import Foundation
@testable import Juggler
import Synchronization
import Testing

@Suite("Timed session disposition", .serialized)
@MainActor
struct SessionSnoozeTests {
    private let start = TestFixtures.date("2026-09-04T12:00:00Z")
    private let identity = AgentSessionIdentity(agent: "codex", agentSessionID: "conversation")

    @discardableResult
    private func receive(
        _ manager: SessionManager,
        pane: String = "pane",
        conversation: String = "conversation",
        agent: String = "codex",
        state: SessionState = .idle,
        event: String? = "Stop",
        source: StatusSource = .live,
        binding: String? = "binding",
        turns: Int? = nil,
        at offset: TimeInterval = 0,
        observedAt: Date? = nil,
        timestamped: Bool = true
    ) -> Bool {
        manager.addOrUpdateSession(
            agentSessionID: conversation, terminalSessionID: pane, agent: agent, projectPath: "/test",
            state: state, event: event, bindingID: binding, source: source,
            detailsChange: .replace(SessionDetails(
                turns: turns, reportedTurns: turns,
                observedAt: timestamped ? (observedAt ?? start + offset) : nil
            )), now: start + offset
        )
    }

    private func row(_ manager: SessionManager, _ id: String = "pane") throws -> Session {
        try #require(manager.sessions.first { $0.id == id })
    }

    private func postStatus(
        _ server: HookServer, state: SessionState, event: String, at offset: TimeInterval,
        conversation: String = "conversation", turns: Int? = 4
    ) async {
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "b1", agent: "codex", event: event, phase: state.rawValue,
            observedAt: (start + offset).formatted(.iso8601), sessionID: conversation, terminalSessionID: "pane",
            activity: turns.map { #"{"turns":\#($0)}"# }
        ))
    }

    private func snooze(
        _ manager: SessionManager, pane: String = "pane", at offset: TimeInterval = 1,
        until deadline: TimeInterval = 100
    ) throws {
        let target = try row(manager, pane)
        #expect(manager.setSessionSnooze(for: target, until: start + deadline, now: start + offset))
    }

    private func configure(_ clearsOnBusy: Bool?) -> () -> Void {
        let restore = preserveDefaults(
            AppStorageKeys.clearSnoozeOnBusy, AppStorageKeys.autoAdvanceOnBusy,
            AppStorageKeys.autoRestartOnIdle, AppStorageKeys.queueOrderMode, AppStorageKeys.prioritizePermissionSessions
        )
        UserDefaults.standard.set(clearsOnBusy, forKey: AppStorageKeys.clearSnoozeOnBusy)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.autoRestartOnIdle)
        UserDefaults.standard.set("fair", forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.prioritizePermissionSessions)
        return restore
    }

    @Test(arguments: [SessionState.idle, .permission], [false, true])
    func waitingSnoozeRestoresLatestPhase(initial: SessionState, expires: Bool) throws {
        let restore = configure(nil)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, state: initial)
        try snooze(manager)
        #expect(try row(manager).state == .backburner)
        #expect(manager.cyclableSessions.isEmpty)
        #expect(try row(manager).snoozedUntil == start + 100)

        let next: SessionState = initial == .idle ? .permission : .idle
        receive(manager, state: next, event: next == .permission ? "PermissionRequest" : "Stop", at: 2)
        #expect(try row(manager).actualState == next)
        #expect(try row(manager).state == .backburner)
        manager.expireSnoozes(now: start + 99)
        #expect(try row(manager).snoozedUntil == start + 100)
        if expires {
            manager.expireSnoozes(now: start + 100)
        } else {
            manager.reactivateSession(terminalSessionID: "pane", now: start + 3)
        }
        #expect(try row(manager).state == next)
        #expect(manager.cyclableSessions.map(\.id) == ["pane"])
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
        #expect(try row(manager).lastBecameIdle == start + (expires ? 100 : 3))
    }

    @Test(arguments: [SessionState.idle, .permission], [SessionState.working, .compacting])
    func defaultPreferenceClearsOnFreshWork(initial: SessionState, busy: SessionState) throws {
        let restore = configure(nil)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, state: initial, turns: 4)
        try snooze(manager)
        receive(manager, state: busy, event: busy == .working ? "PostToolUse" : "PreCompact", turns: 4, at: 2)
        #expect(try row(manager).state == busy)
        #expect(try row(manager).lastBecameWorking == start + 2)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
    }

    @Test func busySnoozeAndExpiryPreserveAnAntigravityStretch() throws {
        let restore = configure(nil)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, agent: "antigravity", state: .working, event: "PreInvocation",
                binding: nil, timestamped: false)
        try snooze(manager)
        receive(manager, agent: "antigravity", state: .working, event: "PreInvocation",
                binding: nil, at: 2, timestamped: false)
        #expect(try row(manager).state == .working)
        #expect(try row(manager).snoozedUntil == start + 100)
        #expect(try row(manager).turnCount == 1)
        #expect(try row(manager).lastBecameWorking == start)

        manager.expireSnoozes(now: start + 100)
        #expect(try row(manager).state == .working)
        #expect(try row(manager).lastBecameWorking == start)
        receive(manager, agent: "antigravity", binding: nil, at: 110, timestamped: false)
        #expect(try row(manager).busyTimeToday == 110)
        #expect(manager.dailyStats.busySeconds(for: start) == 110)
    }

    @Test func keptSnoozeTracksBusyStretchesAndActualTurns() throws {
        let restore = configure(false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, turns: 4)
        try snooze(manager)
        receive(manager, state: .working, event: "UserPromptSubmit", turns: 5, at: 2)
        #expect(try row(manager).state == .working)
        #expect(try row(manager).lastBecameWorking == start + 2)
        #expect(try row(manager).turnCount == 1)
        receive(manager, state: .compacting, event: "PreCompact", turns: 5, at: 3)
        #expect(try row(manager).lastBecameWorking == start + 2)
        receive(manager, state: .permission, event: "PermissionRequest", turns: 5, at: 5)
        #expect(try row(manager).state == .backburner)
        #expect(try row(manager).actualState == .permission)
        #expect(try row(manager).busyTimeToday == 3)

        receive(manager, state: .working, event: "PostToolUse", turns: 5, at: 6)
        #expect(try row(manager).turnCount == 1)
        receive(manager, turns: 5, at: 8)
        #expect(try row(manager).busyTimeToday == 5)
        receive(manager, state: .working, event: "UserPromptSubmit", turns: 6, at: 10)
        #expect(try row(manager).turnCount == 2)
        receive(manager, state: .permission, event: "PermissionRequest", turns: 6, at: 12)
        #expect(try row(manager).snoozedUntil == start + 100)
        #expect(try row(manager).busyTimeToday == 7)
        #expect(manager.dailyStats.busySeconds(for: start) == 7)
        manager.reactivateSession(terminalSessionID: "pane", now: start + 13)
        #expect(try row(manager).state == .permission)
        #expect(manager.cyclableSessions.map(\.id) == ["pane"])
    }

    @Test(arguments: [-10.0, 50.0])
    func equalTimestampReplayCannotClearEvenWithClockSkew(skew: TimeInterval) throws {
        let restore = configure(nil)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, turns: 4, observedAt: start + skew)
        try snooze(manager)
        receive(manager, state: .working, event: "UserPromptSubmit", turns: 5, at: 2, observedAt: start + skew)
        #expect(try row(manager).state == .working)
        #expect(try row(manager).snoozedUntil == start + 100)
        #expect(try row(manager).turnCount == 0)
        receive(manager, state: .working, event: "PreToolUse", turns: 5, at: 3, observedAt: start + skew + 1)
        #expect(try row(manager).snoozedUntil == start + 100)
        receive(manager, state: .working, event: "UserPromptSubmit", turns: 6, at: 4, observedAt: start + skew + 2)
        #expect(try row(manager).state == .working)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
        #expect(try row(manager).turnCount == 1)
    }

    @Test(arguments: [StatusSource.hydration, .reconciliation, .live])
    func firstSeenBusyReplayUsesPersistedEvidence(source: StatusSource) throws {
        let restore = configure(nil)
        defer { restore() }
        let initial = TestFixtures.isolatedSessionManager()
        receive(initial, state: .working, event: "UserPromptSubmit", turns: 4, observedAt: start + 20)
        try snooze(initial)
        let stored = initial.dispositionStore.disposition(for: identity)
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: initial.dispositionStore)
        receive(manager, state: .working, event: "UserPromptSubmit", source: source,
                turns: 5, at: 2, observedAt: start + 20)
        #expect(try row(manager).disposition == stored)
        receive(manager, state: .working, event: "PreToolUse", source: source, turns: 5, at: 3,
                observedAt: start + 21)
        #expect(try row(manager).disposition == stored)
        #expect(try row(manager).state == .working)
        receive(manager, source: source, turns: 6, at: 30)
        #expect(try row(manager).state == .idle)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
    }

    @Test(arguments: [StatusSource.hydration, .reconciliation, .live])
    func knownBindingCountProvesOfflineWorkEvenOnAnIdleSnapshot(source: StatusSource) throws {
        let restore = configure(nil)
        defer { restore() }
        let initial = TestFixtures.isolatedSessionManager()
        receive(initial, state: .working, turns: 4)
        try snooze(initial)
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: initial.dispositionStore)
        receive(manager, source: source, turns: 5, at: 2)
        #expect(try row(manager).state == .idle)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
    }

    @Test(arguments: [StatusSource.hydration, .reconciliation, .live])
    func storedAwaitingPhaseAndFreshBusyObservationProveResumedWork(source: StatusSource) throws {
        let restore = configure(nil)
        defer { restore() }
        let initial = TestFixtures.isolatedSessionManager()
        receive(initial, state: .permission)
        try snooze(initial)
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: initial.dispositionStore)
        receive(manager, state: .working, event: "PostToolUse", source: source, at: 2)
        #expect(try row(manager).state == .working)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
    }

    @Test(arguments: [StatusSource.hydration, .reconciliation, .live])
    func missingOrUnknownBindingEvidenceKeepsSnooze(source: StatusSource) throws {
        let restore = configure(nil)
        defer { restore() }
        let initial = TestFixtures.isolatedSessionManager()
        receive(initial, state: .working, turns: 4)
        try snooze(initial)
        let stored = initial.dispositionStore.disposition(for: identity)
        for (binding, turns, timestamped) in [("binding", 5, false), ("unknown", 100, true)] {
            let manager = TestFixtures.isolatedSessionManager(dispositionStore: initial.dispositionStore)
            receive(manager, state: .working, event: "PreToolUse", source: source,
                    binding: binding, turns: turns, at: 2, timestamped: timestamped)
            #expect(try row(manager).disposition == stored)
        }
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: initial.dispositionStore)
        receive(manager, source: source, at: 2)
        #expect(try row(manager).disposition == stored)
    }

    @Test func staleHydratedAwaitingPhaseCannotTurnBusyReplayIntoNewWork() throws {
        let restore = configure(nil)
        defer { restore() }
        let initial = TestFixtures.isolatedSessionManager()
        receive(initial, state: .working, turns: 4)
        try snooze(initial)
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: initial.dispositionStore)
        receive(manager, source: .hydration, turns: 3, at: 2, observedAt: start - 1)
        #expect(try row(manager).state == .backburner)
        receive(manager, state: .working, event: "PreToolUse", turns: 4, at: 3)
        #expect(try row(manager).state == .working)
        #expect(try row(manager).snoozedUntil == start + 100)
    }

    @Test func timestampLessBusyPromptCannotProveAnotherTurn() throws {
        let restore = configure(nil)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, state: .working, event: "UserPromptSubmit", binding: nil, timestamped: false)
        try snooze(manager)
        receive(manager, state: .working, event: "UserPromptSubmit", binding: nil, at: 2, timestamped: false)
        #expect(try row(manager).snoozedUntil == start + 100)
        #expect(try row(manager).turnCount == 1)
        receive(manager, binding: nil, at: 3, timestamped: false)
        receive(manager, state: .working, event: "UserPromptSubmit", binding: nil, at: 4, timestamped: false)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
        #expect(try row(manager).turnCount == 2)
    }

    @Test(arguments: [SessionState.idle, .working])
    func legacyAntigravityFirstLiveObservationIsConservative(initial: SessionState) throws {
        let restore = configure(nil)
        defer { restore() }
        let original = TestFixtures.isolatedSessionManager()
        receive(original, agent: "antigravity", state: initial, binding: nil, timestamped: false)
        try snooze(original)
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: original.dispositionStore)
        receive(manager, agent: "antigravity", state: .working, event: "PreInvocation",
                binding: nil, at: 2, timestamped: false)
        #expect(try row(manager).state == .working)
        #expect(try row(manager).isSnoozed == (initial == .working))
        receive(manager, agent: "antigravity", binding: nil, at: 3, timestamped: false)
        receive(manager, agent: "antigravity", state: .working, event: "PreInvocation",
                binding: nil, at: 4, timestamped: false)
        #expect(try row(manager).isSnoozed == false)
        #expect(try row(manager).state == .working)
    }

    @Test func duplicatesKeepIndependentActualPhasesAndBaseline() throws {
        let restore = configure(false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, turns: 4)
        receive(manager, pane: "busy", state: .working, event: "UserPromptSubmit", binding: "busy-binding", turns: 8)
        receive(manager, pane: "compact", state: .compacting, binding: "compact-binding", turns: 2)
        try snooze(manager)
        let stored = try #require(manager.dispositionStore.disposition(for: identity).snooze)
        #expect(stored.turnsByBinding == ["binding": 4, "busy-binding": 8, "compact-binding": 2])
        #expect(stored.awaitingByBinding == ["binding": true, "busy-binding": false, "compact-binding": false])
        #expect(stored.observedAtByBinding == ["binding": start, "busy-binding": start, "compact-binding": start])
        #expect(try row(manager).state == .backburner)
        #expect(try row(manager, "busy").state == .working)
        #expect(try row(manager, "compact").state == .compacting)
        receive(manager, pane: "busy", state: .permission, event: "PermissionRequest",
                binding: "busy-binding", turns: 8, at: 3)
        manager.setSessionHidden(sessionID: "busy", isHidden: true)
        manager.setSessionPrioritized(sessionID: "compact", isPrioritized: true)
        #expect(manager.sessions.allSatisfy { $0.disposition.snooze == stored && $0.isHidden && $0.isPrioritized })

        manager.expireSnoozes(now: start + 100)
        #expect(try row(manager).state == .idle)
        #expect(try row(manager, "busy").state == .permission)
        #expect(try row(manager, "busy").busyTimeToday == 3)
        #expect(try row(manager, "compact").state == .compacting)
        #expect(try row(manager, "compact").lastBecameWorking == start)
        #expect(manager.dispositionStore.disposition(for: identity) == .init(isHidden: true, isPrioritized: true))
    }

    @Test func transientSetAndClearMigrateByIdentityWithoutRevivingStoredChoice() throws {
        let restore = configure(false)
        defer { restore() }
        let store = SessionDispositionStore()
        let old = SnoozeDisposition(until: start + 1000, setAt: start, wasAwaitingUser: true)
        store.setDisposition(.init(isHidden: true, snooze: old), for: identity)
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: store)
        receive(manager, conversation: "", binding: nil)
        try snooze(manager)
        let provisional = try row(manager)
        receive(manager, at: 2)
        #expect(try row(manager).snoozedUntil == start + 100)
        #expect(try row(manager).isHidden)
        #expect(manager.setSessionSnooze(for: provisional, until: start + 200, now: start + 3))
        #expect(try row(manager).snoozedUntil == start + 200)

        let missing = AgentSessionIdentity(agent: "codex", agentSessionID: "missing")
        store.setDisposition(.init(isHidden: true, snooze: old), for: missing)
        receive(manager, pane: "transient", conversation: "", binding: nil)
        try snooze(manager, pane: "transient", until: 10)
        manager.expireSnoozes(now: start + 10)
        receive(manager, pane: "transient", conversation: "missing", binding: "other", at: 11)
        #expect(try row(manager, "transient").state == .idle)
        #expect(store.disposition(for: missing) == .init(isHidden: true))
    }

    @Test func explicitTransientClearOnlyRemovesTimedIntentAndManualShelvingConvertsIt() throws {
        let restore = configure(nil)
        defer { restore() }
        let store = SessionDispositionStore()
        let manual = BackburnerDisposition(wasAwaitingUser: true, backburneredAt: start)
        store.setDisposition(.init(isHidden: true, backburner: manual), for: identity)
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: store)
        receive(manager, conversation: "", binding: nil)
        #expect(try manager.setSessionSnooze(for: row(manager), until: nil, now: start + 1))
        receive(manager, at: 2)
        #expect(try row(manager).state == .backburner)
        #expect(store.disposition(for: identity) == .init(isHidden: true, backburner: manual))

        let timed = AgentSessionIdentity(agent: "codex", agentSessionID: "timed")
        store.setDisposition(.init(isHidden: false, snooze: .init(
            until: start + 100, setAt: start, wasAwaitingUser: true
        )), for: timed)
        receive(manager, pane: "other", conversation: "", binding: nil)
        manager.backburnerSession(terminalSessionID: "other", now: start + 1)
        receive(manager, pane: "other", conversation: "timed", binding: "other-binding", at: 2)
        #expect(try row(manager, "other").isManuallyBackburnered)
        #expect(store.disposition(for: timed) == .init(isHidden: false, backburner: .init(
            wasAwaitingUser: true, backburneredAt: start + 1
        )))

        let cleared = AgentSessionIdentity(agent: "codex", agentSessionID: "cleared")
        store.setDisposition(.init(isHidden: true, snooze: .init(
            until: start + 100, setAt: start, wasAwaitingUser: true
        )), for: cleared)
        receive(manager, pane: "third", conversation: "", binding: nil)
        #expect(try manager.setSessionSnooze(for: row(manager, "third"), until: nil, now: start + 1))
        receive(manager, pane: "third", conversation: "cleared", binding: "third-binding", at: 2)
        #expect(try row(manager, "third").state == .idle)
        #expect(store.disposition(for: cleared) == .init(isHidden: true))
    }

    @Test func replacementAndRemovalKeepTheOriginalEditorTargetAndResetInvalidatesIt() throws {
        let restore = configure(false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager)
        let captured = try row(manager)
        let generation = manager.sessionResetGeneration
        try snooze(manager)
        receive(manager, conversation: "new", event: "SessionStart", at: 2)
        #expect(try row(manager).state == .idle)
        #expect(manager.setSessionSnooze(
            for: captured, until: start + 200, now: start + 3, expectedResetGeneration: generation
        ))
        #expect(manager.dispositionStore.disposition(for: identity).snooze?.until == start + 200)
        #expect(try row(manager).disposition == .empty)
        manager.dismissSession(sessionID: "pane", now: start + 4)
        receive(manager, pane: "restored", at: 5)
        #expect(try row(manager, "restored").snoozedUntil == start + 200)
        manager.clearAllSessions(now: start + 6)
        #expect(manager.dispositionStore.disposition(for: identity).snooze?.until == start + 200)
        manager.completeSessionReset(now: start + 7)
        #expect(manager.dispositionStore.dispositions.isEmpty)
        #expect(manager.setSessionSnooze(
            for: captured, until: start + 300, now: start + 8, expectedResetGeneration: generation
        ) == false)
    }

    @Test func invalidDeadlineAndRemovedProvisionalTargetRejectWithoutMutation() throws {
        let restore = configure(nil)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager)
        let target = try row(manager)
        try snooze(manager)
        let saved = try row(manager).disposition
        for invalid in [start, start + 1, Date(timeIntervalSinceReferenceDate: .infinity),
                        Date(timeIntervalSinceReferenceDate: .nan)] {
            #expect(manager.setSessionSnooze(for: target, until: invalid, now: start + 1) == false)
            #expect(try row(manager).disposition == saved)
        }
        receive(manager, pane: "temporary", conversation: "", binding: nil)
        let provisional = try row(manager, "temporary")
        manager.removeSession(sessionID: "temporary", now: start + 2)
        receive(manager, pane: "temporary", conversation: "new", binding: "new", at: 3)
        #expect(manager.setSessionSnooze(for: provisional, until: start + 100, now: start + 4) == false)
        #expect(try row(manager, "temporary").state == .idle)
    }

    @Test func dueLiveAndOfflineDispositionsExpireInOneWrite() throws {
        let restore = configure(false)
        defer { restore() }
        let suite = "JugglerTests.SnoozeExpiry.\(UUID().uuidString)"
        let defaults = try #require(SessionStoreCountingDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionDispositionStore(defaults: defaults)
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: store)
        receive(manager)
        receive(manager, pane: "duplicate", state: .permission, binding: "duplicate")
        receive(manager, pane: "offline", conversation: "offline", binding: "offline")
        receive(manager, pane: "future", conversation: "future", binding: "future")
        try snooze(manager)
        try snooze(manager, pane: "offline")
        try snooze(manager, pane: "future", until: 200)
        manager.setSessionHidden(sessionID: "offline", isHidden: true)
        manager.setSessionPrioritized(sessionID: "duplicate", isPrioritized: true)
        manager.dismissSession(sessionID: "offline", now: start + 2)
        let before = defaults.dispositionWrites

        manager.expireSnoozes(now: start + 100)

        let reloaded = SessionDispositionStore(defaults: defaults)
        #expect(defaults.dispositionWrites == before + 1)
        #expect(reloaded.disposition(for: identity) == .init(isHidden: false, isPrioritized: true))
        #expect(reloaded.disposition(for: .init(agent: "codex", agentSessionID: "offline")) == .init(isHidden: true))
        #expect(try row(manager, "duplicate").state == .permission)
        #expect(try row(manager).state == .idle)
        #expect(try row(manager, "future").snoozedUntil == start + 200)
    }

    @Test func overdueStoredSnoozeHydratesActualPhaseWithoutManualBackburner() throws {
        let restore = configure(false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager)
        try snooze(manager)
        manager.clearAllSessions(now: start + 2)
        receive(manager, state: .permission, source: .hydration, at: 100)
        #expect(try row(manager).state == .permission)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
    }

    @Test(arguments: QueueOrderMode.allCases)
    func expiryUsesNormalQueuePlacement(mode: QueueOrderMode) throws {
        let restore = configure(false)
        defer { restore() }
        UserDefaults.standard.set(mode.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, pane: "plain", conversation: "plain", binding: "plain")
        receive(manager, pane: "waiting", conversation: "waiting", binding: "waiting", at: 1)
        receive(manager, pane: "permission", conversation: "permission", state: .permission, binding: "perm", at: 2)
        manager.setSessionPrioritized(sessionID: "waiting", isPrioritized: true)
        try snooze(manager, pane: "waiting", at: 3)
        #expect(manager.cyclableSessions.map(\.id) == (mode.reordersQueue ? ["permission", "plain"] : [
            "plain",
            "permission"
        ]))
        manager.expireSnoozes(now: start + 100)
        let expected = mode.reordersQueue ? ["permission", "waiting", "plain"] : ["plain", "waiting", "permission"]
        #expect(manager.cyclableSessions.map(\.id) == expected)
        #expect(try row(manager, "waiting").isPrioritized)
    }

    @Test(arguments: [SessionState.working, .compacting], [SessionState.idle, .permission])
    func perRowReactivationIsQuietAndAllIgnoresTimedSnoozes(busy: SessionState, waiting: SessionState) throws {
        let restore = configure(false)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.autoRestartOnIdle)
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, state: waiting)
        receive(manager, pane: "busy", conversation: "busy", state: busy, binding: "busy")
        try snooze(manager)
        try snooze(manager, pane: "busy")
        let restarts = Mutex(0)
        let observer = NotificationCenter.default
            .addObserver(forName: .shouldAutoRestart, object: nil, queue: nil) { _ in
                restarts.withLock { $0 += 1 }
            }
        defer { NotificationCenter.default.removeObserver(observer) }
        let list = SessionListController()
        list.reactivateAll(sessionManager: manager)
        #expect(manager.sessions.allSatisfy { $0.isSnoozed })

        list.setSelection(toSessionID: "busy", syncColor: false, sessionManager: manager)
        list.reactivateSelected(sessionManager: manager)
        list.reactivateSelected(sessionManager: manager)
        #expect(try row(manager, "busy").state == busy)
        #expect(try row(manager, "busy").lastBecameWorking == start)
        #expect(try row(manager, "busy").busyTimeToday == 0)
        list.setSelection(toSessionID: "pane", syncColor: false, sessionManager: manager)
        list.reactivateSelected(sessionManager: manager)
        list.reactivateSelected(sessionManager: manager)
        #expect(try row(manager).state == waiting)
        #expect(manager.dispositionStore.dispositions.isEmpty)
        #expect(restarts.withLock { $0 } == 0)
    }

    @Test func snoozingABusyAnchorDisablesDeferredAutomationWithoutLosingExplicitFocus() throws {
        let restore = configure(false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager)
        receive(manager, pane: "other", conversation: "other", binding: "other")
        manager.updateFocusedSession(terminalSessionID: "pane")
        receive(manager, state: .working, event: "UserPromptSubmit", at: 1)
        #expect(manager.lastActiveSessionID == "pane")
        try snooze(manager, at: 2)
        #expect(manager.lastActiveSessionID == nil)
        #expect(manager.focusedSessionID == "pane")
        #expect(manager.currentSession?.id == "other")
        #expect(manager.makeAutomaticActivation(.advance, sessionID: "pane") == nil)
        #expect(manager.cycleForward(now: start + 3)?.id == "other")
        receive(manager, at: 4)
        #expect(try row(manager).state == .backburner)
        #expect(manager.cyclableSessions.map(\.id) == ["other"])
    }

    @Test(arguments: [SessionState.idle, .working])
    func convertingTimedToManualUsesAntigravityActualPhase(initial: SessionState) throws {
        let restore = configure(false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, agent: "antigravity", state: initial, binding: nil, timestamped: false)
        try snooze(manager)
        manager.backburnerSession(terminalSessionID: "pane", now: start + 2)
        #expect(try row(manager).state == .backburner)
        #expect(try row(manager).disposition.backburner?.wasAwaitingUser == (initial == .idle))
        #expect(try row(manager).snoozedUntil == nil)
        receive(manager, agent: "antigravity", state: .working, event: "PreInvocation",
                binding: nil, at: 3, timestamped: false)
        #expect(try row(manager).state == (initial == .idle ? .working : .backburner))
    }

    @Test(arguments: [SessionState.working, .compacting])
    func convertingManualToTimedRestoresTheRetainedBusyPhase(busy: SessionState) throws {
        let restore = configure(false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager)
        manager.backburnerSession(terminalSessionID: "pane", now: start + 1)
        receive(manager, state: busy, event: busy == .working ? "PostToolUse" : "PreCompact", at: 2)
        #expect(try row(manager).isManuallyBackburnered)
        #expect(try row(manager).actualState == busy)
        #expect(try row(manager).state == .backburner)

        try snooze(manager, at: 3)
        #expect(try row(manager).actualState == busy)
        #expect(try row(manager).state == busy)
        #expect(try row(manager).lastBecameWorking == start + 3)
        #expect(manager.dispositionStore.disposition(for: identity).backburner == nil)
        #expect(manager.dispositionStore.disposition(for: identity).snooze?.until == start + 100)
        receive(manager, state: .permission, event: "PermissionRequest", at: 8)
        #expect(try row(manager).state == .backburner)
        manager.expireSnoozes(now: start + 100)
        #expect(try row(manager).state == .permission)
        #expect(try row(manager).busyTimeToday == 5)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
    }

    @Test(arguments: [false, true])
    func explicitProvisionalReactivationClearsSavedShelvingWhenIdentityArrives(scripted: Bool) throws {
        let restore = configure(false)
        defer { restore() }
        let store = SessionDispositionStore()
        let saved = SnoozeDisposition(until: start + 100, setAt: start, wasAwaitingUser: true)
        store.setDisposition(.init(isHidden: true, snooze: saved), for: identity)
        let manager = TestFixtures.isolatedSessionManager(dispositionStore: store)
        receive(manager, conversation: "", binding: nil)

        if scripted {
            let id = try row(manager).scriptID
            _ = try manager.execute(.patchSessions(.ids([id]), .init(backburnered: false)))
        } else {
            manager.reactivateSession(terminalSessionID: "pane", now: start + 1)
        }
        receive(manager, at: 2)
        #expect(try row(manager).state == .idle)
        #expect(store.disposition(for: identity) == .init(isHidden: true))
    }

    @Test func scriptedBackburnerAllLeavesSnoozeAndSelectedFalseRestoresOwnPhase() throws {
        let restore = configure(false)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, state: .permission)
        receive(manager, pane: "duplicate", state: .working, binding: "duplicate")
        receive(manager, pane: "manual", conversation: "manual", binding: "manual")
        try snooze(manager)
        manager.backburnerSession(terminalSessionID: "manual", now: start + 2)
        _ = try manager.execute(.patchSessions(.all, .init(backburnered: false)))
        #expect(try row(manager, "manual").state == .idle)
        #expect(try row(manager).snoozedUntil == start + 100)
        #expect(try row(manager, "duplicate").state == .working)
        let id = try row(manager, "duplicate").scriptID
        _ = try manager.execute(.patchSessions(.ids([id]), .init(backburnered: false, isPrioritized: true)))
        #expect(try row(manager).state == .permission)
        #expect(try row(manager, "duplicate").state == .working)
        #expect(manager.sessions.filter { $0.agentSessionIdentity == identity }.allSatisfy { $0.isPrioritized })
        try snooze(manager)
        _ = try manager.execute(.patchSessions(.ids([id]), .init(backburnered: true)))
        #expect(manager.sessions.filter { $0.agentSessionIdentity == identity }
            .allSatisfy { $0.isManuallyBackburnered })
    }

    @Test func bindingRelocationCarriesSnoozeAndAnOpenEditorFollowsIt() async throws {
        let restore = configure(false)
        let restorePermission = preserveDefaults(AppStorageKeys.codexIgnorePermissionEvents)
        defer {
            restore()
            restorePermission()
        }
        UserDefaults.standard.set(false, forKey: AppStorageKeys.codexIgnorePermissionEvents)
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { _, _ in })
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            agent: "codex", sessionID: "conversation", terminalSessionID: "pane"
        ))
        let target = try row(manager)
        #expect(manager.setSessionSnooze(for: target, until: .distantFuture, now: start + 1))
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            agent: "codex", event: "PermissionRequest", phase: "permission", observedAt: "2026-09-04T12:00:02Z",
            sessionID: "conversation", terminalSessionID: "4", terminalType: "wezterm"
        ))
        let moved = try row(manager, "wezterm:4")
        #expect(moved.scriptID == target.scriptID)
        #expect(moved.snoozedUntil == .distantFuture)
        #expect(moved.actualState == .permission)
        #expect(manager.setSessionSnooze(for: target, until: nil, now: start + 3))
        #expect(try row(manager, "wezterm:4").state == .permission)
        #expect(manager.sessions.count == 1)
        await server.stop()
    }

    @Test func codexSuppressedPermissionAndOrdinaryNotificationsRespectKeptSnooze() async throws {
        let restore = configure(nil)
        let restorePermission = preserveDefaults(AppStorageKeys.codexIgnorePermissionEvents)
        defer { restore(); restorePermission() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.codexIgnorePermissionEvents)
        let manager = TestFixtures.isolatedSessionManager()
        let notices = Mutex<[String]>([])
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { title, _ in notices.withLock { $0.append(title) } })
        func post(_ event: String, _ phase: String, _ offset: TimeInterval, _ turns: Int) async {
            await server.handleStatusForTesting(TestFixtures.statusJSON(
                agent: "codex", event: event, phase: phase, observedAt: (start + offset).formatted(.iso8601),
                sessionID: "conversation", terminalSessionID: "pane", activity: #"{"turns":\#(turns)}"#
            ))
        }
        await post("UserPromptSubmit", "working", 0, 4)
        #expect(try manager.setSessionSnooze(for: row(manager), until: .distantFuture, now: start + 1))
        await post("UserPromptSubmit", "working", 0, 4)
        #expect(try row(manager).isSnoozed)
        await post("PermissionRequest", "permission", 2, 4)
        #expect(try row(manager).actualState == .working)
        await post("PostToolUse", "working", 3, 4)
        #expect(try row(manager).isSnoozed)
        await post("Stop", "idle", 4, 4)
        #expect(try row(manager).state == .backburner)
        #expect(notices.withLock { $0 }.isEmpty)
        await post("UserPromptSubmit", "working", 5, 5)
        await post("Stop", "idle", 6, 5)
        #expect(try row(manager).state == .idle)
        #expect(notices.withLock { $0 } == ["Session Idle"])
        await server.stop()
    }

    @Test(arguments: [true, false], [nil, #"{"turns":"invalid"}"#] as [String?])
    func missingCountDoesNotReproveObservedTurn(clears: Bool, missingActivity: String?) async throws {
        let restore = configure(clears)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { _, _ in })
        func post(_ event: String, _ offset: TimeInterval, _ activity: String?) async {
            await server.handleStatusForTesting(TestFixtures.statusJSON(
                agent: "codex", event: event, phase: "working", observedAt: (start + offset).formatted(.iso8601),
                sessionID: "conversation", terminalSessionID: "pane", activity: activity
            ))
        }
        await post("UserPromptSubmit", 0, #"{"turns":4}"#)
        #expect(try manager.setSessionSnooze(for: row(manager), until: .distantFuture, now: start + 1))
        await post("UserPromptSubmit", clears ? 0 : 2, #"{"turns":5}"#)
        let count = try row(manager).turnCount
        await post("PostToolUse", 3, missingActivity)
        await post("PostToolUse", 4, #"{"turns":5}"#)
        #expect(try row(manager).isSnoozed)
        #expect(try row(manager).turnCount == count)
        await server.stop()
    }

    @Test(arguments: [true, false], [
        ("UserPromptSubmit", nil),
        ("UserPromptSubmit", #"{"turns":4}"#),
        ("PostToolUse", #"{"turns":5}"#)
    ] as [(String, String?)])
    func busyStatusProvesAnotherTurnIndependentlyOfPromptOrCount(
        clears: Bool, proof: (event: String, activity: String?)
    ) async throws {
        let restore = configure(clears)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { _, _ in })
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            agent: "codex", event: "UserPromptSubmit", phase: "working",
            sessionID: "conversation", terminalSessionID: "pane", activity: #"{"turns":4}"#
        ))
        #expect(try row(manager).turnCount == 1)
        #expect(try manager.setSessionSnooze(for: row(manager), until: .distantFuture, now: start + 1))

        await server.handleStatusForTesting(TestFixtures.statusJSON(
            agent: "codex", event: proof.event, phase: "working", observedAt: (start + 2).formatted(.iso8601),
            sessionID: "conversation", terminalSessionID: "pane", activity: proof.activity
        ))
        #expect(try row(manager).state == .working)
        #expect(try row(manager).turnCount == 2)
        #expect(manager.dispositionStore.disposition(for: identity).snooze?.until == (clears ? nil : .distantFuture))
        await server.stop()
    }

    @Test func conflictingLaterPhaseReplayDoesNotProveWork() throws {
        let restore = configure(true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, state: .working, turns: 4)
        try snooze(manager)
        receive(manager, state: .working, event: "PostToolUse", turns: 4, at: 2)
        receive(manager, state: .permission, event: "PermissionRequest", turns: 4, at: 3, observedAt: start + 2)
        #expect(try row(manager).actualState == .permission)
        receive(manager, state: .working, event: "PostToolUse", turns: 4, at: 4)
        #expect(try row(manager).isSnoozed)
        receive(manager, state: .permission, event: "PermissionRequest", turns: 4, at: 5)
        receive(manager, state: .working, event: "PostToolUse", turns: 4, at: 6)
        #expect(try row(manager).disposition == .empty)
    }

    @Test func unboundMixedPhaseDuplicateReappearanceKeepsSnooze() throws {
        let restore = configure(true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        receive(manager, agent: "antigravity", binding: nil, timestamped: false)
        receive(manager, pane: "busy", agent: "antigravity", state: .working, event: "PreInvocation",
                binding: nil, timestamped: false)
        try snooze(manager)
        manager.dismissSession(sessionID: "busy")
        receive(manager, pane: "busy", agent: "antigravity", state: .working, event: "PreInvocation",
                binding: nil, at: 2, timestamped: false)
        #expect(try row(manager, "busy").snoozedUntil == start + 100)
        #expect(try row(manager).snoozedUntil == start + 100)
    }

    @Test(arguments: ["b1", "b2"])
    func idlessStatusDoesNotAttributeEvidenceToPriorBinding(binding: String) async throws {
        let restore = configure(true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { _, _ in })
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "b1", agent: "codex", event: "UserPromptSubmit", phase: "working",
            sessionID: "conversation", terminalSessionID: "pane", activity: #"{"turns":4}"#
        ))
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: binding, agent: "codex", event: "Stop", phase: "idle",
            observedAt: (start + 1).formatted(.iso8601), sessionID: "", terminalSessionID: "pane",
            activity: #"{"turns":8}"#
        ))
        #expect(try manager.setSessionSnooze(for: row(manager), until: .distantFuture, now: start + 2))
        let scheduled = try #require(row(manager).disposition.snooze)
        #expect(scheduled.turnsByBinding == ["b1": 4])
        #expect(scheduled.observedAtByBinding == ["b1": start])
        #expect(scheduled.awaitingByBinding["b1"] == false)
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "b1", agent: "codex", event: "PostToolUse", phase: "working",
            observedAt: (start + 3).formatted(.iso8601), sessionID: "conversation", terminalSessionID: "pane",
            activity: #"{"turns":4}"#
        ))
        #expect(try row(manager).disposition.snooze == scheduled)
        await server.stop()
    }

    @Test(arguments: [
        (SessionState.idle, SessionState.idle),
        (.idle, .permission),
        (.permission, .idle),
        (.permission, .permission)
    ], [
        (SessionState.working, nil), (.working, 4), (.compacting, nil), (.compacting, 4)
    ] as [(SessionState, Int?)])
    func attributedWaitingPhaseSurvivesIdlessInterposition(
        waiting: (initial: SessionState, idless: SessionState), busy: (state: SessionState, turns: Int?)
    ) async throws {
        let restore = configure(true)
        let restorePermission = preserveDefaults(AppStorageKeys.codexIgnorePermissionEvents)
        defer { restore(); restorePermission() }
        UserDefaults.standard.set(false, forKey: AppStorageKeys.codexIgnorePermissionEvents)
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { _, _ in })
        await postStatus(server, state: waiting.initial,
                         event: waiting.initial == .idle ? "Stop" : "PermissionRequest", at: 0)
        #expect(try manager.setSessionSnooze(for: row(manager), until: .distantFuture, now: start + 1))
        let scheduled = try #require(row(manager).disposition.snooze)
        #expect(scheduled.awaitingByBinding == ["b1": true])

        await postStatus(server, state: waiting.idless,
                         event: waiting.idless == .idle ? "Stop" : "PermissionRequest",
                         at: 2, conversation: "", turns: 9)
        #expect(try row(manager).actualState == waiting.idless)
        #expect(try row(manager).state == .backburner)
        #expect(try row(manager).details.reportedTurns == 4)
        #expect(manager.dispositionStore.disposition(for: identity).snooze == scheduled)

        await postStatus(server, state: busy.state, event: busy.state == .working ? "PostToolUse" : "PreCompact",
                         at: 3, turns: busy.turns)
        #expect(try row(manager).actualState == busy.state)
        #expect(try row(manager).state == busy.state)
        #expect(try row(manager).turnCount == 0)
        #expect(try row(manager).disposition == .empty)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
        await server.stop()
    }

    @Test(arguments: [false, true])
    func idlessInterpositionCannotMakeConflictingReplayReliable(distinctTurn: Bool) async throws {
        let restore = configure(true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { _, _ in })
        await postStatus(server, state: .working, event: "UserPromptSubmit", at: 0)
        #expect(try manager.setSessionSnooze(for: row(manager), until: .distantFuture, now: start + 1))
        let scheduled = try #require(row(manager).disposition.snooze)
        await postStatus(server, state: .working, event: "PostToolUse", at: 2)
        await postStatus(server, state: .idle, event: "Stop", at: 2, conversation: "", turns: 9)
        #expect(try row(manager).actualState == .idle)
        #expect(try row(manager).state == .backburner)
        await postStatus(server, state: .idle, event: "Stop", at: 2)
        await postStatus(server, state: .idle, event: "Stop", at: 2)
        #expect(manager.dispositionStore.disposition(for: identity).snooze == scheduled)
        #expect(try row(manager).turnCount == 1)

        await postStatus(server, state: .working, event: "PostToolUse", at: 3, turns: distinctTurn ? 5 : 4)
        #expect(try row(manager).actualState == .working)
        #expect(try row(manager).state == .working)
        if distinctTurn {
            #expect(try row(manager).turnCount == 2)
            #expect(manager.dispositionStore.disposition(for: identity) == .empty)
        } else {
            #expect(try row(manager).turnCount == 1)
            #expect(try row(manager).disposition.snooze == scheduled)
            #expect(manager.dispositionStore.disposition(for: identity).snooze == scheduled)

            await postStatus(server, state: .idle, event: "Stop", at: 4)
            #expect(try row(manager).state == .backburner)
            await postStatus(server, state: .working, event: "PostToolUse", at: 5)
            #expect(try row(manager).state == .working)
            #expect(try row(manager).turnCount == 1)
            #expect(manager.dispositionStore.disposition(for: identity) == .empty)
        }
        await server.stop()
    }

    @Test func snoozeScheduledDuringIdlessBusyPhaseKeepsRepeatedVerifiedWork() async throws {
        let restore = configure(true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { _, _ in })
        await postStatus(server, state: .idle, event: "Stop", at: 0)
        await postStatus(server, state: .working, event: "PostToolUse", at: 1, conversation: "")
        #expect(try row(manager).actualState == .working)
        #expect(try manager.setSessionSnooze(for: row(manager), until: .distantFuture, now: start + 2))
        let scheduled = try #require(row(manager).disposition.snooze)
        #expect(scheduled.awaitingByBinding == ["b1": false])

        await postStatus(server, state: .working, event: "PostToolUse", at: 3)
        #expect(try row(manager).state == .working)
        #expect(manager.dispositionStore.disposition(for: identity).snooze == scheduled)
        await postStatus(server, state: .idle, event: "Stop", at: 4)
        #expect(try row(manager).state == .backburner)
        await postStatus(server, state: .working, event: "PostToolUse", at: 5)
        #expect(try row(manager).state == .working)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
        await server.stop()
    }

    @Test(arguments: [StatusSource.live, .hydration])
    func idlessStatusRetainsTimedSnoozeAndStillUpdatesDisplayedPhase(source: StatusSource) async throws {
        let restore = configure(true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { _, _ in })
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "b1", agent: "codex", event: "UserPromptSubmit", phase: "working",
            sessionID: "conversation", terminalSessionID: "pane", activity: #"{"turns":4}"#
        ))
        #expect(try manager.setSessionSnooze(for: row(manager), until: .distantFuture, now: start + 1))
        let scheduled = try #require(row(manager).disposition.snooze)
        let count = try row(manager).turnCount
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "b1", agent: "codex", event: "PostToolUse", phase: "working",
            observedAt: (start + 2).formatted(.iso8601), sessionID: "conversation", terminalSessionID: "pane",
            activity: #"{"turns":4}"#
        ))

        for (state, event, offset) in [(SessionState.idle, "Stop", 3.0), (.working, "UserPromptSubmit", 4.0)] {
            let body = TestFixtures.statusJSON(
                bindingId: "b1", agent: "codex", event: event, phase: state.rawValue,
                observedAt: (start + offset).formatted(.iso8601), sessionID: "", terminalSessionID: "pane",
                activity: #"{"turns":5}"#
            )
            let status = try JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(body.utf8))
            await server.handleStatus(status, source: source)
            #expect(try row(manager).actualState == state)
            #expect(try row(manager).state == (state == .idle ? .backburner : .working))
            #expect(try row(manager).turnCount == count)
            #expect(try row(manager).details.reportedTurns == 4)
            #expect(manager.dispositionStore.disposition(for: identity).snooze == scheduled)
        }

        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "b1", agent: "codex", event: "UserPromptSubmit", phase: "working",
            observedAt: (start + 2).formatted(.iso8601), sessionID: "conversation", terminalSessionID: "pane",
            activity: #"{"turns":4}"#
        ))
        #expect(manager.dispositionStore.disposition(for: identity).snooze == scheduled)
        #expect(try row(manager).turnCount == count)

        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "b1", agent: "codex", event: "UserPromptSubmit", phase: "working",
            observedAt: (start + 5).formatted(.iso8601), sessionID: "conversation", terminalSessionID: "pane",
            activity: #"{"turns":5}"#
        ))
        #expect(try row(manager).state == .working)
        #expect(try row(manager).turnCount == count + 1)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
        await server.stop()
    }

    @Test func idlessHydrationDoesNotWakeManualBackburner() async throws {
        let restore = configure(true)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { _, _ in })
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "b1", agent: "codex", sessionID: "conversation", terminalSessionID: "pane",
            activity: #"{"turns":4}"#
        ))
        manager.backburnerSession(terminalSessionID: "pane", now: start + 1)
        let saved = try #require(row(manager).disposition.backburner)
        let body = TestFixtures.statusJSON(
            bindingId: "b1", agent: "codex", event: "Stop", phase: "idle",
            observedAt: (start + 2).formatted(.iso8601), sessionID: "", terminalSessionID: "pane",
            activity: #"{"turns":5}"#
        )
        try await server.handleStatus(JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(body.utf8)),
                                      source: .hydration)
        #expect(try row(manager).state == .backburner)
        #expect(manager.dispositionStore.disposition(for: identity).backburner == saved)

        let confirmed = TestFixtures.statusJSON(
            bindingId: "b1", agent: "codex", event: "Stop", phase: "idle",
            observedAt: (start + 3).formatted(.iso8601), sessionID: "conversation", terminalSessionID: "pane",
            activity: #"{"turns":5}"#
        )
        try await server.handleStatus(JSONDecoder().decode(HooklinesinkerStatus.self, from: Data(confirmed.utf8)),
                                      source: .hydration)
        #expect(try row(manager).state == .idle)
        #expect(manager.dispositionStore.disposition(for: identity) == .empty)
        await server.stop()
    }

    @Test func legacyHookKeepsBusySnoozeThroughRepeatedPreInvocation() async throws {
        let restore = configure(nil)
        defer { restore() }
        let manager = TestFixtures.isolatedSessionManager()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry(),
                                notificationSink: { _, _ in })
        func post(_ event: String) async {
            let body = """
            {"agent":"antigravity","event":"\(event)","hookInput":{"session_id":"conversation"},
            "terminal":{"sessionId":"pane","cwd":"/test","terminalType":"iterm2"}}
            """
            _ = await server.processRequest(HTTPRequest(method: "POST", path: "/hook", body: body))
        }
        await post("PreInvocation")
        #expect(try manager.setSessionSnooze(for: row(manager), until: .distantFuture, now: start + 1))
        await post("PreInvocation")
        #expect(try row(manager).state == .working)
        #expect(try row(manager).turnCount == 1)
        #expect(try row(manager).isSnoozed)
        await post("Stop")
        #expect(try row(manager).state == .backburner)
        await post("PreInvocation")
        #expect(try row(manager).state == .working)
        #expect(try row(manager).turnCount == 2)
        await server.stop()
    }
}
