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
            let restored = try await Self.request(
                socket, method: "PATCH", body: #"{"all":true,"backburnered":false}"#
            )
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
            let body = try Self.patchSelection(selected, fields: #""backburnered":true"#)
            let result = try await Self.request(socket, method: "PATCH", body: body)
            #expect(Set(result.sessions.filter { $0.state == "backburner" }.map(\.id)) == Set(selected))
            #expect(result.sessions.filter { $0.state == "working" }.map(\.id) == [codex.scriptID])
            #expect(result.sessions.filter(\.isHidden).map(\.id) == [hiddenClaude.scriptID])
            let current = try await Self.request(socket)
            #expect(current.sessions.map(\.id) == result.sessions.map(\.id))
            #expect(current.sessions.map(\.state) == result.sessions.map(\.state))
        }
    }

    @Test func manageMetadataSendToBackDismissAndControlsOverSocket() async throws {
        let restoreControls = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions,
            AppStorageKeys.autoAdvanceOnBusy,
            AppStorageKeys.autoRestartOnIdle,
            AppStorageKeys.beaconEnabled
        )
        defer { restoreControls() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.prioritizePermissionSessions)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoRestartOnIdle)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.beaconEnabled)

        let first = makeSession("first")
        let second = makeSession("second", state: .permission)
        try await ScriptingTestFixture.withServer(sessions: [first, second]) { _, socket in
            let metaBody = #"{"customName":"🚀 API: v1, {ok}","note":"line1\nline2 \"quoted\"","isHidden":true}"#
            let renamed = try await Self.request(
                socket, method: "PATCH", route: first.scriptID.uuidString, body: metaBody
            )
            let row = try #require(renamed.sessions.first { $0.id == first.scriptID })
            #expect(row.customName == "🚀 API: v1, {ok}")
            #expect(row.displayName == "🚀 API: v1, {ok}")
            #expect(row.note == #"line1 line2 "quoted""#)
            #expect(row.isHidden)
            #expect(!row.isFocused)

            let cleared = try await Self.request(
                socket, method: "PATCH", route: first.scriptID.uuidString,
                body: #"{"customName":null,"note":"","isHidden":false}"#
            )
            let clearedRow = try #require(cleared.sessions.first { $0.id == first.scriptID })
            #expect(clearedRow.customName == nil)
            #expect(clearedRow.note == nil)
            #expect(!clearedRow.isHidden)

            let controlsPatch = try await ScriptingTestFixture.curl(
                socket, path: "/v1/controls", method: "PATCH", body: #"{"permissionFirst":true,"showsHidden":true}"#
            )
            #expect(controlsPatch.status == 200)
            #expect(try controlsPatch.controls() == ScriptingTestFixture.Controls(
                mode: "fair",
                permissionFirst: true,
                autoNext: false,
                autoRestart: false,
                beacon: true,
                showsHidden: true
            ))

            let controlsRead = try await ScriptingTestFixture.curl(socket, path: "/v1/controls", method: "GET")
            #expect(controlsRead.status == 200)
            #expect(try controlsRead.controls() == controlsPatch.controls())

            let afterPermissionFirst = try await Self.request(socket)
            #expect(afterPermissionFirst.sessions.map(\.id) == [second.scriptID, first.scriptID])

            let third = try await Self.request(
                socket, method: "PATCH", route: second.scriptID.uuidString, body: #"{"isPrioritized":false}"#
            )
            #expect(third.sessions.map(\.id) == [second.scriptID, first.scriptID])
            let disablePermFirst = try await ScriptingTestFixture.curl(
                socket, path: "/v1/controls", method: "PATCH", body: #"{"permissionFirst":false}"#
            )
            #expect(disablePermFirst.status == 200)
            let sentBack = try await Self.request(
                socket, method: "POST", route: "\(second.scriptID.uuidString)/send-to-back"
            )
            #expect(sentBack.sessions.map(\.id) == [first.scriptID, second.scriptID])

            let afterDelete = try await Self.request(socket, method: "DELETE", route: first.scriptID.uuidString)
            #expect(afterDelete.sessions.map(\.id) == [second.scriptID])

            let afterDismissBatch = try await Self.request(
                socket, method: "POST", route: "dismiss", body: Self.selection([second.scriptID])
            )
            #expect(afterDismissBatch.sessions.isEmpty)

            let staleSendBack = try await ScriptingTestFixture.curl(
                socket, route: "\(UUID().uuidString)/send-to-back", method: "POST"
            )
            #expect(staleSendBack.status == 409)
            #expect(try staleSendBack.error() == "stale_sessions")

            let legacyRoute = try await ScriptingTestFixture.curl(
                socket, route: "backburner", method: "POST", body: #"{"all":true}"#
            )
            #expect(legacyRoute.status == 404)
            #expect(try legacyRoute.error() == "not_found")
        }
    }

    @Test func snoozeSetReplaceAndClearThroughBothPatchRoutes() async throws {
        let waiting = makeSession("waiting", state: .permission)
        let busy = makeSession("busy", state: .working)
        try await withServer(sessions: [waiting, busy], mode: .fair) { socket in
            let deadline = ScriptTimestamp.format(Date() + 3600)
            let set = try await Self.request(
                socket, method: "PATCH", body: #"{"all":true,"snoozedUntil":"\#(deadline)"}"#
            )
            #expect(set.sessions.map(\.snoozedUntil) == [deadline, deadline])
            #expect(set.sessions.first { $0.id == waiting.scriptID }?.state == "backburner")
            #expect(set.sessions.first { $0.id == busy.scriptID }?.state == "working")
            let replacement = ScriptTimestamp.format(Date() + 7200)
            let changed = try await Self.request(
                socket, method: "PATCH", route: waiting.scriptID.uuidString,
                body: #"{"snoozedUntil":"\#(replacement)","note":"later"}"#
            )
            #expect(changed.sessions.first { $0.id == waiting.scriptID }?.snoozedUntil == replacement)
            #expect(changed.sessions.first { $0.id == waiting.scriptID }?.note == "later")
            #expect(changed.sessions.first { $0.id == busy.scriptID }?.snoozedUntil == deadline)
            let metadata = try await Self.request(
                socket, method: "PATCH", route: busy.scriptID.uuidString, body: #"{"customName":"building"}"#
            )
            #expect(metadata.sessions.first { $0.id == busy.scriptID }?.customName == "building")
            #expect(metadata.sessions.first { $0.id == busy.scriptID }?.snoozedUntil == deadline)
            #expect(metadata.sessions.first { $0.id == waiting.scriptID }?.snoozedUntil == replacement)
            let invalid = try await ScriptingTestFixture.curl(
                socket, route: waiting.scriptID.uuidString, method: "PATCH",
                body: #"{"snoozedUntil":"2000-01-01T00:00:00Z","isHidden":true}"#
            )
            #expect(invalid.status == 400)
            let afterInvalid = try await Self.request(socket)
            #expect(afterInvalid.sessions.first { $0.id == waiting.scriptID }?.snoozedUntil == replacement)
            #expect(afterInvalid.sessions.first { $0.id == waiting.scriptID }?.isHidden == false)
            let cleared = try await Self.request(
                socket, method: "PATCH", body: #"{"all":true,"snoozedUntil":null}"#
            )
            #expect(cleared.sessions.first { $0.id == waiting.scriptID }?.state == "permission")
            #expect(cleared.sessions.first { $0.id == busy.scriptID }?.state == "working")
            #expect(cleared.sessions.allSatisfy { $0.snoozedUntil == nil })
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

    private static func patchSelection(_ ids: [UUID], fields: String) throws -> String {
        let idList = ids.map { "\"\($0.uuidString)\"" }.joined(separator: ",")
        return #"{"ids":[\#(idList)],\#(fields)}"#
    }

    private nonisolated static func request(
        _ socket: URL, method: String = "GET", route: String? = nil, body: String? = nil
    ) async throws -> ScriptingTestFixture.Snapshot {
        let response = try await ScriptingTestFixture.curl(socket, route: route, method: method, body: body)
        try #require(response.status == 200, "\(String(bytes: response.body, encoding: .utf8) ?? "")")
        return try response.snapshot()
    }
}
