import AppKit
@testable import Juggler
import Synchronization
import Testing
import UserNotifications

private final nonisolated class TimerCancellation: Sendable {
    let cancelled = Mutex(false)
}

@MainActor
private final class FakeSnoozeClock {
    struct Timer {
        let delay: TimeInterval
        let callback: SnoozeDeadlineScheduler.Callback
        let cancellation: TimerCancellation

        var isCancelled: Bool { cancellation.cancelled.withLock { $0 } }
    }

    let start = TestFixtures.date("2026-09-04T12:00:00Z")
    var now: Date
    var advancePerRead: TimeInterval = 0
    let clockChanges = NotificationCenter()
    let wakes = NotificationCenter()
    private(set) var timers: [Timer] = []

    init() { now = start }

    var activeDelays: [TimeInterval] {
        timers.filter { !$0.isCancelled }.map(\.delay)
    }

    func scheduler() -> SnoozeDeadlineScheduler {
        SnoozeDeadlineScheduler(now: readTime, schedule: schedule,
                                clockCenter: clockChanges, wakeCenter: wakes)
    }

    private func readTime() -> Date {
        let captured = now
        now += advancePerRead
        return captured
    }

    private func schedule(delay: TimeInterval, callback: @escaping SnoozeDeadlineScheduler.Callback)
        -> SnoozeDeadlineScheduler.Cancellation {
        let cancellation = TimerCancellation()
        timers.append(Timer(delay: delay, callback: callback, cancellation: cancellation))
        return { cancellation.cancelled.withLock { $0 = true } }
    }

    func fire(_ index: Int) { timers[index].callback() }

    func firePending() throws {
        let timer = try #require(timers.last(where: { !$0.isCancelled }))
        timer.callback()
    }

    func changeClock(to offset: TimeInterval) {
        now = start + offset
        clockChanges.post(name: .NSSystemClockDidChange, object: nil)
    }

    func wake(at offset: TimeInterval) {
        now = start + offset
        wakes.post(name: NSWorkspace.didWakeNotification, object: nil)
    }
}

@MainActor
private final class SnoozeSchedulingFixture {
    let clock = FakeSnoozeClock()
    let manager: SessionManager
    let delivery = NotificationDeliveryRecorder()
    let notifications: NotificationManager
    let server: HookServer

    init(
        store: SessionDispositionStore = SessionDispositionStore(), ready: Bool = true,
        willProcessQueuedAction: (@Sendable () async -> Void)? = nil,
        loadRunningSessions: (@Sendable () async throws -> HooklinesinkerSessions)? = nil
    ) {
        manager = TestFixtures.isolatedSessionManager(dispositionStore: store)
        let registry = TerminalBridgeRegistry()
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        notifications = NotificationManager(sessionManager: manager, activator: activator, sendRequest: delivery.send)
        server = HookServer(
            sessionManager: manager,
            terminalBridgeRegistry: registry,
            willProcessQueuedAction: willProcessQueuedAction,
            loadRunningSessions: loadRunningSessions,
            notificationManager: notifications
        )
        manager.startSnoozeScheduling(scheduler: clock.scheduler(), notificationManager: notifications)
        if ready { manager.finishSnoozeStartup() }
    }

    func row(_ pane: String) throws -> Session {
        try #require(manager.sessions.first { $0.id == pane })
    }

    func receive(_ pane: String, conversation: String? = nil, state: SessionState = .idle,
                 event: String? = nil) {
        let identity = conversation ?? pane
        manager.addOrUpdateSession(
            agentSessionID: identity, terminalSessionID: pane, agent: "codex", projectPath: "/test/\(pane)",
            state: state, event: event, bindingID: identity.isEmpty ? nil : pane,
            detailsChange: .replace(SessionDetails(observedAt: clock.now)), now: clock.now
        )
    }

    func snooze(_ pane: String, until offset: TimeInterval) throws {
        #expect(try manager.setSessionSnooze(for: row(pane), until: clock.start + offset, now: clock.now))
    }

    func status(_ pane: String, conversation: String? = nil, phase: SessionState = .idle,
                event: String = "Stop", bindingID: String? = nil, turns: Int? = nil) throws -> HooklinesinkerStatus {
        let json = TestFixtures.statusJSON(
            bindingId: bindingID ?? pane, agent: "codex", event: event,
            phase: phase.rawValue, observedAt: clock.now.formatted(.iso8601),
            sessionID: conversation ?? pane, cwd: "/test/\(pane)", terminalSessionID: pane,
            activity: turns.map { "{\"turns\":\($0)}" }
        )
        return try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(json.utf8))
    }

    var deliveredTargets: [SessionNotificationTarget] {
        delivery.requests.compactMap { SessionNotificationTarget(userInfo: $0.content.userInfo) }
    }

    var deliveredRows: [String?] {
        deliveredTargets.map { manager.session(for: $0)?.id }
    }

    var deliveredTitles: [String] {
        delivery.requests.map(\.content.title)
    }
}

@Suite("Snooze deadline scheduling and attention", .serialized)
@MainActor
struct SnoozeSchedulingTests {
    private func configure(
        idle: Bool = true, permission: Bool = true, unsnooze: Bool? = true, autoRestart: Bool = false,
        mode: QueueOrderMode = .fair, permissionFirst: Bool = false, playSound: Bool = false
    ) -> () -> Void {
        let restore = preserveDefaults(
            AppStorageKeys.notifyOnIdle, AppStorageKeys.notifyOnPermission, AppStorageKeys.notifyOnUnsnooze,
            AppStorageKeys.playSound,
            AppStorageKeys.autoRestartOnIdle, AppStorageKeys.autoAdvanceOnBusy,
            AppStorageKeys.queueOrderMode, AppStorageKeys.prioritizePermissionSessions,
            AppStorageKeys.clearSnoozeOnBusy, AppStorageKeys.codexIgnorePermissionEvents,
            AppStorageKeys.sessionTitleMode
        )
        let defaults = UserDefaults.standard
        defaults.set(idle, forKey: AppStorageKeys.notifyOnIdle)
        defaults.set(permission, forKey: AppStorageKeys.notifyOnPermission)
        if let unsnooze {
            defaults.set(unsnooze, forKey: AppStorageKeys.notifyOnUnsnooze)
        } else {
            defaults.removeObject(forKey: AppStorageKeys.notifyOnUnsnooze)
        }
        defaults.set(playSound, forKey: AppStorageKeys.playSound)
        defaults.set(autoRestart, forKey: AppStorageKeys.autoRestartOnIdle)
        defaults.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)
        defaults.set(mode.rawValue, forKey: AppStorageKeys.queueOrderMode)
        defaults.set(permissionFirst, forKey: AppStorageKeys.prioritizePermissionSessions)
        defaults.set(false, forKey: AppStorageKeys.clearSnoozeOnBusy)
        defaults.set(false, forKey: AppStorageKeys.codexIgnorePermissionEvents)
        defaults.set(SessionTitleMode.folderName.rawValue, forKey: AppStorageKeys.sessionTitleMode)
        return restore
    }

    @Test func editorDeadlineSurvivesHookActivityAndExpiresThroughTheScriptSocket() async throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture(ready: false)
        defer { fixture.manager.stopSnoozeScheduling() }
        let clock = fixture.clock
        try await fixture.server.hydrate([fixture.status("pane")])
        fixture.manager.finishSnoozeStartup()
        let root = try ScriptingTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("private", isDirectory: true)
        let script = ScriptingServer(sessionManager: fixture.manager, directory: directory, filename: "api.sock")
        let socket = directory.appendingPathComponent("api.sock")
        try await script.start()
        await script.markReady()
        do {
            let controller = SessionListController()
            controller.setSelection(toSessionID: "pane", sessionManager: fixture.manager)
            controller.snoozeSelected(sessionManager: fixture.manager)
            let editor = try #require(controller.sessionToSnooze)
            let submitTime = editor.currentTime()
            let choice = try #require(editor.draft.choiceForSubmission(now: submitTime))
            #expect(choice == .until(clock.start + 900))
            let deadline = ScriptTimestamp.format(clock.start + 900)
            #expect(controller
                .saveSnooze(choice, for: editor, now: submitTime, sessionManager: fixture.manager) == .saved)
            #expect(fixture.manager.cyclableSessions.isEmpty)
            let waiting = try await ScriptingTestFixture.curl(socket)
            #expect(waiting.status == 200)
            #expect(try waiting.rows().first?.state == "backburner")
            #expect(try waiting.rows().first?.snoozedUntil == deadline)

            clock.now += 60
            try await fixture.server.handleStatus(fixture.status("pane", phase: .working, event: "UserPromptSubmit"))
            let busy = try await ScriptingTestFixture.curl(socket)
            #expect(busy.status == 200)
            #expect(try busy.rows().first?.state == "working")
            #expect(try busy.rows().first?.snoozedUntil == deadline)
            clock.now += 60
            try await fixture.server.handleStatus(fixture.status(
                "pane",
                phase: .permission,
                event: "PermissionRequest"
            ))
            #expect(try fixture.row("pane").state == .backburner)
            #expect(fixture.manager.cyclableSessions.isEmpty)
            #expect(fixture.deliveredRows.isEmpty)

            clock.now = clock.start + 900
            try clock.firePending()
            let expired = try await ScriptingTestFixture.curl(socket)
            #expect(expired.status == 200)
            #expect(try expired.rows().first?.snoozedUntil == nil)
            #expect(try expired.rows().first?.state == "permission")
            #expect(fixture.manager.cyclableSessions.map(\.id) == ["pane"])
            #expect(fixture.deliveredRows == ["pane"])
            #expect(fixture.deliveredTitles == ["Session Unsnoozed"])

            controller.snoozeSelected(sessionManager: fixture.manager)
            let nextEditor = try #require(controller.sessionToSnooze)
            nextEditor.draft.updateText("2h", now: clock.now)
            let nextChoice = try #require(nextEditor.draft.choiceForSubmission(now: clock.now))
            #expect(controller.saveSnooze(
                nextChoice, for: nextEditor, now: clock.now, sessionManager: fixture.manager
            ) == .saved)
            let cleared = try await ScriptingTestFixture.curl(
                socket, method: "PATCH", body: #"{"all":true,"snoozedUntil":null}"#
            )
            #expect(cleared.status == 200)
            #expect(try cleared.rows().first?.state == "permission")
            #expect(try cleared.rows().first?.snoozedUntil == nil)
            #expect(fixture.deliveredTitles == ["Session Unsnoozed"])
            #expect(fixture.deliveredRows == [nil])
            #expect(clock.activeDelays.isEmpty)
        } catch {
            await script.stop()
            await fixture.server.stop()
            throw error
        }
        await script.stop()
        await fixture.server.stop()
    }

    @Test func productionTimerExpiresWithoutHookOrClockChange() async throws {
        let restore = configure()
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let delivery = NotificationDeliveryRecorder()
        let activator = SessionActivator(sessionManager: manager, registry: TerminalBridgeRegistry(),
                                         presentBeacon: { _, _, _, _ in })
        let notifications = NotificationManager(
            sessionManager: manager,
            activator: activator,
            sendRequest: delivery.send
        )
        manager.startSnoozeScheduling(
            scheduler: SnoozeDeadlineScheduler(clockCenter: NotificationCenter(), wakeCenter: NotificationCenter()),
            notificationManager: notifications
        )
        defer { manager.stopSnoozeScheduling(); withExtendedLifetime(notifications) {} }
        manager.finishSnoozeStartup()
        let now = manager.currentSnoozeTime()
        manager.addOrUpdateSession(agentSessionID: "conversation", terminalSessionID: "pane", agent: "codex",
                                   projectPath: "/test/pane", state: .permission, now: now)
        let target = try #require(manager.sessions.first)
        #expect(manager.setSessionSnooze(for: target, until: now + 0.1, now: now))
        #expect(manager.sessions.first?.state == .backburner)

        let deadline = ContinuousClock.now + .seconds(5)
        while manager.sessions.first?.isSnoozed == true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(manager.sessions.first?.state == .permission)
        #expect(manager.dispositionStore.disposition(for: target.agentSessionIdentity) == .empty)
        #expect(manager.cyclableSessions.map(\.id) == ["pane"])
        #expect(delivery.requests.map(\.content.title) == ["Session Unsnoozed"])
        let notification = try #require(delivery.requests.first)
        let notificationTarget = try #require(SessionNotificationTarget(userInfo: notification.content.userInfo))
        #expect(manager.session(for: notificationTarget)?.scriptID == target.scriptID)
    }

    @Test(arguments: ["ended", "detached", "script"])
    func removingABusySnoozeCreditsTheInjectedClock(path: String) async throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let clock = fixture.clock
        defer { fixture.manager.stopSnoozeScheduling() }
        let tmuxPane = path == "detached" ? "%1" : nil
        await fixture.server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "binding", agent: "codex", event: "UserPromptSubmit", phase: "working",
            sessionID: "conversation", terminalSessionID: "pane", tmuxPane: tmuxPane
        ))
        let target = try #require(fixture.manager.sessions.first)
        #expect(target.lastBecameWorking == clock.start)
        let until = clock.start + 60
        #expect(fixture.manager.setSessionSnooze(for: target, until: until, now: clock.now))
        clock.now += 15
        if path == "script" {
            _ = try fixture.manager.execute(.dismissSessions(.ids([target.scriptID])))
        } else {
            await fixture.server.handleStatusForTesting(TestFixtures.statusJSON(
                bindingId: "binding", agent: "codex", event: path == "ended" ? "SessionEnd" : "Stop",
                phase: "working", running: path != "ended", observedAt: clock.now.formatted(.iso8601),
                sessionID: "conversation", terminalSessionID: path == "ended" ? "pane" : nil,
                tmuxPane: tmuxPane
            ))
        }
        #expect(fixture.manager.sessions.isEmpty)
        #expect(fixture.manager.dailyStats.busySeconds(for: clock.start) == 15)
        #expect(fixture.manager.dispositionStore.disposition(for: target.agentSessionIdentity).snooze?.until == until)
        #expect(clock.activeDelays.count == 1)
        await fixture.server.stop()
    }

    @Test func displacementAndIncomingPhaseUseTheSameHookTime() async throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let clock = fixture.clock
        defer { fixture.manager.stopSnoozeScheduling() }
        try await fixture.server.handleStatus(fixture.status("occupied", phase: .working, event: "UserPromptSubmit"))
        try await fixture.server.handleStatus(fixture.status("moving"))
        try fixture.snooze("occupied", until: 60)
        clock.now += 15
        clock.advancePerRead = 1
        try await fixture.server.handleStatus(fixture.status(
            "occupied", conversation: "moving", phase: .working, event: "PostToolUse", bindingID: "moving"
        ))
        #expect(fixture.manager.sessions.map(\.id) == ["occupied"])
        #expect(try fixture.row("occupied").agentSessionID == "moving")
        #expect(try fixture.row("occupied").lastBecameWorking == clock.start + 15)
        #expect(fixture.manager.dailyStats.busySeconds(for: clock.start) == 15)
        #expect(fixture.manager.dispositionStore.disposition(for: .init(agent: "codex", agentSessionID: "occupied"))
            .snooze?.until == clock.start + 60)
        await fixture.server.stop()
    }

    @Test func scriptedBatchUsesOneTimeAndRearmsOnceWhilePreservingRowPhases() throws {
        let restore = configure()
        defer { restore() }
        let suite = "JugglerTests.Scripting.SnoozeBatch"
        let defaults = try #require(SessionStoreCountingDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionDispositionStore(defaults: defaults)
        let fixture = SnoozeSchedulingFixture(store: store)
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("idle", conversation: "shared")
        fixture.receive("busy", conversation: "shared", state: .working)
        fixture.receive("permission", state: .permission)
        fixture.receive("offline")
        try fixture.snooze("offline", until: 100)
        let offline = try fixture.row("offline")
        fixture.manager.dismissSession(sessionID: offline.id, now: fixture.clock.now)
        fixture.manager.updateFocusedSession(terminalSessionID: "busy")
        let writes = defaults.dispositionWrites
        let timers = fixture.clock.timers.count
        let now = fixture.clock.now
        let until = now + 0.001
        fixture.clock.advancePerRead = 0.002
        let patch = ScriptSessionPatch(isPrioritized: true, note: .set("later"), snoozedUntil: .set(until))
        _ = try fixture.manager.execute(.patchSessions(.all, patch))
        #expect(defaults.dispositionWrites == writes + 1)
        #expect(fixture.clock.timers.count == timers + 1)
        #expect(fixture.clock.activeDelays == [0])
        fixture.clock.advancePerRead = 0
        #expect(fixture.manager.sessions.allSatisfy {
            $0.snoozedUntil == until && $0.disposition.snooze?.setAt == now && $0.isPrioritized && $0.note == "later"
        })
        #expect(try fixture.row("busy").state == .working)
        #expect(try fixture.row("idle").state == .backburner)
        #expect(try fixture.row("permission").state == .backburner)
        #expect(fixture.manager.focusedSessionID == "busy")
        #expect(store.disposition(for: offline.agentSessionIdentity).snooze?.until == now + 100)
        _ = try fixture.manager.execute(.patchSessions(.all, ScriptSessionPatch(snoozedUntil: .clear)))
        #expect(defaults.dispositionWrites == writes + 2)
        #expect(store.dispositions.values.allSatisfy { $0.snooze == nil })
        #expect(fixture.clock.activeDelays.isEmpty)
        #expect(try fixture.row("idle").state == .idle)
        #expect(try fixture.row("permission").state == .permission)
        #expect(try fixture.row("busy").state == .working)
        #expect(fixture.delivery.requests.isEmpty)
    }

    @Test func scriptedSelectedSnoozeUpdatesUnselectedPeerButNotOtherConversations() throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("idle", conversation: "shared")
        fixture.receive("busy", conversation: "shared", state: .working)
        fixture.receive("other")
        fixture.receive("offline")
        try fixture.snooze("offline", until: 300)
        fixture.manager.setSessionHidden(sessionID: "offline", isHidden: true)
        fixture.manager.setSessionPrioritized(sessionID: "offline", isPrioritized: true)
        let offline = try fixture.row("offline").agentSessionIdentity
        fixture.manager.dismissSession(sessionID: "offline", now: fixture.clock.now)
        try fixture.snooze("other", until: 100)
        let selected = try fixture.row("idle")
        let now = fixture.clock.now
        let patch = ScriptSessionPatch(snoozedUntil: .set(now + 200))
        _ = try fixture.manager.execute(.patchSessions(.ids([selected.scriptID]), patch))
        #expect(try fixture.row("idle").snoozedUntil == now + 200)
        #expect(try fixture.row("busy").snoozedUntil == now + 200)
        #expect(try fixture.row("other").snoozedUntil == now + 100)
        let store = fixture.manager.dispositionStore
        let before = store.dispositions
        let beforeRows = fixture.manager.sessions
        let clear = ScriptSessionPatch(snoozedUntil: .clear)
        _ = try fixture.manager.execute(.patchSessions(.ids([]), clear))
        #expect(store.dispositions == before)
        #expect(fixture.manager.sessions == beforeRows)
        #expect(fixture.clock.activeDelays == [100])

        _ = try fixture.manager.execute(.patchSessions(.ids([selected.scriptID]), clear))
        #expect(try fixture.row("idle").state == .idle)
        #expect(try fixture.row("busy").state == .working)
        #expect(try fixture.row("idle").disposition == .empty)
        #expect(try fixture.row("busy").disposition == .empty)
        #expect(store.disposition(for: selected.agentSessionIdentity) == .empty)
        #expect(try fixture.row("other").snoozedUntil == now + 100)
        #expect(store.disposition(for: offline) == before[offline])
        #expect(fixture.clock.activeDelays == [100])

        fixture.manager.clearAllSessions(now: now)
        _ = try fixture.manager.execute(.patchSessions(.all, clear))
        #expect(fixture.manager.sessions.isEmpty)
        #expect(store.dispositions == [offline: .init(isHidden: true, isPrioritized: true)])
        #expect(fixture.clock.activeDelays.isEmpty)
    }

    @Test func scriptedInvalidDeadlineRejectsAllFieldsBeforeSelectionOrMutation() throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("idle")
        let now = fixture.clock.now
        let before = fixture.manager.sessions
        let outOfRange = Date(timeIntervalSinceReferenceDate: 300_000_000_000)
        for deadline in [now, now - 1, Date(timeIntervalSinceReferenceDate: .infinity), outOfRange] {
            let patch = ScriptSessionPatch(isHidden: true, note: .set("bad"), snoozedUntil: .set(deadline))
            for selection in [ScriptSelection.all, .ids([])] {
                #expect(throws: ScriptError.invalidRequest) {
                    try fixture.manager.execute(.patchSessions(selection, patch))
                }
            }
        }
        let conflict = ScriptSessionPatch(backburnered: false, isHidden: true, snoozedUntil: .clear)
        #expect(throws: ScriptError.invalidRequest) {
            try fixture.manager.execute(.patchSessions(.all, conflict))
        }
        #expect(fixture.manager.sessions == before)
        #expect(fixture.clock.timers.isEmpty)
    }

    @Test func earliestDeadlineChangesRearmAndSupersededCallbacksAreHarmless() throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let clock = fixture.clock
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("first")
        try fixture.snooze("first", until: 100)
        fixture.receive("later")
        try fixture.snooze("later", until: 200)
        #expect(clock.activeDelays == [100])
        #expect(clock.timers.count == 1)

        clock.now = clock.start + 1
        fixture.receive("first")
        try fixture.snooze("first", until: 100)
        fixture.manager.setSessionPrioritized(sessionID: "later", isPrioritized: true)
        #expect(clock.timers.count == 1)

        try fixture.snooze("later", until: 50)
        #expect(clock.activeDelays == [49])
        #expect(clock.timers.count == 2)
        clock.now = clock.start + 50
        clock.fire(0)
        #expect(try fixture.row("later").snoozedUntil == clock.start + 50)
        try clock.firePending()
        #expect(try fixture.row("later").state == .idle)
        #expect(try fixture.row("first").snoozedUntil == clock.start + 100)
        #expect(clock.activeDelays == [50])
        #expect(clock.timers.count == 3)
        #expect(fixture.deliveredRows == ["later"])

        #expect(try fixture.manager.setSessionSnooze(for: fixture.row("first"), until: nil, now: clock.now))
        clock.now = clock.start + 200
        clock.fire(2)
        #expect(clock.activeDelays.isEmpty)
        #expect(fixture.manager.cyclableSessions.count == 2)
        #expect(fixture.deliveredRows == ["later"])
    }

    @Test func removalDropsTransientTimerAndRetainsOfflineConversationDeadline() throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let clock = fixture.clock
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("persistent")
        try fixture.snooze("persistent", until: 30)
        fixture.receive("transient", conversation: "")
        try fixture.snooze("transient", until: 20)
        fixture.manager.removeSession(sessionID: "transient", now: clock.now)
        #expect(clock.activeDelays == [30])
        let scheduleCount = clock.timers.count
        fixture.manager.dismissSession(sessionID: "persistent", now: clock.now)
        #expect(clock.timers.count == scheduleCount)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        clock.now = clock.start + 30
        try clock.firePending()
        #expect(fixture.manager.dispositionStore.dispositions.isEmpty)
        #expect(clock.activeDelays.isEmpty)
        #expect(fixture.delivery.requests.isEmpty)
        #expect(restarts.requests.isEmpty)
    }

    @Test func transientRowsHaveIndependentLiveExpiryAttention() throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("first", conversation: "")
        fixture.receive("second", conversation: "", state: .permission)
        try fixture.snooze("first", until: 60)
        try fixture.snooze("second", until: 60)
        #expect(fixture.clock.timers.count == 1)
        fixture.clock.now += 60
        try fixture.clock.firePending()
        #expect(fixture.deliveredRows == ["first", "second"])
        #expect(fixture.deliveredTitles == ["Session Unsnoozed", "Session Unsnoozed"])
        #expect(fixture.manager.cyclableSessions.count == 2)
        #expect(fixture.clock.activeDelays.isEmpty)
    }

    @Test func identityFillingAndConversionToManualKeepDeadlineScheduleConsistent() throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let clock = fixture.clock
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("provisional", conversation: "")
        try fixture.snooze("provisional", until: 40)
        fixture.receive("other")
        try fixture.snooze("other", until: 100)
        fixture.receive("provisional", conversation: "known")
        #expect(clock.timers.count == 1)
        #expect(fixture.manager.dispositionStore.disposition(
            for: .init(agent: "codex", agentSessionID: "known")
        ).snooze?.until == clock.start + 40)
        fixture.manager.backburnerSession(terminalSessionID: "provisional", now: clock.now)
        #expect(clock.activeDelays == [100])
        #expect(try fixture.row("provisional").isManuallyBackburnered)
        clock.now = clock.start + 100
        try clock.firePending()
        #expect(fixture.deliveredRows == ["other"])
        #expect(try fixture.row("provisional").state == .backburner)
    }

    @Test(arguments: [false, true])
    func earlyWorkWakeCancelsTimerButRepeatedCurrentWorkDoesNot(unsnooze: Bool) throws {
        let restore = configure(unsnooze: unsnooze)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.clearSnoozeOnBusy)
        let fixture = SnoozeSchedulingFixture()
        let clock = fixture.clock
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("pane", state: .working, event: "UserPromptSubmit")
        try fixture.snooze("pane", until: 60)
        clock.now = clock.start + 1
        fixture.receive("pane", state: .working, event: "PostToolUse")
        #expect(clock.timers.count == 1)
        #expect(fixture.deliveredRows.isEmpty)
        clock.now = clock.start + 2
        fixture.receive("pane", event: "Stop")
        #expect(try fixture.row("pane").state == .backburner)
        clock.now = clock.start + 3
        fixture.receive("pane", state: .working, event: "UserPromptSubmit")
        #expect(try fixture.row("pane").state == .working)
        #expect(try fixture.row("pane").disposition == .empty)
        #expect(clock.activeDelays.isEmpty)
        #expect(fixture.deliveredRows == (unsnooze ? ["pane"] : []))
        #expect(fixture.deliveredTitles == (unsnooze ? ["Session Unsnoozed"] : []))
    }

    @Test(arguments: [false, true])
    func freshPromptUnsnoozesSessionThatRemainsWorking(unsnooze: Bool) async throws {
        let restore = configure(unsnooze: unsnooze)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.clearSnoozeOnBusy)
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        try await fixture.server.handleStatus(fixture.status("pane", phase: .working, event: "UserPromptSubmit"))
        try fixture.snooze("pane", until: 60)

        fixture.clock.now += 1
        try await fixture.server.handleStatus(fixture.status("pane", phase: .working, event: "PostToolUse"))
        #expect(try fixture.row("pane").state == .working)
        #expect(try fixture.row("pane").snoozedUntil == fixture.clock.start + 60)
        #expect(fixture.deliveredTitles.isEmpty)

        fixture.clock.now += 1
        let resumed = try fixture.status("pane", phase: .working, event: "UserPromptSubmit")
        await fixture.server.handleStatus(resumed)
        #expect(try fixture.row("pane").state == .working)
        #expect(try fixture.row("pane").disposition == .empty)
        #expect(fixture.clock.activeDelays.isEmpty)
        let expected = unsnooze ? ["Session Unsnoozed"] : []
        #expect(fixture.deliveredTitles == expected)
        #expect(fixture.deliveredRows == expected.map { _ in "pane" })

        await fixture.server.handleStatus(resumed)
        fixture.clock.fire(0)
        #expect(fixture.deliveredTitles == expected)
        await fixture.server.stop()
    }

    @Test(arguments: [false, true], [false, true])
    func automaticWorkWakeNotifiesOncePerVisibleConversation(unsnooze: Bool, hidden: Bool) async throws {
        let restore = configure(unsnooze: unsnooze)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.clearSnoozeOnBusy)
        let fixture = SnoozeSchedulingFixture(ready: false)
        defer { fixture.manager.stopSnoozeScheduling() }
        try await fixture.server.hydrate([
            fixture.status("incoming", conversation: "shared"),
            fixture.status("peer", conversation: "shared", phase: .permission, event: "PermissionRequest")
        ])
        fixture.manager.finishSnoozeStartup()
        try fixture.snooze("incoming", until: 60)
        if hidden { fixture.manager.setSessionHidden(sessionID: "incoming", isHidden: true) }
        fixture.clock.now += 1
        let resumed = try fixture.status("incoming", conversation: "shared", phase: .working, event: "UserPromptSubmit")
        await fixture.server.handleStatus(resumed)
        #expect(try fixture.row("incoming").state == .working)
        #expect(try fixture.row("peer").state == .permission)
        #expect(try fixture.row("incoming").snoozedUntil == nil)
        #expect(try fixture.row("peer").snoozedUntil == nil)
        #expect(fixture.clock.activeDelays.isEmpty)
        let expected = unsnooze && !hidden ? ["Session Unsnoozed"] : []
        #expect(fixture.deliveredTitles == expected)
        #expect(fixture.deliveredRows == expected.map { _ in "incoming" })

        await fixture.server.handleStatus(resumed)
        fixture.clock.fire(0)
        #expect(fixture.deliveredTitles == expected)
        fixture.clock.now += 1
        try await fixture.server.handleStatus(fixture.status("incoming", conversation: "shared"))
        #expect(fixture.deliveredTitles == expected + (hidden ? [] : ["Session Idle"]))
        await fixture.server.stop()
    }

    @Test(arguments: [StatusSource.live, .hydration, .reconciliation])
    func restoredSnoozeClearedByNewWorkOnlyNotifiesForLiveStatus(source: StatusSource) async throws {
        let restore = configure()
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.clearSnoozeOnBusy)
        let start = TestFixtures.date("2026-09-04T12:00:00Z")
        let key = AgentSessionIdentity(agent: "codex", agentSessionID: "pane")
        let store = SessionDispositionStore()
        store.setDisposition(.init(isHidden: false, snooze: .init(
            until: start + 60, setAt: start - 20, wasAwaitingUser: true
        )), for: key)
        let fixture = SnoozeSchedulingFixture(store: store)
        defer { fixture.manager.stopSnoozeScheduling() }
        try await fixture.server.handleStatus(fixture.status("pane", phase: .working, event: "UserPromptSubmit"),
                                              source: source)
        #expect(try fixture.row("pane").state == .working)
        #expect(store.disposition(for: key) == .empty)
        #expect(fixture.clock.activeDelays.isEmpty)
        #expect(fixture.deliveredTitles == (source == .live ? ["Session Unsnoozed"] : []))
        await fixture.server.stop()
    }

    @Test(arguments: [SessionState.idle, .permission], [(false, false), (false, true), (true, false), (true, true)])
    func restoredSnoozeWithNewWaitingTurnUsesIndependentPreferences(
        phase: SessionState, preferences: (unsnooze: Bool, ordinary: Bool)
    ) async throws {
        let restore = configure(idle: preferences.ordinary, permission: preferences.ordinary,
                                unsnooze: preferences.unsnooze)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.clearSnoozeOnBusy)
        let start = TestFixtures.date("2026-09-04T12:00:00Z")
        let key = AgentSessionIdentity(agent: "codex", agentSessionID: "pane")
        let store = SessionDispositionStore()
        store.setDisposition(.init(isHidden: false, snooze: .init(
            until: start + 60, setAt: start - 20, wasAwaitingUser: false,
            turnsByBinding: ["pane": 4], observedAtByBinding: ["pane": start - 30]
        )), for: key)
        let fixture = SnoozeSchedulingFixture(store: store)
        defer { fixture.manager.stopSnoozeScheduling() }
        let event = phase == .idle ? "Stop" : "PermissionRequest"
        let status = try fixture.status("pane", phase: phase, event: event, turns: 5)
        await fixture.server.handleStatus(status)
        #expect(try fixture.row("pane").state == phase)
        #expect(store.disposition(for: key) == .empty)
        #expect(fixture.clock.activeDelays.isEmpty)
        let expected = preferences.unsnooze ? ["Session Unsnoozed"] : []
        #expect(fixture.deliveredTitles == expected)
        #expect(fixture.deliveredRows == expected.map { _ in "pane" })

        await fixture.server.handleStatus(status)
        fixture.clock.fire(0)
        #expect(fixture.deliveredTitles == expected)
        fixture.clock.now += 1
        try await fixture.server.handleStatus(fixture.status("pane", phase: .working, event: "UserPromptSubmit",
                                                             turns: 6))
        fixture.clock.now += 1
        try await fixture.server.handleStatus(fixture.status("pane", phase: phase, event: event, turns: 6))
        #expect(try fixture.row("pane").state == phase)
        let ordinaryTitle = phase == .idle ? "Session Idle" : "Permission Required"
        #expect(fixture.deliveredTitles == expected + (preferences.ordinary ? [ordinaryTitle] : []))
        await fixture.server.stop()
    }

    @Test func liveNewWorkClearsQuietlyBeforeSnoozeStartupFinishes() async throws {
        let restore = configure()
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.clearSnoozeOnBusy)
        let start = TestFixtures.date("2026-09-04T12:00:00Z")
        let key = AgentSessionIdentity(agent: "codex", agentSessionID: "pane")
        let store = SessionDispositionStore()
        store.setDisposition(.init(isHidden: false, snooze: .init(
            until: start + 60, setAt: start - 20, wasAwaitingUser: true
        )), for: key)
        let fixture = SnoozeSchedulingFixture(store: store, ready: false)
        defer { fixture.manager.stopSnoozeScheduling() }

        try await fixture.server.handleStatus(fixture.status("pane", phase: .working, event: "UserPromptSubmit"))
        #expect(try fixture.row("pane").state == .working)
        #expect(store.disposition(for: key) == .empty)
        #expect(fixture.clock.activeDelays.isEmpty)
        #expect(fixture.deliveredTitles.isEmpty)

        fixture.manager.finishSnoozeStartup()
        try fixture.snooze("pane", until: 60)
        fixture.clock.now += 1
        try await fixture.server.handleStatus(fixture.status("pane", phase: .working, event: "UserPromptSubmit"))
        #expect(try fixture.row("pane").state == .working)
        #expect(store.disposition(for: key) == .empty)
        #expect(fixture.deliveredRows == ["pane"])
        #expect(fixture.deliveredTitles == ["Session Unsnoozed"])
        #expect(fixture.clock.activeDelays.isEmpty)
        await fixture.server.stop()
    }

    @Test func overdueTransientMigrationCanNotifyAWaitingDuplicate() throws {
        let restore = configure(autoRestart: true, mode: .static)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("peer", conversation: "known", state: .permission)
        try fixture.snooze("peer", until: 100)
        fixture.receive("provisional", conversation: "")
        try fixture.snooze("provisional", until: 60)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }

        fixture.clock.now += 60
        fixture.receive("provisional", conversation: "known", state: .working, event: "UserPromptSubmit")
        #expect(try fixture.row("provisional").state == .working)
        #expect(try fixture.row("peer").state == .permission)
        #expect(fixture.manager.dispositionStore.dispositions.isEmpty)
        #expect(fixture.clock.activeDelays.isEmpty)
        #expect(fixture.deliveredRows == ["peer"])
        #expect(restarts.requests.map(\.sourceID) == ["peer"])
    }

    @Test func resetAndShutdownInvalidateCallbacksEvenWhenTheSameDeadlineIsReused() throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let clock = fixture.clock
        fixture.receive("pane")
        try fixture.snooze("pane", until: 60)
        fixture.manager.completeSessionReset(now: clock.now)
        #expect(clock.activeDelays.isEmpty)
        fixture.receive("pane")
        try fixture.snooze("pane", until: 60)
        clock.now = clock.start + 60
        clock.fire(0)
        #expect(try fixture.row("pane").snoozedUntil == clock.start + 60)

        fixture.manager.stopSnoozeScheduling()
        fixture.manager.finishSnoozeStartup()
        clock.wake(at: 100)
        clock.changeClock(to: 200)
        clock.fire(1)
        #expect(clock.activeDelays.isEmpty)
        #expect(clock.timers.count == 2)
        #expect(try fixture.row("pane").snoozedUntil == clock.start + 60)
        #expect(fixture.delivery.requests.isEmpty)
    }

    @Test func clockChangesWakeAndEarlyDeliveryRecomputeWallTime() throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let clock = fixture.clock
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("pane")
        try fixture.snooze("pane", until: 60)

        clock.changeClock(to: -120)
        #expect(clock.activeDelays == [180])
        clock.wake(at: 20)
        #expect(clock.activeDelays == [40])
        try clock.firePending()
        #expect(try fixture.row("pane").snoozedUntil == clock.start + 60)
        #expect(clock.activeDelays == [40])
        clock.changeClock(to: 70)
        #expect(try fixture.row("pane").state == .idle)
        #expect(clock.activeDelays.isEmpty)
        #expect(fixture.deliveredRows == ["pane"])
        clock.fire(2)
        #expect(fixture.deliveredRows == ["pane"])
    }

    @Test func farFutureDeadlineArmsRepresentableWaitAndRechecksAtTheBoundary() throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let clock = fixture.clock
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("pane")
        let distant = Date(timeIntervalSinceReferenceDate: .greatestFiniteMagnitude)
        #expect(try fixture.manager.setSessionSnooze(for: fixture.row("pane"), until: distant, now: clock.now))
        let delay = try #require(clock.activeDelays.first)
        #expect(delay.isFinite && delay > 0 && delay < Double(Int64.max) / 1_000_000_000)
        clock.now += delay
        try clock.firePending()
        #expect(try fixture.row("pane").snoozedUntil == distant)
        #expect(clock.activeDelays.count == 1)
        #expect(fixture.delivery.requests.isEmpty)
    }

    @Test func releasingManagerCancelsTimerAndClockObserversDoNotKeepItAlive() throws {
        let restore = configure()
        defer { restore() }
        let clock = FakeSnoozeClock()
        var manager: SessionManager? = TestFixtures.isolatedSessionManager()
        manager?.startSnoozeScheduling(scheduler: clock.scheduler())
        manager?.finishSnoozeStartup()
        manager?.testSetSessions([makeSession("pane")])
        let row = try #require(manager?.sessions.first)
        #expect(manager?.setSessionSnooze(for: row, until: clock.start + 60, now: clock.now) == true)
        #expect(clock.activeDelays == [60])
        weak let retainedManager = manager
        manager = nil
        #expect(retainedManager == nil)
        #expect(clock.activeDelays.isEmpty)
        clock.wake(at: 80)
        clock.fire(0)
        #expect(clock.timers.count == 1)
    }

    @Test func startupPrunesOfflineAndOverdueHydratedRowsQuietlyBeforeEnablingFutureAttention() async throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let start = TestFixtures.date("2026-09-04T12:00:00Z")
        let store = SessionDispositionStore()
        for (conversation, offset) in [
            ("expired", -1.0), ("during", 10), ("inline", 15), ("at-ready", 20), ("future", 100)
        ] {
            store.setDisposition(
                .init(isHidden: conversation == "expired", snooze: SnoozeDisposition(
                    until: start + offset, setAt: start - 60, wasAwaitingUser: true
                )),
                for: .init(agent: "codex", agentSessionID: conversation)
            )
        }
        let fixture = SnoozeSchedulingFixture(store: store, ready: false)
        let clock = fixture.clock
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer {
            NotificationCenter.default.removeObserver(observer)
            fixture.manager.stopSnoozeScheduling()
        }
        #expect(store.disposition(for: .init(agent: "codex", agentSessionID: "expired")) == .init(isHidden: true))
        #expect(clock.activeDelays == [10])
        try await fixture.server.hydrate([
            fixture.status("expired"), fixture.status("during", phase: .permission, event: "PermissionRequest"),
            fixture.status("inline"), fixture.status("at-ready"), fixture.status("future")
        ])
        #expect(try fixture.row("expired").state == .idle)
        #expect(try fixture.row("during").state == .backburner)
        clock.now = start + 10
        try clock.firePending()
        #expect(try fixture.row("during").state == .permission)
        clock.now = start + 15
        try await fixture.server.handleStatus(fixture.status("inline", phase: .permission, event: "PermissionRequest"))
        #expect(try fixture.row("inline").state == .permission)
        clock.now = start + 20
        fixture.manager.finishSnoozeStartup()
        #expect(try fixture.row("at-ready").state == .idle)
        #expect(clock.activeDelays == [80])
        #expect(fixture.delivery.requests.isEmpty)
        #expect(restarts.requests.isEmpty)

        fixture.manager.removeSession(sessionID: "during", now: clock.now)
        fixture.manager.removeSession(sessionID: "inline", now: clock.now)
        fixture.manager.removeSession(sessionID: "at-ready", now: clock.now)
        clock.now = start + 100
        try clock.firePending()
        #expect(fixture.deliveredRows == ["future"])
        #expect(fixture.deliveredTitles == ["Session Unsnoozed"])
        #expect(restarts.requests.map(\.sourceID) == ["future"])
        await fixture.server.stop()
    }

    @Test func noRestoredRowsStillPruneFutureOfflineDeadlinesAfterReadiness() async throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let clockStart = TestFixtures.date("2026-09-04T12:00:00Z")
        let store = SessionDispositionStore()
        let key = AgentSessionIdentity(agent: "codex", agentSessionID: "offline")
        store.setDisposition(.init(isHidden: false, isPrioritized: true, snooze: .init(
            until: clockStart + 10, setAt: clockStart - 20, wasAwaitingUser: true
        )), for: key)
        let fixture = SnoozeSchedulingFixture(store: store, ready: false)
        defer { fixture.manager.stopSnoozeScheduling() }
        await fixture.server.hydrate([])
        fixture.manager.finishSnoozeStartup()
        #expect(fixture.clock.activeDelays == [10])
        fixture.clock.now = clockStart + 10
        try fixture.clock.firePending()
        #expect(store.disposition(for: key) == .init(isHidden: false, isPrioritized: true))
        #expect(fixture.clock.activeDelays.isEmpty)
        #expect(fixture.delivery.requests.isEmpty)
        await fixture.server.stop()
    }

    @Test(arguments: [false, true], [(false, false), (false, true), (true, false), (true, true)])
    func expiryNotifiesOneVisibleRowPerConversationUsingUnsnoozePreference(
        unsnooze: Bool, preferences: (ordinaryNotifications: Bool, playSound: Bool)
    ) throws {
        let restore = configure(idle: preferences.ordinaryNotifications, permission: preferences.ordinaryNotifications,
                                unsnooze: unsnooze, playSound: preferences.playSound)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let clock = fixture.clock
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("duplicate-idle", conversation: "duplicate")
        fixture.receive("duplicate-permission", conversation: "duplicate", state: .permission)
        fixture.receive("duplicate-working", conversation: "duplicate", state: .working)
        fixture.receive("other-idle")
        fixture.receive("other-permission", state: .permission)
        fixture.receive("busy", state: .compacting)
        fixture.receive("hidden")
        fixture.receive("offline")
        for pane in ["duplicate-idle", "other-idle", "other-permission", "busy", "hidden", "offline"] {
            try fixture.snooze(pane, until: 60)
        }
        fixture.manager.setSessionHidden(sessionID: "hidden", isHidden: true)
        fixture.manager.dismissSession(sessionID: "offline", now: clock.now)
        #expect(clock.timers.count == 1)
        clock.now = clock.start + 60
        try clock.firePending()

        let expected = unsnooze ? ["duplicate-idle", "other-idle", "other-permission", "busy"] : []
        #expect(fixture.deliveredRows == expected.map(Optional.some))
        #expect(fixture.delivery.requests.map(\.content.body) == expected)
        #expect(fixture.deliveredTitles == expected.map { _ in "Session Unsnoozed" })
        #expect(fixture.delivery.requests.map { $0.content.sound != nil } == expected.map { _ in
            preferences.playSound
        })
        #expect(try fixture.row("duplicate-working").state == .working)
        #expect(try fixture.row("busy").state == .compacting)
        #expect(try fixture.row("hidden").state == .idle)
        #expect(fixture.manager.cyclableSessions.map(\.id) ==
            ["duplicate-idle", "duplicate-permission", "other-idle", "other-permission"])
        #expect(clock.activeDelays.isEmpty)
        for completion in fixture.delivery.completions { completion(true) }
        #expect(fixture.manager.lastNotifiedSessionID == expected.last)
    }

    @Test func registeredUnsnoozeDefaultDeliversAndPreservesExplicitOff() throws {
        let defaults = UserDefaults.standard
        let domain = UserDefaults.registrationDomain
        let previousRegistration = defaults.volatileDomain(forName: domain)
        var registration = previousRegistration
        registration.removeValue(forKey: AppStorageKeys.notifyOnUnsnooze)
        defaults.removeVolatileDomain(forName: domain)
        defaults.setVolatileDomain(registration, forName: domain)
        let restore = configure(idle: false, permission: false, unsnooze: nil)
        defer {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(previousRegistration, forName: domain)
            restore()
        }
        #expect(defaults.object(forKey: AppStorageKeys.notifyOnUnsnooze) == nil)
        let appDefaults = TestDefaults.fresh("appDefaults")
        JugglerApp.registerDefaults(in: appDefaults)

        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("default-on")
        try fixture.snooze("default-on", until: 60)
        fixture.clock.now += 60
        try fixture.clock.firePending()
        #expect(fixture.deliveredRows == ["default-on"])
        #expect(fixture.deliveredTitles == ["Session Unsnoozed"])

        defaults.set(false, forKey: AppStorageKeys.notifyOnUnsnooze)
        JugglerApp.registerDefaults(in: appDefaults)
        fixture.receive("explicit-off")
        try fixture.snooze("explicit-off", until: 120)
        fixture.clock.now += 60
        try fixture.clock.firePending()
        #expect(try fixture.row("explicit-off").disposition == .empty)
        #expect(fixture.deliveredRows == ["default-on"])
        #expect(fixture.deliveredTitles == ["Session Unsnoozed"])
    }

    @Test func permissionFirstSelectsThePermissionExpiryRepresentative() throws {
        let restore = configure(permissionFirst: true)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("idle", conversation: "shared")
        fixture.receive("permission", conversation: "shared", state: .permission)
        try fixture.snooze("idle", until: 60)

        fixture.clock.now += 60
        try fixture.clock.firePending()
        #expect(fixture.manager.cyclableSessions.map(\.id) == ["permission", "idle"])
        #expect(fixture.deliveredRows == ["permission"])
        #expect(fixture.deliveredTitles == ["Session Unsnoozed"])
    }

    @Test func simultaneousExpiryRestartsExactlyOnceAtTheFinalQueueHead() async throws {
        let restore = configure(idle: false, permission: false, unsnooze: false, autoRestart: true,
                                mode: .prio, permissionFirst: true)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let manager = fixture.manager
        let clock = fixture.clock
        defer { manager.stopSnoozeScheduling() }
        fixture.receive("idle")
        fixture.receive("permission", state: .permission)
        try fixture.snooze("idle", until: 60)
        try fixture.snooze("permission", until: 60)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        clock.now = clock.start + 60
        try clock.firePending()
        #expect(manager.cyclableSessions.map(\.id) == ["permission", "idle"])
        #expect(restarts.requests.map(\.sourceID) == ["permission"])
        #expect(fixture.delivery.requests.isEmpty)
        let request = try #require(restarts.requests.first)
        #expect(manager.isValidAutomaticActivation(request))

        let bridge = SessionActivatorMockBridge()
        let registry = TerminalBridgeRegistry()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: manager, registry: registry, presentBeacon: { _, _, _, _ in })
        let hotkeys = HotkeyManager(sessionManager: manager, activator: activator, showBeacon: { _ in })
        await hotkeys.handleAutomaticActivation(request)
        #expect(await bridge.recordedActivationCalls() == ["permission"])
    }

    @Test func existingEligibleSessionAndExplicitClearDoNotAutoRestart() throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        let manager = fixture.manager
        defer { manager.stopSnoozeScheduling() }
        fixture.receive("eligible")
        fixture.receive("due")
        fixture.receive("cleared")
        try fixture.snooze("due", until: 60)
        try fixture.snooze("cleared", until: 60)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        #expect(try manager.setSessionSnooze(for: fixture.row("cleared"), until: nil, now: fixture.clock.now))
        fixture.clock.now += 60
        try fixture.clock.firePending()
        #expect(manager.cyclableSessions.count == 3)
        #expect(restarts.requests.isEmpty)
        #expect(fixture.deliveredRows == ["due"])
    }

    @Test(arguments: [SessionState.idle, .permission, .working])
    func overdueHookOwnsAllDueRowsAndUsesTheIncomingActualPhase(phase: SessionState) async throws {
        let restore = configure(autoRestart: true, mode: .static)
        defer { restore() }
        let suite = "JugglerTests.OverdueHook.\(UUID().uuidString)"
        let defaults = try #require(SessionStoreCountingDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = SnoozeSchedulingFixture(store: SessionDispositionStore(defaults: defaults), ready: false)
        let clock = fixture.clock
        defer { fixture.manager.stopSnoozeScheduling() }
        try await fixture.server.hydrate([
            fixture.status("incoming", conversation: "duplicate"),
            fixture.status("peer", conversation: "duplicate", phase: .permission, event: "PermissionRequest"),
            fixture.status("busy", conversation: "duplicate", phase: .working, event: "UserPromptSubmit"),
            fixture.status("other")
        ])
        fixture.manager.finishSnoozeStartup()
        try fixture.snooze("incoming", until: 60)
        try fixture.snooze("other", until: 60)
        let before = defaults.dispositionWrites
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        clock.now = clock.start + 60
        let event = switch phase {
        case .working: "UserPromptSubmit"
        case .permission: "PermissionRequest"
        default: "Stop"
        }
        let status = try fixture.status("incoming", conversation: "duplicate", phase: phase, event: event)
        await fixture.server.handleStatus(status)
        let representative = phase == .working ? "peer" : "incoming"
        #expect(fixture.deliveredRows == [representative, "other"])
        #expect(fixture.deliveredTitles == ["Session Unsnoozed", "Session Unsnoozed"])
        #expect(restarts.requests.map(\.sourceID) == [representative])
        #expect(try fixture.row("incoming").state == phase)
        #expect(try fixture.row("peer").state == .permission)
        #expect(try fixture.row("busy").state == .working)
        #expect(defaults.dispositionWrites == before + 1)
        #expect(clock.activeDelays.isEmpty)

        clock.fire(0)
        await fixture.server.handleStatus(status)
        #expect(fixture.deliveredRows == [representative, "other"])
        #expect(restarts.requests.map(\.sourceID) == [representative])
        #expect(defaults.dispositionWrites == before + 1)
        await fixture.server.stop()
    }

    @Test func timerWinningBeforeARepeatedIdleHookDoesNotNotifyOrRestartTwice() async throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture(ready: false)
        defer { fixture.manager.stopSnoozeScheduling() }
        try await fixture.server.hydrate([fixture.status("pane")])
        fixture.manager.finishSnoozeStartup()
        try fixture.snooze("pane", until: 60)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        fixture.clock.now += 60
        try fixture.clock.firePending()
        try await fixture.server.handleStatus(fixture.status("pane"))
        #expect(fixture.deliveredRows == ["pane"])
        #expect(restarts.requests.map(\.sourceID) == ["pane"])
        await fixture.server.stop()
    }

    @Test func overdueLegacyHookSinkOwnsExpiryAndKeepsPreferenceBypass() async throws {
        let restore = configure(idle: false, permission: false, unsnooze: false, autoRestart: true)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        let notices = Mutex<[String]>([])
        let server = HookServer(sessionManager: fixture.manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { title, _ in notices.withLock { $0.append(title) } })
        func post(_ event: String) async {
            let body = """
            {"agent":"antigravity","event":"\(event)","hookInput":{"session_id":"conversation"},
            "terminal":{"sessionId":"pane","cwd":"/test","terminalType":"iterm2"}}
            """
            _ = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))
        }
        await post("PreInvocation")
        try fixture.snooze("pane", until: 60)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        fixture.clock.now += 60
        await post("Stop")
        #expect(try fixture.row("pane").state == .idle)
        #expect(notices.withLock { $0 } == ["Session Unsnoozed"])
        #expect(restarts.requests.map(\.sourceID) == ["pane"])
        fixture.clock.fire(0)
        await post("Stop")
        #expect(notices.withLock { $0 } == ["Session Unsnoozed"])
        #expect(restarts.requests.map(\.sourceID) == ["pane"])
        #expect(fixture.delivery.requests.isEmpty)
        await server.stop()
    }

    @Test(arguments: [false, true])
    func expiredOfflineIntentDoesNotRemindOnNewOrReplacementRow(replaces: Bool) async throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let start = TestFixtures.date("2026-09-04T12:00:00Z")
        let store = SessionDispositionStore()
        let identity = AgentSessionIdentity(agent: "codex", agentSessionID: "new")
        store.setDisposition(.init(isHidden: false, snooze: .init(
            until: start + 60, setAt: start - 20, wasAwaitingUser: true
        )), for: identity)
        let fixture = SnoozeSchedulingFixture(store: store)
        defer { fixture.manager.stopSnoozeScheduling() }
        if replaces {
            try await fixture.server.handleStatus(fixture.status(
                "pane", conversation: "old", phase: .working, event: "UserPromptSubmit", bindingID: "old"
            ))
        }
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        fixture.clock.now = start + 60
        try await fixture.server.handleStatus(fixture.status(
            "pane", conversation: "new", event: "SessionStart", bindingID: "new"
        ))
        #expect(try fixture.row("pane").agentSessionIdentity == identity)
        #expect(try fixture.row("pane").state == .idle)
        #expect(store.disposition(for: identity) == .empty)
        fixture.clock.fire(0)
        #expect(fixture.delivery.requests.isEmpty)
        #expect(restarts.requests.isEmpty)
        await fixture.server.stop()
    }

    @Test(arguments: [StatusSource.hydration, .reconciliation])
    func overdueSilentStatusRestoresPhaseWithoutReminder(source: StatusSource) async throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture(ready: false)
        defer { fixture.manager.stopSnoozeScheduling() }
        try await fixture.server.hydrate([fixture.status("pane")])
        fixture.manager.finishSnoozeStartup()
        try fixture.snooze("pane", until: 60)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        fixture.clock.now += 60
        try await fixture.server.handleStatus(
            fixture.status("pane", phase: .permission, event: "PermissionRequest"), source: source
        )
        #expect(try fixture.row("pane").state == .permission)
        #expect(try fixture.row("pane").disposition == .empty)
        #expect(fixture.delivery.requests.isEmpty)
        #expect(restarts.requests.isEmpty)
        fixture.clock.fire(0)
        #expect(fixture.clock.activeDelays.isEmpty)
        await fixture.server.stop()
    }

    @Test(arguments: [false, true], [false, true])
    func ordinaryHookUsesTheSameStateNotificationPreferences(idle: Bool, permission: Bool) async throws {
        let restore = configure(idle: idle, permission: permission)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        try await fixture.server.handleStatus(fixture.status("pane", phase: .working, event: "UserPromptSubmit"))
        fixture.clock.now += 1
        try await fixture.server.handleStatus(fixture.status("pane"))
        fixture.clock.now += 1
        try await fixture.server.handleStatus(fixture.status("pane", phase: .permission, event: "PermissionRequest"))
        let titles = (idle ? ["Session Idle"] : []) + (permission ? ["Permission Required"] : [])
        #expect(fixture.deliveredTitles == titles)
        #expect(fixture.delivery.requests.map(\.content.body) == titles.map { _ in "pane" })
        #expect(fixture.deliveredRows == titles.map { _ in "pane" })
        await fixture.server.stop()
    }

    @Test(arguments: [false, true], [false, true])
    func duplicateFirstWaitingObservationCoalescesExpiry(timerFirst: Bool, unsnooze: Bool) async throws {
        let restore = configure(unsnooze: unsnooze)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        try await fixture.server.hydrate([
            fixture.status("original", conversation: "shared"),
            fixture.status("permission-peer", conversation: "shared", phase: .permission, event: "PermissionRequest")
        ])
        try fixture.snooze("original", until: 60)
        fixture.clock.now += 60
        if timerFirst { try fixture.clock.firePending() }
        try await fixture.server.handleStatus(fixture.status("duplicate", conversation: "shared"))
        fixture.clock.fire(0)
        let expectedRows: [String?] = unsnooze ? ["original"] : []
        let expectedTitles = unsnooze ? ["Session Unsnoozed"] : []
        #expect(fixture.deliveredRows == expectedRows)
        #expect(try fixture.row("duplicate").state == .idle)
        try await fixture.server.handleStatus(fixture.status("permission-duplicate", conversation: "shared",
                                                             phase: .permission, event: "PermissionRequest"))
        #expect(try fixture.row("permission-duplicate").state == .permission)
        #expect(fixture.deliveredRows == expectedRows)
        #expect(fixture.deliveredTitles == expectedTitles)

        fixture.clock.now += 1
        try await fixture.server.handleStatus(
            fixture.status("duplicate", conversation: "shared", phase: .working, event: "UserPromptSubmit")
        )
        fixture.clock.now += 1
        try await fixture.server.handleStatus(fixture.status("duplicate", conversation: "shared"))
        fixture.clock.now += 1
        try await fixture.server.handleStatus(fixture.status("permission-duplicate", conversation: "shared",
                                                             phase: .working, event: "UserPromptSubmit"))
        fixture.clock.now += 1
        try await fixture.server.handleStatus(fixture.status("permission-duplicate", conversation: "shared",
                                                             phase: .permission, event: "PermissionRequest"))
        #expect(fixture.deliveredRows == expectedRows + ["duplicate", "permission-duplicate"])
        #expect(fixture.deliveredTitles == expectedTitles + ["Session Idle", "Permission Required"])
        await fixture.server.stop()
    }

    @Test(arguments: ["", "previous"])
    func dueIdentityChangeDoesNotRestartAnAlreadyEligibleQueue(previous: String) throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("old", conversation: "new")
        try fixture.snooze("old", until: 60)
        fixture.manager.removeSession(sessionID: "old")
        fixture.receive("other")
        try fixture.snooze("other", until: 60)
        fixture.receive("pane", conversation: previous)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        fixture.clock.now += 60
        fixture.receive("pane", conversation: "new", event: "SessionStart")
        #expect(fixture.manager.cyclableSessions.count == 2)
        #expect(restarts.requests.isEmpty)
        #expect(fixture.deliveredRows == ["other"])
    }

    @Test func newDueBindingDoesNotSuppressLivePeerRestart() throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("original", conversation: "shared")
        try fixture.snooze("original", until: 60)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        fixture.clock.now += 60
        fixture.receive("duplicate", conversation: "shared")
        #expect(restarts.requests.map(\.sourceID) == ["original"])
        #expect(fixture.deliveredRows == ["original"])
    }

    @Test(arguments: [false, true])
    func duplicateReconciliationLeavesLivePeerExpiryAttention(timerFirst: Bool) async throws {
        let restore = configure()
        defer { restore() }
        let gate = AsyncStream<Void>.makeStream()
        let candidate = try statusForReconciliation()
        let fixture = SnoozeSchedulingFixture(loadRunningSessions: {
            for await _ in gate.stream {}
            return HooklinesinkerSessions(statuses: [candidate], skippedRecordCount: 0, problems: [])
        })
        defer { fixture.manager.stopSnoozeScheduling() }
        try await fixture.server.hydrate([
            fixture.status("original", conversation: "shared"),
            fixture.status("occupied", conversation: "old")
        ])
        try fixture.snooze("original", until: 60)
        fixture.clock.now += 60
        await fixture.server.handleStatus(candidate)
        #expect(try fixture.row("occupied").agentSessionID == "old")
        if timerFirst { try fixture.clock.firePending() }
        gate.continuation.finish()
        await fixture.server.waitForSessionReconciliations()
        fixture.clock.fire(0)
        #expect(try fixture.row("occupied").agentSessionID == "shared")
        #expect(fixture.deliveredRows == ["original"])
        await fixture.server.stop()
    }

    private func statusForReconciliation() throws -> HooklinesinkerStatus {
        let body = TestFixtures.statusJSON(
            bindingId: "replacement", agent: "codex", event: "Stop", phase: "idle",
            observedAt: "2026-09-04T12:01:00Z", sessionID: "shared", terminalSessionID: "occupied"
        )
        return try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(body.utf8))
    }

    @Test func startupWaitsForOutstandingReconciliationBeforeEnablingAttention() async throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let gate = AsyncStream<Void>.makeStream()
        let candidate = try statusForReconciliation()
        let reconciliationStarted = AsyncStream<Void>.makeStream()
        let releaseReconciliation = AsyncStream<Void>.makeStream()
        let releaseRuntimeAction = AsyncStream<Void>.makeStream()
        let processedCount = Mutex(0)
        let fixture = SnoozeSchedulingFixture(ready: false, willProcessQueuedAction: {
            let index = processedCount.withLock {
                $0 += 1
                return $0
            }
            if index == 1 {
                reconciliationStarted.continuation.finish()
                for await _ in releaseReconciliation.stream {}
            } else {
                for await _ in releaseRuntimeAction.stream {}
            }
        }, loadRunningSessions: {
            for await _ in gate.stream {}
            return HooklinesinkerSessions(statuses: [candidate], skippedRecordCount: 0, problems: [])
        })
        defer {
            gate.continuation.finish()
            releaseReconciliation.continuation.finish()
            releaseRuntimeAction.continuation.finish()
            fixture.manager.stopSnoozeScheduling()
        }
        try await fixture.server.handleStatus(fixture.status("occupied", conversation: "old"))
        let before = fixture.deliveredTitles
        try fixture.snooze("occupied", until: 60)
        await fixture.server.handleStatus(candidate)
        await fixture.server.hydrate([candidate])
        let startup = Task {
            await fixture.server.waitForStartupReconciliations()
            fixture.manager.finishSnoozeStartup()
        }
        let waitDeadline = ContinuousClock.now + .seconds(5)
        while await !(fixture.server.hasReconciliationWaitersForTesting), ContinuousClock.now < waitDeadline {
            await Task.yield()
        }
        try #require(await fixture.server.hasReconciliationWaitersForTesting)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        fixture.clock.now += 60
        try fixture.clock.firePending()
        #expect(fixture.deliveredTitles == before)
        #expect(restarts.requests.isEmpty)
        gate.continuation.finish()
        for await _ in reconciliationStarted.stream {}
        let body = TestFixtures.statusJSON(
            bindingId: "runtime", agent: "codex", event: "Stop", phase: "idle",
            observedAt: "2026-09-04T12:01:00Z", sessionID: "runtime", terminalSessionID: "runtime"
        )
        await fixture.server.acknowledge(HTTPRequest(method: "POST", path: "/hook", body: body)) { _ in }
        releaseReconciliation.continuation.finish()
        await startup.value
        #expect(try fixture.row("occupied").agentSessionID == "shared")
        #expect(fixture.deliveredTitles == before)
        try fixture.snooze("occupied", until: 120)
        fixture.clock.now += 60
        try fixture.clock.firePending()
        #expect(fixture.deliveredRows.last == "occupied")
        releaseRuntimeAction.continuation.finish()
        await fixture.server.waitForQueuedRequests()
        #expect(try fixture.row("runtime").agentSessionID == "runtime")
        await fixture.server.stop()
    }

    @Test func shutdownInvalidatesQueuedExpiryRestart() async throws {
        let restore = configure(autoRestart: true)
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        fixture.receive("pane")
        try fixture.snooze("pane", until: 60)
        let restarts = AutomaticRequestRecorder()
        let observer = restarts.observe(.shouldAutoRestart)
        defer { NotificationCenter.default.removeObserver(observer) }
        fixture.clock.now += 60
        try fixture.clock.firePending()
        let request = try #require(restarts.requests.first)
        fixture.manager.stopSnoozeScheduling()
        let bridge = SessionActivatorMockBridge()
        let registry = TerminalBridgeRegistry()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(sessionManager: fixture.manager, registry: registry,
                                         presentBeacon: { _, _, _, _ in })
        let hotkeys = HotkeyManager(sessionManager: fixture.manager, activator: activator, showBeacon: { _ in })
        await hotkeys.handleAutomaticActivation(request)
        #expect(await bridge.recordedActivationCalls().isEmpty)
    }

    @Test func snoozingAgainInvalidatesExpiredReminderAndItsDeliveryCompletion() throws {
        let restore = configure()
        defer { restore() }
        let fixture = SnoozeSchedulingFixture()
        defer { fixture.manager.stopSnoozeScheduling() }
        fixture.receive("pane")
        try fixture.snooze("pane", until: 60)
        fixture.clock.now += 60
        try fixture.clock.firePending()
        let target = try #require(fixture.deliveredTargets.first)
        #expect(fixture.manager.session(for: target)?.id == "pane")

        try fixture.snooze("pane", until: 120)
        #expect(try fixture.manager.setSessionSnooze(for: fixture.row("pane"), until: nil, now: fixture.clock.now))
        fixture.delivery.completions[0](true)
        #expect(fixture.manager.session(for: target) == nil)
        #expect(fixture.manager.lastNotificationTarget == nil)
        #expect(fixture.deliveredTitles == ["Session Unsnoozed"])
    }
}
