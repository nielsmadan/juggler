import Darwin
import Foundation
import Network

actor ScriptingServer {
    @MainActor
    static let shared = ScriptingServer(
        sessionManager: .shared,
        directory: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Juggler/Scripting", isDirectory: true),
        filename: TestInstanceConfig.scriptingSocketFilename()
    )

    private struct Client {
        let connection: NWConnection
        let request: Task<Void, Never>
        let deadline: Task<Void, Never>

        func cancel() {
            request.cancel()
            connection.cancel()
        }
    }

    private let sessionManager: SessionManager
    private let directory: URL
    private let filename: String
    private let queue: DispatchQueue
    private var listener: NWListener?
    private var listenerTask: Task<Void, Never>?
    private var socketLease: ScriptingSocketLease?
    private var ownedSocket: ScriptingSocketInode?
    private var startup: CheckedContinuation<Void, Error>?
    private var startupDeadline: Task<Void, Never>?
    private var clients: [UUID: Client] = [:]
    private var isHydrated = false
    private(set) var isStopping = false
    var activeClientCount: Int { clients.count }

    init(
        sessionManager: SessionManager, directory: URL, filename: String,
        queue: DispatchQueue = DispatchQueue(label: "com.juggler.scripting")
    ) {
        self.sessionManager = sessionManager
        self.directory = directory
        self.filename = filename
        self.queue = queue
    }

    func start() async throws {
        try Task.checkCancellation()
        guard !isStopping else { throw CancellationError() }
        guard listener == nil else { throw ScriptingServerError.endpointInUse }

        let lease = try ScriptingSocketLease(directory: directory, filename: filename)
        try lease.removeStaleSocket()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .unix(path: lease.path)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        socketLease = lease

        let (states, stateUpdates) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { state in
            stateUpdates.yield(state)
            if case .cancelled = state { stateUpdates.finish() }
        }
        let permits = DispatchSemaphore(value: 16)
        listener.newConnectionHandler = { [weak self] connection in
            guard permits.wait(timeout: .now()) == .success else {
                connection.cancel()
                return
            }
            Task {
                guard let self else {
                    connection.cancel()
                    permits.signal()
                    return
                }
                await self.accept(connection, permit: permits)
            }
        }

        let listenerTask = Task { [weak self] in
            for await state in states {
                await self?.listenerChanged(state)
            }
        }
        self.listenerTask = listenerTask
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    startup = continuation
                    startupDeadline = Task {
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        guard startup != nil else { return }
                        cancelListener(ScriptingServerError.startupTimeout)
                    }
                    listener.start(queue: queue)
                }
            } onCancel: { [weak self] in
                Task { await self?.stop() }
            }
        } catch {
            await listenerTask.value
            throw error
        }
    }

    func markReady() {
        guard !isStopping else { return }
        isHydrated = true
    }

    func stop() async {
        isStopping = true
        let activeClients = Array(clients.values)
        activeClients.forEach { $0.cancel() }
        // A pending bind must report its inode before cancellation.
        if startup == nil { listener?.cancel() }
        await listenerTask?.value
        for client in activeClients {
            await client.request.value
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            do {
                ownedSocket = try socketLease?.boundInode()
                if isStopping {
                    cancelListener(CancellationError())
                } else {
                    try socketLease?.recordOwnership()
                    finishStartup(.success(()))
                }
            } catch {
                cancelListener(error)
            }
        case let .waiting(error), let .failed(error):
            cancelListener(error)
        case .cancelled:
            isStopping = true
            clients.values.forEach { $0.cancel() }
            if let ownedSocket { socketLease?.removeSocket(matching: ownedSocket) }
            socketLease = nil
            listener = nil
            finishStartup(.failure(CancellationError()))
        default:
            break
        }
    }

    private func finishStartup(_ result: Result<Void, Error>) {
        startupDeadline?.cancel()
        startupDeadline = nil
        startup?.resume(with: result)
        startup = nil
    }

    private func cancelListener(_ error: Error) {
        isStopping = true
        finishStartup(.failure(error))
        clients.values.forEach { $0.cancel() }
        listener?.cancel()
    }

    private func accept(_ connection: NWConnection, permit: DispatchSemaphore) {
        guard !isStopping else {
            connection.cancel()
            permit.signal()
            return
        }

        let id = UUID()
        connection.start(queue: queue)
        let request = Task {
            defer {
                clients.removeValue(forKey: id)?.deadline.cancel()
                connection.cancel()
                permit.signal()
            }
            await serve(connection)
        }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            clients[id]?.cancel()
        }
        clients[id] = Client(connection: connection, request: request, deadline: deadline)
    }

    private func serve(_ connection: NWConnection) async {
        let response: HTTPResponse
        do {
            let command = try await Self.receiveCommand(connection)
            guard !isStopping, !Task.isCancelled else { return }
            guard isHydrated, ownedSocket != nil else { throw ScriptingAPI.Failure.notReady }
            let manager = sessionManager
            let snapshot = try await MainActor.run {
                try Task.checkCancellation()
                return try manager.execute(command)
            }
            response = try ScriptingAPI.snapshotResponse(snapshot)
        } catch let error as ScriptingAPI.Failure {
            response = error.response
        } catch ScriptError.invalidRequest {
            response = ScriptingAPI.Failure.invalidRequest.response
        } catch ScriptError.staleSessions {
            response = ScriptingAPI.Failure.staleSessions.response
        } catch is CancellationError {
            return
        } catch is NWError {
            return
        } catch {
            response = ScriptingAPI.Failure.internalError.response
        }
        guard !isStopping, !Task.isCancelled else { return }
        await withCheckedContinuation { continuation in
            connection.send(content: response.serialize(), completion: .contentProcessed { _ in
                continuation.resume()
            })
        }
    }

    private static func receiveCommand(_ connection: NWConnection) async throws -> ScriptCommand {
        var parser = ScriptingAPI.Parser()
        while !Task.isCancelled {
            let (data, isComplete): (Data, Bool) = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: (data ?? Data(), isComplete))
                    }
                }
            }
            if let command = try parser.receive(data, isComplete: isComplete) { return command }
        }
        throw CancellationError()
    }
}

private nonisolated enum ScriptingServerError: LocalizedError {
    case invalidPath
    case unsafeDirectory
    case unsafeEndpoint
    case endpointInUse
    case startupTimeout

    var errorDescription: String? {
        switch self {
        case .invalidPath: "Invalid scripting socket path."
        case .unsafeDirectory: "The scripting socket directory must be private and owned by this user."
        case .unsafeEndpoint: "The scripting socket or lock file could not be verified."
        case .endpointInUse: "The scripting socket is already in use."
        case .startupTimeout: "The scripting socket did not start in time."
        }
    }
}

private nonisolated struct ScriptingSocketInode: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

private final nonisolated class ScriptingSocketLease {
    let path: String
    private let filename: String
    private let ownerFilename: String
    private let directoryDescriptor: Int32
    private let lockDescriptor: Int32

    init(directory: URL, filename: String) throws {
        let path = directory.appendingPathComponent(filename, isDirectory: false).path
        guard directory.isFileURL, path.hasPrefix("/"), !path.utf8.contains(0),
              !filename.isEmpty, filename != ".", filename != "..", !filename.utf8.contains(47),
              path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        else { throw ScriptingServerError.invalidPath }

        let descriptor = try Self.openPrivateDirectory(directory)
        do {
            lockDescriptor = try Self.lockEndpoint(filename + ".lock", in: descriptor)
        } catch {
            close(descriptor)
            throw error
        }
        directoryDescriptor = descriptor
        self.filename = filename
        ownerFilename = filename + ".owner"
        self.path = path
    }

    deinit {
        close(lockDescriptor)
        close(directoryDescriptor)
    }

    func boundInode() throws -> ScriptingSocketInode {
        var bound = stat()
        guard let inode = try socketInode(filename), lstat(path, &bound) == 0,
              ScriptingSocketInode(bound) == inode else {
            throw ScriptingServerError.unsafeEndpoint
        }
        return inode
    }

    func recordOwnership() throws {
        // A hard link keeps the socket inode from being recycled after a crash.
        guard linkat(directoryDescriptor, filename, directoryDescriptor, ownerFilename, 0) == 0 else {
            throw ScriptingServerError.unsafeEndpoint
        }
    }

    func removeStaleSocket() throws {
        let recordedOwner = try socketInode(ownerFilename)
        guard let oldSocket = try socketInode(filename) else {
            if recordedOwner != nil, unlinkat(directoryDescriptor, ownerFilename, 0) != 0 {
                throw ScriptingServerError.unsafeEndpoint
            }
            return
        }
        guard oldSocket == recordedOwner else { throw ScriptingServerError.endpointInUse }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw ScriptingServerError.unsafeEndpoint }
        defer { close(probe) }
        guard fcntl(probe, F_SETFD, FD_CLOEXEC) == 0, fcntl(probe, F_SETFL, O_NONBLOCK) == 0 else {
            throw ScriptingServerError.unsafeEndpoint
        }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == -1, errno == ECONNREFUSED else { throw ScriptingServerError.endpointInUse }
        guard try socketInode(filename) == oldSocket, try socketInode(ownerFilename) == oldSocket,
              unlinkat(directoryDescriptor, filename, 0) == 0, unlinkat(directoryDescriptor, ownerFilename, 0) == 0
        else {
            throw ScriptingServerError.unsafeEndpoint
        }
    }

    func removeSocket(matching inode: ScriptingSocketInode) {
        if (try? socketInode(filename)) == inode {
            unlinkat(directoryDescriptor, filename, 0)
        }
        if (try? socketInode(ownerFilename)) == inode {
            unlinkat(directoryDescriptor, ownerFilename, 0)
        }
    }

    private func socketInode(_ name: String) throws -> ScriptingSocketInode? {
        var info = stat()
        if fstatat(directoryDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == -1 {
            guard errno == ENOENT else { throw ScriptingServerError.unsafeEndpoint }
            return nil
        }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else {
            throw ScriptingServerError.unsafeEndpoint
        }
        return ScriptingSocketInode(info)
    }

    private static func openPrivateDirectory(_ directory: URL) throws -> Int32 {
        try FileManager.default.createDirectory(
            at: directory.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let path = directory.path
        guard mkdir(path, 0o700) == 0 || errno == EEXIST else { throw ScriptingServerError.unsafeDirectory }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw ScriptingServerError.unsafeDirectory
        }

        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw ScriptingServerError.unsafeDirectory }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, ScriptingSocketInode(opened) == ScriptingSocketInode(info),
              opened.st_mode & 0o7777 == 0o700, opened.st_uid == geteuid(), hasNoACL(descriptor)
        else {
            close(descriptor)
            throw ScriptingServerError.unsafeDirectory
        }
        return descriptor
    }

    private static func hasNoACL(_ descriptor: Int32) -> Bool {
        if let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) {
            acl_free(UnsafeMutableRawPointer(acl))
            return false
        }
        return errno == ENOENT || errno == ENOTSUP
    }

    private static func lockEndpoint(_ name: String, in directoryDescriptor: Int32) throws -> Int32 {
        let flags = O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let descriptor = openat(directoryDescriptor, name, flags, 0o600)
        guard descriptor >= 0 else { throw ScriptingServerError.unsafeEndpoint }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1
        else {
            close(descriptor)
            throw ScriptingServerError.unsafeEndpoint
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw ScriptingServerError.endpointInUse
        }
        return descriptor
    }
}
