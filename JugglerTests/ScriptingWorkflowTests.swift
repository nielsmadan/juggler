import Foundation
@testable import Juggler
import Testing

@Suite(.serialized)
@MainActor
struct ScriptingWorkflowTests {
    @Test func reactivateAllThenArrangeTheFreshSnapshot() async throws {
        let working = makeSession("working", state: .working)
        let shelved = makeSession("shelved", state: .backburner)
        let idle = makeSession("idle")
        try await withServer(sessions: [working, shelved, idle], mode: .fair) { socket in
            let restored = try await Self.request(socket, method: "POST", route: "reactivate", body: #"{"all":true}"#)
            #expect(restored.sessions.filter { $0.state == "idle" }.map(\.id).sorted() == [
                shelved.scriptID, idle.scriptID
            ].sorted())
            #expect(restored.sessions.filter { $0.state == "working" }.map(\.id) == [working.scriptID])

            let fresh = try await Self.request(socket)
            let ids = try ["working", "idle", "shelved"].map { name in
                try #require(fresh.sessions.first { $0.terminalSessionID == name }).id
            }
            let order = try Self.selection(ids)
            let arranged = try await Self.request(socket, method: "PUT", route: "order", body: order)
            #expect(arranged.mode == "fair")
            #expect(arranged.sessions.map(\.id) == [idle.scriptID, shelved.scriptID, working.scriptID])
            let current = try await Self.request(socket)
            #expect(current.sessions.map(\.id) == arranged.sessions.map(\.id))
            #expect(current.sessions.map(\.state) == ["idle", "idle", "working"])
        }
    }

    @Test func backburnerAllSessionsSelectedByAgent() async throws {
        let claude = makeSession("claude")
        var hiddenClaude = makeSession("hidden-claude", state: .working)
        hiddenClaude.disposition.isHidden = true
        let codex = makeSession("codex", state: .working, agent: "codex")
        try await withServer(sessions: [claude, codex, hiddenClaude], mode: .fair) { socket in
            let initial = try await Self.request(socket)
            let selected = initial.sessions.filter { $0.agent == "claude-code" }.map(\.id)
            #expect(Set(selected) == [claude.scriptID, hiddenClaude.scriptID])
            let body = try Self.selection(selected)
            let result = try await Self.request(socket, method: "POST", route: "backburner", body: body)
            #expect(Set(result.sessions.filter { $0.state == "backburner" }.map(\.id)) == Set(selected))
            #expect(result.sessions.filter { $0.state == "working" }.map(\.id) == [codex.scriptID])
            #expect(result.sessions.filter(\.isHidden).map(\.id) == [hiddenClaude.scriptID])
            let current = try await Self.request(socket)
            #expect(current.sessions.map(\.id) == result.sessions.map(\.id))
            #expect(current.sessions.map(\.state) == result.sessions.map(\.state))
        }
    }

    private func withServer(
        sessions: [Session], mode: QueueOrderMode, run: (URL) async throws -> Void
    ) async throws {
        let restore = overrideQueueOrderMode(mode)
        defer { restore() }
        try await ScriptingTestFixture.withServer(sessions: sessions) { _, socket in
            try await run(socket)
        }
    }

    private static func selection(_ ids: [UUID]) throws -> String {
        let data = try JSONEncoder().encode(["ids": ids])
        return try #require(String(bytes: data, encoding: .utf8))
    }

    private nonisolated static func request(
        _ socket: URL, method: String = "GET", route: String? = nil, body: String? = nil
    ) async throws -> ScriptingTestFixture.Snapshot {
        let response = try await ScriptingTestFixture.curl(socket, route: route, method: method, body: body)
        try #require(response.status == 200, "\(String(bytes: response.body, encoding: .utf8) ?? "")")
        return try response.snapshot()
    }
}
