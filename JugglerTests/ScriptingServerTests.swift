import Darwin
import Foundation
@testable import Juggler
import Testing

@Suite(.serialized)
@MainActor
struct ScriptingServerTests {
    @Test func curlWaitsForHydrationAndReceivesCommittedSnapshots() async throws {
        let first = makeSession("first")
        let second = makeSession("second")
        try await ScriptingTestFixture.withServer(sessions: [first, second], ready: false) { server, path in
            let pending = try await ScriptingTestFixture.curl(
                path,
                method: "PATCH",
                body: #"{"all":true,"backburnered":true}"#
            )
            #expect(pending.status == 503)
            #expect(try pending.error() == "not_ready")

            await server.markReady()
            let initial = try await ScriptingTestFixture.curl(path)
            #expect(initial.status == 200)
            #expect(try initial.rows().map(\.id) == [first.scriptID, second.scriptID])
            #expect(try initial.rows().map(\.state) == ["idle", "idle"])

            let ordered = try await ScriptingTestFixture.curl(path, route: "order", method: "PUT",
                                                              body: Self.ids(second.scriptID, first.scriptID))
            #expect(ordered.status == 200)
            #expect(try ordered.rows().map(\.terminalSessionID) == ["second", "first"])

            let stale = try await ScriptingTestFixture.curl(
                path,
                route: "order",
                method: "PUT",
                body: Self.ids(first.scriptID)
            )
            #expect(stale.status == 409)
            #expect(try stale.error() == "stale_sessions")
            let repeated = try await ScriptingTestFixture.curl(
                path,
                method: "PATCH",
                body: Self.patchIDs([first.scriptID, first.scriptID], fields: #""backburnered":true"#)
            )
            #expect(repeated.status == 400)
            #expect(try repeated.error() == "invalid_request")
            let current = try await ScriptingTestFixture.curl(path)
            #expect(try current.rows().map(\.id) == [second.scriptID, first.scriptID])

            let hook = try await ScriptingTestFixture.curl(path, path: "/hook", method: "POST")
            #expect(hook.status == 404)
            #expect(try hook.error() == "not_found")
            let wrongMethod = try await ScriptingTestFixture.curl(path, method: "PUT")
            #expect(wrongMethod.status == 405)
            #expect(try wrongMethod.error() == "method_not_allowed")
        }
    }

    @Test func concurrentWritesReturnSnapshotsOfWholeCommits() async throws {
        let first = makeSession("first")
        let second = makeSession("second")
        try await ScriptingTestFixture.withServer(sessions: [first, second]) { _, path in
            async let left = ScriptingTestFixture.curl(
                path,
                method: "PATCH",
                body: Self.patchIDs([first.scriptID], fields: #""backburnered":true"#)
            )
            async let right = ScriptingTestFixture.curl(
                path,
                method: "PATCH",
                body: Self.patchIDs([second.scriptID], fields: #""backburnered":true"#)
            )
            let replies = try await [left, right]
            let changed = try replies.map { try $0.rows().filter { $0.state == "backburner" }.map(\.id) }
            #expect(replies.map(\.status) == [200, 200])
            #expect(changed.map(\.count).sorted() == [1, 2])
            #expect(changed[0].contains(first.scriptID))
            #expect(changed[1].contains(second.scriptID))

            let reactivated = try await ScriptingTestFixture.curl(
                path,
                method: "PATCH",
                body: #"{"all":true,"backburnered":false}"#
            )
            #expect(reactivated.status == 200)
            #expect(try reactivated.rows().map(\.state) == ["idle", "idle"])
        }
    }

    @Test func fragmentedAndTruncatedBodiesAreHandledOnTheSocket() async throws {
        let row = makeSession("target")
        try await ScriptingTestFixture.withServer(sessions: [row]) { _, path in
            let request = "PATCH /v1/sessions HTTP/1.1\r\nHost: localhost\r\n"
                + "Content-Type: application/json\r\nContent-Length: 32\r\n\r\n"
            let truncated = try RawScriptingSocket()
            try truncated.connect(to: path)
            try truncated.write(request + #"{"all":t"#)
            try truncated.finishWriting()
            let badResponse = try await Task.detached { try truncated.readToEnd() }.value
            #expect(badResponse.hasPrefix("HTTP/1.1 400 "))
            #expect(badResponse.hasSuffix(#"{"error":"invalid_request"}"#))
            let current = try await ScriptingTestFixture.curl(path)
            #expect(try current.rows().map(\.state) == ["idle"])

            let fragmented = try RawScriptingSocket()
            try fragmented.connect(to: path)
            let body = String(repeating: " ", count: 16384) + #"{"all":true,"backburnered":true}"#
            let header = "PATCH /v1/sessions HTTP/1.1\r\nHost: localhost\r\n"
                + "Content-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n"
            try fragmented.write(header + body)
            let goodResponse = try await Task.detached { try fragmented.readToEnd() }.value
            #expect(goodResponse.hasPrefix("HTTP/1.1 200 "))
            let final = try await ScriptingTestFixture.curl(path)
            #expect(try final.rows().map(\.state) == ["backburner"])
        }
    }

    @Test func partialClientsTimeOutAndShutdownClosesActiveClients() async throws {
        try await ScriptingTestFixture.withServer { server, path in
            let slow = try RawScriptingSocket()
            try slow.connect(to: path)
            try slow.write("GET /v1/sessions")
            let expired = try await Task.detached { try slow.readToEnd() }.value
            #expect(expired.isEmpty)
            let available = try await ScriptingTestFixture.curl(path)
            #expect(available.status == 200)
            try #require(await Self.waitUntil { await server.activeClientCount == 0 })

            let active = try RawScriptingSocket()
            let connectedAt = ContinuousClock.now
            try active.connect(to: path)
            try active.write("GET /v1/sessions")
            try #require(await Self.waitUntil { await server.activeClientCount == 1 })
            await server.stop()
            let closed = try await Task.detached { try active.readToEnd() }.value
            #expect(closed.isEmpty)
            #expect(connectedAt.duration(to: .now) < .seconds(5))
            #expect(!FileManager.default.fileExists(atPath: path.path))
        }
    }

    @Test func headerErrorsReturnBeforeReadingTheBody() async throws {
        try await ScriptingTestFixture.withServer { _, path in
            let waiting = try RawScriptingSocket()
            try waiting.connect(to: path)
            try waiting.write(
                "PATCH /v1/sessions HTTP/1.1\r\nHost: localhost\r\n"
                    + "Content-Type: application/json\r\nContent-Length: 32\r\nExpect: 100-continue\r\n\r\n"
            )
            let rejected = try await Task.detached { try waiting.readToEnd() }.value
            #expect(rejected.hasPrefix("HTTP/1.1 417 "))
            #expect(rejected.hasSuffix(#"{"error":"expectation_failed"}"#))

            let wrongMethod = try RawScriptingSocket()
            try wrongMethod.connect(to: path)
            try wrongMethod.write("GET /v1/sessions/order HTTP/1.1\r\nHost: localhost\r\n\r\n")
            let disallowed = try await Task.detached { try wrongMethod.readToEnd() }.value
            #expect(disallowed.hasPrefix("HTTP/1.1 405 "))
            #expect(disallowed.contains("\r\nAllow: PUT\r\n"))

            let oversized = try RawScriptingSocket()
            try oversized.connect(to: path)
            try oversized.write(
                "PATCH /v1/sessions HTTP/1.1\r\nHost: localhost\r\n"
                    + "Content-Type: application/json\r\nContent-Length: 1048577\r\n\r\n"
            )
            let tooLarge = try await Task.detached { try oversized.readToEnd() }.value
            #expect(tooLarge.hasPrefix("HTTP/1.1 413 "))
            #expect(tooLarge.hasSuffix(#"{"error":"request_too_large"}"#))
        }
    }

    @Test func competingStartsLeaveOneOwnerAndReleaseTheLockOnShutdown() async throws {
        let directory = try ScriptingTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = ScriptingTestFixture.makeServer(in: directory)
        let second = ScriptingTestFixture.makeServer(in: directory)
        async let left = Self.started(first)
        async let right = Self.started(second)
        let outcomes = await [left, right]
        #expect(outcomes.filter { $0 }.count == 1)

        let winner = outcomes[0] ? first : second
        await winner.markReady()
        let response = try await ScriptingTestFixture.curl(directory.appendingPathComponent("api.sock"))
        #expect(response.status == 200)
        await first.stop()
        await second.stop()

        let successor = ScriptingTestFixture.makeServer(in: directory)
        try await successor.start()
        await successor.stop()
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("api.sock").path))
    }

    @Test func aStopRacingStartupLeavesNoEndpointAndPreventsRestart() async throws {
        let directory = try ScriptingTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = DispatchQueue(label: "scripting-pending-start-test")
        let server = ScriptingServer(
            sessionManager: TestFixtures.isolatedSessionManager(), directory: directory, filename: "api.sock",
            queue: queue
        )
        queue.suspend()
        let startup = Task { try await server.start() }
        let lockFile = directory.appendingPathComponent("api.sock.lock")
        let started = await Self.waitUntil { FileManager.default.fileExists(atPath: lockFile.path) }
        let shutdown = Task { await server.stop() }
        let stopping = await Self.waitUntil { await server.isStopping }
        queue.resume()

        #expect(started)
        #expect(stopping)
        await #expect(throws: CancellationError.self) { try await startup.value }
        await shutdown.value
        await server.markReady()

        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("api.sock").path))
        await #expect(throws: CancellationError.self) { try await server.start() }
        let successor = ScriptingTestFixture.makeServer(in: directory)
        try await successor.start()
        await successor.stop()
    }

    @Test func foreignSocketsArePreservedEvenBeforeListening() async throws {
        let directory = try ScriptingTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("api.sock")
        let live = try RawScriptingSocket()
        try live.bind(to: path)
        let competing = ScriptingTestFixture.makeServer(in: directory)
        await #expect(throws: (any Error).self) { try await competing.start() }
        await competing.stop()
        try live.listen()
        let probe = try RawScriptingSocket()
        try probe.connect(to: path)
    }

    @Test func recordedSocketsAreReplacedOnlyWhenTheyStopAcceptingConnections() async throws {
        let directory = try ScriptingTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("api.sock")
        let owner = directory.appendingPathComponent("api.sock.owner")
        do {
            let live = try RawScriptingSocket()
            try live.bind(to: path)
            try #require(link(path.path, owner.path) == 0)
            try live.listen()
            let competing = ScriptingTestFixture.makeServer(in: directory)
            await #expect(throws: (any Error).self) { try await competing.start() }
            await competing.stop()
            let probe = try RawScriptingSocket()
            try probe.connect(to: path)
        }

        let server = ScriptingTestFixture.makeServer(in: directory)
        try await server.start()
        await server.markReady()
        var bound = stat()
        var marker = stat()
        #expect(lstat(path.path, &bound) == 0)
        #expect(lstat(owner.path, &marker) == 0)
        #expect(marker.st_dev == bound.st_dev)
        #expect(marker.st_ino == bound.st_ino)
        let response = try await ScriptingTestFixture.curl(path)
        await server.stop()
        #expect(response.status == 200)
        #expect(!FileManager.default.fileExists(atPath: path.path))
        #expect(!FileManager.default.fileExists(atPath: owner.path))
    }

    @Test func shutdownLeavesAReplacementInodeAlone() async throws {
        try await ScriptingTestFixture.withServer { server, path in
            try FileManager.default.moveItem(
                at: path,
                to: path.deletingLastPathComponent().appendingPathComponent("old")
            )
            let replacement = try RawScriptingSocket()
            try replacement.bind(to: path)
            try replacement.listen()

            await server.stop()

            let client = try RawScriptingSocket()
            try client.connect(to: path)
        }
    }

    @Test func unsafeDirectoriesAndNonSocketEndpointsAreRejected() async throws {
        let root = try ScriptingTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let unsafe = root.appendingPathComponent("public", isDirectory: true)
        let linkedDirectory = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: unsafe, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unsafe.path)
        try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: root)

        for directory in [unsafe, linkedDirectory] {
            let server = ScriptingTestFixture.makeServer(in: directory)
            await #expect(throws: (any Error).self) { try await server.start() }
            await server.stop()
        }

        let original = root.appendingPathComponent("original")
        let linkedSocket = root.appendingPathComponent("linked.sock")
        let contents = Data("preserve me".utf8)
        try contents.write(to: original)
        try FileManager.default.createSymbolicLink(at: linkedSocket, withDestinationURL: original)

        for filename in ["original", "linked.sock", String(repeating: "é", count: 53) + ".sock"] {
            let server = ScriptingTestFixture.makeServer(in: root, filename: filename)
            await #expect(throws: (any Error).self) { try await server.start() }
            await server.stop()
        }
        #expect(try Data(contentsOf: original) == contents)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linkedSocket.path) == original.path)
    }

    @Test func instancesHaveIndependentSockets() async throws {
        let directory = try ScriptingTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = TestDefaults.fresh()
        let primary = TestInstanceConfig.scriptingSocketFilename(defaults)
        defaults.set(7497, forKey: "hookPort")
        let testInstance = TestInstanceConfig.scriptingSocketFilename(defaults)
        #expect(primary == "api.sock")
        #expect(testInstance == "api_7497.sock")

        let first = ScriptingTestFixture.makeServer(
            in: directory,
            filename: primary,
            sessions: [makeSession("primary")]
        )
        let second = ScriptingTestFixture.makeServer(
            in: directory,
            filename: testInstance,
            sessions: [makeSession("test")]
        )
        try await first.start()
        do {
            try await second.start()
            await first.markReady()
            await second.markReady()
            let primary = try await ScriptingTestFixture.curl(directory.appendingPathComponent(primary))
            let test = try await ScriptingTestFixture.curl(directory.appendingPathComponent(testInstance))
            #expect(try primary.rows().map(\.terminalSessionID) == ["primary"])
            #expect(try test.rows().map(\.terminalSessionID) == ["test"])
        } catch {
            await first.stop()
            await second.stop()
            throw error
        }
        await first.stop()
        await second.stop()
    }

    private nonisolated static func started(_ server: ScriptingServer) async -> Bool {
        do {
            try await server.start()
            return true
        } catch {
            return false
        }
    }

    private static func waitUntil(_ condition: () async -> Bool) async -> Bool {
        for _ in 0 ..< 100 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func curlCoversSingleSessionMutationsDismissSendToBackAndControls() async throws {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions,
            AppStorageKeys.autoAdvanceOnBusy,
            AppStorageKeys.autoRestartOnIdle,
            AppStorageKeys.beaconEnabled
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.prioritizePermissionSessions)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoRestartOnIdle)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.beaconEnabled)

        let first = makeSession("first")
        let second = makeSession("second")
        try await ScriptingTestFixture.withServer(sessions: [first, second]) { _, path in
            let patched = try await ScriptingTestFixture.curl(
                path,
                route: first.scriptID.uuidString,
                method: "PATCH",
                body: #"{"customName":"Primary","note":"check PR","isPrioritized":true}"#
            )
            #expect(patched.status == 200)
            let updatedFirst = try #require(patched.rows().first { $0.id == first.scriptID })
            #expect(updatedFirst.customName == "Primary")
            #expect(updatedFirst.note == "check PR")
            #expect(updatedFirst.isPrioritized)

            let sentBack = try await ScriptingTestFixture.curl(
                path,
                route: "\(first.scriptID.uuidString)/send-to-back",
                method: "POST"
            )
            #expect(sentBack.status == 200)
            #expect(try sentBack.rows().map(\.id) == [second.scriptID, first.scriptID])

            let initialControls = try await ScriptingTestFixture.curl(path, path: "/v1/controls", method: "GET")
            #expect(initialControls.status == 200)
            #expect(try initialControls.controls() == ScriptingTestFixture.Controls(
                mode: "fair",
                permissionFirst: false,
                autoNext: false,
                autoRestart: false,
                beacon: true,
                showsHidden: false
            ))

            let controls = try await ScriptingTestFixture.curl(
                path,
                path: "/v1/controls",
                method: "PATCH",
                body: #"{"mode":"static","permissionFirst":true,"autoNext":true,"beacon":false,"showsHidden":true}"#
            )
            #expect(controls.status == 200)
            #expect(try controls.controls() == ScriptingTestFixture.Controls(
                mode: "static",
                permissionFirst: true,
                autoNext: true,
                autoRestart: false,
                beacon: false,
                showsHidden: true
            ))

            let deleted = try await ScriptingTestFixture.curl(
                path,
                route: first.scriptID.uuidString,
                method: "DELETE"
            )
            #expect(deleted.status == 200)
            #expect(try deleted.rows().map(\.id) == [second.scriptID])

            let dismissedAll = try await ScriptingTestFixture.curl(
                path,
                route: "dismiss",
                method: "POST",
                body: #"{"all":true}"#
            )
            #expect(dismissedAll.status == 200)
            #expect(try dismissedAll.rows().isEmpty)
        }
    }

    private static func ids(_ ids: UUID...) -> String {
        #"{"ids":[\#(ids.map { "\"\($0)\"" }.joined(separator: ","))]}"#
    }

    private static func patchIDs(_ ids: [UUID], fields: String) -> String {
        #"{"ids":[\#(ids.map { "\"\($0)\"" }.joined(separator: ","))],\#(fields)}"#
    }
}

private final nonisolated class RawScriptingSocket: Sendable {
    private let descriptor: Int32

    init() throws {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Self.socketError }
        var timeout = timeval(tv_sec: 8, tv_usec: 0)
        var noSIGPIPE: Int32 = 1
        guard setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSIGPIPE, socklen_t(MemoryLayout<Int32>.size)) == 0
        else {
            let error = Self.socketError
            close(descriptor)
            throw error
        }
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    func connect(to path: URL) throws {
        try withAddress(path) { Darwin.connect(descriptor, $0, $1) }
    }

    func bind(to path: URL) throws {
        try withAddress(path) { Darwin.bind(descriptor, $0, $1) }
    }

    func listen() throws {
        guard Darwin.listen(descriptor, 16) == 0 else { throw Self.socketError }
    }

    func finishWriting() throws {
        guard shutdown(descriptor, SHUT_WR) == 0 else { throw Self.socketError }
    }

    func write(_ value: String) throws {
        let bytes = Data(value.utf8)
        try bytes.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(descriptor, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
                guard written > 0 else { throw Self.socketError }
                offset += written
            }
        }
    }

    func readToEnd() throws -> String {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var data = Data()
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            guard count >= 0 else { throw Self.socketError }
            if count == 0 { return try #require(String(bytes: data, encoding: .utf8)) }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    private static var socketError: POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private func withAddress(_ path: URL, _ operation: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.path.utf8) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                operation($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw Self.socketError }
    }
}
