import Foundation
import Network

actor HookServer {
    @MainActor
    static let shared = HookServer(
        sessionManager: .shared,
        loadRunningSessions: { try await HooklinesinkerClient.shared.sessions(timeout: .seconds(5)) },
        notificationManager: .shared
    )

    private var listener: NWListener?
    private var eventProcessingTask: Task<Void, Never>?
    private var pendingActions: [HookServerRequestAction] = []
    private var terminalRefreshTasks: [String: Task<Void, Never>] = [:]
    private var pendingTerminalRefreshes: [String: TerminalRefreshRequest] = [:]
    private var sessionReconciliations: [String: PendingSessionReconciliation] = [:]
    private var reconciliationWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var hasConnectedToITerm2 = false
    private var warnedEmptySessionSources: Set<String> = []
    /// Keep handled binding IDs until hydration completes to prevent stale snapshots from overwriting live updates.
    private var bindingsHandledLive: Set<String> = []
    private var hasHydrated = false
    private var workGeneration = 0
    private var port: UInt16 = 7483
    private let maxRequestSize = 1_048_576
    private let maxPendingActions = 256
    private let maxRetainedInvalidBodySize = 200
    private let maxLoggedFieldLength = 120
    private let maxLoggedPayloadBytes = 4096
    private let sessionManager: SessionManager
    private let terminalBridgeRegistry: TerminalBridgeRegistry
    private let logManager: LogManager
    private let willProcessQueuedAction: (@Sendable () async -> Void)?
    private let loadRunningSessions: (@Sendable () async throws -> HooklinesinkerSessions)?
    private let notificationSink: SessionNotificationDelivery.Sink?
    private let notificationManager: NotificationManager?
    private var suppressedCodexPermissionBindings: Set<String> = []
    private var codexIgnorePermissionEvents: Bool {
        UserDefaults.standard.bool(forKey: AppStorageKeys.codexIgnorePermissionEvents)
    }

    @MainActor
    init(
        sessionManager: SessionManager = .shared,
        terminalBridgeRegistry: TerminalBridgeRegistry = .shared,
        logManager: LogManager = .shared,
        willProcessQueuedAction: (@Sendable () async -> Void)? = nil,
        loadRunningSessions: (@Sendable () async throws -> HooklinesinkerSessions)? = nil,
        notificationSink: SessionNotificationDelivery.Sink? = nil,
        notificationManager: NotificationManager? = nil
    ) {
        self.sessionManager = sessionManager
        self.terminalBridgeRegistry = terminalBridgeRegistry
        self.logManager = logManager
        self.willProcessQueuedAction = willProcessQueuedAction
        self.loadRunningSessions = loadRunningSessions
        self.notificationSink = notificationSink
        self.notificationManager = notificationManager
    }

    func start() async throws {
        port = TestInstanceConfig.hookPort()
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(integerLiteral: port)
        )

        listener = try NWListener(using: parameters)

        listener?.newConnectionHandler = { [weak self] connection in
            Task {
                await self?.handleConnection(connection)
            }
        }

        listener?.stateUpdateHandler = { [port] state in
            switch state {
            case .ready:
                Task { await MainActor.run { logInfo(.hooks, "Hook server listening on port \(port)") } }
            case let .failed(error):
                Task { await MainActor.run { logError(.hooks, "Hook server failed: \(error)") } }
            default:
                break
            }
        }

        listener?.start(queue: .global())
    }

    func stop() {
        listener?.cancel()
        listener = nil
        workGeneration += 1
        eventProcessingTask?.cancel()
        eventProcessingTask = nil
        pendingActions.removeAll()
        for task in terminalRefreshTasks.values {
            task.cancel()
        }
        terminalRefreshTasks.removeAll()
        pendingTerminalRefreshes.removeAll()
        for pane in Array(sessionReconciliations.keys) {
            cancelSessionReconciliation(pane: pane)
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: .global())

        receiveHTTPRequest(connection) { request in
            Task {
                await self.acknowledge(request, on: connection)
            }
        }
    }

    private func acknowledge(_ request: HTTPRequest, on connection: NWConnection) async {
        await acknowledge(request) { [weak self] response in
            self?.sendHTTPResponseData(connection, data: response.serialize())
        }
    }

    func acknowledge(
        _ request: HTTPRequest,
        sendResponse: @escaping @Sendable (HTTPResponse) async -> Void
    ) async {
        let routedRequest = routeRequest(request)
        await sendResponse(routedRequest.response)
        await enqueue(routedRequest.action)
    }

    private func enqueue(_ action: HookServerRequestAction) async {
        if case .none = action { return }

        let queueWasFull = pendingActions.count >= maxPendingActions
        if queueWasFull {
            let dropped = pendingActions.removeFirst()
            if case let .reconcileSession(pane, requestID, _) = dropped {
                finishSessionReconciliation(pane: pane, requestID: requestID)
            }
        }
        pendingActions.append(action)
        if eventProcessingTask == nil {
            let generation = workGeneration
            eventProcessingTask = Task { [weak self] in
                await self?.processQueuedActions(generation: generation)
            }
        }
        if queueWasFull {
            await MainActor.run {
                logWarning(.hooks, "Hook event queue full; dropped oldest pending event")
            }
        }
    }

    private func processQueuedActions(generation: Int) async {
        while generation == workGeneration, !Task.isCancelled, !pendingActions.isEmpty {
            let action = pendingActions.removeFirst()
            await willProcessQueuedAction?()
            guard generation == workGeneration, !Task.isCancelled else { break }
            await processRequestAction(action)
        }
        if generation == workGeneration {
            eventProcessingTask = nil
        }
    }

    func waitForQueuedRequests() async {
        let task = eventProcessingTask
        await task?.value
    }

    func waitForTerminalRefreshes() async {
        while !terminalRefreshTasks.isEmpty {
            let tasks = Array(terminalRefreshTasks.values)
            for task in tasks {
                await task.value
            }
        }
    }

    func waitForSessionReconciliations() async {
        while !sessionReconciliations.isEmpty {
            await waitForStartupReconciliations()
        }
    }

    func waitForStartupReconciliations() async {
        let requests = sessionReconciliations.mapValues(\.id)
        for (pane, requestID) in requests {
            await waitForSessionReconciliation(pane: pane, requestID: requestID)
        }
    }

    var hasReconciliationWaitersForTesting: Bool { !reconciliationWaiters.isEmpty }

    private func waitForSessionReconciliation(pane: String, requestID: UUID) async {
        guard sessionReconciliations[pane]?.id == requestID else { return }
        await withCheckedContinuation { continuation in
            reconciliationWaiters[requestID, default: []].append(continuation)
        }
    }

    private nonisolated func receiveHTTPRequest(
        _ connection: NWConnection,
        completion: @escaping @Sendable (HTTPRequest) -> Void
    ) {
        receiveFullRequest(connection, buffer: Data(), completion: completion)
    }

    private nonisolated func receiveFullRequest(
        _ connection: NWConnection,
        buffer: Data,
        completion: @escaping @Sendable (HTTPRequest) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            guard let data, error == nil else {
                if !buffer.isEmpty, let request = HTTPRequest.parse(buffer) {
                    completion(request)
                } else {
                    connection.cancel()
                }
                return
            }

            var accumulated = buffer
            accumulated.append(data)

            guard accumulated.count <= self.maxRequestSize else {
                connection.cancel()
                return
            }

            if self.hasCompleteHTTPBody(accumulated) || isComplete {
                if let request = HTTPRequest.parse(accumulated) {
                    completion(request)
                } else {
                    connection.cancel()
                }
            } else {
                self.receiveFullRequest(connection, buffer: accumulated, completion: completion)
            }
        }
    }

    nonisolated func hasCompleteHTTPBody(_ data: Data) -> Bool {
        let string = String(bytes: data, encoding: .utf8) ?? ""

        guard let separatorRange = string.range(of: "\r\n\r\n") else {
            return false
        }

        let headerPart = string[string.startIndex ..< separatorRange.lowerBound]
        let bodyStartIndex = separatorRange.upperBound
        let currentBodyLength = string[bodyStartIndex...].utf8.count

        for line in headerPart.split(separator: "\r\n") where line.lowercased().hasPrefix("content-length:") {
            let value = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
            if let contentLength = Int(value) {
                return currentBodyLength >= contentLength
            }
        }

        // Without a parseable Content-Length, assume the body is complete once the header separator arrives.
        return true
    }

    private nonisolated func sendHTTPResponseData(_ connection: NWConnection, data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    func decodeUnifiedPayload(_ body: String) -> UnifiedHookPayload? {
        try? JSONDecoder().decode(UnifiedHookPayload.self, from: Data(body.utf8))
    }

    func decodeStatusPayload(_ body: String) -> HooklinesinkerStatus? {
        guard let status = try? JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(body.utf8)),
              status.protocol == HooklinesinkerStatus.supportedProtocol
        else { return nil }
        return status
    }

    func processRequest(_ request: HTTPRequest) async -> HTTPResponse {
        let routedRequest = routeRequest(request)
        await processRequestAction(routedRequest.action)
        return routedRequest.response
    }

    func routeRequest(_ request: HTTPRequest) -> RoutedHTTPRequest {
        guard request.method == "POST" else {
            return RoutedHTTPRequest(
                response: HTTPResponse(
                    status: .methodNotAllowed,
                    body: #"{"status":"error","message":"Method not allowed"}"#
                ),
                action: .none
            )
        }

        switch request.path {
        case "/hook":
            if let status = decodeStatusPayload(request.body) {
                return RoutedHTTPRequest(
                    response: HTTPResponse(status: .ok, body: #"{"status":"ok"}"#),
                    action: .status(status, rawBody: retainedRawBody(request.body, category: .hooks))
                )
            }

            guard let payload = decodeUnifiedPayload(request.body) else {
                return RoutedHTTPRequest(
                    response: HTTPResponse(
                        status: .badRequest,
                        body: #"{"status":"error","message":"Invalid JSON"}"#
                    ),
                    action: .invalidHook(logSafe(request.body, maxBytes: maxRetainedInvalidBodySize))
                )
            }

            return RoutedHTTPRequest(
                response: HTTPResponse(status: .ok, body: #"{"status":"ok"}"#),
                action: .hook(payload, rawBody: retainedRawBody(request.body, category: .hooks))
            )

        case "/kitty-event":
            guard let eventPayload = try? JSONDecoder().decode(KittyEventPayload.self, from: Data(request.body.utf8))
            else {
                return RoutedHTTPRequest(
                    response: HTTPResponse(
                        status: .badRequest,
                        body: #"{"status":"error","message":"Invalid JSON"}"#
                    ),
                    action: .invalidKittyEvent(logSafe(request.body, maxBytes: maxRetainedInvalidBodySize))
                )
            }

            return RoutedHTTPRequest(
                response: HTTPResponse(status: .ok, body: #"{"status":"ok"}"#),
                action: .kittyEvent(eventPayload, rawBody: retainedRawBody(request.body, category: .kitty))
            )

        default:
            return RoutedHTTPRequest(
                response: HTTPResponse(status: .notFound, body: #"{"status":"error","message":"Not found"}"#),
                action: .none
            )
        }
    }

    private func processRequestAction(_ action: HookServerRequestAction) async {
        switch action {
        case let .status(status, rawBody):
            await logRawPayload(kind: "status", rawBody: rawBody, category: .hooks)
            guard !Task.isCancelled else { return }
            await handleStatus(status)
        case let .reconcileSession(pane, requestID, snapshot):
            await reconcileSession(pane: pane, requestID: requestID, snapshot: snapshot)
        case let .hook(payload, rawBody):
            await logRawPayload(kind: "hook", rawBody: rawBody, category: .hooks)
            guard !Task.isCancelled else { return }
            await handleUnifiedHookEvent(payload)
        case let .kittyEvent(payload, rawBody):
            await logRawPayload(kind: "kitty-event", rawBody: rawBody, category: .kitty)
            guard !Task.isCancelled else { return }
            await handleKittyEvent(payload)
        case let .invalidHook(body):
            await logManager.log(.warning, category: .hooks, "Invalid JSON in hook request: \(body)")
        case let .invalidKittyEvent(body):
            await logManager.log(.warning, category: .kitty, "Invalid JSON in kitty-event request: \(body)")
        case .none:
            break
        }
    }

    private func retainedRawBody(_ body: String, category: LogCategory) -> String? {
        guard logManager.shouldCapture(.debug, category: category) else { return nil }
        return logSafe(body, maxBytes: maxLoggedPayloadBytes)
    }

    private func logRawPayload(kind: String, rawBody: String?, category: LogCategory) async {
        guard let rawBody else { return }
        await logManager.log(.debug, category: category, "Raw \(kind) payload: \(rawBody)")
    }

    /// Exported logs are newline-joined, so an unescaped newline here forges log entries.
    private nonisolated func logSafe(_ value: String, maxBytes: Int? = nil) -> String {
        let limit = maxBytes ?? maxLoggedFieldLength
        var result = String.UnicodeScalarView()
        var used = 0
        var truncated = false
        for scalar in value.unicodeScalars {
            let output: UnicodeScalar = scalar.properties.generalCategory == .control ? "?" : scalar
            let width = output.utf8.count
            if used + width > limit {
                truncated = true
                break
            }
            result.append(output)
            used += width
        }
        return truncated ? String(result) + "…" : String(result)
    }

    /// Headless runs (cron, `claude -p`) re-emit this per event and would flush the 500-entry log buffer.
    private func warnOnceAboutEmptySessionID(agent: String, cwd: String, remoteHost: String?) async {
        guard warnedEmptySessionSources.insert("\(agent)|\(cwd)").inserted else { return }
        let remote = remoteHost.flatMap { $0.isEmpty ? nil : $0 } ?? "none"
        let agent = logSafe(agent)
        let cwd = logSafe(cwd)
        let safeRemote = logSafe(remote)
        await MainActor.run {
            logWarning(
                .hooks,
                "Dropping hook events with empty terminal session ID "
                    + "(agent=\(agent), cwd=\(cwd), remote=\(safeRemote)) "
                    + "— further occurrences from this source suppressed"
            )
        }
    }

    // Once tmux detaches, hooklinesinker withholds the terminal; remove the row it had while attached.
    @MainActor
    private func removeDetachedTmuxRows(for status: HooklinesinkerStatus, now: Date) -> Bool {
        guard let pane = status.tmux?.pane, !pane.isEmpty, !status.session.id.isEmpty else { return false }
        let binding = status.bindingIdentity
        let rowIDs = if let current = sessionManager.session(forHookBinding: binding) {
            [current.id]
        } else {
            sessionManager.sessions.filter {
                $0.tmuxPane == pane && $0.agentSessionIdentity == status.agentSessionIdentity
                    && $0.remoteHost.nonEmpty == status.remoteHost.nonEmpty && $0.canRemove(for: binding)
            }.map(\.id)
        }
        for rowID in rowIDs {
            logDebug(.hooks, "Removing \(rowID): its tmux session has no attached client")
            sessionManager.removeSession(sessionID: rowID, now: now)
        }
        return !rowIDs.isEmpty
    }

    // MARK: - Protocol-v1 status ingress

    // Keep dismissed rows hidden during hydration until their bindings report new activity.
    func hydrate(_ statuses: [HooklinesinkerStatus]) async {
        let hiddenByUser = await MainActor.run {
            Set(statuses.filter { sessionManager.isHiddenFromHydration($0) }.map(\.bindingId))
        }
        for status in statuses where status.running {
            let skipReason: String? = if bindingsHandledLive.contains(status.bindingId) {
                "already seen live"
            } else if hiddenByUser.contains(status.bindingId) {
                "the user removed"
            } else {
                nil
            }
            if let skipReason {
                let event = logSafe(status.event)
                await MainActor.run {
                    logDebug(.hooks, "Skipping hydration for binding \(skipReason): \(event)")
                }
                continue
            }
            await handleStatus(status, source: .hydration)
        }
        hasHydrated = true
        bindingsHandledLive.removeAll()
    }

    /// Prune removal records only after a complete ledger read to keep dismissed rows hidden across partial snapshots.
    func hydrate(from snapshot: HooklinesinkerSessions) async {
        await hydrate(snapshot.statuses)
        guard snapshot.listsEveryLedgerRecord else { return }
        await MainActor.run {
            sessionManager.pruneHiddenBindings(keeping: Set(snapshot.statuses.map(\.bindingId)))
        }
    }

    private func recordHandledLive(_ bindingID: String) {
        guard !hasHydrated else { return }
        bindingsHandledLive.insert(bindingID)
    }

    private func logUnsupportedAgent(_ status: HooklinesinkerStatus) async {
        let agent = logSafe(status.agent)
        await MainActor.run { logDebug(.hooks, "Ignoring status from unsupported agent: \(agent)") }
    }

    func handleStatusForTesting(_ body: String) async {
        guard let status = decodeStatusPayload(body) else { return }
        await handleStatus(status)
    }

    func handleStatus(_ status: HooklinesinkerStatus, source: StatusSource = .live) async {
        guard status.isFromSupportedAgent else { return await logUnsupportedAgent(status) }
        let ignoresPermission = shouldIgnoreCodexPermission(status)
        let generation = workGeneration
        let (resolved, update) = await applyStatus(
            status, source: source, ignoresPermission: ignoresPermission, canReconcile: loadRunningSessions != nil,
            reconciliations: sessionReconciliations.mapValues(\.anchor)
        )
        guard generation == workGeneration, !Task.isCancelled else { return }
        switch update {
        case .stale:
            return
        case .ended:
            recordHandledLive(resolved.bindingId)
            suppressedCodexPermissionBindings.remove(resolved.bindingId)
            cancelSessionReconciliations(bindingID: resolved.bindingId)
            return
        case let .detached(removed):
            if resolved.tmux?.pane?.isEmpty == false {
                recordHandledLive(resolved.bindingId)
                cancelSessionReconciliations(bindingID: resolved.bindingId)
            }
            if !removed {
                await warnOnceAboutEmptySessionID(
                    agent: resolved.jugglerAgent, cwd: resolved.session.cwd, remoteHost: resolved.remoteHost
                )
            }
            return
        case .applied, .conflict, .rejected:
            break
        }
        finishRunningStatus(resolved, update: update, source: source, ignoresPermission: ignoresPermission)
    }

    private func finishRunningStatus(_ resolved: HooklinesinkerStatus, update: StatusUpdate,
                                     source: StatusSource, ignoresPermission: Bool) {
        if source == .live {
            cancelSessionReconciliations(bindingID: resolved.bindingId, keepingPane: resolved.rowID)
        }
        if ignoresPermission {
            suppressedCodexPermissionBindings.insert(resolved.bindingId)
            if case .applied = update {
                recordHandledLive(resolved.bindingId)
                cancelSessionReconciliations(bindingID: resolved.bindingId)
                scheduleTerminalRefresh(for: resolved)
            } else if let pending = sessionReconciliations[resolved.rowID],
                      pending.status.bindingIdentity == resolved.bindingIdentity {
                sessionReconciliations[resolved.rowID]?.suppressedPermission = resolved
            }
            return
        }
        if resolved.agent == "codex", resolved.phase != .permission {
            suppressedCodexPermissionBindings.remove(resolved.bindingId)
        }
        guard resolved.phase.sessionState != nil else { return }
        recordHandledLive(resolved.bindingId)
        switch update {
        case .applied:
            if source == .live { cancelSessionReconciliations(bindingID: resolved.bindingId) }
            scheduleTerminalRefresh(for: resolved)
        case let .conflict(anchor):
            scheduleSessionReconciliation(for: resolved, anchor: anchor)
        case .rejected, .stale, .ended, .detached:
            break
        }
    }

    @MainActor
    private func applyStatus(
        _ incoming: HooklinesinkerStatus, source: StatusSource, ignoresPermission: Bool, canReconcile: Bool,
        reconciliations: [String: SessionReconciliationAnchor]
    ) -> (HooklinesinkerStatus, StatusUpdate) {
        var status = sessionManager.resolveHookHost(incoming)
        guard sessionManager.recordHookObservation(status, source: source) else { return (status, .stale) }
        let now = sessionManager.currentSnoozeTime()
        guard status.running else {
            removeEndedStatus(status, reconciliations: reconciliations, now: now)
            return (status, .ended)
        }
        guard !status.terminalSessionID.isEmpty else {
            return (status, .detached(removeDetachedTmuxRows(for: status, now: now)))
        }
        let previous = sessionManager.session(forHookBinding: status.bindingIdentity)
        if ignoresPermission {
            logDebug(.hooks, "Ignoring Codex permission event by user preference")
            guard sessionManager.applySuppressedHookStatus(status, source: source, now: now) else {
                return (status, .rejected)
            }
            releaseRelocatedAnchor(previous: previous, status: status, reconciliations: reconciliations)
            return (status, .applied)
        }
        guard let state = status.phase.sessionState else {
            let event = logSafe(status.event)
            let agent = logSafe(status.jugglerAgent)
            logDebug(.hooks, "Ignoring \(event) with unknown phase from \(agent)")
            return (status, .rejected)
        }
        logDebug(.hooks, "Status received: \(status.event) from \(status.jugglerAgent) "
            + "(\(status.resolvedTerminalType.displayName))")
        if applyRunningStatus(status, state: state, source: source, now: now) {
            status.remoteHost = sessionManager.sessions.first { $0.id == status.rowID }?.remoteHost
            releaseRelocatedAnchor(previous: previous, status: status, reconciliations: reconciliations)
            return (status, .applied)
        }
        let identity = status.agentSessionIdentity
        guard canReconcile, source == .live, identity.isPersistent, !status.bindingId.isEmpty,
              status.remoteHost.nonEmpty == nil,
              let current = sessionManager.sessions.first(where: { $0.id == status.rowID }),
              current.remoteHost.nonEmpty == nil, !current.bindingTurnObservations.isEmpty
        else { return (status, .rejected) }
        return (status, .conflict(SessionReconciliationAnchor(
            row: current,
            resetGeneration: sessionManager.sessionResetGeneration
        )))
    }

    @MainActor
    private func releaseRelocatedAnchor(previous: Session?, status: HooklinesinkerStatus,
                                        reconciliations: [String: SessionReconciliationAnchor]) {
        if let previous, previous.id != status.rowID {
            reconciliations[previous.id]?.rowDidEnd(previous)
        }
    }

    @MainActor
    private func applyRunningStatus(
        _ status: HooklinesinkerStatus, state: SessionState, source: StatusSource, now: Date
    ) -> Bool {
        let compositeID = status.rowID
        let bound = sessionManager.session(forHookBinding: status.bindingIdentity)
        let before = (bound ?? sessionManager.sessions.first(where: { $0.id == compositeID }))?.state
        let wasQueueEmpty = !sessionManager.sessions.contains(where: \.isCycleEligible)
        guard sessionManager.prepareHookAddress(status, source: source, now: now) else { return false }
        return sessionManager.addOrUpdateSession(
            agentSessionID: status.session.id,
            terminalSessionID: status.terminalSessionID,
            tmuxPane: status.tmux?.pane.nonEmpty,
            tmuxSessionName: status.tmux?.sessionName,
            terminalType: status.resolvedTerminalType,
            agent: status.jugglerAgent,
            projectPath: status.session.cwd,
            state: state,
            event: status.event,
            gitBranch: status.git?.branch,
            gitRepoName: status.git?.repo,
            transcriptPath: status.session.transcriptPath,
            remoteHost: status.remoteHost,
            bindingID: status.bindingId,
            source: source,
            detailsChange: status.session.id.isEmpty ? nil : .replace(status.sessionDetails),
            hookStatus: status,
            notificationContext: notificationContext(before: before),
            now: now,
            wasQueueEmpty: wasQueueEmpty
        )
    }

    private func scheduleTerminalRefresh(for status: HooklinesinkerStatus) {
        scheduleTerminalRefresh(
            terminalSessionID: status.terminalSessionID,
            terminalType: status.resolvedTerminalType,
            remoteHost: status.remoteHost,
            listenSocket: status.terminal?.kittyListenOn
        )
    }

    private func scheduleSessionReconciliation(for status: HooklinesinkerStatus, anchor: SessionReconciliationAnchor) {
        guard let loadRunningSessions else { return }
        let pane = status.rowID
        if let pending = sessionReconciliations[pane] {
            if pending.status.bindingId == status.bindingId, pending.anchor.rowUpdateToken == anchor.rowUpdateToken {
                if Self.isAtLeastAsRecent(status, as: pending.status) {
                    sessionReconciliations[pane]?.status = status
                    sessionReconciliations[pane]?.receivedNewerStatus = true
                    sessionReconciliations[pane]?.suppressedPermission = nil
                }
                return
            }
            cancelSessionReconciliation(pane: pane)
        }
        let requestID = UUID()
        let task = Task<Void, Never> { [weak self] in
            await self?.loadSessionSnapshot(pane: pane, requestID: requestID, loadRunningSessions: loadRunningSessions)
        }
        sessionReconciliations[pane] = PendingSessionReconciliation(
            id: requestID, status: status, anchor: anchor, task: task
        )
    }

    private func cancelSessionReconciliations(bindingID: String, keepingPane: String? = nil) {
        let panes = sessionReconciliations.filter { $0.value.status.bindingId == bindingID && $0.key != keepingPane }
            .keys
        for pane in panes {
            cancelSessionReconciliation(pane: pane)
        }
    }

    private func loadSessionSnapshot(
        pane: String, requestID: UUID, loadRunningSessions: @Sendable () async throws -> HooklinesinkerSessions
    ) async {
        do {
            let snapshot = try await loadRunningSessions()
            guard !Task.isCancelled, sessionReconciliations[pane]?.id == requestID else { return }
            await enqueue(.reconcileSession(pane: pane, requestID: requestID, snapshot: snapshot))
            await waitForSessionReconciliation(pane: pane, requestID: requestID)
        } catch {
            guard !Task.isCancelled else { return }
            finishSessionReconciliation(pane: pane, requestID: requestID)
            let message = logSafe(error.localizedDescription)
            await MainActor.run { logDebug(.hooks, "Could not reconcile hooklinesinker session: \(message)") }
        }
    }

    private func reconcileSession(pane: String, requestID: UUID, snapshot: HooklinesinkerSessions) async {
        guard let pending = sessionReconciliations[pane], pending.id == requestID else { return }
        defer { finishSessionReconciliation(pane: pane, requestID: requestID) }
        guard let status = Self.confirmedStatus(in: snapshot, for: pending.status,
                                                preferCandidateOnTie: pending.receivedNewerStatus),
            let state = status.phase.sessionState, !shouldIgnoreCodexPermission(status),
            await applyReconciledStatus(status, state: state, pending: pending),
            !Task.isCancelled, !pending.task.isCancelled
        else { return }
        scheduleTerminalRefresh(for: status)
    }

    private func finishSessionReconciliation(pane: String, requestID: UUID) {
        guard sessionReconciliations[pane]?.id == requestID else { return }
        sessionReconciliations.removeValue(forKey: pane)
        for waiter in reconciliationWaiters.removeValue(forKey: requestID) ?? [] {
            waiter.resume()
        }
    }

    private func cancelSessionReconciliation(pane: String) {
        guard let pending = sessionReconciliations[pane] else { return }
        pending.task.cancel()
        finishSessionReconciliation(pane: pane, requestID: pending.id)
    }

    private nonisolated static func confirmedStatus(
        in snapshot: HooklinesinkerSessions, for candidate: HooklinesinkerStatus, preferCandidateOnTie: Bool
    ) -> HooklinesinkerStatus? {
        guard snapshot.listsEveryLedgerRecord else { return nil }
        let contenders = snapshot.statuses.filter {
            $0.running && $0.resolvedTerminalType == candidate.resolvedTerminalType
                && $0.rowID == candidate.rowID
        }
        guard contenders.count == 1, let live = contenders.first, live.remoteHost.nonEmpty == nil,
              live.bindingId == candidate.bindingId, live.agent == candidate.agent,
              live.session.id == candidate.session.id
        else { return nil }
        if live.observedDate == candidate.observedDate { return preferCandidateOnTie ? candidate : live }
        return isAtLeastAsRecent(candidate, as: live) ? candidate : live
    }

    private nonisolated static func isAtLeastAsRecent(
        _ incoming: HooklinesinkerStatus, as current: HooklinesinkerStatus
    ) -> Bool {
        guard let currentDate = current.observedDate else { return true }
        return incoming.observedDate.map { $0 >= currentDate } ?? false
    }

    @MainActor
    private func applyReconciledStatus(_ status: HooklinesinkerStatus, state: SessionState,
                                       pending: PendingSessionReconciliation) -> Bool {
        let row = sessionManager.sessions.first { $0.id == status.rowID }
        let observed = if let suppressed = pending.suppressedPermission,
                          Self.isAtLeastAsRecent(suppressed, as: status) {
            suppressed
        } else {
            status
        }
        guard !Task.isCancelled, !pending.task.isCancelled,
              pending.anchor.matches(row, resetGeneration: sessionManager.sessionResetGeneration),
              !sessionManager.isHiddenFromHydration(status),
              sessionManager.recordHookObservation(observed, source: .reconciliation)
        else { return false }
        return applyRunningStatus(
            status,
            state: state,
            source: .reconciliation,
            now: sessionManager.currentSnoozeTime()
        )
    }

    @MainActor
    private func notificationContext(before: SessionState?) -> HookNotificationContext {
        HookNotificationContext(
            previousState: before,
            delivery: SessionNotificationDelivery(notificationManager: notificationManager, sink: notificationSink)
        )
    }

    private func shouldIgnoreCodexPermission(_ status: HooklinesinkerStatus) -> Bool {
        guard status.agent == "codex", status.phase == .permission, codexIgnorePermissionEvents else { return false }
        return status.event.split(separator: ":").last == "PermissionRequest"
            || suppressedCodexPermissionBindings.contains(status.bindingId)
    }

    private func handleUnifiedHookEvent(_ payload: UnifiedHookPayload) async {
        let terminalSessionID = payload.terminal?.sessionId ?? ""
        let agentSessionID = payload.hookInput?.sessionId ?? ""
        let cwd = payload.terminal?.cwd ?? ""
        let gitBranch = payload.git?.branch
        let gitRepo = payload.git?.repo
        let transcriptPath = payload.hookInput?.transcriptPath
        let tmuxPane = payload.tmux?.pane
        let tmuxSessionName = payload.tmux?.sessionName
        let remoteHost = payload.remoteHost

        guard !terminalSessionID.isEmpty else {
            await warnOnceAboutEmptySessionID(agent: payload.agent, cwd: cwd, remoteHost: remoteHost)
            return
        }

        let terminalType: TerminalType = if let typeStr = payload.terminal?.terminalType,
                                            let type = TerminalType(rawValue: typeStr) {
            type
        } else {
            .iterm2
        }

        let compositeID = Session.rowID(terminalSessionID: terminalSessionID, tmuxPane: tmuxPane,
                                        terminalType: terminalType)
        await MainActor.run {
            logDebug(.hooks, "Hook received: \(payload.event) from \(payload.agent) (\(terminalType.displayName))")
        }

        if await ignoreCodexPermissionIfNeeded(payload) { return }

        let action = HookEventMapper.map(
            event: payload.event, agent: payload.agent, toolName: payload.hookInput?.toolName
        )

        switch action {
        case let .updateState(state):
            let detailsChange: DetailsChange? = payload.agent == "antigravity" ? .antigravity(
                event: payload.event,
                model: payload.hookInput?.model,
                terminationReason: payload.hookInput?.terminationReason
            ) : nil
            let result = await MainActor.run {
                let before = self.sessionManager.sessions.first(where: { $0.id == compositeID })?.state
                return self.sessionManager.addOrUpdateSession(
                    agentSessionID: agentSessionID,
                    terminalSessionID: terminalSessionID,
                    tmuxPane: tmuxPane,
                    tmuxSessionName: tmuxSessionName,
                    terminalType: terminalType,
                    agent: payload.agent,
                    projectPath: cwd,
                    state: state,
                    event: payload.event,
                    gitBranch: gitBranch,
                    gitRepoName: gitRepo,
                    transcriptPath: transcriptPath,
                    remoteHost: remoteHost,
                    detailsChange: detailsChange,
                    notificationContext: self.notificationContext(before: before),
                    now: self.sessionManager.currentSnoozeTime()
                )
            }
            guard result else { return }

            scheduleTerminalRefresh(
                terminalSessionID: terminalSessionID,
                terminalType: terminalType,
                remoteHost: remoteHost,
                listenSocket: payload.terminal?.kittyListenOn
            )

        case .removeSession:
            await removeSessionIfCurrent(
                compositeID: compositeID,
                incoming: AgentSessionIdentity(agent: payload.agent, agentSessionID: agentSessionID),
                event: payload.event
            )

        case .ignore:
            await MainActor.run {
                logDebug(.hooks, "Ignoring unknown event: \(payload.event)")
            }
        }
    }

    private func ignoreCodexPermissionIfNeeded(_ payload: UnifiedHookPayload) async -> Bool {
        guard payload.agent == "codex", payload.event == "PermissionRequest", codexIgnorePermissionEvents else {
            return false
        }
        await MainActor.run {
            logDebug(.hooks, "Ignoring Codex permission event by user preference")
        }
        return true
    }

    private func prepareTerminalAddressing(
        sessionID: String,
        terminalType: TerminalType,
        remoteHost: String?,
        listenSocket: String?
    ) async {
        guard let bridge = await terminalBridgeRegistry.bridge(for: terminalType) else { return }
        await bridge.prepareAddressing(
            sessionID: sessionID,
            context: HookAddressingContext(
                isRemote: !(remoteHost?.isEmpty ?? true),
                listenSocket: listenSocket
            )
        )
    }

    func iterm2DaemonDidBecomeReady() async {
        guard !hasConnectedToITerm2 else { return }
        hasConnectedToITerm2 = true

        let generation = workGeneration
        let terminalSessionIDs = await MainActor.run {
            Set(sessionManager.sessions.lazy.filter { $0.terminalType == .iterm2 }.map(\.terminalSessionID))
        }
        guard generation == workGeneration else { return }

        for terminalSessionID in terminalSessionIDs {
            scheduleTerminalRefresh(
                terminalSessionID: terminalSessionID,
                terminalType: .iterm2,
                remoteHost: nil,
                listenSocket: nil
            )
        }
    }

    private func scheduleTerminalRefresh(
        terminalSessionID: String,
        terminalType: TerminalType,
        remoteHost: String?,
        listenSocket: String?,
        discoverKittySocket: Bool = false
    ) {
        let key = "\(terminalType.rawValue):\(terminalSessionID)"
        pendingTerminalRefreshes[key] = TerminalRefreshRequest(
            terminalSessionID: terminalSessionID,
            terminalType: terminalType,
            remoteHost: remoteHost,
            listenSocket: listenSocket,
            discoverKittySocket: discoverKittySocket
        )
        guard terminalRefreshTasks[key] == nil else { return }

        let generation = workGeneration
        terminalRefreshTasks[key] = Task { [weak self] in
            await self?.processTerminalRefreshes(for: key, generation: generation)
        }
    }

    private func processTerminalRefreshes(for key: String, generation: Int) async {
        while generation == workGeneration,
              !Task.isCancelled,
              let refresh = pendingTerminalRefreshes.removeValue(forKey: key) {
            if refresh.discoverKittySocket {
                await KittyBridge.shared.registerLocalSocket(forWindowID: refresh.terminalSessionID)
            } else {
                await prepareTerminalAddressing(
                    sessionID: refresh.terminalSessionID,
                    terminalType: refresh.terminalType,
                    remoteHost: refresh.remoteHost,
                    listenSocket: refresh.listenSocket
                )
            }
            guard generation == workGeneration, !Task.isCancelled else { break }

            if pendingTerminalRefreshes[key] == nil {
                await updateTerminalInfo(
                    terminalSessionID: refresh.terminalSessionID,
                    terminalType: refresh.terminalType
                )
            }
        }

        if generation == workGeneration {
            terminalRefreshTasks[key] = nil
        }
    }

    @MainActor
    private func removeEndedStatus(_ status: HooklinesinkerStatus,
                                   reconciliations: [String: SessionReconciliationAnchor], now: Date) {
        let bound = sessionManager.session(forHookBinding: status.bindingIdentity)
        if bound == nil, status.terminalSessionID.isEmpty {
            _ = removeDetachedTmuxRows(for: status, now: now)
            return
        }
        let currentID = bound?.id ?? status.rowID
        removeSessionIfCurrent(
            compositeID: status.rowID,
            incoming: status.agentSessionIdentity,
            event: status.event,
            binding: status.bindingIdentity,
            reconciliation: reconciliations[currentID],
            now: now
        )
    }

    /// Codex can idle-unload a thread after `/new` has replaced it in the pane.
    @MainActor
    private func removeSessionIfCurrent(
        compositeID: String,
        incoming: AgentSessionIdentity,
        event: String,
        binding: HookBindingIdentity? = nil,
        reconciliation: SessionReconciliationAnchor? = nil,
        now: Date? = nil
    ) {
        let current = sessionManager.session(forHookBinding: binding)
            ?? sessionManager.sessions.first { $0.id == compositeID }
        if let current,
           current.agent != incoming.agent
           || (!incoming.agentSessionID.isEmpty && current.agentSessionID != incoming.agentSessionID)
           || !current.canRemove(for: binding) {
            logDebug(
                .hooks,
                "Ignoring \(event) from stale session \(incoming.agentSessionID) "
                    + "(pane holds \(current.agentSessionID))"
            )
            return
        }
        if let current { reconciliation?.rowDidEnd(current) }
        sessionManager.removeSession(sessionID: current?.id ?? compositeID, now: now)
    }

    private func updateTerminalInfo(terminalSessionID: String, terminalType: TerminalType) async {
        guard !terminalSessionID.isEmpty else { return }

        guard let bridge = await terminalBridgeRegistry.bridge(for: terminalType) else {
            await MainActor.run {
                logDebug(.hooks, "No bridge available for \(terminalType.displayName)")
            }
            return
        }

        if terminalType == .iterm2, !hasConnectedToITerm2 {
            await bridge.retryFailedStartup()
            return
        }

        await MainActor.run {
            logDebug(.hooks, "updateTerminalInfo: calling getSessionInfo for \(terminalSessionID)")
        }

        do {
            if let info = try await bridge.getSessionInfo(sessionID: terminalSessionID) {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    logDebug(.hooks, "Got terminal info for \(terminalSessionID): tab=\(info.tabName)")
                    self.sessionManager.updateSessionTerminalInfo(
                        terminalSessionID: terminalSessionID,
                        terminalType: terminalType,
                        tabName: info.tabName,
                        windowName: info.windowName,
                        paneIndex: info.paneIndex,
                        paneCount: info.paneCount
                    )
                }
            } else {
                await MainActor.run {
                    logDebug(.hooks, "No terminal info found for \(terminalSessionID)")
                }
            }
        } catch {
            await MainActor.run {
                logWarning(.hooks, "Failed to get terminal info: \(error)")
            }
        }
    }

    private func handleKittyEvent(_ payload: KittyEventPayload) async {
        await MainActor.run {
            logDebug(.kitty, "Kitty event: \(payload.event) window=\(payload.windowID)")
        }

        switch payload.event {
        case "focus_changed":
            await MainActor.run {
                self.sessionManager.updateFocusedSession(
                    terminalSessionID: payload.windowID,
                    focusTerminalType: .kitty
                )
            }
            scheduleTerminalRefresh(
                terminalSessionID: payload.windowID,
                terminalType: .kitty,
                remoteHost: nil,
                listenSocket: nil,
                discoverKittySocket: true
            )
        case "session_terminated":
            await terminalDidClose(payload.windowID, terminalType: .kitty)
        default:
            await MainActor.run {
                logDebug(.kitty, "Unknown kitty event: \(payload.event)")
            }
        }
    }

    func terminalDidClose(_ terminalSessionID: String, terminalType: TerminalType) async {
        guard !terminalSessionID.isEmpty else { return }
        let panes = sessionReconciliations.filter {
            $0.value.status.resolvedTerminalType == terminalType
                && Session.matchesTerminalID($0.value.status.terminalSessionID, reportedID: terminalSessionID)
        }.keys
        for pane in panes {
            cancelSessionReconciliation(pane: pane)
        }
        await sessionManager.removeSessionsByTerminalID(terminalSessionID, terminalType: terminalType)
    }
}

// MARK: - HTTP Parsing

struct HTTPRequest: Sendable {
    let method: String
    let path: String
    let body: String

    nonisolated static func parse(_ data: Data) -> HTTPRequest? {
        guard let string = String(bytes: data, encoding: .utf8) else { return nil }

        let lines = string.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0])
        let path = String(parts[1])

        if let emptyLineIndex = lines.firstIndex(of: "") {
            let bodyLines = lines.dropFirst(emptyLineIndex + 1)
            let body = bodyLines.joined(separator: "\r\n")
            return HTTPRequest(method: method, path: path, body: body)
        }

        return HTTPRequest(method: method, path: path, body: "")
    }
}

struct RoutedHTTPRequest: Sendable {
    let response: HTTPResponse
    let action: HookServerRequestAction
}

enum HookServerRequestAction: Sendable {
    case status(HooklinesinkerStatus, rawBody: String?)
    case reconcileSession(pane: String, requestID: UUID, snapshot: HooklinesinkerSessions)
    case hook(UnifiedHookPayload, rawBody: String?)
    case kittyEvent(KittyEventPayload, rawBody: String?)
    case invalidHook(String)
    case invalidKittyEvent(String)
    case none
}

private struct TerminalRefreshRequest: Sendable {
    let terminalSessionID: String
    let terminalType: TerminalType
    let remoteHost: String?
    let listenSocket: String?
    let discoverKittySocket: Bool
}

private enum StatusUpdate: Sendable {
    case stale
    case ended
    case detached(Bool)
    case applied
    case rejected
    case conflict(SessionReconciliationAnchor)
}

private struct PendingSessionReconciliation: Sendable {
    let id: UUID
    var status: HooklinesinkerStatus
    var receivedNewerStatus = false
    var suppressedPermission: HooklinesinkerStatus?
    let anchor: SessionReconciliationAnchor
    let task: Task<Void, Never>
}

@MainActor
private final class SessionReconciliationAnchor {
    nonisolated let rowUpdateToken: UUID
    private let resetGeneration: Int
    private var rowEnded = false

    init(row: Session, resetGeneration: Int) {
        rowUpdateToken = row.hookUpdateToken
        self.resetGeneration = resetGeneration
    }

    func matches(_ row: Session?, resetGeneration: Int) -> Bool {
        guard self.resetGeneration == resetGeneration else { return false }
        return rowEnded ? row == nil : row?.hookUpdateToken == rowUpdateToken
    }

    func rowDidEnd(_ row: Session) {
        if row.hookUpdateToken == rowUpdateToken { rowEnded = true }
    }
}

// MARK: - Unified Hook Payload

struct UnifiedHookPayload: Sendable {
    let agent: String
    let event: String
    let hookInput: HookInput?
    let terminal: TerminalInfo?
    let git: GitInfo?
    let tmux: TmuxInfo?
    let remoteHost: String?

    struct HookInput: Sendable {
        let sessionId: String?
        let transcriptPath: String?
        let toolName: String?
        let model: String?
        let terminationReason: String?

        enum CodingKeys: String, CodingKey {
            case sessionId = "session_id"
            case transcriptPath = "transcript_path"
            case toolName = "tool_name"
            case model
            case terminationReason = "termination_reason"
        }
    }

    struct TerminalInfo: Sendable {
        let sessionId: String?
        let cwd: String?
        let terminalType: String?
        let kittyListenOn: String?
        let kittyPid: String?
    }

    struct GitInfo: Sendable {
        let branch: String?
        let repo: String?
    }

    struct TmuxInfo: Sendable {
        let pane: String?
        let sessionName: String?
    }
}

extension UnifiedHookPayload: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard !container.contains(.protocol) else {
            throw DecodingError.dataCorruptedError(
                forKey: .protocol,
                in: container,
                debugDescription: "Versioned hook payload requires a supported status protocol"
            )
        }
        agent = try container.decode(String.self, forKey: .agent)
        event = try container.decode(String.self, forKey: .event)
        hookInput = try container.decodeIfPresent(HookInput.self, forKey: .hookInput)
        terminal = try container.decodeIfPresent(TerminalInfo.self, forKey: .terminal)
        git = try container.decodeIfPresent(GitInfo.self, forKey: .git)
        tmux = try container.decodeIfPresent(TmuxInfo.self, forKey: .tmux)
        remoteHost = try container.decodeIfPresent(String.self, forKey: .remoteHost)
    }

    enum CodingKeys: String, CodingKey {
        case `protocol`, agent, event, hookInput, terminal, git, tmux, remoteHost
    }
}

extension UnifiedHookPayload.HookInput: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
        transcriptPath = try container.decodeIfPresent(String.self, forKey: .transcriptPath)
        toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
        model = try? container.decodeIfPresent(String.self, forKey: .model)
        terminationReason = try? container.decodeIfPresent(String.self, forKey: .terminationReason)
    }
}

extension UnifiedHookPayload.TerminalInfo: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
        cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
        terminalType = try container.decodeIfPresent(String.self, forKey: .terminalType)
        kittyListenOn = try container.decodeIfPresent(String.self, forKey: .kittyListenOn)
        kittyPid = try container.decodeIfPresent(String.self, forKey: .kittyPid)
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, cwd, terminalType, kittyListenOn, kittyPid
    }
}

extension UnifiedHookPayload.GitInfo: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        branch = try container.decodeIfPresent(String.self, forKey: .branch)
        repo = try container.decodeIfPresent(String.self, forKey: .repo)
    }

    enum CodingKeys: String, CodingKey {
        case branch, repo
    }
}

extension UnifiedHookPayload.TmuxInfo: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pane = try container.decodeIfPresent(String.self, forKey: .pane)
        sessionName = try container.decodeIfPresent(String.self, forKey: .sessionName)
    }

    enum CodingKeys: String, CodingKey {
        case pane, sessionName
    }
}

// MARK: - Kitty Event Payload

struct KittyEventPayload: Sendable {
    let event: String
    let windowID: String

    enum CodingKeys: String, CodingKey {
        case event
        case windowID = "window_id"
    }
}

extension KittyEventPayload: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        event = try container.decode(String.self, forKey: .event)
        windowID = try container.decode(String.self, forKey: .windowID)
    }
}
