import Foundation
@testable import Juggler
import Testing

@Suite("HookServer")
struct HookServerTests {
    private actor RequestOrderRecorder {
        private var events: [String] = []

        func record(_ event: String) {
            events.append(event)
        }

        func recordedEvents() -> [String] {
            events
        }
    }

    private actor BlockingTerminalBridge: TerminalBridge {
        private var prepareCallCount = 0
        private var infoCallCount = 0
        private var prepareStarted = false
        private var prepareStartWaiters: [CheckedContinuation<Void, Never>] = []
        private var prepareContinuation: CheckedContinuation<Void, Never>?

        func start() async throws {}
        func stop() async {}
        func activate(sessionID _: String) async throws {}
        func highlight(
            sessionID _: String,
            tabConfig _: HighlightConfig?,
            paneConfig _: HighlightConfig?
        ) async throws {}

        func prepareAddressing(sessionID _: String, context _: HookAddressingContext) async {
            prepareCallCount += 1
            guard prepareCallCount == 1 else { return }
            prepareStarted = true
            for waiter in prepareStartWaiters {
                waiter.resume()
            }
            prepareStartWaiters.removeAll()
            await withCheckedContinuation { continuation in
                prepareContinuation = continuation
            }
        }

        func getSessionInfo(sessionID _: String) async throws -> TerminalSessionInfo? {
            infoCallCount += 1
            return nil
        }

        func waitUntilPrepareStarts() async {
            if prepareStarted { return }
            await withCheckedContinuation { continuation in
                prepareStartWaiters.append(continuation)
            }
        }

        func releasePrepare() {
            prepareContinuation?.resume()
            prepareContinuation = nil
        }

        func callCounts() -> (prepare: Int, info: Int) {
            (prepareCallCount, infoCallCount)
        }
    }

    // MARK: - HTTPRequest.parse Tests

    @Test func parse_validGETRequest() {
        let raw = "GET /status HTTP/1.1\r\nHost: localhost\r\n\r\n"
        let request = HTTPRequest.parse(Data(raw.utf8))

        #expect(request != nil)
        #expect(request?.method == "GET")
        #expect(request?.path == "/status")
        #expect(request?.body == "")
    }

    @Test func parse_validPOSTWithBody() {
        let raw = "POST /hook HTTP/1.1\r\nContent-Type: application/json\r\n\r\n{\"event\":\"Stop\"}"
        let request = HTTPRequest.parse(Data(raw.utf8))

        #expect(request != nil)
        #expect(request?.method == "POST")
        #expect(request?.path == "/hook")
        #expect(request?.body == "{\"event\":\"Stop\"}")
    }

    @Test func parse_emptyBody() {
        let raw = "POST /hook HTTP/1.1\r\nHost: localhost\r\n\r\n"
        let request = HTTPRequest.parse(Data(raw.utf8))

        #expect(request != nil)
        #expect(request?.body == "")
    }

    @Test func parse_invalidData_parsesWithEmptyBody() {
        let request = HTTPRequest.parse(Data("not http at all".utf8))

        // Space-separated, so the first two words parse as method/path; there is no body separator.
        #expect(request?.body == "")
    }

    @Test func parse_emptyData_returnsNil() {
        let request = HTTPRequest.parse(Data())

        #expect(request == nil)
    }

    // MARK: - HTTPResponse.serialize Tests

    @Test func serialize_200OK() {
        let response = HTTPResponse(status: .ok, body: "{\"status\":\"ok\"}")
        let data = response.serialize()
        let string = String(bytes: data, encoding: .utf8) ?? ""

        #expect(string.contains("HTTP/1.1 200 OK"))
        #expect(string.contains("Content-Type: application/json"))
        #expect(string.contains("{\"status\":\"ok\"}"))
    }

    @Test func serialize_404NotFound() {
        let response = HTTPResponse(status: .notFound, body: "{}")
        let data = response.serialize()
        let string = String(bytes: data, encoding: .utf8) ?? ""

        #expect(string.contains("HTTP/1.1 404 Not Found"))
    }

    @Test func serialize_405MethodNotAllowed() {
        let response = HTTPResponse(status: .methodNotAllowed, body: "{}")
        let data = response.serialize()
        let string = String(bytes: data, encoding: .utf8) ?? ""

        #expect(string.contains("HTTP/1.1 405 Method Not Allowed"))
    }

    @Test func serialize_bodyContentLengthMatchesUTF8() {
        let body = "{\"message\":\"hello world\"}"
        let response = HTTPResponse(status: .ok, body: body)
        let data = response.serialize()
        let string = String(bytes: data, encoding: .utf8) ?? ""

        #expect(string.contains("Content-Length: \(body.utf8.count)"))
    }

    // MARK: - hasCompleteHTTPBody Tests

    @Test func hasCompleteHTTPBody_noHeaderSeparator_returnsFalse() async {
        let server = HookServer()
        let data = Data("GET /status HTTP/1.1\r\nHost: localhost".utf8)

        #expect(server.hasCompleteHTTPBody(data) == false)
    }

    @Test func hasCompleteHTTPBody_noContentLength_returnsTrue() async {
        let server = HookServer()
        let data = Data("GET /status HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)

        #expect(server.hasCompleteHTTPBody(data) == true)
    }

    @Test func hasCompleteHTTPBody_bodyMatchesContentLength_returnsTrue() async {
        let server = HookServer()
        let body = "{\"ok\":true}"
        let raw = "POST /hook HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"

        #expect(server.hasCompleteHTTPBody(Data(raw.utf8)) == true)
    }

    @Test func hasCompleteHTTPBody_bodyTooShort_returnsFalse() async {
        let server = HookServer()
        let raw = "POST /hook HTTP/1.1\r\nContent-Length: 100\r\n\r\nshort"

        #expect(server.hasCompleteHTTPBody(Data(raw.utf8)) == false)
    }

    @Test func hasCompleteHTTPBody_bodyLongerThanContentLength_returnsTrue() async {
        let server = HookServer()
        let raw = "POST /hook HTTP/1.1\r\nContent-Length: 2\r\n\r\nextra data here"

        #expect(server.hasCompleteHTTPBody(Data(raw.utf8)) == true)
    }

    // MARK: - UnifiedHookPayload Decoding Tests

    @Test func decodePayload_fullPayload() throws {
        let json = """
        {
            "agent": "claude-code",
            "event": "SessionStart",
            "hookInput": {
                "session_id": "s123",
                "transcript_path": "/tmp/transcript.jsonl",
                "tool_name": "bash"
            },
            "terminal": {
                "sessionId": "w0t0p0:uuid",
                "cwd": "/Users/test/project"
            },
            "git": {
                "branch": "main",
                "repo": "my-repo"
            },
            "tmux": {
                "pane": "%1",
                "sessionName": "dev"
            }
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))

        #expect(payload.agent == "claude-code")
        #expect(payload.event == "SessionStart")
        #expect(payload.hookInput?.sessionId == "s123")
        #expect(payload.hookInput?.transcriptPath == "/tmp/transcript.jsonl")
        #expect(payload.hookInput?.toolName == "bash")
        #expect(payload.terminal?.sessionId == "w0t0p0:uuid")
        #expect(payload.terminal?.cwd == "/Users/test/project")
        #expect(payload.git?.branch == "main")
        #expect(payload.git?.repo == "my-repo")
        #expect(payload.tmux?.pane == "%1")
        #expect(payload.tmux?.sessionName == "dev")
    }

    @Test func decodePayload_minimalPayload() throws {
        let json = """
        {
            "agent": "claude-code",
            "event": "Stop"
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))

        #expect(payload.agent == "claude-code")
        #expect(payload.event == "Stop")
        #expect(payload.hookInput == nil)
        #expect(payload.terminal == nil)
        #expect(payload.git == nil)
        #expect(payload.tmux == nil)
    }

    @Test func decodePayload_missingRequiredField_throws() {
        let json = """
        {
            "agent": "claude-code"
        }
        """

        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))
        }
    }

    @Test func decodePayload_hookInput_snakeCaseKeys() throws {
        let json = """
        {
            "agent": "claude-code",
            "event": "PreToolUse",
            "hookInput": {
                "session_id": "abc-123",
                "transcript_path": "~/path/to/transcript.jsonl"
            }
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))

        #expect(payload.hookInput?.sessionId == "abc-123")
        #expect(payload.hookInput?.transcriptPath == "~/path/to/transcript.jsonl")
    }

    // MARK: - Terminal Type Payload Tests

    @Test func decodePayload_kittyTerminalType() throws {
        let json = """
        {
            "agent": "claude-code",
            "event": "SessionStart",
            "terminal": {
                "sessionId": "42",
                "cwd": "/Users/test",
                "terminalType": "kitty",
                "kittyListenOn": "unix:/tmp/kitty-12345",
                "kittyPid": "12345"
            }
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))

        #expect(payload.terminal?.terminalType == "kitty")
        #expect(payload.terminal?.kittyListenOn == "unix:/tmp/kitty-12345")
        #expect(payload.terminal?.kittyPid == "12345")
        #expect(payload.terminal?.sessionId == "42")
    }

    @Test func decodePayload_wezTermTerminalType() throws {
        let json = """
        {
            "agent": "claude-code",
            "event": "SessionStart",
            "terminal": {
                "sessionId": "7",
                "cwd": "/Users/test",
                "terminalType": "wezterm"
            }
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))

        #expect(payload.terminal?.terminalType == "wezterm")
        #expect(payload.terminal?.sessionId == "7")
        // The raw string must resolve to the enum case HookServer routes on.
        #expect(TerminalType(rawValue: payload.terminal?.terminalType ?? "") == .wezterm)
    }

    @Test func decodePayload_noTerminalType_defaultsToNil() throws {
        let json = """
        {
            "agent": "claude-code",
            "event": "Stop",
            "terminal": {
                "sessionId": "w0t0p0:uuid",
                "cwd": "/tmp"
            }
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))

        #expect(payload.terminal?.terminalType == nil)
        #expect(payload.terminal?.kittyListenOn == nil)
        #expect(payload.terminal?.kittyPid == nil)
    }

    // MARK: - KittyEventPayload Tests

    @Test func decodeKittyEventPayload_focusChanged() throws {
        let json = """
        {
            "event": "focus_changed",
            "window_id": "42"
        }
        """

        let payload = try JSONDecoder().decode(KittyEventPayload.self, from: Data(json.utf8))

        #expect(payload.event == "focus_changed")
        #expect(payload.windowID == "42")
    }

    @Test func decodeKittyEventPayload_sessionTerminated() throws {
        let json = """
        {
            "event": "session_terminated",
            "window_id": "99"
        }
        """

        let payload = try JSONDecoder().decode(KittyEventPayload.self, from: Data(json.utf8))

        #expect(payload.event == "session_terminated")
        #expect(payload.windowID == "99")
    }

    // MARK: - HookEventMapper Agent-Aware Tests

    @Test func mapOpenCode_sessionCreated_mapsToIdle() {
        let action = HookEventMapper.map(event: "session.created", agent: "opencode")
        #expect(action == .updateState(.idle))
    }

    @Test func mapOpenCode_sessionStatusIdle_mapsToIdle() {
        let action = HookEventMapper.map(event: "session.status.idle", agent: "opencode")
        #expect(action == .updateState(.idle))
    }

    @Test func mapOpenCode_sessionStatusBusy_mapsToWorking() {
        let action = HookEventMapper.map(event: "session.status.busy", agent: "opencode")
        #expect(action == .updateState(.working))
    }

    @Test func mapOpenCode_sessionStatusRetry_mapsToWorking() {
        let action = HookEventMapper.map(event: "session.status.retry", agent: "opencode")
        #expect(action == .updateState(.working))
    }

    @Test func mapOpenCode_permissionAsked_mapsToPermission() {
        let action = HookEventMapper.map(event: "permission.asked", agent: "opencode")
        #expect(action == .updateState(.permission))
    }

    @Test func mapOpenCode_sessionCompacted_mapsToCompacting() {
        let action = HookEventMapper.map(event: "session.compacted", agent: "opencode")
        #expect(action == .updateState(.compacting))
    }

    @Test func mapOpenCode_sessionDeleted_mapsToRemoveSession() {
        let action = HookEventMapper.map(event: "session.deleted", agent: "opencode")
        #expect(action == .removeSession)
    }

    @Test func mapOpenCode_serverDisposed_mapsToRemoveSession() {
        let action = HookEventMapper.map(event: "server.instance.disposed", agent: "opencode")
        #expect(action == .removeSession)
    }

    @Test func mapOpenCode_unknownEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "lsp.updated", agent: "opencode")
        #expect(action == .ignore)
    }

    @Test func mapClaudeCode_defaultAgent_unchanged() {
        let action = HookEventMapper.map(event: "Stop")
        #expect(action == .updateState(.idle))
    }

    // MARK: - HTTPResponse Status Text Tests

    @Test func serialize_400BadRequest() {
        let response = HTTPResponse(status: .badRequest, body: "{}")
        let string = String(bytes: response.serialize(), encoding: .utf8) ?? ""

        #expect(string.contains("HTTP/1.1 400 Bad Request"))
    }

    @Test func serialize_500InternalServerError() {
        let response = HTTPResponse(status: .internalServerError, body: "{}")
        let string = String(bytes: response.serialize(), encoding: .utf8) ?? ""

        #expect(string.contains("HTTP/1.1 500 Internal Server Error"))
    }

    // MARK: - Additional Payload Edge Cases

    @Test func decodePayload_emptyStrings() throws {
        let json = """
        {
            "agent": "",
            "event": "",
            "terminal": {
                "sessionId": "",
                "cwd": ""
            }
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))

        #expect(payload.agent == "")
        #expect(payload.event == "")
        #expect(payload.terminal?.sessionId == "")
        #expect(payload.terminal?.cwd == "")
    }

    @Test func decodePayload_gitWithoutBranch() throws {
        let json = """
        {
            "agent": "claude-code",
            "event": "Stop",
            "git": {
                "repo": "my-repo"
            }
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))

        #expect(payload.git?.repo == "my-repo")
        #expect(payload.git?.branch == nil)
    }

    @Test func decodePayload_tmuxWithoutSessionName() throws {
        let json = """
        {
            "agent": "claude-code",
            "event": "Stop",
            "tmux": {
                "pane": "%3"
            }
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))

        #expect(payload.tmux?.pane == "%3")
        #expect(payload.tmux?.sessionName == nil)
    }

    // MARK: - HTTPRequest.parse Additional Tests

    @Test func parse_multipleHeaders() {
        let raw =
            "POST /hook HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: 11\r\n\r\n{\"ok\":true}"
        let request = HTTPRequest.parse(Data(raw.utf8))

        #expect(request != nil)
        #expect(request?.method == "POST")
        #expect(request?.path == "/hook")
        #expect(request?.body == "{\"ok\":true}")
    }

    @Test func parse_bodyWithNewlines() {
        let body = "{\"msg\":\"line1\\nline2\"}"
        let raw = "POST /hook HTTP/1.1\r\nHost: localhost\r\n\r\n\(body)"
        let request = HTTPRequest.parse(Data(raw.utf8))

        #expect(request?.body == body)
    }

    @Test func parse_longPath() {
        let raw = "GET /very/long/path/to/resource HTTP/1.1\r\nHost: localhost\r\n\r\n"
        let request = HTTPRequest.parse(Data(raw.utf8))

        #expect(request?.path == "/very/long/path/to/resource")
    }

    // MARK: - HTTPResponse Content-Length Tests

    @Test func serialize_contentLengthMatchesUnicodeBody() {
        let body = "{\"name\":\"日本語\"}"
        let response = HTTPResponse(status: .ok, body: body)
        let data = response.serialize()
        let string = String(bytes: data, encoding: .utf8) ?? ""

        #expect(string.contains("Content-Length: \(body.utf8.count)"))
    }

    @Test func serialize_emptyBody() {
        let response = HTTPResponse(status: .ok, body: "")
        let data = response.serialize()
        let string = String(bytes: data, encoding: .utf8) ?? ""

        #expect(string.contains("Content-Length: 0"))
        #expect(string.contains("HTTP/1.1 200 OK"))
    }

    // MARK: - HookEventMapper additional Tests

    @Test func mapOpenCode_allRemoveEvents() {
        #expect(HookEventMapper.map(event: "session.deleted", agent: "opencode") == .removeSession)
        #expect(HookEventMapper.map(event: "server.instance.disposed", agent: "opencode") == .removeSession)
    }

    @Test func mapOpenCode_allWorkingEvents() {
        #expect(HookEventMapper.map(event: "session.status.busy", agent: "opencode") == .updateState(.working))
        #expect(HookEventMapper.map(event: "session.status.retry", agent: "opencode") == .updateState(.working))
    }

    // MARK: - processRequest Route Tests

    @Test func processRequest_getNonPost_returns405() async {
        let server = HookServer(sessionManager: SessionManager())
        let request = HTTPRequest(method: "GET", path: "/hook", body: "")
        let response = await server.processRequest(request)
        #expect(response.status == 405)
    }

    @Test func processRequest_postUnknownPath_returns404() async {
        let server = HookServer(sessionManager: SessionManager())
        let request = HTTPRequest(method: "POST", path: "/unknown", body: "")
        let response = await server.processRequest(request)
        #expect(response.status == 404)
    }

    @Test func processRequest_postHook_invalidJSON_returns400() async {
        let server = HookServer(sessionManager: SessionManager())
        let request = HTTPRequest(method: "POST", path: "/hook", body: "not json")
        let response = await server.processRequest(request)
        #expect(response.status == 400)
    }

    @Test @MainActor func processRequest_postHook_validPayload_returns200() async {
        let server = HookServer(sessionManager: SessionManager())
        let body = """
        {"agent":"claude-code","event":"Stop","terminal":{"sessionId":"s1","cwd":"/test","terminalType":"iterm2"}}
        """
        let request = HTTPRequest(method: "POST", path: "/hook", body: body)
        let response = await server.processRequest(request)
        #expect(response.status == 200)
    }

    @Test @MainActor func acknowledge_validHook_sendsResponseBeforeProcessing() async {
        let manager = SessionManager()
        let recorder = RequestOrderRecorder()
        let server = HookServer(
            sessionManager: manager,
            willProcessQueuedAction: { await recorder.record("process") }
        )
        let body = """
        {"agent":"claude-code","event":"SessionStart",\
        "terminal":{"sessionId":"s1","cwd":"/test","terminalType":"iterm2"}}
        """

        await server.acknowledge(HTTPRequest(method: "POST", path: "/hook", body: body)) { response in
            await recorder.record("response-\(response.status)")
        }
        await server.waitForQueuedRequests()

        #expect(await recorder.recordedEvents() == ["response-200", "process"])
        #expect(manager.sessions.count == 1)
    }

    @Test @MainActor func acknowledge_multipleHooks_processesEveryRequestInOrder() async {
        let manager = SessionManager()
        let recorder = RequestOrderRecorder()
        let server = HookServer(
            sessionManager: manager,
            willProcessQueuedAction: { await recorder.record("process") }
        )
        let events = ["SessionStart", "PreToolUse", "Stop"]

        for event in events {
            let body = """
            {"agent":"claude-code","event":"\(event)",\
            "terminal":{"sessionId":"s1","cwd":"/test","terminalType":"iterm2"}}
            """
            await server.acknowledge(HTTPRequest(method: "POST", path: "/hook", body: body)) { _ in }
        }
        await server.waitForQueuedRequests()

        #expect(await recorder.recordedEvents() == ["process", "process", "process"])
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].state == .idle)
    }

    @Test @MainActor func slowTerminalRefresh_doesNotBlockStateAndCoalescesRepeatedEvents() async {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = BlockingTerminalBridge()
        await registry.register(bridge, for: .kitty)
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: registry)
        let kittyBody = """
        {"agent":"claude-code","event":"SessionStart","remoteHost":"user@host",\
        "terminal":{"sessionId":"kitty-1","cwd":"/test","terminalType":"kitty"}}
        """

        await server.acknowledge(HTTPRequest(method: "POST", path: "/hook", body: kittyBody)) { _ in }
        await bridge.waitUntilPrepareStarts()

        for _ in 0 ..< 10 {
            await server.acknowledge(HTTPRequest(method: "POST", path: "/hook", body: kittyBody)) { _ in }
        }
        let itermBody = """
        {"agent":"codex","event":"SessionStart",\
        "terminal":{"sessionId":"iterm-1","cwd":"/test","terminalType":"iterm2"}}
        """
        await server.acknowledge(HTTPRequest(method: "POST", path: "/hook", body: itermBody)) { _ in }
        await server.waitForQueuedRequests()

        #expect(manager.sessions.contains { $0.terminalSessionID == "kitty-1" })
        #expect(manager.sessions.contains { $0.terminalSessionID == "iterm-1" })

        await bridge.releasePrepare()
        await server.waitForTerminalRefreshes()
        let counts = await bridge.callCounts()
        #expect(counts.prepare == 2)
        #expect(counts.info == 1)
    }

    @Test @MainActor func processRequest_postHook_createsSessionInManager() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SessionStart","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"iterm2"},\
        "git":{"branch":"main","repo":"juggler"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].agentSessionID == "claude-1")
        #expect(manager.sessions[0].terminalSessionID == "s1")
        #expect(manager.sessions[0].projectPath == "/test/project")
        #expect(manager.sessions[0].gitBranch == "main")
        #expect(manager.sessions[0].gitRepoName == "juggler")
        #expect(manager.sessions[0].state == .idle)
    }

    @Test @MainActor func processRequest_postHook_updatesExistingSessionState() async {
        let manager = SessionManager()
        manager.addOrUpdateSession(
            agentSessionID: "claude-1",
            terminalSessionID: "s1",
            projectPath: "/test/project",
            state: .idle
        )
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"PreToolUse","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"iterm2"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].state == .working)
    }

    @Test @MainActor func processRequest_codexRequestUserInput_marksSessionIdle() async {
        let manager = SessionManager()
        manager.addOrUpdateSession(
            agentSessionID: "thread-1",
            terminalSessionID: "s1",
            agent: "codex",
            projectPath: "/test/project",
            state: .working
        )
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"codex","event":"PreToolUse","hookInput":{"session_id":"thread-1",\
        "tool_name":"request_user_input"},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"iterm2"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].state == .idle)
    }

    @Test @MainActor func processRequest_postHook_unknownEvent_isIgnored() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SomethingUnexpected","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"iterm2"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func processRequest_postHook_invalidTerminalType_defaultsToITerm2() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SessionStart","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"unknown-terminal"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].terminalType == .iterm2)
    }

    @Test @MainActor func processRequest_postHook_kittyWithoutSocket_stillCreatesSession() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SessionStart","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"kitty-window","cwd":"/test/project","terminalType":"kitty"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].terminalType == .kitty)
        #expect(manager.sessions[0].terminalSessionID == "kitty-window")
    }

    @Test @MainActor func processRequest_postHook_removeEvent_removesCompositeTmuxSession() async {
        let manager = SessionManager()
        manager.addOrUpdateSession(
            agentSessionID: "claude-1",
            terminalSessionID: "s1",
            tmuxPane: "%1",
            projectPath: "/test/project",
            state: .idle
        )
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SessionEnd","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"iterm2"},\
        "tmux":{"pane":"%1","sessionName":"dev"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func processRequest_staleSessionEnd_doesNotRemoveCurrentConversation() async {
        let manager = SessionManager()
        manager.addOrUpdateSession(
            agentSessionID: "new-conversation",
            terminalSessionID: "pane-1",
            agent: "codex",
            projectPath: "/test/project",
            state: .idle
        )
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"codex","event":"SessionEnd","hookInput":{"session_id":"old-conversation"},\
        "terminal":{"sessionId":"pane-1","cwd":"/test/project","terminalType":"iterm2"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.map(\.agentSessionID) == ["new-conversation"])
    }

    @Test @MainActor func processRequest_staleSessionEndFromDifferentAgent_doesNotRemoveCurrentConversation() async {
        let manager = SessionManager()
        manager.addOrUpdateSession(
            agentSessionID: "shared-id",
            terminalSessionID: "pane-1",
            agent: "pi",
            projectPath: "/test/project",
            state: .idle
        )
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"codex","event":"SessionEnd","hookInput":{"session_id":"shared-id"},\
        "terminal":{"sessionId":"pane-1","cwd":"/test/project","terminalType":"iterm2"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.map(\.agentSessionIdentity) == [
            .init(agent: "pi", agentSessionID: "shared-id")
        ])
    }

    @Test @MainActor func processRequest_staleSessionEndFromDifferentAgent_doesNotRemoveIDLessCurrentSession() async {
        let manager = SessionManager()
        manager.addOrUpdateSession(
            agentSessionID: "",
            terminalSessionID: "pane-1",
            agent: "pi",
            projectPath: "/test/project",
            state: .idle
        )
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"codex","event":"SessionEnd","hookInput":{"session_id":"old-conversation"},\
        "terminal":{"sessionId":"pane-1","cwd":"/test/project","terminalType":"iterm2"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.map(\.agentSessionIdentity) == [
            .init(agent: "pi", agentSessionID: "")
        ])
    }

    @Test func processRequest_postKittyEvent_invalidJSON_returns400() async {
        let server = HookServer(sessionManager: SessionManager())
        let request = HTTPRequest(method: "POST", path: "/kitty-event", body: "bad")
        let response = await server.processRequest(request)
        #expect(response.status == 400)
    }

    @Test @MainActor func processRequest_postKittyEvent_valid_returns200() async {
        let server = HookServer(sessionManager: SessionManager())
        let body = #"{"event":"focus_changed","window_id":"42"}"#
        let request = HTTPRequest(method: "POST", path: "/kitty-event", body: body)
        let response = await server.processRequest(request)
        #expect(response.status == 200)
    }

    @Test @MainActor func processRequest_postKittyEvent_focusChanged_updatesFocusedSession() async {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("42", terminalType: .kitty)])
        let server = HookServer(sessionManager: manager)

        let response = await server.processRequest(
            HTTPRequest(method: "POST", path: "/kitty-event", body: #"{"event":"focus_changed","window_id":"42"}"#)
        )

        #expect(response.status == 200)
        #expect(manager.focusedSessionID == "kitty:42")
    }

    @Test @MainActor func processRequest_postKittyEvent_sessionTerminated_removesMatchingSessions() async {
        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("42", terminalType: .kitty),
            makeSession("99", terminalType: .kitty)
        ])
        let server = HookServer(sessionManager: manager)

        let response = await server.processRequest(
            HTTPRequest(
                method: "POST",
                path: "/kitty-event",
                body: #"{"event":"session_terminated","window_id":"42"}"#
            )
        )

        #expect(response.status == 200)
        #expect(manager.sessions.map(\.terminalSessionID) == ["99"])
    }

    @Test @MainActor func processRequest_postKittyEvent_unknownEvent_isNoOp() async {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("42")])
        manager.updateFocusedSession(terminalSessionID: "42")
        let server = HookServer(sessionManager: manager)

        let response = await server.processRequest(
            HTTPRequest(method: "POST", path: "/kitty-event", body: #"{"event":"future_event","window_id":"99"}"#)
        )

        #expect(response.status == 200)
        #expect(manager.sessions.map(\.terminalSessionID) == ["42"])
        #expect(manager.focusedSessionID == "42")
    }

    @Test func processRequest_putMethod_returns405() async {
        let server = HookServer(sessionManager: SessionManager())
        let request = HTTPRequest(method: "PUT", path: "/hook", body: "{}")
        let response = await server.processRequest(request)
        #expect(response.status == 405)
    }

    // MARK: - decodeUnifiedPayload Tests

    @Test func decodeUnifiedPayload_validMinimal_succeeds() async {
        let server = HookServer(sessionManager: SessionManager())
        let body = #"{"agent":"claude-code","event":"Stop"}"#
        let payload = await server.decodeUnifiedPayload(body)
        #expect(payload != nil)
        #expect(payload?.agent == "claude-code")
        #expect(payload?.event == "Stop")
    }

    @Test func decodeUnifiedPayload_withAllFields_succeeds() async {
        let server = HookServer(sessionManager: SessionManager())
        let body = """
        {"agent":"opencode","event":"session.created","hookInput":{"session_id":"abc","transcript_path":"/tmp/t.jsonl"},\
        "terminal":{"sessionId":"s1","cwd":"/test","terminalType":"kitty","kittyListenOn":"unix:/tmp/kitty",\
        "kittyPid":"123"},"git":{"branch":"main","repo":"myrepo"},"tmux":{"pane":"%1","sessionName":"dev"}}
        """
        let payload = await server.decodeUnifiedPayload(body)
        #expect(payload != nil)
        #expect(payload?.agent == "opencode")
        #expect(payload?.hookInput?.sessionId == "abc")
        #expect(payload?.terminal?.kittyListenOn == "unix:/tmp/kitty")
        #expect(payload?.git?.branch == "main")
        #expect(payload?.tmux?.pane == "%1")
        #expect(payload?.tmux?.sessionName == "dev")
    }

    // Pins the legacy Pi payload shape against the server's decoder.
    @Test func decodeUnifiedPayload_piPayload_succeeds() async {
        let server = HookServer(sessionManager: SessionManager())
        let body = """
        {"agent":"pi","event":"agent_start","hookInput":{"session_id":"pi-sess-1"},\
        "terminal":{"sessionId":"w0t0p0:xyz","cwd":"/test","terminalType":"iterm2"},\
        "git":{"branch":"main","repo":"juggler"},"tmux":{"pane":"%1"}}
        """
        let payload = await server.decodeUnifiedPayload(body)
        #expect(payload != nil)
        #expect(payload?.agent == "pi")
        #expect(payload?.event == "agent_start")
        #expect(payload?.hookInput?.sessionId == "pi-sess-1")
        #expect(payload?.terminal?.terminalType == "iterm2")
        #expect(payload?.git?.repo == "juggler")
        #expect(payload?.tmux?.pane == "%1")
    }

    @Test func decodeUnifiedPayload_invalidJSON_returnsNil() async {
        let server = HookServer(sessionManager: SessionManager())
        let payload = await server.decodeUnifiedPayload("not json")
        #expect(payload == nil)
    }

    // Pins the legacy Codex payload shape against the server's decoder.
    @Test func decodeUnifiedPayload_codexPayload_succeeds() async {
        let server = HookServer(sessionManager: SessionManager())
        let body = """
        {"agent":"codex","event":"PreToolUse","hookInput":{"session_id":"thread-1",\
        "transcript_path":"/tmp/rollout.jsonl","tool_name":"Bash"},\
        "terminal":{"sessionId":"w0t0p0:abc","cwd":"/test","terminalType":"iterm2"},\
        "git":{"branch":"main","repo":"juggler"},"tmux":{"pane":"%1"}}
        """
        let payload = await server.decodeUnifiedPayload(body)
        #expect(payload != nil)
        #expect(payload?.agent == "codex")
        #expect(payload?.event == "PreToolUse")
        #expect(payload?.hookInput?.sessionId == "thread-1")
        #expect(payload?.hookInput?.toolName == "Bash")
        #expect(payload?.terminal?.terminalType == "iterm2")
        #expect(payload?.git?.repo == "juggler")
        #expect(payload?.tmux?.pane == "%1")
    }

    @Test func mapClaudeCode_allEvents() {
        #expect(HookEventMapper.map(event: "SessionStart") == .updateState(.idle))
        #expect(HookEventMapper.map(event: "Stop") == .updateState(.idle))
        #expect(HookEventMapper.map(event: "PreToolUse") == .updateState(.working))
        #expect(HookEventMapper.map(event: "PostToolUse") == .updateState(.working))
        #expect(HookEventMapper.map(event: "UserPromptSubmit") == .updateState(.working))
        #expect(HookEventMapper.map(event: "PreCompact") == .updateState(.compacting))
        #expect(HookEventMapper.map(event: "PermissionRequest") == .updateState(.permission))
        #expect(HookEventMapper.map(event: "SessionEnd") == .removeSession)
    }

    // MARK: - KittyEventPayload Additional Tests

    @Test func decodeKittyEventPayload_unknownEvent() throws {
        let json = """
        {
            "event": "some_future_event",
            "window_id": "1"
        }
        """

        let payload = try JSONDecoder().decode(KittyEventPayload.self, from: Data(json.utf8))
        #expect(payload.event == "some_future_event")
        #expect(payload.windowID == "1")
    }

    // MARK: - UnifiedHookPayload terminal fields Tests

    @Test func decodePayload_allTerminalFields() throws {
        let json = """
        {
            "agent": "claude-code",
            "event": "SessionStart",
            "terminal": {
                "sessionId": "42",
                "cwd": "/home/user",
                "terminalType": "kitty",
                "kittyListenOn": "unix:/tmp/kitty.sock",
                "kittyPid": "9999"
            }
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))
        #expect(payload.terminal?.sessionId == "42")
        #expect(payload.terminal?.cwd == "/home/user")
        #expect(payload.terminal?.terminalType == "kitty")
        #expect(payload.terminal?.kittyListenOn == "unix:/tmp/kitty.sock")
        #expect(payload.terminal?.kittyPid == "9999")
    }

    @Test func decodePayload_hookInputAllFields() throws {
        let json = """
        {
            "agent": "claude-code",
            "event": "PreToolUse",
            "hookInput": {
                "session_id": "sess-001",
                "transcript_path": "/path/to/transcript.jsonl",
                "tool_name": "write_file"
            }
        }
        """

        let payload = try JSONDecoder().decode(UnifiedHookPayload.self, from: Data(json.utf8))
        #expect(payload.hookInput?.sessionId == "sess-001")
        #expect(payload.hookInput?.transcriptPath == "/path/to/transcript.jsonl")
        #expect(payload.hookInput?.toolName == "write_file")
    }

    // MARK: - processRequest error & missing-field branches

    @Test @MainActor func processRequest_postHook_missingTerminalSessionID_isDropped() async {
        // Without terminal.sessionId there is no activation address, so the event is dropped
        // (still 200).
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SessionStart","hookInput":{"session_id":"claude-1"},\
        "terminal":{"cwd":"/test/project","terminalType":"iterm2"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func processRequest_postHook_emptyTerminalSessionID_warnsOncePerSource() async {
        LogManager.shared.clear()
        defer { LogManager.shared.clear() }
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let cwd = "/test/dedupe-\(UUID().uuidString)"
        let otherCwd = "/test/dedupe-\(UUID().uuidString)"
        func body(agent: String, event: String, cwd: String) -> String {
            """
            {"agent":"\(agent)","event":"\(event)","hookInput":{"session_id":"s-1"},\
            "terminal":{"cwd":"\(cwd)","terminalType":"iterm2"}}
            """
        }
        func post(agent: String = "claude-code", event: String, cwd: String) async -> Int {
            await server.processRequest(
                HTTPRequest(method: "POST", path: "/hook", body: body(agent: agent, event: event, cwd: cwd))
            ).status
        }
        func warnings(for cwd: String) -> [LogEntry] {
            LogManager.shared.entries.filter {
                $0.level == .warning && $0.category == .hooks && $0.message.contains(cwd)
            }
        }

        // Four different event types, so suppression is proven to span events, not just repeats.
        for event in ["SessionStart", "PreToolUse", "PostToolUse", "Stop"] {
            #expect(await post(event: event, cwd: cwd) == 200)
        }
        #expect(await post(event: "SessionStart", cwd: otherCwd) == 200)
        // Same cwd, different agent: the agent half of the dedupe key must split these.
        #expect(await post(agent: "codex", event: "SessionStart", cwd: cwd) == 200)

        #expect(warnings(for: cwd).count == 2)
        #expect(warnings(for: otherCwd).count == 1)
        #expect(warnings(for: otherCwd).first?.message.contains("remote=none") == true)
        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func processRequest_postHook_emptySessionIDWithControlCharacters_isSanitized() async {
        LogManager.shared.clear()
        defer { LogManager.shared.clear() }
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let marker = UUID().uuidString
        let body = """
        {"agent":"claude-code","event":"SessionStart",\
        "terminal":{"cwd":"/test/\(marker)\\n[FORGED] [ERROR] [hooks] fake","terminalType":"iterm2"}}
        """

        #expect(await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body)).status == 200)

        let entry = LogManager.shared.entries.first { $0.message.contains(marker) }
        #expect(entry != nil)
        #expect(entry?.message.contains("\n") == false)
    }

    @Test @MainActor func processRequest_postHook_missingAgent_returns400() async {
        // `agent` is required by the decoder, so its absence fails decoding.
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"event":"SessionStart","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"iterm2"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 400)
        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func processRequest_postHook_kittyTerminalWithoutSocket_stillCreatesSession_noBridgeSideEffect()
        async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SessionStart","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"kitty-win-1","cwd":"/test/project","terminalType":"kitty"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].terminalType == .kitty)
        #expect(manager.sessions[0].terminalSessionID == "kitty-win-1")
    }

    @Test @MainActor func processRequest_postHook_kittyTerminalWithMalformedSocket_ignored() async {
        // Malformed socket — has "unix:" prefix but no "kitty" substring, so the bridge
        // registration guard fails. Session is still created, no crash.
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SessionStart","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"kitty-win-2","cwd":"/test/project","terminalType":"kitty",\
        "kittyListenOn":"unix:/tmp/not-a-valid-socket"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].terminalType == .kitty)
        #expect(manager.sessions[0].terminalSessionID == "kitty-win-2")
    }

    @Test @MainActor func processRequest_postHook_emptyHookInput_treatedAsAbsent() async {
        // hookInput: {} decodes to a non-nil HookInput with all nil fields, so agentSessionID
        // ends up as "" — equivalent to the missing-hookInput case for session creation.
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SessionStart","hookInput":{},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"iterm2"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].agentSessionID == "")
        #expect(manager.sessions[0].terminalSessionID == "s1")
    }

    @Test @MainActor func processRequest_postHook_missingGitFields_createsSessionWithoutBranch() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SessionStart","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"iterm2"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].gitBranch == nil)
        #expect(manager.sessions[0].gitRepoName == nil)
    }

    @Test @MainActor func processRequest_postHook_incompleteTmuxFields_paneOnly_handledSensibly() async {
        // Only tmux.pane is present (no sessionName). Production accepts partial tmux info:
        // the pane is used to build a composite session ID "s1:%7" and sessionName stays nil.
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"agent":"claude-code","event":"SessionStart","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"iterm2"},\
        "tmux":{"pane":"%7"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].tmuxPane == "%7")
        #expect(manager.sessions[0].tmuxSessionName == nil)
        #expect(manager.sessions[0].id == "s1:%7")
    }
}

@Suite("HookServer — protocol-v1 status")
struct HookServerStatusTests {
    private actor TerminalInfoBridge: TerminalBridge {
        private(set) var startupRetryRequests = 0
        private let prefix: String
        private let blocksInfo: Bool
        private let releaseGate = AsyncStream<Void>.makeStream()
        private var requested = false

        init(prefix: String = "Tab", blocksInfo: Bool = false) {
            self.prefix = prefix
            self.blocksInfo = blocksInfo
        }

        func waitForInfoRequest() async -> Bool {
            let deadline = ContinuousClock.now + .seconds(5)
            while !requested, ContinuousClock.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            return requested
        }

        func releaseInfo() {
            releaseGate.continuation.finish()
        }

        func start() async throws {}
        func retryFailedStartup() async { startupRetryRequests += 1 }
        func stop() async {}
        func activate(sessionID _: String) async throws {}
        func highlight(
            sessionID _: String,
            tabConfig _: HighlightConfig?,
            paneConfig _: HighlightConfig?
        ) async throws {}

        func getSessionInfo(sessionID: String) async throws -> TerminalSessionInfo? {
            requested = true
            if blocksInfo {
                for await _ in releaseGate.stream {}
            }
            return TerminalSessionInfo(
                id: sessionID,
                tabName: "\(prefix) \(sessionID)",
                windowName: "Window",
                tabIndex: 0,
                paneIndex: 0,
                paneCount: 1,
                isActive: false
            )
        }
    }

    @Test @MainActor func delayedMetadataFromThePreviousTerminalCannotChangeTheMovedRow() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let registry = TerminalBridgeRegistry()
        let kitty = TerminalInfoBridge(prefix: "Kitty", blocksInfo: true)
        let wezterm = TerminalInfoBridge(prefix: "WezTerm")
        await registry.register(kitty, for: .kitty)
        await registry.register(wezterm, for: .wezterm)
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: registry)
        await server.handleStatusForTesting(TestFixtures.statusJSON(terminalSessionID: "4", terminalType: "kitty"))
        guard await kitty.waitForInfoRequest() else {
            Issue.record("Kitty metadata request did not start")
            await kitty.releaseInfo()
            await server.stop()
            return
        }
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            observedAt: "2026-09-04T12:00:01Z", terminalSessionID: "4", terminalType: "wezterm"
        ))
        #expect(await wezterm.waitForInfoRequest())
        let deadline = ContinuousClock.now + .seconds(5)
        while manager.sessions.first?.terminalTabName != "WezTerm 4", ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(manager.sessions.first?.terminalTabName == "WezTerm 4")
        await kitty.releaseInfo()
        await server.waitForTerminalRefreshes()
        #expect(manager.sessions.first?.terminalTabName == "WezTerm 4")
        await server.stop()
    }

    @Test func statusPayloadDecodesProtocolOne() throws {
        let payload = try JSONDecoder().decode(
            HooklinesinkerStatus.self,
            from: Data(TestFixtures.workingStatus.utf8)
        )
        #expect(payload.protocol == 1)
        #expect(payload.phase == .working)
        #expect(payload.session.id == "native-session")
        #expect(payload.terminal?.sessionId == "terminal-session")
    }

    /// Pins every field of the wire contract this build reads, including the identity fields
    /// only diagnostics consume today — a rename on either side must fail here, not silently
    /// decode to nil.
    @Test func statusPayloadDecodesTheFullWireContract() throws {
        let body = """
        {"protocol":1,"bindingId":"b-1","agent":"codex","event":"PreToolUse","phase":"permission",\
        "running":true,"observedAt":"2026-09-04T12:00:00Z",\
        "session":{"id":"thread-1","cwd":"/work/repo","transcriptPath":"/tmp/t.jsonl"},\
        "process":{"pid":4242,"startedAt":"2026-09-04T11:00:00Z","host":"test-host"},\
        "terminal":{"sessionId":"s1","terminalType":"kitty","kittyListenOn":"unix:/tmp/kitty-1",\
        "kittyPid":"12345"},"tmux":{"pane":"%1","sessionName":"dev"},\
        "git":{"branch":"main","repo":"juggler"},"remoteHost":"build-box"}
        """
        let payload = try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(body.utf8))

        #expect(payload.bindingId == "b-1")
        #expect(payload.agent == "codex")
        #expect(payload.event == "PreToolUse")
        #expect(payload.phase == .permission)
        #expect(payload.running)
        #expect(payload.observedAt == "2026-09-04T12:00:00Z")
        #expect(payload.session.transcriptPath == "/tmp/t.jsonl")
        #expect(payload.process?.pid == 4242)
        #expect(payload.process?.startedAt == "2026-09-04T11:00:00Z")
        #expect(payload.process?.host == "test-host")
        #expect(payload.terminal?.kittyListenOn == "unix:/tmp/kitty-1")
        #expect(payload.terminal?.kittyPid == "12345")
        #expect(payload.tmux?.sessionName == "dev")
        #expect(payload.git?.branch == "main")
        #expect(payload.git?.repo == "juggler")
        #expect(payload.remoteHost == "build-box")
        #expect(payload.rowID == "kitty:s1:%1")
        #expect(payload.resolvedTerminalType == .kitty)
    }

    @Test @MainActor func oversizedRetainedIdentityIsRejectedAtIngress() async {
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager)
        let body = TestFixtures.statusJSON(bindingId: String(repeating: "x", count: 100_000), running: false)
        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))
        #expect(response.status == 400)
        await server.stop()
    }

    @Test func statusPayloadCarriesCwdOnSessionNotTerminal() throws {
        let payload = try JSONDecoder().decode(
            HooklinesinkerStatus.self,
            from: Data(TestFixtures.statusJSON(cwd: "/work/repo").utf8)
        )
        #expect(payload.session.cwd == "/work/repo")
    }

    @Test func unknownPhaseSpellingDecodesAsUnknown() throws {
        let payload = try JSONDecoder().decode(
            HooklinesinkerStatus.self,
            from: Data(TestFixtures.statusJSON(phase: "hibernating").utf8)
        )
        #expect(payload.phase == .unknown)
        #expect(payload.phase.sessionState == nil)
    }

    @Test func legacyPayloadIsNotMistakenForStatus() async {
        let server = HookServer(sessionManager: SessionManager())
        let legacy = """
        {"agent":"claude-code","event":"SessionStart","hookInput":{"session_id":"claude-1"},\
        "terminal":{"sessionId":"s1","cwd":"/test/project","terminalType":"iterm2"}}
        """
        #expect(await server.decodeStatusPayload(legacy) == nil)
        #expect(await server.decodeUnifiedPayload(legacy) != nil)
    }

    @Test func statusPayloadRoutesToStatusActionNotLegacyHook() async {
        let server = HookServer(sessionManager: SessionManager())
        let routed = await server.routeRequest(
            HTTPRequest(method: "POST", path: "/hook", body: TestFixtures.workingStatus)
        )

        #expect(routed.response.status == 200)
        if case .status = routed.action {
            // Reached the v1 handler.
        } else {
            Issue.record("protocol-v1 body routed to \(routed.action) instead of .status")
        }
    }

    @Test(arguments: ["2", "null", "true", "\"1\""])
    @MainActor func unsupportedStatusProtocolLeavesExistingSessionUnchanged(protocolValue: String) async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        _ = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: TestFixtures.workingStatus))
        let body = TestFixtures.statusJSON(agent: "codex", event: "Stop")
            .replacingOccurrences(of: "\"protocol\":1", with: "\"protocol\":\(protocolValue)")

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 400)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].state == .working)
        #expect(manager.sessions[0].agentSessionID == "native-session")
        #expect(manager.sessions[0].projectPath == "/test/project")
    }

    @Test @MainActor func malformedStatusCannotFallBackToLegacyHook() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = """
        {"protocol":1,"agent":"codex","event":"Stop",\
        "terminal":{"sessionId":"s1","cwd":"/test/project"}}
        """

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 400)
        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func statusCreatesSessionWithCompositeIdentity() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let body = TestFixtures.statusJSON(
            phase: "working",
            terminalSessionID: "s1",
            tmuxPane: "%1",
            tmuxSessionName: "dev",
            gitBranch: "main",
            gitRepo: "juggler"
        )

        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))

        #expect(response.status == 200)
        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].id == "s1:%1")
        #expect(manager.sessions[0].terminalSessionID == "s1")
        #expect(manager.sessions[0].tmuxPane == "%1")
        #expect(manager.sessions[0].tmuxSessionName == "dev")
        #expect(manager.sessions[0].agentSessionID == "native-session")
        #expect(manager.sessions[0].projectPath == "/test/project")
        #expect(manager.sessions[0].gitBranch == "main")
        #expect(manager.sessions[0].gitRepoName == "juggler")
        #expect(manager.sessions[0].state == .working)
    }

    @Test @MainActor func claudeAgentKeepsJugglersOwnSpelling() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)

        await server.handleStatusForTesting(TestFixtures.statusJSON(agent: "claude"))

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].agent == "claude-code")
        #expect(manager.sessions[0].agentShortName == "CC")
    }

    @Test(arguments: [
        ("droid", "DR"),
        ("qwen", "QW"),
        ("kimi", "KM"),
        ("cursor", "CU"),
        ("devin", "DV")
    ])
    @MainActor
    func newAgentsPassThroughUnchanged(wireAgent: String, shortName: String) async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)

        await server.handleStatusForTesting(TestFixtures.statusJSON(agent: wireAgent))

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].agent == wireAgent)
        #expect(manager.sessions[0].agentShortName == shortName)
    }

    @Test(arguments: ["goose", "copilot", "kilo"])
    @MainActor
    func statusesFromAgentsJugglerDoesNotSupportCreateNoRow(wireAgent: String) async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)

        await server.handleStatusForTesting(TestFixtures.statusJSON(agent: wireAgent))

        #expect(manager.sessions.isEmpty)
    }

    @Test(arguments: [
        ("idle", SessionState.idle),
        ("working", SessionState.working),
        ("permission", SessionState.permission),
        ("compacting", SessionState.compacting)
    ])
    @MainActor
    func everyPhaseMapsDirectlyToASessionState(phase: String, expected: SessionState) async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)

        await server.handleStatusForTesting(TestFixtures.statusJSON(phase: phase))

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].state == expected)
    }

    @Test @MainActor func unknownPhaseDoesNotCycleAnExistingSession() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        await server.handleStatusForTesting(TestFixtures.statusJSON(phase: "working"))

        await server.handleStatusForTesting(TestFixtures.statusJSON(event: "Odd", phase: "hibernating"))

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].state == .working)
    }

    @Test @MainActor func endedStatusRemovesExistingSession() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        await server.handleStatusForTesting(TestFixtures.workingStatus)
        #expect(manager.sessions.count == 1)

        await server.handleStatusForTesting(TestFixtures.endedStatus)

        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func endedStatusFromASupersededThreadLeavesTheLiveRow() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        await server.handleStatusForTesting(
            TestFixtures.statusJSON(bindingId: "b-new", sessionID: "thread-2", terminalSessionID: "s1")
        )

        await server.handleStatusForTesting(
            TestFixtures.statusJSON(
                bindingId: "b-old",
                event: "SessionEnd",
                running: false,
                sessionID: "thread-1",
                terminalSessionID: "s1"
            )
        )

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].agentSessionID == "thread-2")
    }

    @Test(arguments: [true, false])
    @MainActor func newConversationInAReusedPaneRefreshesProjectMetadata(hasGit: Bool) async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager)
        await server.handleStatusForTesting(Self.previousConversation)

        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "new-binding", sessionID: "current", cwd: "/new/project",
            gitBranch: hasGit ? "main" : nil, gitRepo: hasGit ? "new" : nil
        ))

        let row = try #require(manager.sessions.first)
        #expect(row.agentSessionID == "current")
        #expect(row.projectPath == "/new/project")
        #expect(row.gitBranch == (hasGit ? "main" : nil))
        #expect(row.gitRepoName == (hasGit ? "new" : nil))
        #expect(row.transcriptPath == nil)
    }

    @Test(arguments: [true, false])
    @MainActor func loneLiveBindingRecoversAMissedStart(oldConversationEndsDuringRead: Bool) async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.nameStore.setName("Previous title", for: .init(agent: "claude-code", agentSessionID: "previous"))
        let ledger = try BlockingSessionLedger(snapshot: Self.snapshot([Self.currentConversationStop]))
        let server = HookServer(sessionManager: manager, loadRunningSessions: { await ledger.load() })
        await server.handleStatusForTesting(Self.previousConversation)
        #expect(manager.sessions.first?.customName == "Previous title")

        let request = HTTPRequest(method: "POST", path: "/hook", body: Self.currentConversationStop)
        await server.acknowledge(request) { _ in }
        await server.acknowledge(request) { _ in }
        await server.waitForQueuedRequests()
        #expect(manager.sessions.map(\.agentSessionID) == ["previous"])
        if oldConversationEndsDuringRead {
            await server.handleStatusForTesting(Self.previousConversationEnd)
            #expect(manager.sessions.isEmpty)
        }
        await ledger.release()
        await server.waitForSessionReconciliations()
        #expect(await ledger.reads == 1)

        await server.handleStatusForTesting(Self.previousConversationEnd)
        #expect(manager.sessions.map(\.agentSessionID) == ["current"])
        let row = try #require(manager.sessions.first)
        #expect(row.title(for: .agentTitle) == "Current title")
        #expect(row.projectPath == "/new/project")
        #expect(row.state == .idle)
    }

    @Test @MainActor func reconciliationLeavesAConversationThatStartedDuringTheReadInPlace() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let ledger = try BlockingSessionLedger(snapshot: Self.snapshot([Self.currentConversationStop]))
        let server = HookServer(sessionManager: manager, loadRunningSessions: { await ledger.load() })
        await server.handleStatusForTesting(Self.previousConversation)
        await server.handleStatusForTesting(Self.currentConversationStop)

        await server.handleStatusForTesting(TestFixtures.statusJSON(bindingId: "later-binding", sessionID: "later"))
        await ledger.release()
        await server.waitForSessionReconciliations()

        #expect(manager.sessions.map(\.agentSessionID) == ["later"])
    }

    @Test @MainActor func anEndAtThePreviousAddressLetsTheMovedPanesReconciliationFinish() async throws {
        let candidate = TestFixtures.statusJSON(
            bindingId: "candidate", event: "Stop", observedAt: "2026-09-04T12:00:02Z",
            sessionID: "next", terminalSessionID: "new"
        )
        let ledger = try BlockingSessionLedger(snapshot: Self.snapshot([candidate]))
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, loadRunningSessions: { await ledger.load() })
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "moving", sessionID: "previous", terminalSessionID: "old"
        ))
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "moving", observedAt: "2026-09-04T12:00:01Z",
            sessionID: "previous", terminalSessionID: "new"
        ))
        await server.handleStatusForTesting(candidate)
        #expect(manager.sessions.map(\.agentSessionID) == ["previous"])

        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "moving", event: "SessionEnd", running: false, observedAt: "2026-09-04T12:00:03Z",
            sessionID: "previous", terminalSessionID: "old"
        ))
        #expect(manager.sessions.isEmpty)
        await ledger.release()
        await server.waitForSessionReconciliations()

        #expect(manager.sessions.map(\.id) == ["new"])
        #expect(manager.sessions.map(\.agentSessionID) == ["next"])
    }

    @Test @MainActor func aMoveAwayReleasesThePreviousPanesPendingReconciliation() async throws {
        let candidate = TestFixtures.statusJSON(
            bindingId: "candidate", event: "Stop", observedAt: "2026-09-04T12:00:02Z",
            sessionID: "next", terminalSessionID: "old"
        )
        let ledger = try BlockingSessionLedger(snapshot: Self.snapshot([candidate]))
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, loadRunningSessions: { await ledger.load() })
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "moving", sessionID: "previous", terminalSessionID: "old"
        ))
        await server.handleStatusForTesting(candidate)
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "moving", observedAt: "2026-09-04T12:00:03Z", sessionID: "previous", terminalSessionID: "moved"
        ))
        await ledger.release()
        await server.waitForSessionReconciliations()
        #expect(manager.sessions.first { $0.agentSessionID == "previous" }?.terminalSessionID == "moved")
        #expect(manager.sessions.first { $0.agentSessionID == "next" }?.terminalSessionID == "old")
        await server.stop()
    }

    @Test(arguments: [true, false])
    @MainActor func reconciliationKeepsTheFinalStatusWithinTheSameSecond(stopArrivesLive: Bool) async throws {
        let working = TestFixtures.statusJSON(
            bindingId: "new-binding", event: "PreToolUse", phase: "working",
            observedAt: "2026-09-04T12:01:00Z", sessionID: "current"
        )
        let ledger = try BlockingSessionLedger(snapshot: Self.snapshot([
            stopArrivesLive ? working : Self.currentConversationStop
        ]))
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, loadRunningSessions: { await ledger.load() })
        await server.handleStatusForTesting(Self.previousConversation)
        await server.handleStatusForTesting(working)
        if stopArrivesLive {
            let stop = HTTPRequest(method: "POST", path: "/hook", body: Self.currentConversationStop)
            await server.acknowledge(stop) { _ in }
            await server.waitForQueuedRequests()
        }

        await ledger.release()
        await server.waitForSessionReconciliations()

        #expect(await ledger.reads == 1)
        #expect(manager.sessions.map(\.agentSessionID) == ["current"])
        #expect(manager.sessions.first?.state == .idle)
    }

    @Test @MainActor func anotherConflictRetriesWithTheUpdatedRow() async throws {
        let ledger = try BlockingSessionLedger(snapshot: Self.snapshot([Self.currentConversationStop]))
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, loadRunningSessions: { await ledger.load() })
        await server.handleStatusForTesting(Self.previousConversation)
        await server.handleStatusForTesting(Self.currentConversationStop)
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "old-binding", event: "PostToolUse", phase: "working", sessionID: "previous"
        ))

        await server.handleStatusForTesting(Self.currentConversationStop)
        await ledger.release()
        await server.waitForSessionReconciliations()

        #expect(manager.sessions.map(\.agentSessionID) == ["current"])
    }

    @Test(arguments: [true, false])
    @MainActor func onlyTheMatchingTerminalCloseCancelsRecovery(closesTarget: Bool) async throws {
        let terminal = "w0t0p0:pane-uuid"
        let previous = TestFixtures.statusJSON(
            bindingId: "old-binding", sessionID: "previous", terminalSessionID: terminal
        )
        let current = TestFixtures.statusJSON(
            bindingId: "new-binding", event: "Stop", sessionID: "current", terminalSessionID: terminal
        )
        let previousEnd = TestFixtures.statusJSON(
            bindingId: "old-binding", event: "SessionEnd", running: false,
            sessionID: "previous", terminalSessionID: terminal
        )
        let ledger = try BlockingSessionLedger(snapshot: Self.snapshot([current]))
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, loadRunningSessions: { await ledger.load() })
        await server.handleStatusForTesting(previous)
        await server.handleStatusForTesting(current)
        await server.handleStatusForTesting(previousEnd)

        await server.terminalDidClose(closesTarget ? "pane-uuid" : "other-pane", terminalType: .iterm2)
        await ledger.release()
        await server.waitForSessionReconciliations()

        #expect(manager.sessions.map(\.agentSessionID) == (closesTarget ? [] : ["current"]))
    }

    @Test @MainActor func reconciliationDoesNotRepublishASessionAfterReset() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let ledger = try BlockingSessionLedger(snapshot: Self.snapshot([Self.currentConversationStop]))
        let server = HookServer(sessionManager: manager, loadRunningSessions: { await ledger.load() })
        await server.handleStatusForTesting(Self.previousConversation)
        await server.handleStatusForTesting(Self.currentConversationStop)
        await server.handleStatusForTesting(Self.previousConversationEnd)

        manager.completeSessionReset()
        await ledger.release()
        await server.waitForSessionReconciliations()

        #expect(manager.sessions.isEmpty)
    }

    @Test(arguments: ["ambiguous", "partial", "different-binding"])
    @MainActor func reconciliationRequiresAnUnambiguousCompleteSnapshot(snapshotKind: String) async throws {
        let snapshot = switch snapshotKind {
        case "ambiguous": try Self.snapshot([Self.previousConversation, Self.currentConversationStop])
        case "partial": try Self.snapshot([Self.currentConversationStop], skipped: 1)
        default: try Self.snapshot([TestFixtures.statusJSON(bindingId: "other-binding", sessionID: "current")])
        }
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, loadRunningSessions: { snapshot })
        await server.handleStatusForTesting(Self.previousConversation)

        await server.handleStatusForTesting(Self.currentConversationStop)
        await server.waitForSessionReconciliations()

        #expect(manager.sessions.map(\.agentSessionID) == ["previous"])
        #expect(manager.sessions.first?.projectPath == "/old/project")
    }

    private static let previousConversation = TestFixtures.statusJSON(
        bindingId: "old-binding", phase: "working", sessionID: "previous", cwd: "/old/project",
        transcriptPath: "/old/transcript", gitBranch: "topic", gitRepo: "old"
    )

    private static let previousConversationEnd = TestFixtures.statusJSON(
        bindingId: "old-binding", event: "SessionEnd", running: false, sessionID: "previous"
    )

    private static let currentConversationStop = TestFixtures.statusJSON(
        bindingId: "new-binding", event: "Stop", observedAt: "2026-09-04T12:01:00Z", sessionID: "current",
        cwd: "/new/project", sessionExtras: #", "title":"Current title""#
    )

    private static func snapshot(_ bodies: [String], skipped: Int = 0) throws -> HooklinesinkerSessions {
        try HooklinesinkerSessions(statuses: decodeAll(bodies), skippedRecordCount: skipped, problems: [])
    }

    private actor BlockingSessionLedger {
        private let snapshot: HooklinesinkerSessions
        private let releaseGate = AsyncStream<Void>.makeStream()
        private(set) var reads = 0

        init(snapshot: HooklinesinkerSessions) {
            self.snapshot = snapshot
        }

        func load() async -> HooklinesinkerSessions {
            reads += 1
            for await _ in releaseGate.stream {}
            return snapshot
        }

        func release() {
            releaseGate.continuation.finish()
        }
    }

    @Test @MainActor func statusWithoutATerminalSessionIDIsDropped() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)

        await server.handleStatusForTesting(TestFixtures.statusJSON(terminalSessionID: nil))

        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func detachedTmuxStatusRemovesTheRowTheSessionHadWhileAttached() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        await server.handleStatusForTesting(TestFixtures.statusJSON(tmuxPane: "%5"))
        #expect(manager.sessions.map(\.id) == ["terminal-session:%5"])

        await server.handleStatusForTesting(
            TestFixtures.statusJSON(phase: "working", terminalSessionID: nil, tmuxPane: "%5")
        )

        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func detachedTmuxStatusKeepsAnotherSessionInThatPane() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        await server.handleStatusForTesting(TestFixtures.statusJSON(sessionID: "other", tmuxPane: "%5"))

        await server.handleStatusForTesting(
            TestFixtures.statusJSON(phase: "working", terminalSessionID: nil, tmuxPane: "%5")
        )

        #expect(manager.sessions.map(\.agentSessionID) == ["other"])
    }

    @Test @MainActor func tmuxStatusWithoutATerminalOrMatchingRowWarns() async {
        LogManager.shared.clear()
        defer { LogManager.shared.clear() }
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let cwd = "/test/unidentified-\(UUID().uuidString)"

        await server.handleStatusForTesting(
            TestFixtures.statusJSON(cwd: cwd, terminalSessionID: nil, tmuxPane: "%5")
        )

        let warnings = LogManager.shared.entries.filter {
            $0.level == .warning && $0.category == .hooks && $0.message.contains(cwd)
        }
        #expect(warnings.count == 1)
    }

    @Test @MainActor func kittyTerminalTypeSurvivesTheRoundTrip() async {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)

        await server.handleStatusForTesting(
            TestFixtures.statusJSON(terminalSessionID: "kitty-window", terminalType: "kitty")
        )

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].terminalType == .kitty)
    }

    // MARK: - Hydration

    @Test @MainActor func hydrationRestoresRunningSessions() async throws {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let statuses = try Self.decodeAll([
            TestFixtures.statusJSON(bindingId: "b1", phase: "idle", terminalSessionID: "s1"),
            TestFixtures.statusJSON(bindingId: "b2", phase: "working", terminalSessionID: "s2")
        ])

        await server.hydrate(statuses)

        #expect(manager.sessions.count == 2)
        #expect(manager.sessions.contains { $0.id == "s1" && $0.state == .idle })
        #expect(manager.sessions.contains { $0.id == "s2" && $0.state == .working })
    }

    @Test @MainActor func iterm2TerminalInfoWaitsForDaemonReadiness() async throws {
        let manager = SessionManager()
        let registry = TerminalBridgeRegistry()
        let bridge = TerminalInfoBridge()
        await registry.register(bridge, for: .iterm2)
        await registry.register(bridge, for: .wezterm)
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: registry)

        let statuses = try Self.decodeAll([
            TestFixtures.statusJSON(bindingId: "restored", terminalSessionID: "restored"),
            TestFixtures.statusJSON(bindingId: "wezterm", terminalSessionID: "wezterm", terminalType: "wezterm")
        ])
        await server.hydrate(statuses)
        await server.handleStatusForTesting(TestFixtures.statusJSON(bindingId: "live", terminalSessionID: "live"))
        await server.waitForTerminalRefreshes()

        #expect(manager.sessions.map(\.id).sorted() == ["live", "restored", "wezterm:wezterm"])
        #expect(manager.sessions.first { $0.id == "restored" }?.terminalTabName == nil)
        #expect(manager.sessions.first { $0.id == "live" }?.terminalTabName == nil)
        #expect(manager.sessions.first { $0.id == "wezterm:wezterm" }?.terminalTabName == "Tab wezterm")
        #expect(await bridge.startupRetryRequests == 2)

        await server.iterm2DaemonDidBecomeReady()
        await server.waitForTerminalRefreshes()

        #expect(manager.sessions.first { $0.id == "restored" }?.terminalTabName == "Tab restored")
        #expect(manager.sessions.first { $0.id == "live" }?.terminalTabName == "Tab live")
    }

    @Test @MainActor func hydrationKeepsBothTerminalBindingsOfOneNativeSession() async throws {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        // One agent session (`native-session`) attached to two panes: distinct bindings,
        // distinct composite ids, two rows.
        let statuses = try Self.decodeAll([
            TestFixtures.statusJSON(
                bindingId: "b1", sessionID: "native-session", terminalSessionID: "s1", tmuxPane: "%1"
            ),
            TestFixtures.statusJSON(
                bindingId: "b2", sessionID: "native-session", terminalSessionID: "s1", tmuxPane: "%2"
            )
        ])

        await server.hydrate(statuses)

        #expect(manager.sessions.count == 2)
        #expect(manager.sessions.map(\.id).sorted() == ["s1:%1", "s1:%2"])
    }

    @Test @MainActor func hydrationSkipsBindingsAlreadySeenLive() async throws {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        // The live event wins the race and reports `working`.
        await server.handleStatusForTesting(
            TestFixtures.statusJSON(bindingId: "b1", phase: "working", terminalSessionID: "s1")
        )
        // The stored snapshot for the same binding is older and says `idle`.
        let stale = try Self.decodeAll([
            TestFixtures.statusJSON(bindingId: "b1", phase: "idle", terminalSessionID: "s1")
        ])

        await server.hydrate(stale)

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].state == .working)
    }

    // The snapshot is read once at startup; a session that ends between the read and the replay
    // must not be resurrected by its own stale record.
    @Test @MainActor func hydrationSkipsBindingsThatEndedLiveAfterTheSnapshot() async throws {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let snapshot = try Self.decodeAll([
            TestFixtures.statusJSON(bindingId: "b1", phase: "working", terminalSessionID: "s1")
        ])
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "b1", event: "SessionEnd", running: false, terminalSessionID: "s1"
        ))

        await server.hydrate(snapshot)

        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func hydrationSkipsBindingsThatDetachedFromTmuxAfterTheSnapshot() async throws {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let snapshot = try Self.decodeAll([
            TestFixtures.statusJSON(bindingId: "b1", phase: "working", terminalSessionID: "s1", tmuxPane: "%5")
        ])
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "b1", phase: "working", terminalSessionID: nil, tmuxPane: "%5"
        ))

        await server.hydrate(snapshot)

        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func hydrationIgnoresRecordsThatAreNoLongerRunning() async throws {
        let manager = SessionManager()
        let server = HookServer(sessionManager: manager)
        let statuses = try Self.decodeAll([
            TestFixtures.statusJSON(bindingId: "b1", running: false, terminalSessionID: "s1")
        ])

        await server.hydrate(statuses)

        #expect(manager.sessions.isEmpty)
    }

    private static let hiddenAt = TestFixtures.date("2026-09-04T12:00:30Z")
    private static let beforeHiding = TestFixtures.date("2026-09-04T12:00:00Z")

    private static func hiding(_ bindingIDs: Set<String>, function: String = #function) -> HiddenBindingStore {
        let store = HiddenBindingStore(defaults: TestDefaults.fresh("hidden", function: function))
        store.hide(bindingIDs, at: hiddenAt)
        return store
    }

    @Test @MainActor func hydrationSkipsABindingTheUserRemoved() async throws {
        let hidden = Self.hiding(["b1"])
        let manager = TestFixtures.isolatedSessionManager(hiddenBindings: hidden)
        let server = HookServer(sessionManager: manager)

        try await server.hydrate(Self.decodeAll([
            TestFixtures.statusJSON(bindingId: "b1", observedAt: "2026-09-04T12:00:00Z", terminalSessionID: "s1")
        ]))

        #expect(manager.sessions.isEmpty)
        #expect(hidden.hides("b1", observedAt: Self.beforeHiding))
    }

    @Test @MainActor func hydrationRestoresARemovedBindingThatReportedActivityAfterTheRemoval() async throws {
        let hidden = Self.hiding(["b1"])
        let manager = TestFixtures.isolatedSessionManager(hiddenBindings: hidden)
        let server = HookServer(sessionManager: manager)

        try await server.hydrate(Self.decodeAll([
            TestFixtures.statusJSON(bindingId: "b1", observedAt: "2026-09-04T12:01:00Z", terminalSessionID: "s1")
        ]))

        #expect(manager.sessions.map(\.id) == ["s1"])
        #expect(hidden.hides("b1", observedAt: Self.beforeHiding) == false)
    }

    @Test @MainActor func liveStatusForARemovedBindingBringsTheRowBack() async {
        let hidden = Self.hiding(["b1"])
        let manager = TestFixtures.isolatedSessionManager(hiddenBindings: hidden)
        let server = HookServer(sessionManager: manager)

        await server.handleStatusForTesting(
            TestFixtures.statusJSON(
                bindingId: "b1", phase: "working", observedAt: "2026-09-04T12:00:00Z", terminalSessionID: "s1"
            )
        )

        #expect(manager.sessions.map(\.id) == ["s1"])
        #expect(hidden.hides("b1", observedAt: Self.beforeHiding) == false)
    }

    @Test @MainActor func hydrationRestoresOtherBindingsWhenOneWasRemoved() async throws {
        let manager = TestFixtures.isolatedSessionManager(hiddenBindings: Self.hiding(["b1"]))
        let server = HookServer(sessionManager: manager)

        try await server.hydrate(Self.decodeAll([
            TestFixtures.statusJSON(bindingId: "b1", terminalSessionID: "s1"),
            TestFixtures.statusJSON(bindingId: "b2", terminalSessionID: "s2")
        ]))

        #expect(manager.sessions.map(\.id) == ["s2"])
    }

    @Test @MainActor func aDismissedRowStaysHiddenAtTheNextHydration() async throws {
        let hidden = HiddenBindingStore(defaults: TestDefaults.fresh("hidden"))
        let manager = TestFixtures.isolatedSessionManager(hiddenBindings: hidden)
        let snapshot = try Self.decodeAll([
            TestFixtures.statusJSON(bindingId: "ghost", observedAt: "2026-09-04T12:00:00Z", terminalSessionID: "s1")
        ])
        await HookServer(sessionManager: manager).hydrate(snapshot)
        manager.dismissSession(sessionID: "s1", now: Self.hiddenAt)

        await HookServer(sessionManager: manager).hydrate(snapshot)

        #expect(manager.sessions.isEmpty)
        #expect(hidden.hides("ghost", observedAt: Self.beforeHiding))
    }

    @Test @MainActor func snapshotHydrationPrunesHiddenBindingsTheLedgerNoLongerLists() async throws {
        let hidden = Self.hiding(["listed", "gone"])
        let server = HookServer(sessionManager: TestFixtures.isolatedSessionManager(hiddenBindings: hidden))
        let snapshot = try HooklinesinkerSessions(
            statuses: Self.decodeAll([TestFixtures.statusJSON(bindingId: "listed", terminalSessionID: "s1")]),
            skippedRecordCount: 0,
            problems: [HooklinesinkerProblem(observedAt: "", message: "sink juggler failed", kind: "sink")]
        )

        await server.hydrate(from: snapshot)

        #expect(hidden.hides("listed", observedAt: Self.beforeHiding))
        #expect(hidden.hides("gone", observedAt: Self.beforeHiding) == false)
    }

    @Test(arguments: [
        HooklinesinkerSessions(
            statuses: [],
            skippedRecordCount: 0,
            problems: [HooklinesinkerProblem(observedAt: "", message: "failed to read running sessions", kind: "other")]
        ),
        HooklinesinkerSessions(
            statuses: [],
            skippedRecordCount: 0,
            problems: [HooklinesinkerProblem(observedAt: "", message: "failed to read running sessions", kind: nil)]
        ),
        HooklinesinkerSessions(statuses: [], skippedRecordCount: 1, problems: [])
    ])
    @MainActor func snapshotHydrationKeepsHiddenBindingsWhenTheLedgerWasNotFullyRead(
        _ snapshot: HooklinesinkerSessions
    ) async {
        let hidden = Self.hiding(["ghost"])
        let server = HookServer(sessionManager: TestFixtures.isolatedSessionManager(hiddenBindings: hidden))

        await server.hydrate(from: snapshot)

        #expect(hidden.hides("ghost", observedAt: Self.beforeHiding))
    }

    private static func decodeAll(_ bodies: [String]) throws -> [HooklinesinkerStatus] {
        try bodies.map { try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data($0.utf8)) }
    }

    @Suite(.serialized)
    struct CodexIgnorePermissionEventsTests {
        private static func withCodexIgnorePermissionEvents(_ value: Bool, _ body: () async -> Void) async {
            let key = AppStorageKeys.codexIgnorePermissionEvents
            let previous = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.set(value, forKey: key)
            await body()
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        @Test @MainActor func reconciliationPreservesSuppressionFromALaterPermissionRequest() async throws {
            let working = TestFixtures.statusJSON(
                bindingId: "new-binding", agent: "codex", event: "PreToolUse", phase: "working", sessionID: "current"
            )
            let ledger = try BlockingSessionLedger(snapshot: HookServerStatusTests.snapshot([working]))
            await Self.withCodexIgnorePermissionEvents(true) {
                let manager = TestFixtures.isolatedSessionManager()
                let server = HookServer(sessionManager: manager, loadRunningSessions: { await ledger.load() })
                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    bindingId: "old-binding", agent: "codex", phase: "working", sessionID: "previous"
                ))
                await server.handleStatusForTesting(working)
                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    bindingId: "new-binding", agent: "codex", event: "PermissionRequest",
                    phase: "permission", observedAt: "2026-09-04T12:00:01Z", sessionID: "current"
                ))
                await ledger.release()
                await server.waitForSessionReconciliations()

                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    bindingId: "new-binding", agent: "codex", event: "child:PreToolUse",
                    phase: "permission", observedAt: "2026-09-04T12:00:01Z", sessionID: "current"
                ))

                #expect(manager.sessions.map(\.agentSessionID) == ["current"])
                #expect(manager.sessions.first?.state == .working)
            }
        }

        @Test @MainActor func codexPermissionRequestIsIgnoredWhenPreferenceIsOn() async {
            await Self.withCodexIgnorePermissionEvents(true) {
                let manager = SessionManager()
                let server = HookServer(sessionManager: manager)

                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "PermissionRequest", phase: "permission", terminalSessionID: "s1"
                ))

                #expect(manager.sessions.isEmpty)
            }
        }

        @Test @MainActor func codexChildPermissionRequestIsIgnoredWhenPreferenceIsOn() async {
            await Self.withCodexIgnorePermissionEvents(true) {
                let manager = SessionManager()
                let server = HookServer(sessionManager: manager)

                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "child:PermissionRequest", phase: "permission", terminalSessionID: "s1"
                ))

                #expect(manager.sessions.isEmpty)
            }
        }

        @Test @MainActor func codexRootEventWithAggregatedPermissionPhaseIsNotIgnored() async {
            await Self.withCodexIgnorePermissionEvents(true) {
                let manager = SessionManager()
                let server = HookServer(sessionManager: manager)

                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "child:PreToolUse", phase: "permission", terminalSessionID: "s1"
                ))

                #expect(manager.sessions.first?.state == .permission)
            }
        }

        @Test @MainActor func codexPermissionRequestIsNotIgnoredWhenPreferenceIsOff() async {
            await Self.withCodexIgnorePermissionEvents(false) {
                let manager = SessionManager()
                let server = HookServer(sessionManager: manager)

                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "PermissionRequest", phase: "permission", terminalSessionID: "s1"
                ))

                #expect(manager.sessions.first?.state == .permission)
            }
        }

        @Test @MainActor func codexResentPermissionRequestIsIgnoredWhenPreferenceIsOn() async {
            await Self.withCodexIgnorePermissionEvents(true) {
                let manager = SessionManager()
                let server = HookServer(sessionManager: manager)

                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "resend:PermissionRequest", phase: "permission", terminalSessionID: "s1"
                ))

                #expect(manager.sessions.isEmpty)
            }
        }

        @Test @MainActor func childActivityDuringAnIgnoredPermissionIsIgnored() async {
            await Self.withCodexIgnorePermissionEvents(true) {
                let manager = SessionManager()
                let server = HookServer(sessionManager: manager)

                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "UserPromptSubmit", phase: "working", terminalSessionID: "s1"
                ))
                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "PermissionRequest", phase: "permission", terminalSessionID: "s1"
                ))
                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "child:PostToolUse", phase: "permission", terminalSessionID: "s1"
                ))

                #expect(manager.sessions.first?.state == .working)
            }
        }

        @Test @MainActor func childPermissionSurfacesOnceTheIgnoredPermissionEnds() async {
            await Self.withCodexIgnorePermissionEvents(true) {
                let manager = SessionManager()
                let server = HookServer(sessionManager: manager)

                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "PermissionRequest", phase: "permission", terminalSessionID: "s1"
                ))
                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "PostToolUse", phase: "working", terminalSessionID: "s1"
                ))
                await server.handleStatusForTesting(TestFixtures.statusJSON(
                    agent: "codex", event: "child:PreToolUse", phase: "permission", terminalSessionID: "s1"
                ))

                #expect(manager.sessions.first?.state == .permission)
            }
        }
    }
}

@MainActor
private final class NotificationRecorder {
    private(set) var titles: [String] = []

    func record(_ title: String) {
        titles.append(title)
    }
}

@Suite("HookServer — binding relocation", .serialized)
@MainActor
struct HookServerBindingRelocationTests {
    private let oldTerminal = "w0t0p0:old-pane"
    private let newTerminal = "w0t1p0:new-pane"

    private func status(_ terminal: String?, at second: Int, binding: String = "studio-binding",
                        conversation: String = "conversation", event: String = "Stop", phase: String = "idle",
                        running: Bool = true, agent: String = "claude", terminalType: String = "iterm2",
                        remoteHost: String? = "niels@studio", tmuxName: String? = "work") -> String {
        TestFixtures.statusJSON(
            bindingId: binding, agent: agent, event: event, phase: phase, running: running,
            observedAt: String(format: "2026-09-04T12:00:%02dZ", second), sessionID: conversation,
            terminalSessionID: terminal, terminalType: terminalType, tmuxPane: "%0",
            tmuxSessionName: tmuxName, remoteHost: remoteHost
        )
    }

    private func server(for manager: SessionManager) -> HookServer {
        HookServer(
            sessionManager: manager,
            terminalBridgeRegistry: TerminalBridgeRegistry(),
            notificationSink: { _, _ in }
        )
    }

    @Test func aMovedBindingKeepsItsRowDispositionAndActivationAddress() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.updateFocusedSession(terminalSessionID: "old-pane", focusTerminalType: .iterm2)
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0, event: "UserPromptSubmit", phase: "working"))
        await server.handleStatusForTesting(status("other-terminal", at: 0, binding: "other", conversation: "other"))
        let oldID = "\(oldTerminal):%0"
        let newID = "\(newTerminal):%0"
        let initial = try #require(manager.sessions.first { $0.id == oldID })
        #expect(initial.liveHostPaneID == "old-pane")
        manager.renameSession(terminalSessionID: oldID, customName: "Studio session")
        #expect(manager.updateNote(for: initial, note: "Keep the note"))
        manager.setSessionPrioritized(sessionID: oldID, isPrioritized: true)
        manager.setSessionHidden(sessionID: oldID, isHidden: true)
        manager.backburnerSession(terminalSessionID: oldID)
        manager.updateSessionTerminalInfo(
            terminalSessionID: oldTerminal,
            terminalType: .iterm2,
            tabName: "Old tab",
            windowName: "Old window",
            paneIndex: 2,
            paneCount: 3
        )
        let before = try #require(manager.sessions.first { $0.id == oldID })
        let order = manager.sessions.map(\.scriptID)

        await server.handleStatusForTesting(status(newTerminal, at: 2))
        await server.handleStatusForTesting(status(oldTerminal, at: 1, event: "UserPromptSubmit", phase: "working"))
        await server.terminalDidClose("old-pane", terminalType: .iterm2)

        #expect(manager.sessions.map(\.scriptID) == order)
        let moved = try #require(manager.sessions.first { $0.id == newID })
        #expect(moved.scriptID == before.scriptID)
        #expect(moved.startedAt == before.startedAt)
        #expect(moved.busyTimeToday == before.busyTimeToday)
        #expect(moved.turnCount == before.turnCount)
        #expect(moved.state == .backburner)
        #expect(moved.disposition == before.disposition)
        #expect(moved.customName == "Studio session")
        #expect(moved.note == "Keep the note")
        #expect(moved.liveHostPaneID == newTerminal)
        #expect(moved.paneIndex == 0)
        #expect(moved.paneCount == 1)
        #expect(moved.terminalTabName == nil)
        #expect(moved.terminalWindowName == nil)
        #expect(ScriptSession(moved).layoutPaneID == "new-pane")

        await server.handleStatusForTesting(status(newTerminal, at: 3, event: "UserPromptSubmit", phase: "working"))
        let woken = try #require(manager.sessions.first { $0.id == newID })
        #expect(woken.liveHostPaneID == newTerminal)
        #expect(woken.state == .working)
        #expect(woken.turnCount == before.turnCount + 1)
        #expect(woken.isHidden && woken.isPrioritized)
        await server.stop()
    }

    @Test func focusAndNotificationsUseTheMovedRow() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let recorder = NotificationRecorder()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { title, _ in recorder.record(title) })
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.isTerminalAppActive = true
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        let original = try #require(manager.sessions.first)
        let target = try #require(manager.makeNotificationTarget(sessionID: original.id))
        manager.recordLastNotification(target)
        manager.updateFocusedSession(terminalSessionID: "new-pane", focusTerminalType: .iterm2)

        await server.handleStatusForTesting(status(newTerminal, at: 0))

        #expect(manager.sessions.map(\.scriptID) == [original.scriptID])
        #expect(manager.focusedSessionID == newTerminal)
        #expect(manager.focusedTrackedSession?.scriptID == original.scriptID)
        #expect(recorder.titles == ["Session Idle"])
        #expect(manager.lastNotifiedSessionID == "\(newTerminal):%0")

        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let reveal = try #require(manager.monitorReveal)
        #expect(manager.session(for: reveal)?.scriptID == original.scriptID)
        let outcome = await activator.activate(session: original, trigger: .notification, policy: .notification(target))
        guard case let .activated(activated) = outcome else {
            Issue.record("Expected the notification to activate the moved row")
            return
        }
        #expect(activated.scriptID == original.scriptID)
        #expect(activated.terminalSessionID == newTerminal)
        #expect(await bridge.recordedActivationCalls() == [newTerminal])

        await server.handleStatusForTesting(status(oldTerminal, at: 1, binding: "reused-address"))
        manager.removeSession(sessionID: original.id)
        #expect(manager.lastNotifiedSessionID == "\(newTerminal):%0")
        manager.setSessionHidden(sessionID: "\(newTerminal):%0", isHidden: true)
        #expect(manager.lastNotificationTarget == nil)
        await server.stop()
    }

    @Test func aFailedActivationOfTheOldAddressCannotRemoveItsNewOccupant() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { nil }
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        let original = try #require(manager.sessions.first)
        await server.handleStatusForTesting(status(newTerminal, at: 1))
        await server.handleStatusForTesting(status(oldTerminal, at: 2, binding: "new-occupant"))
        let occupant = try #require(manager.sessions.first { $0.id == original.id })
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: [oldTerminal: .sessionNotFound])
        await registry.register(bridge, for: .iterm2)

        await #expect(throws: TerminalBridgeError.self) {
            try await TerminalActivation.activate(session: original, trigger: .hotkey, sessionManager: manager,
                                                  registry: registry)
        }

        #expect(await bridge.recordedActivationCalls() == [oldTerminal])
        #expect(Set(manager.sessions.map(\.scriptID)) == [original.scriptID, occupant.scriptID])
        await server.stop()
    }

    @Test func aSameSecondMoveCanClaimAnOccupiedAddressWithoutLosingFocus() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.isTerminalAppActive = true
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        let original = try #require(manager.sessions.first)
        manager.updateFocusedSession(terminalSessionID: "new-pane", focusTerminalType: .iterm2)
        await server.handleStatusForTesting(status(newTerminal, at: 1, binding: "old-occupant", conversation: "other"))
        #expect(manager.focusedSessionID == "\(newTerminal):%0")

        await server.handleStatusForTesting(status(newTerminal, at: 1))
        await server.handleStatusForTesting(status(newTerminal, at: 3, binding: "old-occupant", conversation: "other",
                                                   event: "SessionEnd", running: false))

        #expect(manager.sessions.map(\.id) == ["\(newTerminal):%0"])
        #expect(manager.sessions.map(\.scriptID) == [original.scriptID])
        #expect(manager.focusedTrackedSession?.scriptID == original.scriptID)
        await server.stop()
    }

    @Test func aMovedAndAFocusBoundRemoteSessionSharingAPaneRemainAmbiguous() async {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.isTerminalAppActive = true
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        manager.updateFocusedSession(terminalSessionID: "new-pane", focusTerminalType: .iterm2)
        await server.handleStatusForTesting(status("other-terminal", at: 0, binding: "other", conversation: "other"))

        await server.handleStatusForTesting(status(newTerminal, at: 1))
        manager.updateFocusedSession(terminalSessionID: "new-pane", focusTerminalType: .iterm2)

        #expect(Set(manager.sessions.compactMap(\.liveHostPaneID)) == ["new-pane", newTerminal])
        #expect(manager.focusedTrackedSession == nil)
        await server.stop()
    }

    @Test func aTerminalTypeMoveIgnoresTheOldTerminalsMetadataAndClose() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { .kitty }
        manager.isTerminalAppActive = true
        let server = server(for: manager)
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "moving", terminalSessionID: "4", terminalType: "kitty", tmuxPane: "%0"
        ))
        manager.updateFocusedSession(terminalSessionID: "4", focusTerminalType: .kitty)
        let original = try #require(manager.sessions.first)
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "moving", observedAt: "2026-09-04T12:00:01Z",
            terminalSessionID: "4", terminalType: "wezterm", tmuxPane: "%0"
        ))
        manager.updateSessionTerminalInfo(terminalSessionID: "4", terminalType: .wezterm,
                                          tabName: "New tab", paneIndex: 0, paneCount: 1)
        manager.updateSessionTerminalInfo(terminalSessionID: "4", terminalType: .kitty,
                                          tabName: "Old tab", paneIndex: 1, paneCount: 2)
        await server.terminalDidClose("4", terminalType: .kitty)

        #expect(manager.sessions.map(\.scriptID) == [original.scriptID])
        #expect(manager.sessions.first?.terminalType == .wezterm)
        #expect(manager.focusedCommandSession == nil)
        #expect(manager.sessions.first?.terminalTabName == "New tab")
        #expect(manager.sessions.first?.paneCount == 1)
        await server.stop()
    }

    @Test(arguments: [SessionActivatorMockBridge.Behavior.suspends, .suspendsThenFails])
    func relocationInvalidatesAnInFlightActivation(behavior: SessionActivatorMockBridge.Behavior) async throws {
        let restore = preserveDefaults(AppStorageKeys.highlightOnGuiSelect)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.highlightOnGuiSelect)
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { nil }
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        let original = try #require(manager.sessions.first)
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: [oldTerminal: behavior])
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let activation = Task { await activator.activate(session: original, trigger: .guiSelect, policy: .explicit) }
        await bridge.waitUntilActivationStarts(oldTerminal)

        await server.handleStatusForTesting(status(newTerminal, at: 1))
        await bridge.completeActivation(oldTerminal)

        guard case .unavailable = await activation.value else {
            Issue.record("Expected stale activation to be unavailable")
            await server.stop()
            return
        }
        #expect(manager.sessions.map(\.id) == ["\(newTerminal):%0"])
        #expect(await bridge.recordedHighlightCalls().isEmpty)
        await server.stop()
    }

    @Test func relocationDuringTheMissingPaneProbeInvalidatesTheFailure() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { nil }
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        let original = try #require(manager.sessions.first)
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: [oldTerminal: .commandFailsWithLookup])
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let activation = Task { await activator.activate(session: original, trigger: .guiSelect, policy: .explicit) }
        let deadline = ContinuousClock.now + .seconds(5)
        while await !bridge.probeStarted,
              ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await bridge.probeStarted)
        await server.handleStatusForTesting(status(newTerminal, at: 1))
        await bridge.releaseProbe()
        guard case .unavailable = await activation.value else {
            Issue.record("Expected the stale failure to be unavailable")
            await server.stop()
            return
        }
        #expect(manager.sessions.map(\.id) == ["\(newTerminal):%0"])
        await server.stop()
    }

    @Test func aDelayedMissingPaneErrorCannotRemoveARowThatMovedAwayAndBack() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { nil }
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        let original = try #require(manager.sessions.first)
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge(behaviors: [oldTerminal: .suspendsThenNotFound])
        await registry.register(bridge, for: .iterm2)
        let activation = Task {
            try await TerminalActivation.activate(session: original, trigger: .hotkey, sessionManager: manager,
                                                  registry: registry)
        }
        await bridge.waitUntilActivationStarts(oldTerminal)
        await server.handleStatusForTesting(status(newTerminal, at: 1))
        await server.handleStatusForTesting(status(oldTerminal, at: 2))
        await bridge.completeActivation(oldTerminal)
        await #expect(throws: TerminalBridgeError.self) { try await activation.value }
        #expect(manager.sessions.map(\.scriptID) == [original.scriptID])
        await server.stop()
    }

    @Test func offFocusSelectionAndAnOpenRenameFollowTheSameRow() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        await server.handleStatusForTesting(status("other-terminal", at: 0, binding: "other", conversation: "other"))
        let original = try #require(manager.sessions.first { $0.id == "\(oldTerminal):%0" })
        let controller = SessionListController()
        controller.syncSelection(sessions: manager.listedSessions)
        controller.setSelection(toSessionID: original.id, syncColor: false, sessionManager: manager)

        await server.handleStatusForTesting(status("intermediate", at: 1))
        controller.syncSelection(sessions: manager.listedSessions,
                                 renderedSessions: manager.listedSessions.filter { $0.scriptID != original.scriptID })
        await server.handleStatusForTesting(status(newTerminal, at: 2))
        await server.handleStatusForTesting(status(oldTerminal, at: 3, binding: "occupant", conversation: "occupant"))
        manager.renameSession(terminalSessionID: original.id, customName: "New occupant")
        controller.syncSelection(sessions: manager.listedSessions)
        manager.renameSession(for: original, customName: "Relocated session")

        #expect(controller.selectedSessionID == "\(newTerminal):%0")
        #expect(manager.sessions.first { $0.scriptID == original.scriptID }?.customName == "Relocated session")
        #expect(manager.sessions.first { $0.id == original.id }?.customName == "New occupant")
        await server.stop()
    }

    @Test func olderStatusesCannotRollBackOrResurrectAMovedBinding() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0, phase: "working"))
        await server.handleStatusForTesting(status(newTerminal, at: 3))
        let moved = try #require(manager.sessions.first)

        await server.handleStatusForTesting(status(oldTerminal, at: 2, phase: "working"))
        await server.handleStatusForTesting(status(newTerminal, at: 1, phase: "permission"))
        await server.handleStatusForTesting(status(oldTerminal, at: 2, event: "SessionEnd", running: false))
        await server.handleStatusForTesting(status(nil, at: 2))
        #expect(manager.sessions.map(\.id) == ["\(newTerminal):%0"])
        #expect(manager.sessions.first?.scriptID == moved.scriptID)
        #expect(manager.sessions.first?.state == .idle)

        await server.handleStatusForTesting(status(oldTerminal, at: 4, event: "SessionEnd", running: false))
        await server.handleStatusForTesting(status(newTerminal, at: 3, phase: "working"))
        #expect(manager.sessions.isEmpty)

        await server.handleStatusForTesting(status(newTerminal, at: 5))
        #expect(manager.sessions.map(\.id) == ["\(newTerminal):%0"])
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "studio-binding", event: "SessionEnd", running: false,
            observedAt: "2026-09-04T12:00:06Z", sessionID: "conversation", terminalSessionID: nil,
            remoteHost: "niels@studio"
        ))
        #expect(manager.sessions.isEmpty)
        await server.stop()
    }

    @Test func separateBindingsOfTheSameConversationMoveAndEndIndependently() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        await server.handleStatusForTesting(status("other-terminal", at: 0, binding: "other"))
        let original = try #require(manager.sessions.first { $0.id == "\(oldTerminal):%0" })

        await server.handleStatusForTesting(status(newTerminal, at: 1))
        #expect(Set(manager.sessions.map(\.id)) == ["\(newTerminal):%0", "other-terminal:%0"])

        await server.handleStatusForTesting(status(nil, at: 2, binding: "other"))
        #expect(manager.sessions.map(\.scriptID) == [original.scriptID])
        await server.handleStatusForTesting(status(
            newTerminal,
            at: 3,
            binding: "other",
            event: "SessionEnd",
            running: false
        ))
        #expect(manager.sessions.map(\.id) == ["\(newTerminal):%0"])
        await server.stop()
    }

    @Test func previousBindingCannotMoveOrEndItsReplacement() async {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        await server.handleStatusForTesting(status(oldTerminal, at: 2, binding: "replacement", phase: "working"))

        await server.handleStatusForTesting(status(newTerminal, at: 1))
        #expect(Set(manager.sessions.map(\.id)) == ["\(oldTerminal):%0", "\(newTerminal):%0"])
        await server.handleStatusForTesting(status(oldTerminal, at: 1, phase: "permission"))
        await server.handleStatusForTesting(status(oldTerminal, at: 3, event: "SessionEnd", running: false))
        await server.handleStatusForTesting(status(nil, at: 4))

        #expect(manager.sessions.map(\.id) == ["\(oldTerminal):%0"])
        #expect(manager.sessions.first?.state == .working)
        #expect(manager.sessions.first?.currentHookBinding?.id == "replacement")
        await server.stop()
    }

    @Test func dismissingAReplacementDoesNotSuppressAnIndependentMovedBinding() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        await server.handleStatusForTesting(status(oldTerminal, at: 2, binding: "replacement"))
        let movedStatus = status(newTerminal, at: 3)
        await server.handleStatusForTesting(movedStatus)
        manager.dismissSession(sessionID: "\(oldTerminal):%0")
        let moved = try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(movedStatus.utf8))
        #expect(manager.isHiddenFromHydration(moved) == false)
        #expect(manager.sessions.map(\.id) == ["\(newTerminal):%0"])
        await server.stop()
    }

    @Test func detachRemembersTheBindingTimeAndAReattachRestoresDisposition() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.updateFocusedSession(terminalSessionID: "old-pane", focusTerminalType: .iterm2)
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        manager.renameSession(terminalSessionID: "\(oldTerminal):%0", customName: "Studio")
        manager.backburnerSession(terminalSessionID: "\(oldTerminal):%0")
        let disposition = try #require(manager.sessions.first?.disposition)

        await server.handleStatusForTesting(status(newTerminal, at: 1, binding: "occupant", conversation: "other"))
        await server.handleStatusForTesting(status(nil, at: 2))
        await server.handleStatusForTesting(status(oldTerminal, at: 1))
        #expect(manager.sessions.map(\.agentSessionID) == ["other"])

        await server.handleStatusForTesting(status(newTerminal, at: 3))
        #expect(manager.sessions.map(\.id) == ["\(newTerminal):%0"])
        #expect(manager.sessions.first?.customName == "Studio")
        #expect(manager.sessions.first?.disposition == disposition)
        #expect(manager.sessions.first?.liveHostPaneID == newTerminal)
        await server.stop()
    }

    @Test func anEndedBindingCannotBeCreatedByAnOlderEventEvenWithoutARow() async {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 2, event: "SessionEnd", running: false))
        await server.handleStatusForTesting(status(oldTerminal, at: 1))
        #expect(manager.sessions.isEmpty)

        manager.completeSessionReset()
        await server.handleStatusForTesting(status(newTerminal, at: 1))
        #expect(manager.sessions.map(\.id) == ["\(newTerminal):%0"])
        await server.stop()
    }

    @Test func aHydratedRowMovesOnTheFirstLiveStatus() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        let original = try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(status(oldTerminal, at: 0).utf8))
        await server.hydrate([original])
        let scriptID = try #require(manager.sessions.first?.scriptID)

        await server.handleStatusForTesting(status(newTerminal, at: 1))
        await server.hydrate([original])

        #expect(manager.sessions.map(\.id) == ["\(newTerminal):%0"])
        #expect(manager.sessions.first?.scriptID == scriptID)
        await server.stop()
    }

    @Test func aRejectedMoveStillRejectsEarlierLifecycleEvents() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0, phase: "working"))
        let original = try #require(manager.sessions.first)
        await server.handleStatusForTesting(status(newTerminal, at: 4, binding: "occupant", conversation: "other"))
        await server.handleStatusForTesting(status(newTerminal, at: 3))
        await server.handleStatusForTesting(status(oldTerminal, at: 2, running: false))
        await server.handleStatusForTesting(status(nil, at: 2))
        #expect(manager.sessions.first { $0.scriptID == original.scriptID }?.state == .working)

        await server.handleStatusForTesting(status(newTerminal, at: 5))
        #expect(manager.sessions.map(\.scriptID) == [original.scriptID])
        #expect(manager.sessions.first?.terminalSessionID == newTerminal)
        await server.stop()
    }

    @Test(arguments: [true, false])
    func aRejectedAddressIsNotAnAcceptedClaimOrAPaneBinding(replaceOriginal: Bool) async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.updateFocusedSession(terminalSessionID: "live-pane", focusTerminalType: .iterm2)
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        let original = try #require(manager.sessions.first)
        await server.handleStatusForTesting(status(newTerminal, at: 1, binding: "occupant", conversation: "other",
                                                   remoteHost: "other@host"))
        await server.handleStatusForTesting(status(newTerminal, at: 3))
        if replaceOriginal {
            await server.handleStatusForTesting(status(oldTerminal, at: 2, binding: "replacement",
                                                       conversation: "replacement", event: "SessionStart"))
            #expect(manager.sessions.first { $0.id == original.id }?.agentSessionID == "replacement")
        } else {
            await server.handleStatusForTesting(status(oldTerminal, at: 4))
            #expect(manager.sessions.first { $0.id == original.id }?.scriptID == original.scriptID)
        }
        #expect(manager.sessions.first { $0.id == original.id }?.liveHostPaneID == "live-pane")
        await server.stop()
    }

    @Test func aNewBindingWithoutHostMetadataStillOwnsItsRemoteAddress() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        await server.handleStatusForTesting(status(oldTerminal, at: 5, binding: "replacement", phase: "working",
                                                   remoteHost: nil))
        await server.handleStatusForTesting(status(oldTerminal, at: 3, phase: "permission"))
        let row = try #require(manager.sessions.first)
        #expect(row.remoteHost == "niels@studio")
        #expect(row.state == .working)
        #expect(row.currentHookBinding?.id == "replacement")
        await server.stop()
    }

    @Test func equalTimeHydrationCannotDisplaceALiveClaim() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0, phase: "working"))
        let original = try #require(manager.sessions.first)
        let snapshot = try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(status(
            oldTerminal, at: 0, binding: "snapshot"
        ).utf8))
        await server.hydrate([snapshot])
        await server.handleStatusForTesting(status(oldTerminal, at: 1, binding: "snapshot", running: false))
        #expect(manager.sessions.map(\.scriptID) == [original.scriptID])
        #expect(manager.sessions.first?.state == .working)
        #expect(manager.sessions.first?.currentHookBinding?.id == "studio-binding")
        await server.stop()
    }

    @Test func ignoredPermissionMovesTheRowAndPreservesRemoteMetadata() async throws {
        let restore = preserveDefaults(AppStorageKeys.codexIgnorePermissionEvents)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.codexIgnorePermissionEvents)
        let manager = TestFixtures.isolatedSessionManager()
        let notifications = NotificationRecorder()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { title, _ in notifications.record(title) })
        await server.handleStatusForTesting(status(oldTerminal, at: 0, phase: "working", agent: "codex"))
        let original = try #require(manager.sessions.first)
        await server.handleStatusForTesting(status(newTerminal, at: 1, event: "PermissionRequest", phase: "permission",
                                                   agent: "codex", remoteHost: nil, tmuxName: nil))
        await server.terminalDidClose(oldTerminal, terminalType: .iterm2)
        let moved = try #require(manager.sessions.first)
        #expect(moved.scriptID == original.scriptID)
        #expect(moved.state == .working)
        #expect(moved.remoteHost == original.remoteHost)
        #expect(moved.tmuxSessionName == "work")
        #expect(moved.liveHostPaneID == newTerminal)
        #expect(TerminalActivation.shouldRunLocalTmuxSelect(for: moved) == false)
        #expect(notifications.titles.isEmpty)
        await server.stop()
    }

    @Test func anITermAddressResemblingAnotherTerminalNamespaceStaysIndependent() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status("kitty:4", at: 0))
        let iterm = try #require(manager.sessions.first)
        await server.handleStatusForTesting(status(
            "4",
            at: 1,
            binding: "kitty",
            conversation: "kitty",
            terminalType: "kitty"
        ))
        #expect(Set(manager.sessions.map(\.id)) == ["iterm2:kitty:4:%0", "kitty:4:%0"])
        await server.terminalDidClose("4", terminalType: .kitty)
        #expect(manager.sessions.map(\.scriptID) == [iterm.scriptID])
        await server.stop()
    }

    @Test func matchingNumericAddressesInDifferentTerminalsStayIndependent() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { .kitty }
        manager.isTerminalAppActive = true
        let server = server(for: manager)
        await server.handleStatusForTesting(status("5", at: 0, terminalType: "kitty"))
        let original = try #require(manager.sessions.first)
        await server.handleStatusForTesting(status(
            "4",
            at: 2,
            binding: "other",
            conversation: "other",
            terminalType: "kitty"
        ))
        let occupant = try #require(manager.sessions.first { $0.agentSessionID == "other" })
        manager.updateFocusedSession(terminalSessionID: "4", focusTerminalType: .kitty)
        await server.handleStatusForTesting(status("4", at: 1, terminalType: "wezterm"))
        #expect(Set(manager.sessions.map(\.scriptID)) == [original.scriptID, occupant.scriptID])
        #expect(manager.focusedCommandSession?.scriptID == occupant.scriptID)
        let moved = try #require(manager.sessions.first { $0.scriptID == original.scriptID })
        #expect(moved.terminalType == .wezterm)
        #expect(moved.terminalSessionID == "4")
        await server.terminalDidClose("4", terminalType: .kitty)
        #expect(manager.sessions.map(\.scriptID) == [original.scriptID])
        await server.stop()
    }

    @Test func hidingAHostBoundRowSurvivesAddressNormalization() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.isTerminalAppActive = true
        manager.updateFocusedSession(terminalSessionID: "new-pane", focusTerminalType: .iterm2)
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        let original = try #require(manager.sessions.first)
        manager.setSessionHidden(sessionID: original.id, isHidden: true)
        await server.handleStatusForTesting(status(newTerminal, at: 1))
        #expect(manager.listedSessions.isEmpty)
        manager.updateFocusedSession(terminalSessionID: "elsewhere", focusTerminalType: .iterm2)
        manager.updateFocusedSession(terminalSessionID: "new-pane", focusTerminalType: .iterm2)
        #expect(manager.listedSessions.map(\.scriptID) == [original.scriptID])
        await server.stop()
    }

    @Test(arguments: [true, false])
    func cycleUndoUsesTheLogicalRowsAfterAMove(movingOrigin: Bool) async throws {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode, AppStorageKeys.autoAdvanceOnBusy)
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        await server.handleStatusForTesting(status("other-terminal", at: 1, binding: "other", conversation: "other"))
        let origin = try #require(manager.sessions.first { $0.agentSessionID == "conversation" })
        manager.testSetFocusedSessionID(origin.id)
        let now = Date()
        let target = try #require(manager.cycleForward(now: now))
        #expect(target.agentSessionID == "other")
        manager.revealCycledSessionInMonitor(target)
        let reveal = try #require(manager.monitorReveal)
        manager.testUpdateSessionState(sessionID: origin.id, state: .working, allowsAutomation: false)
        if movingOrigin {
            await server.handleStatusForTesting(status(newTerminal, at: 2, phase: "working"))
            await server.handleStatusForTesting(status(
                oldTerminal,
                at: 3,
                binding: "replacement",
                conversation: "replacement"
            ))
        } else {
            await server.handleStatusForTesting(status(newTerminal, at: 2, binding: "other", conversation: "other"))
        }
        #expect(manager.monitorReveal == reveal)
        #expect(manager.session(for: reveal)?.scriptID == target.scriptID)
        let step = try #require(manager.cycleBackUndoStep(now: now + 1))
        #expect(step.origin.scriptID == origin.scriptID)
        #expect(step.source.scriptID == target.scriptID)
        await server.stop()
    }

    @Test func relocatingAnUnfocusedRowDoesNotRepeatTheFocusReveal() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.isTerminalAppActive = true
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        await server.handleStatusForTesting(status("other-terminal", at: 0, binding: "other", conversation: "other"))
        manager.updateFocusedSession(terminalSessionID: "other-terminal", focusTerminalType: .iterm2)
        let reveal = try #require(manager.monitorReveal)
        await server.handleStatusForTesting(status(newTerminal, at: 1))
        #expect(manager.monitorReveal == reveal)
        #expect(manager.session(for: reveal)?.terminalSessionID == "other-terminal")
        await server.stop()
    }

    @Test func displacingTheCycleOriginCannotRedirectUndoToItsNewOccupant() async throws {
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode, AppStorageKeys.autoAdvanceOnBusy)
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(newTerminal, at: 0, binding: "origin", conversation: "origin"))
        await server.handleStatusForTesting(status("other-terminal", at: 0, binding: "target", conversation: "target"))
        await server.handleStatusForTesting(status(oldTerminal, at: 0))
        let origin = try #require(manager.sessions.first { $0.agentSessionID == "origin" })
        manager.testSetFocusedSessionID(origin.id)
        let now = Date()
        #expect(manager.cycleForward(now: now)?.agentSessionID == "target")
        await server.handleStatusForTesting(status(newTerminal, at: 1))
        #expect(manager.cycleBackUndoStep(now: now + 1) == nil)
        #expect(manager.sessions.first { $0.id == origin.id }?.agentSessionID == "conversation")
        await server.stop()
    }

    @Test func pruningRetainsActiveAndRecentlyEndedBindings() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 3))
        let active = try #require(manager.sessions.first)
        await server.handleStatusForTesting(status(nil, at: 3, binding: "oldest", running: false))
        for index in 0 ..< 4096 {
            let ended = try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(status(
                nil, at: 3, binding: "ended-\(index)", running: false
            ).utf8))
            #expect(manager.recordHookObservation(ended, source: .live))
        }
        await server.handleStatusForTesting(status(newTerminal, at: 1))
        await server.handleStatusForTesting(status("recent", at: 1, binding: "ended-4095"))
        await server.handleStatusForTesting(status("oldest", at: 1, binding: "oldest"))
        #expect(manager.sessions.first { $0.scriptID == active.scriptID }?.terminalSessionID == oldTerminal)
        #expect(Set(manager.sessions.map(\.terminalSessionID)) == [oldTerminal, "oldest"])
        await server.stop()
    }

    @Test func anEmptyBindingIDKeepsIndependentTerminalRows() async {
        let manager = TestFixtures.isolatedSessionManager()
        let server = server(for: manager)
        await server.handleStatusForTesting(status(oldTerminal, at: 0, binding: ""))
        await server.handleStatusForTesting(status(newTerminal, at: 1, binding: ""))

        #expect(Set(manager.sessions.map(\.id)) == ["\(oldTerminal):%0", "\(newTerminal):%0"])
        await server.stop()
    }

    private actor SelectiveITerm2InfoBridge: TerminalBridge {
        let liveSessionIDs: Set<String>
        init(liveSessionIDs: Set<String>) { self.liveSessionIDs = liveSessionIDs }
        func start() async throws {}
        func stop() async {}
        func activate(sessionID _: String) async throws {}
        func highlight(sessionID _: String, tabConfig _: HighlightConfig?,
                       paneConfig _: HighlightConfig?) async throws {}
        func getSessionInfo(sessionID: String) async throws -> TerminalSessionInfo? {
            guard liveSessionIDs.contains(sessionID) else { return nil }
            return TerminalSessionInfo(
                id: sessionID,
                tabName: "Studio",
                windowName: "Main",
                tabIndex: 0,
                paneIndex: 0,
                paneCount: 1,
                isActive: false
            )
        }
    }

    @Test func remoteITerm2TmuxBindsToVerifiedLivePaneAndFallsBackWhenStale() async throws {
        let manager = TestFixtures.isolatedSessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.updateFocusedSession(terminalSessionID: "ANTIGRAVITY-PANE", focusTerminalType: .iterm2)

        let liveTerminal = "w0t7p2:LIVE-STUDIO-PANE"
        let staleTerminal = "w4t1p0:STALE-STUDIO-PANE"
        let registry = TerminalBridgeRegistry()
        await registry.register(SelectiveITerm2InfoBridge(liveSessionIDs: [liveTerminal]), for: .iterm2)
        let server = HookServer(
            sessionManager: manager,
            terminalBridgeRegistry: registry,
            notificationSink: { _, _ in }
        )
        await server.iterm2DaemonDidBecomeReady()

        await server.handleStatusForTesting(status(liveTerminal, at: 0, binding: "live-b", conversation: "live-c"))
        await server.handleStatusForTesting(status(staleTerminal, at: 0, binding: "stale-b", conversation: "stale-c"))
        await server.waitForTerminalRefreshes()

        let liveRow = try #require(manager.sessions.first { $0.terminalSessionID == liveTerminal })
        let staleRow = try #require(manager.sessions.first { $0.terminalSessionID == staleTerminal })
        #expect(liveRow.liveHostPaneID == liveTerminal)
        #expect(staleRow.liveHostPaneID == "ANTIGRAVITY-PANE")

        await server.handleStatusForTesting(status(
            liveTerminal,
            at: 1,
            binding: "live-b",
            conversation: "live-c",
            event: "UserPromptSubmit",
            phase: "working"
        ))
        #expect(manager.sessions.first { $0.terminalSessionID == liveTerminal }?.liveHostPaneID == liveTerminal)
        await server.stop()
    }
}

@Suite("HookServer — payload logging")
struct HookServerPayloadLoggingTests {
    @MainActor
    private func makeIsolatedLogManager(function: String = #function) -> (LogManager, URL, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("juggler-hooklog-\(UUID().uuidString)")
        let fileURL = dir.appendingPathComponent("juggler.log")
        let defaults = TestDefaults.fresh(function: function)
        return (LogManager(fileURL: fileURL, defaults: defaults), dir, fileURL)
    }

    @MainActor
    @Test func processRequest_logsRawHookPayloadOnlyWhenDebugLoggingEnabled() async {
        let (logManager, dir, _) = makeIsolatedLogManager()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(
            sessionManager: manager,
            terminalBridgeRegistry: TerminalBridgeRegistry(),
            logManager: logManager,
            notificationSink: { _, _ in }
        )
        let body = #"{"agent":"antigravity","event":"Stop","hookInput":{"session_id":"c1","fully_idle":false},"terminal":{"sessionId":"w0t0p0:AG1","cwd":"/tmp"}}"#
        let request = HTTPRequest(method: "POST", path: "/hook", body: body)

        logManager.verboseLogging = false
        logManager.fileLoggingEnabled = false
        let offResponse = await server.processRequest(request)
        #expect(offResponse.status == 200)
        #expect(!logManager.entries.contains { $0.message.contains("Raw hook payload:") })

        logManager.verboseLogging = true
        let onResponse = await server.processRequest(request)
        #expect(onResponse.status == 200)
        #expect(logManager.entries.contains {
            $0.category == .hooks && $0.message.contains("Raw hook payload:")
                && $0.message.contains("\"fully_idle\":false")
        })
        await server.stop()
    }

    @MainActor
    @Test func processRequest_logsStatusAndKittyPayloadsToFileWithoutVerbose() async throws {
        let (logManager, dir, fileURL) = makeIsolatedLogManager()
        defer { try? FileManager.default.removeItem(at: dir) }
        logManager.verboseLogging = false
        logManager.fileLoggingEnabled = true

        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(
            sessionManager: manager,
            terminalBridgeRegistry: TerminalBridgeRegistry(),
            logManager: logManager,
            notificationSink: { _, _ in }
        )
        let statusBody = TestFixtures.statusJSON(bindingId: "b-log", terminalSessionID: "w0t0p0:S1")
        let statusResponse = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: statusBody))
        #expect(statusResponse.status == 200)

        let kittyBody = #"{"event":"focus_changed","window_id":"42"}"#
        let kittyResponse = await server.processRequest(
            HTTPRequest(method: "POST", path: "/kitty-event", body: kittyBody)
        )
        #expect(kittyResponse.status == 200)

        await logManager.flushFileLog()
        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(contents.contains("[DEBUG] [hooks] Raw status payload:"))
        #expect(contents.contains("b-log"))
        #expect(contents.contains("[DEBUG] [kitty] Raw kitty-event payload:"))
        #expect(contents.contains("focus_changed"))
        await server.stop()
    }

    @MainActor
    @Test func processRequest_truncatesOversizedRawPayloadWithEllipsis() async throws {
        let (logManager, dir, _) = makeIsolatedLogManager()
        defer { try? FileManager.default.removeItem(at: dir) }
        logManager.verboseLogging = true

        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(
            sessionManager: manager,
            terminalBridgeRegistry: TerminalBridgeRegistry(),
            logManager: logManager,
            notificationSink: { _, _ in }
        )
        let padding = String(repeating: "x", count: 5000)
        let body = #"{"agent":"antigravity","event":"Stop","hookInput":{"session_id":"\#(padding)"},"terminal":{"sessionId":"w0t0p0:AG2","cwd":"/tmp"}}"#
        let response = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))
        #expect(response.status == 200)

        let entry = try #require(logManager.entries.first { $0.message.contains("Raw hook payload:") })
        #expect(entry.message.hasSuffix("…"))
        await server.stop()
    }
}

@Suite("HookServer — notifications", .serialized)
struct HookServerNotificationTests {
    @MainActor
    private let recorder = NotificationRecorder()

    @MainActor private func makeServer() -> HookServer {
        let recorder = recorder
        return HookServer(sessionManager: SessionManager(), notificationSink: { title, _ in
            recorder.record(title)
        })
    }

    private func status(agent: String = "claude", event: String, phase: String, activity: String? = nil) -> String {
        TestFixtures.statusJSON(agent: agent, event: event, phase: phase, terminalSessionID: "s1", activity: activity)
    }

    @Test @MainActor func repeatedPermissionStatusesNotifyOnce() async {
        let server = makeServer()
        await server.handleStatusForTesting(status(event: "UserPromptSubmit", phase: "working"))
        await server.handleStatusForTesting(status(event: "PermissionRequest", phase: "permission"))
        await server.handleStatusForTesting(status(event: "PermissionRequest", phase: "permission"))

        #expect(recorder.titles == ["Permission Required"])
    }

    @Test @MainActor func childActivityWhileInPermissionDoesNotNotifyAgain() async {
        let server = makeServer()
        await server.handleStatusForTesting(status(agent: "droid", event: "UserPromptSubmit", phase: "working"))
        await server.handleStatusForTesting(status(agent: "droid", event: "PermissionRequest", phase: "permission"))
        await server.handleStatusForTesting(status(
            agent: "droid",
            event: "child:PreToolUse",
            phase: "permission",
            activity: "{\"tool\":\"Bash\",\"subagents\":1}"
        ))

        #expect(recorder.titles == ["Permission Required"])
    }

    @Test @MainActor func idleThenPermissionNotifiesEachTransition() async {
        let server = makeServer()
        await server.handleStatusForTesting(status(event: "UserPromptSubmit", phase: "working"))
        await server.handleStatusForTesting(status(event: "Stop", phase: "idle"))
        await server.handleStatusForTesting(status(event: "PermissionRequest", phase: "permission"))

        #expect(recorder.titles == ["Session Idle", "Permission Required"])
    }
}
