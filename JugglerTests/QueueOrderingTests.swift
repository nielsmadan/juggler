import Foundation
@testable import Juggler
import Testing

@Suite(.serialized)
@MainActor
struct QueueOrderingTests {
    private func status(
        _ id: String,
        phase: String,
        event: String,
        observedAt: String = "2026-09-04T12:00:00Z"
    ) -> String {
        TestFixtures.statusJSON(
            bindingId: "\(id)-binding",
            agent: "codex",
            event: event,
            phase: phase,
            observedAt: observedAt,
            sessionID: id,
            terminalSessionID: id
        )
    }

    private func decode(_ body: String) throws -> HooklinesinkerStatus {
        try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(body.utf8))
    }

    private func preserveModes(_ mode: QueueOrderMode, prioritizePermission: Bool) throws -> () -> Void {
        let restore = try preservePersistentDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        UserDefaults.standard.set(mode.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(prioritizePermission, forKey: AppStorageKeys.prioritizePermissionSessions)
        return restore
    }

    @discardableResult
    private func add(
        _ manager: SessionManager, _ id: String, state: SessionState, event: String,
        agent: String = "claude-code"
    ) throws -> Bool {
        try #require(manager.addOrUpdateSession(
            agentSessionID: id, terminalSessionID: id, agent: agent, projectPath: "/test/\(id)",
            state: state, event: event, source: .live
        ))
        return true
    }

    @Test func fairHydrationSeparatesWaitingBusyAndBackburner() async throws {
        let restore = try preserveModes(.fair, prioritizePermission: false)
        defer { restore() }
        let defaults = TestDefaults.fresh()
        let seeded = TestFixtures.isolatedSessionManager(
            dispositionStore: SessionDispositionStore(defaults: defaults)
        )
        await HookServer(sessionManager: seeded, notificationSink: { _, _ in })
            .handleStatusForTesting(status("bb", phase: "idle", event: "Stop"))
        seeded.backburnerSession(terminalSessionID: "bb", now: TestFixtures.date("2026-09-04T12:00:30Z"))

        let manager = TestFixtures.isolatedSessionManager(
            dispositionStore: SessionDispositionStore(defaults: defaults)
        )
        let server = HookServer(sessionManager: manager, notificationSink: { _, _ in })
        let statuses = try [
            decode(status("bb", phase: "idle", event: "Stop", observedAt: "2026-09-04T12:00:31Z")),
            decode(status("w1", phase: "working", event: "UserPromptSubmit", observedAt: "2026-09-04T12:00:32Z")),
            decode(status("i1", phase: "idle", event: "Stop", observedAt: "2026-09-04T12:00:33Z")),
            decode(status("i2", phase: "idle", event: "Stop", observedAt: "2026-09-04T12:00:34Z")),
            decode(status("i3", phase: "idle", event: "Stop", observedAt: "2026-09-04T12:00:35Z"))
        ]
        await server.hydrate(statuses)

        #expect(manager.sessions.map(\.id) == ["i1", "i2", "i3", "w1", "bb"])

        try add(manager, "i1", state: .working, event: "UserPromptSubmit", agent: "codex")
        try add(manager, "i1", state: .idle, event: "Stop", agent: "codex")
        #expect(manager.cyclableSessions.map(\.id) == ["i2", "i3", "i1"])

        try add(manager, "w1", state: .idle, event: "Stop", agent: "codex")
        #expect(manager.cyclableSessions.map(\.id) == ["i2", "i3", "i1", "w1"])

        try add(manager, "i2", state: .working, event: "UserPromptSubmit", agent: "codex")
        try add(manager, "i2", state: .idle, event: "Stop", agent: "codex")
        #expect(manager.cyclableSessions.map(\.id) == ["i3", "i1", "w1", "i2"])
    }

    @Test func fairLiveArrivalsLandInTheirOwnSections() throws {
        let restore = try preserveModes(.fair, prioritizePermission: false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()

        try add(manager, "i1", state: .idle, event: "SessionStart")
        try add(manager, "w1", state: .working, event: "UserPromptSubmit")
        try add(manager, "bb", state: .backburner, event: "SessionStart")
        try add(manager, "i2", state: .idle, event: "SessionStart")
        try add(manager, "p1", state: .permission, event: "Notification")
        try add(manager, "w2", state: .working, event: "UserPromptSubmit")

        #expect(manager.sessions.map(\.id) == ["i1", "i2", "p1", "w1", "w2", "bb"])

        try add(manager, "w1", state: .idle, event: "Stop")
        #expect(manager.cyclableSessions.map(\.id) == ["i1", "i2", "p1", "w1"])
    }

    @Test func fairWorkingToIdleAppendsAfterAllIdleSessionsOnInterleavedArray() throws {
        let restore = try preserveModes(.fair, prioritizePermission: false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        manager.testSetSessions([
            makeSession("bb", state: .backburner),
            makeSession("i1"),
            makeSession("w1", state: .working),
            makeSession("i2")
        ])

        manager.updateSessionState(terminalSessionID: "w1", state: .idle)

        #expect(manager.cyclableSessions.map(\.id) == ["i1", "i2", "w1"])
    }

    @Test func prioNewSessionPlacementWithoutPermissionPriority() throws {
        let restore = try preserveModes(.prio, prioritizePermission: false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()

        try add(manager, "w1", state: .working, event: "UserPromptSubmit")
        try add(manager, "bb", state: .backburner, event: "SessionStart")
        try add(manager, "i1", state: .idle, event: "SessionStart")
        try add(manager, "i2", state: .idle, event: "SessionStart")
        try add(manager, "p1", state: .permission, event: "Notification")

        #expect(manager.sessions.map(\.id) == ["p1", "i2", "i1", "w1", "bb"])
    }

    @Test func prioNewSessionPlacementWithPermissionPriority() throws {
        let restore = try preserveModes(.prio, prioritizePermission: true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()

        try add(manager, "w1", state: .working, event: "UserPromptSubmit")
        try add(manager, "i1", state: .idle, event: "SessionStart")
        try add(manager, "p1", state: .permission, event: "Notification")
        try add(manager, "i2", state: .idle, event: "SessionStart")
        try add(manager, "p2", state: .permission, event: "Notification")

        #expect(manager.sessions.map(\.id) == ["p2", "p1", "i2", "i1", "w1"])
    }

    @Test(arguments: [QueueOrderMode.static, .grouped])
    func staticAndGroupedModesPreserveArrivalOrder(mode: QueueOrderMode) throws {
        let restore = try preserveModes(mode, prioritizePermission: false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()

        try add(manager, "bb", state: .backburner, event: "SessionStart")
        try add(manager, "w1", state: .working, event: "UserPromptSubmit")
        try add(manager, "i1", state: .idle, event: "SessionStart")

        #expect(manager.sessions.map(\.id) == ["bb", "w1", "i1"])
    }
}
