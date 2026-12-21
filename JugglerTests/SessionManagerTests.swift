import Foundation
@testable import Juggler
import Testing

@MainActor
private func freshNoteManager() -> (SessionManager, SessionNoteStore, () -> Void) {
    let suite = "SessionManagerNotes-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let noteStore = SessionNoteStore(defaults: defaults)
    return (
        SessionManager(noteStore: noteStore),
        noteStore,
        { defaults.removePersistentDomain(forName: suite) }
    )
}

@Suite("SessionManager")
struct SessionManagerTests {
    // MARK: - reorderForMode Tests

    @Test func reorderForMode_static_sortsByStartedAt() {
        let manager = SessionManager()
        let t1 = Date(timeIntervalSince1970: 100)
        let t2 = Date(timeIntervalSince1970: 200)
        let t3 = Date(timeIntervalSince1970: 300)

        var s1 = makeSession("s1")
        s1.startedAt = t1
        var s2 = makeSession("s2")
        s2.startedAt = t2
        var s3 = makeSession("s3")
        s3.startedAt = t3

        manager.testSetSessions([s2, s3, s1])

        manager.reorderForMode(.static)

        #expect(manager.sessions[0].terminalSessionID == "s1")
        #expect(manager.sessions[1].terminalSessionID == "s2")
        #expect(manager.sessions[2].terminalSessionID == "s3")
    }

    @Test func reorderForMode_fair_idleThenBusyThenBackburner() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("back", state: .backburner),
            makeSession("busy", state: .working),
            makeSession("idle", state: .idle)
        ])

        manager.reorderForMode(.fair)

        #expect(manager.sessions[0].state == .idle)
        #expect(manager.sessions[1].state == .working)
        #expect(manager.sessions[2].state == .backburner)
    }

    @Test func reorderForMode_fair_sortsIdleByLastBecameIdle_oldestFirst() {
        let manager = SessionManager()
        let earlier = Date(timeIntervalSince1970: 100)
        let later = Date(timeIntervalSince1970: 200)

        var s1 = makeSession("s1")
        s1.lastBecameIdle = later
        var s2 = makeSession("s2")
        s2.lastBecameIdle = earlier

        manager.testSetSessions([s1, s2])

        manager.reorderForMode(.fair)

        #expect(manager.sessions[0].terminalSessionID == "s2")
        #expect(manager.sessions[1].terminalSessionID == "s1")
    }

    @Test func reorderForMode_prio_sortsIdleByLastBecameIdle_newestFirst() {
        let manager = SessionManager()
        let earlier = Date(timeIntervalSince1970: 100)
        let later = Date(timeIntervalSince1970: 200)

        var s1 = makeSession("s1")
        s1.lastBecameIdle = earlier
        var s2 = makeSession("s2")
        s2.lastBecameIdle = later

        manager.testSetSessions([s1, s2])

        manager.reorderForMode(.prio)

        #expect(manager.sessions[0].terminalSessionID == "s2")
        #expect(manager.sessions[1].terminalSessionID == "s1")
    }

    @Test @MainActor func reorderForMode_fair_permissionFirst_partitionsCyclableQueueAndPreservesFairOrder() {
        let restore = preserveDefaults(AppStorageKeys.prioritizePermissionSessions)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        var idleFirst = makeSession("idleFirst", state: .idle)
        idleFirst.lastBecameIdle = Date(timeIntervalSince1970: 50)
        var permissionFirst = makeSession("permissionFirst", state: .permission)
        permissionFirst.lastBecameIdle = Date(timeIntervalSince1970: 100)
        var idleSecond = makeSession("idleSecond", state: .idle)
        idleSecond.lastBecameIdle = Date(timeIntervalSince1970: 150)
        var permissionSecond = makeSession("permissionSecond", state: .permission)
        permissionSecond.lastBecameIdle = Date(timeIntervalSince1970: 200)

        let manager = SessionManager()
        manager.testSetSessions([permissionSecond, idleSecond, permissionFirst, idleFirst])

        manager.reorderForMode(.fair)

        #expect(manager.sessions.map(\.terminalSessionID)
            == ["permissionFirst", "permissionSecond", "idleFirst", "idleSecond"])
    }

    @Test @MainActor func reorderForMode_prio_permissionFirst_partitionsCyclableQueueAndPreservesPrioOrder() {
        let restore = preserveDefaults(AppStorageKeys.prioritizePermissionSessions)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        var idleFirst = makeSession("idleFirst", state: .idle)
        idleFirst.lastBecameIdle = Date(timeIntervalSince1970: 50)
        var permissionFirst = makeSession("permissionFirst", state: .permission)
        permissionFirst.lastBecameIdle = Date(timeIntervalSince1970: 100)
        var idleSecond = makeSession("idleSecond", state: .idle)
        idleSecond.lastBecameIdle = Date(timeIntervalSince1970: 150)
        var permissionSecond = makeSession("permissionSecond", state: .permission)
        permissionSecond.lastBecameIdle = Date(timeIntervalSince1970: 200)

        let manager = SessionManager()
        manager.testSetSessions([idleFirst, permissionFirst, idleSecond, permissionSecond])

        manager.reorderForMode(.prio)

        #expect(manager.sessions.map(\.terminalSessionID)
            == ["permissionSecond", "permissionFirst", "idleSecond", "idleFirst"])
    }

    @Test @MainActor func reorderForPermissionPriority_disablingRestoresUnifiedQueueOrder() {
        let restore = preserveDefaults(AppStorageKeys.prioritizePermissionSessions)
        defer { restore() }
        var idleFirst = makeSession("idleFirst", state: .idle)
        idleFirst.lastBecameIdle = Date(timeIntervalSince1970: 50)
        var permission = makeSession("permission", state: .permission)
        permission.lastBecameIdle = Date(timeIntervalSince1970: 100)
        var idleSecond = makeSession("idleSecond", state: .idle)
        idleSecond.lastBecameIdle = Date(timeIntervalSince1970: 150)

        let manager = SessionManager()
        manager.testSetSessions([idleSecond, permission, idleFirst])

        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)
        manager.reorderForPermissionPriority(true, mode: .fair)
        #expect(manager.sessions.map(\.terminalSessionID) == ["permission", "idleSecond", "idleFirst"])

        manager.reorderForPermissionPriority(false, mode: .fair)

        #expect(manager.sessions.map(\.terminalSessionID) == ["idleFirst", "permission", "idleSecond"])
    }

    @Test @MainActor func reorderForMode_staticAndGrouped_ignorePermissionFirst() {
        let restore = preserveDefaults(AppStorageKeys.prioritizePermissionSessions)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        var idle = makeSession("idle", state: .idle)
        idle.startedAt = Date(timeIntervalSince1970: 100)
        var permission = makeSession("permission", state: .permission)
        permission.startedAt = Date(timeIntervalSince1970: 200)

        let manager = SessionManager()
        manager.testSetSessions([permission, idle])

        manager.reorderForMode(.static)
        #expect(manager.sessions.map(\.terminalSessionID) == ["idle", "permission"])

        manager.testSetSessions([permission, idle])
        manager.reorderForMode(.grouped)
        #expect(manager.sessions.map(\.terminalSessionID) == ["idle", "permission"])
    }

    @Test @MainActor func staticAndGrouped_permissionStateChangesPreserveIdleTimestamp() {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)
        let timestamp = Date(timeIntervalSince1970: 100)

        for mode in [QueueOrderMode.static, .grouped] {
            UserDefaults.standard.set(mode.rawValue, forKey: AppStorageKeys.queueOrderMode)
            var session = makeSession("session", state: .idle)
            session.lastBecameIdle = timestamp
            let manager = SessionManager()
            manager.testSetSessions([session])

            manager.testApplyStateChange(sessionID: "session", from: .idle, to: .permission)

            #expect(manager.sessions[0].lastBecameIdle == timestamp)
        }
    }

    @Test @MainActor func reorderForPermissionPriority_enablingPreservesManualOrderWithinBands() {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(false, forKey: AppStorageKeys.prioritizePermissionSessions)

        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("permission1", state: .permission),
            makeSession("idle1", state: .idle),
            makeSession("permission2", state: .permission),
            makeSession("idle2", state: .idle)
        ])
        manager.moveSessionToBackOfQueue(sessionID: "permission1")

        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)
        manager.reorderForPermissionPriority(true, mode: .fair)

        #expect(manager.sessions.map(\.terminalSessionID)
            == ["permission2", "permission1", "idle1", "idle2"])
    }

    @Test @MainActor func migrateLegacyQueueOrderModeValues_filoToFair() {
        let suiteName = "migrate-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("filo", forKey: "queueOrderMode")
        SessionManager.migrateLegacyQueueOrderModeValues(in: defaults)
        #expect(defaults.string(forKey: "queueOrderMode") == QueueOrderMode.fair.rawValue)
    }

    @Test @MainActor func migrateLegacyQueueOrderModeValues_fifoToPrio() {
        let suiteName = "migrate-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("fifo", forKey: "queueOrderMode")
        SessionManager.migrateLegacyQueueOrderModeValues(in: defaults)
        #expect(defaults.string(forKey: "queueOrderMode") == QueueOrderMode.prio.rawValue)
    }

    @Test @MainActor func migrateLegacyQueueOrderModeValues_unknownValue_untouched() {
        let suiteName = "migrate-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("static", forKey: "queueOrderMode")
        SessionManager.migrateLegacyQueueOrderModeValues(in: defaults)
        #expect(defaults.string(forKey: "queueOrderMode") == "static")
    }

    // MARK: - addOrUpdateSession Tests

    @Test @MainActor func addOrUpdateSession_newSession_appendsToList() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "claude-1",
            terminalSessionID: "w0t0p0:abc",
            projectPath: "/test/project",
            state: .idle
        )

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].terminalSessionID == "w0t0p0:abc")
        #expect(manager.sessions[0].projectPath == "/test/project")
        #expect(manager.sessions[0].state == .idle)
    }

    @Test @MainActor func addSession_hydratesPersistedConversationNote() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        let key = SessionNoteKey(agent: "codex", agentSessionID: "conversation-1")
        store.setNote("Fix parser", for: key)

        manager.addOrUpdateSession(
            agentSessionID: "conversation-1", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )

        #expect(manager.sessions[0].note == "Fix parser")
    }

    @Test @MainActor func sameConversationInAnotherPaneRestoresNote() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        store.setNote("Resume this", for: .init(agent: "pi", agentSessionID: "conversation-1"))

        manager.addOrUpdateSession(
            agentSessionID: "conversation-1", terminalSessionID: "other-pane",
            agent: "pi", projectPath: "/project", state: .idle
        )

        #expect(manager.sessions[0].note == "Resume this")
    }

    @Test @MainActor func newConversationInSamePaneDoesNotInheritOldNote() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        manager.addOrUpdateSession(
            agentSessionID: "old", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )
        _ = manager.updateNote(for: manager.sessions[0], note: "Old task")

        manager.addOrUpdateSession(
            agentSessionID: "new", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )

        #expect(manager.sessions[0].agentSessionID == "new")
        #expect(manager.sessions[0].note == nil)
        #expect(store.note(for: .init(agent: "codex", agentSessionID: "old")) == "Old task")
    }

    @Test @MainActor func newConversationInSamePaneLoadsItsOwnStoredNote() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        store.setNote("New task", for: .init(agent: "codex", agentSessionID: "new"))
        manager.addOrUpdateSession(
            agentSessionID: "old", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )
        _ = manager.updateNote(for: manager.sessions[0], note: "Old task")

        manager.addOrUpdateSession(
            agentSessionID: "new", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )

        #expect(manager.sessions[0].note == "New task")
    }

    @Test @MainActor func transientIDLessNotePersistsWhenIdentityArrives() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        manager.addOrUpdateSession(
            agentSessionID: "", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )
        _ = manager.updateNote(for: manager.sessions[0], note: "Transient task")

        manager.addOrUpdateSession(
            agentSessionID: "conversation-1", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )

        #expect(manager.sessions[0].note == "Transient task")
        #expect(store.note(for: .init(agent: "codex", agentSessionID: "conversation-1")) == "Transient task")
    }

    @Test @MainActor func differentAgentInSamePaneDoesNotInheritEqualConversationIDNote() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        manager.addOrUpdateSession(
            agentSessionID: "shared-id", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )
        _ = manager.updateNote(for: manager.sessions[0], note: "Codex task")

        manager.addOrUpdateSession(
            agentSessionID: "shared-id", terminalSessionID: "pane-1",
            agent: "pi", projectPath: "/project", state: .idle
        )

        #expect(manager.sessions[0].agent == "pi")
        #expect(manager.sessions[0].agentSessionID == "shared-id")
        #expect(manager.sessions[0].note == nil)
        #expect(store.note(for: .init(agent: "codex", agentSessionID: "shared-id")) == "Codex task")
    }

    @Test @MainActor func delayedLifecycleEventDoesNotReclaimPaneFromCurrentConversation() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        store.setNote("Old task", for: .init(agent: "codex", agentSessionID: "old"))
        store.setNote("Current task", for: .init(agent: "pi", agentSessionID: "current"))
        manager.addOrUpdateSession(
            agentSessionID: "old", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle, event: "SessionStart"
        )
        manager.addOrUpdateSession(
            agentSessionID: "current", terminalSessionID: "pane-1",
            agent: "pi", projectPath: "/project", state: .working, event: "session_start"
        )

        manager.addOrUpdateSession(
            agentSessionID: "old", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle, event: "Stop"
        )

        #expect(manager.sessions[0].agentSessionIdentity == .init(agent: "pi", agentSessionID: "current"))
        #expect(manager.sessions[0].state == .working)
        #expect(manager.sessions[0].note == "Current task")
    }

    @Test @MainActor func transientIDLessNoteDoesNotMigrateAcrossAgentChange() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        manager.addOrUpdateSession(
            agentSessionID: "", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )
        _ = manager.updateNote(for: manager.sessions[0], note: "Codex task")

        manager.addOrUpdateSession(
            agentSessionID: "pi-conversation", terminalSessionID: "pane-1",
            agent: "pi", projectPath: "/project", state: .idle
        )

        #expect(manager.sessions[0].agent == "pi")
        #expect(manager.sessions[0].note == nil)
        #expect(store.notes.isEmpty)
    }

    @Test @MainActor func clearingNoteUpdatesLiveDuplicatesAndStore() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        manager.addOrUpdateSession(
            agentSessionID: "shared", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )
        manager.addOrUpdateSession(
            agentSessionID: "shared", terminalSessionID: "pane-2",
            agent: "codex", projectPath: "/project", state: .idle
        )
        _ = manager.updateNote(for: manager.sessions[0], note: "Shared task")
        #expect(manager.sessions.map(\.note) == ["Shared task", "Shared task"])
        _ = manager.updateNote(for: manager.sessions[1], note: "  ")

        #expect(manager.sessions.allSatisfy { $0.note == nil })
        #expect(store.note(for: .init(agent: "codex", agentSessionID: "shared")) == nil)
    }

    @Test @MainActor func idlessNoteDoesNotCreatePersistentTerminalKey() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        manager.addOrUpdateSession(
            agentSessionID: "", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )

        #expect(manager.updateNote(for: manager.sessions[0], note: "Transient") == true)
        #expect(manager.sessions[0].note == "Transient")
        #expect(store.notes.isEmpty)
    }

    @Test @MainActor func disappearedDurableTargetCanStillSaveForResume() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        manager.addOrUpdateSession(
            agentSessionID: "conversation-1", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )
        let target = manager.sessions[0]
        manager.removeSession(sessionID: target.id)

        #expect(manager.updateNote(for: target, note: "Resume later") == true)
        let key = SessionNoteKey(agent: "codex", agentSessionID: "conversation-1")
        #expect(store.note(for: key) == "Resume later")
    }

    @Test @MainActor func disappearedIDLessTargetCannotSave() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        manager.addOrUpdateSession(
            agentSessionID: "", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )
        let target = manager.sessions[0]
        manager.removeSession(sessionID: target.id)

        #expect(manager.updateNote(for: target, note: "Unavailable") == false)
        #expect(store.notes.isEmpty)
    }

    @Test @MainActor func durableEditorTargetDoesNotOverwriteReplacementConversation() {
        let (manager, store, cleanup) = freshNoteManager()
        defer { cleanup() }
        manager.addOrUpdateSession(
            agentSessionID: "old", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )
        let oldTarget = manager.sessions[0]
        manager.addOrUpdateSession(
            agentSessionID: "new", terminalSessionID: "pane-1",
            agent: "codex", projectPath: "/project", state: .idle
        )

        #expect(manager.updateNote(for: oldTarget, note: "Old conversation") == true)
        #expect(manager.sessions[0].agentSessionID == "new")
        #expect(manager.sessions[0].note == nil)
        #expect(store.note(for: .init(agent: "codex", agentSessionID: "old")) == "Old conversation")
    }

    @Test(arguments: [SessionState.working, .backburner])
    @MainActor
    func focusedTrackedSessionReturnsTrackedSessionInAnyState(state: SessionState) {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("focused", state: state)])
        manager.isTerminalAppActive = true
        manager.testSetFocusedSessionID("focused")
        manager.frontmostTerminalTypeProvider = { .iterm2 }

        #expect(manager.focusedTrackedSession?.id == "focused")
    }

    @Test @MainActor func focusedTrackedSessionRequiresActiveTerminal() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("focused")])
        manager.testSetFocusedSessionID("focused")
        manager.isTerminalAppActive = false

        #expect(manager.focusedTrackedSession == nil)
    }

    @Test @MainActor func focusedTrackedSessionDoesNotFallBackWhenFocusIsUnknown() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("available")])
        manager.testSetLastActiveSessionID("available")
        manager.testSetFocusedSessionID("unknown")
        manager.isTerminalAppActive = true
        manager.frontmostTerminalTypeProvider = { .iterm2 }

        #expect(manager.focusedTrackedSession == nil)
    }

    @Test @MainActor func focusedTrackedSessionReturnsNilForAmbiguousTerminalIdentity() {
        let manager = SessionManager()
        var first = makeSession("shared-terminal")
        first.tmuxPane = "%1"
        var second = makeSession("shared-terminal")
        second.tmuxPane = "%2"
        manager.testSetSessions([first, second])
        manager.testSetFocusedSessionID("shared-terminal")
        manager.isTerminalAppActive = true
        manager.frontmostTerminalTypeProvider = { .iterm2 }

        #expect(manager.focusedTrackedSession == nil)
    }

    @Test @MainActor func focusedTrackedSessionRequiresFocusFromFrontmostTerminal() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("focused")])
        manager.testSetFocusedSessionID("focused")
        manager.isTerminalAppActive = true
        manager.frontmostTerminalTypeProvider = { .wezterm }

        #expect(manager.focusedTrackedSession == nil)
    }

    /// Navigation follows the rendered section order, not the raw array order.
    @Test func orderedVisibleSessions_fairMode_groupsBySectionFromUngroupedArray() {
        let key = "queueOrderMode"
        let previous = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        let manager = SessionManager()
        // Deliberately ungrouped: idle, working, idle, backburner.
        manager.testSetSessions([
            makeSession("idleA", state: .idle),
            makeSession("work1", state: .working),
            makeSession("idleB", state: .idle),
            makeSession("back1", state: .backburner)
        ])

        let order = manager.orderedVisibleSessions().map(\.terminalSessionID)

        #expect(order == ["idleA", "idleB", "work1", "back1"])
    }

    @Test func orderedVisibleSessions_staticMode_isRawOrder() {
        let key = "queueOrderMode"
        let previous = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(QueueOrderMode.static.rawValue, forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        let manager = SessionManager()
        let raw = [
            makeSession("idleA", state: .idle),
            makeSession("work1", state: .working),
            makeSession("idleB", state: .idle)
        ]
        manager.testSetSessions(raw)

        #expect(manager.orderedVisibleSessions().map(\.terminalSessionID) == ["idleA", "work1", "idleB"])
    }

    @Test @MainActor func orderedVisibleSessions_groupedMode_groupsByWindowThenStartedAt() {
        let key = "queueOrderMode"
        let previous = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(QueueOrderMode.grouped.rawValue, forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        func windowed(_ id: String, window: String?, startedAt: TimeInterval) -> Session {
            var session = makeSession(id)
            session.terminalWindowName = window
            session.startedAt = Date(timeIntervalSince1970: startedAt)
            return session
        }

        let manager = SessionManager()
        manager.testSetSessions([
            windowed("beta1", window: "Beta", startedAt: 200),
            windowed("alpha2", window: "Alpha", startedAt: 300),
            windowed("alpha1", window: "Alpha", startedAt: 100),
            windowed("orphan", window: nil, startedAt: 50) // nil → "Unknown" bucket
        ])

        // Groups sorted by key (Alpha, Beta, Unknown); within a group by startedAt.
        #expect(manager.orderedVisibleSessions().map(\.terminalSessionID)
            == ["alpha1", "alpha2", "beta1", "orphan"])
    }

    @Test @MainActor func addOrUpdateSession_existingSession_updatesMetadata() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle
        )
        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle,
            gitBranch: "feature-x", gitRepoName: "my-repo"
        )

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].gitBranch == "feature-x")
        #expect(manager.sessions[0].gitRepoName == "my-repo")
    }

    @Test @MainActor func addOrUpdateSession_backburnered_preservesState_unlessUserPromptSubmit() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .backburner
        )

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p",
            state: .working, event: "PreToolUse", gitBranch: "new-branch"
        )

        #expect(manager.sessions[0].state == .backburner)
        #expect(manager.sessions[0].gitBranch == "new-branch")
    }

    @Test @MainActor func addOrUpdateSession_backburnered_exitsOnUserPromptSubmit() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .backburner
        )
        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p",
            state: .working, event: "UserPromptSubmit"
        )

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].state == .working)
    }

    @Test @MainActor func addOrUpdateSession_antigravity_backburneredFromIdle_reactivatesOnWorking() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", agent: "antigravity",
            projectPath: "/p", state: .idle
        )
        manager.backburnerSession(terminalSessionID: "s1")
        #expect(manager.sessions[0].state == .backburner)

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", agent: "antigravity",
            projectPath: "/p", state: .working, event: "PreInvocation"
        )

        #expect(manager.sessions[0].state == .working)
    }

    @Test @MainActor func addOrUpdateSession_antigravity_backburneredFromWorking_staysBackburnered() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", agent: "antigravity",
            projectPath: "/p", state: .working
        )
        manager.backburnerSession(terminalSessionID: "s1")
        #expect(manager.sessions[0].state == .backburner)

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", agent: "antigravity",
            projectPath: "/p", state: .working, event: "PreInvocation"
        )

        #expect(manager.sessions[0].state == .backburner)
    }

    // Pins the `agent == "antigravity"` gate — removing it must fail here.
    @Test @MainActor func addOrUpdateSession_claudeCode_backburneredFromIdle_staysBackburneredOnWorking() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", agent: "claude-code",
            projectPath: "/p", state: .idle
        )
        manager.backburnerSession(terminalSessionID: "s1")
        #expect(manager.sessions[0].state == .backburner)

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", agent: "claude-code",
            projectPath: "/p", state: .working, event: "PreToolUse"
        )

        #expect(manager.sessions[0].state == .backburner)
    }

    @Test @MainActor func addOrUpdateSession_tmuxPane_createsCompositeID() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "w0t0p0:abc",
            tmuxPane: "%1", projectPath: "/p", state: .idle
        )

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].id == "w0t0p0:abc:%1")
    }

    // MARK: - disambiguatedDisplayName Tests

    @Test @MainActor func disambiguatedDisplayName_uniqueName_returnsBaseName() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/project-a", state: .idle
        )
        manager.addOrUpdateSession(
            agentSessionID: "c2", terminalSessionID: "s2", projectPath: "/project-b", state: .idle
        )

        let name = manager.disambiguatedDisplayName(for: manager.sessions[0])
        #expect(name == "project-a")
    }

    @Test @MainActor func disambiguatedDisplayName_duplicateNames_appendsIndex() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/same-project", state: .idle
        )
        manager.addOrUpdateSession(
            agentSessionID: "c2", terminalSessionID: "s2", projectPath: "/same-project", state: .idle
        )

        manager.updateSessionTerminalInfo(
            terminalSessionID: "s1",
            terminalType: .iterm2,
            tabName: nil,
            paneIndex: 0,
            paneCount: 2
        )
        manager.updateSessionTerminalInfo(
            terminalSessionID: "s2",
            terminalType: .iterm2,
            tabName: nil,
            paneIndex: 1,
            paneCount: 2
        )

        let name1 = manager.disambiguatedDisplayName(for: manager.sessions[0])
        let name2 = manager.disambiguatedDisplayName(for: manager.sessions[1])

        #expect(name1 == "same-project (1)")
        #expect(name2 == "same-project (2)")
    }

    @Test @MainActor func disambiguatedDisplayName_folderMode_disambiguatesCollisions() {
        let manager = SessionManager()

        // Different paths but same folder name
        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/a/project", state: .idle
        )
        manager.addOrUpdateSession(
            agentSessionID: "c2", terminalSessionID: "s2", projectPath: "/b/project", state: .idle
        )

        manager.updateSessionTerminalInfo(
            terminalSessionID: "s1",
            terminalType: .iterm2,
            tabName: "tab-a",
            paneIndex: 0,
            paneCount: 1
        )
        manager.updateSessionTerminalInfo(
            terminalSessionID: "s2",
            terminalType: .iterm2,
            tabName: "tab-b",
            paneIndex: 1,
            paneCount: 1
        )

        let name1 = manager.disambiguatedDisplayName(for: manager.sessions[0], titleMode: .folderName)
        let name2 = manager.disambiguatedDisplayName(for: manager.sessions[1], titleMode: .folderName)

        #expect(name1 == "project (1)")
        #expect(name2 == "project (2)")
    }

    @Test @MainActor func disambiguatedDisplayName_parentFolderMode_uniqueParents_noSuffix() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/a/project", state: .idle
        )
        manager.addOrUpdateSession(
            agentSessionID: "c2", terminalSessionID: "s2", projectPath: "/b/project", state: .idle
        )

        let name1 = manager.disambiguatedDisplayName(for: manager.sessions[0], titleMode: .parentAndFolderName)
        let name2 = manager.disambiguatedDisplayName(for: manager.sessions[1], titleMode: .parentAndFolderName)

        // Parent/folder names differ ("a/project" vs "b/project"), so no disambiguation needed
        #expect(name1 == "a/project")
        #expect(name2 == "b/project")
    }

    // MARK: - removeSession Tests

    @Test @MainActor func removeSession_removesFromList() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle
        )
        manager.addOrUpdateSession(
            agentSessionID: "c2", terminalSessionID: "s2", projectPath: "/p", state: .idle
        )

        manager.removeSession(sessionID: "s1")

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].terminalSessionID == "s2")
    }

    @Test @MainActor func removeSession_clearsFocusedSessionID() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle
        )

        manager.removeSession(sessionID: "s1")

        #expect(manager.focusedSessionID == nil)
    }

    @Test @MainActor func removeSession_nonexistent_noOp() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle
        )

        manager.removeSession(sessionID: "nonexistent")

        #expect(manager.sessions.count == 1)
    }

    // MARK: - renameSession Tests

    @Test @MainActor func renameSession_setsCustomName() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle
        )

        manager.renameSession(terminalSessionID: "s1", customName: "My Session")

        #expect(manager.sessions[0].customName == "My Session")
        #expect(manager.sessions[0].displayName == "My Session")
    }

    @Test @MainActor func renameSession_emptyString_clearsName() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/project", state: .idle
        )
        manager.renameSession(terminalSessionID: "s1", customName: "Custom")
        manager.renameSession(terminalSessionID: "s1", customName: "")

        #expect(manager.sessions[0].customName == nil)
        #expect(manager.sessions[0].displayName == "project")
    }

    // MARK: - cyclableSessions Tests

    @Test func cyclableSessions_excludesWorkingAndBackburner() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("idle1", state: .idle),
            makeSession("perm1", state: .permission),
            makeSession("work1", state: .working),
            makeSession("back1", state: .backburner),
            makeSession("comp1", state: .compacting)
        ])

        let cyclable = manager.cyclableSessions
        let ids = cyclable.map(\.terminalSessionID)

        #expect(ids.contains("idle1"))
        #expect(ids.contains("perm1"))
        #expect(!ids.contains("work1"))
        #expect(!ids.contains("back1"))
        #expect(!ids.contains("comp1"))
        #expect(cyclable.count == 2)
    }

    // MARK: - removeSessionsByTerminalID Tests

    @Test func removeSessionsByTerminalID_exactMatch_removesSession() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("abc-123"),
            makeSession("def-456")
        ])

        manager.removeSessionsByTerminalID("abc-123", terminalType: .iterm2)

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].terminalSessionID == "def-456")
    }

    @Test func removeSessionsByTerminalID_suffixMatch_removesCompositeSession() {
        let manager = SessionManager()

        var session = makeSession("w0t0p0:abc-123")
        session = Session(
            agentSessionID: "c1",
            terminalSessionID: "w0t0p0:abc-123",
            terminalType: .iterm2,
            agent: "claude-code",
            projectPath: "/test",
            terminalTabName: nil,
            terminalWindowName: nil,
            customName: nil,
            state: .idle,
            startedAt: Date()
        )
        manager.testSetSessions([session])

        // Bare UUID should match via ":UUID" suffix
        manager.removeSessionsByTerminalID("abc-123", terminalType: .iterm2)

        #expect(manager.sessions.isEmpty)
    }

    @Test func removeSessionsByTerminalID_emptyString_removesNothing() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("s1"),
            makeSession("s2")
        ])

        manager.removeSessionsByTerminalID("", terminalType: .iterm2)

        #expect(manager.sessions.count == 2)
    }

    @Test func removeSessionsByTerminalID_noMatch_removesNothing() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("s1"),
            makeSession("s2")
        ])

        manager.removeSessionsByTerminalID("nonexistent", terminalType: .iterm2)

        #expect(manager.sessions.count == 2)
    }

    @Test func removeSessionsByTerminalID_multipleMatches_removesAll() {
        let manager = SessionManager()

        // Simulate multiple tmux panes sharing the same iTerm2 session UUID
        let s1 = Session(
            agentSessionID: "c1",
            terminalSessionID: "w0t0p0:shared-uuid",
            tmuxPane: "%1",
            terminalType: .iterm2,
            agent: "claude-code",
            projectPath: "/test/a",
            terminalTabName: nil,
            terminalWindowName: nil,
            customName: nil,
            state: .idle,
            startedAt: Date()
        )
        let s2 = Session(
            agentSessionID: "c2",
            terminalSessionID: "w0t0p0:shared-uuid",
            tmuxPane: "%2",
            terminalType: .iterm2,
            agent: "claude-code",
            projectPath: "/test/b",
            terminalTabName: nil,
            terminalWindowName: nil,
            customName: nil,
            state: .idle,
            startedAt: Date()
        )
        let s3 = makeSession("other-session")
        manager.testSetSessions([s1, s2, s3])

        manager.removeSessionsByTerminalID("w0t0p0:shared-uuid", terminalType: .iterm2)

        #expect(manager.sessions.count == 1)
        #expect(manager.sessions[0].terminalSessionID == "other-session")
    }

    // MARK: - reorderForMode Additional Tests

    @Test func reorderForMode_grouped_sortsByStartedAt() {
        let manager = SessionManager()

        var s1 = makeSession("s1", state: .idle)
        s1.startedAt = Date(timeIntervalSince1970: 300)
        var s2 = makeSession("s2", state: .idle)
        s2.startedAt = Date(timeIntervalSince1970: 100)
        var s3 = makeSession("s3", state: .idle)
        s3.startedAt = Date(timeIntervalSince1970: 200)

        manager.testSetSessions([s1, s2, s3])
        manager.reorderForMode(.grouped)

        // Grouped mode sorts by startedAt (same as static)
        #expect(manager.sessions[0].terminalSessionID == "s2")
        #expect(manager.sessions[1].terminalSessionID == "s3")
        #expect(manager.sessions[2].terminalSessionID == "s1")
    }

    @Test func reorderForMode_static_preservesSectioning() {
        let manager = SessionManager()

        var idle1 = makeSession("idle1", state: .idle)
        idle1.startedAt = Date(timeIntervalSince1970: 100)
        var busy1 = makeSession("busy1", state: .working)
        busy1.startedAt = Date(timeIntervalSince1970: 200)
        var back1 = makeSession("back1", state: .backburner)
        back1.startedAt = Date(timeIntervalSince1970: 50)

        manager.testSetSessions([busy1, back1, idle1])
        manager.reorderForMode(.static)

        // Static sorts by startedAt: back1(50), idle1(100), busy1(200)
        #expect(manager.sessions[0].terminalSessionID == "back1")
        #expect(manager.sessions[1].terminalSessionID == "idle1")
        #expect(manager.sessions[2].terminalSessionID == "busy1")
    }

    // MARK: - updateSessionTerminalInfo Tests

    @Test @MainActor func updateSessionTerminalInfo_updatesTabAndPaneInfo() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle
        )

        manager.updateSessionTerminalInfo(
            terminalSessionID: "s1", terminalType: .iterm2, tabName: "My Tab", paneIndex: 1, paneCount: 3
        )

        #expect(manager.sessions[0].terminalTabName == "My Tab")
        #expect(manager.sessions[0].paneIndex == 1)
        #expect(manager.sessions[0].paneCount == 3)
    }

    @Test func updateSessionTerminalInfo_nonexistentSession_noOp() {
        let manager = SessionManager()

        manager.updateSessionTerminalInfo(
            terminalSessionID: "nonexistent", terminalType: .iterm2, tabName: "Tab", paneIndex: 0, paneCount: 1
        )

        #expect(manager.sessions.isEmpty)
    }

    @Test @MainActor func updateSessionTerminalInfo_windowName() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle
        )

        manager.updateSessionTerminalInfo(
            terminalSessionID: "s1", terminalType: .iterm2, tabName: "Tab", windowName: "Window", paneIndex: 0,
            paneCount: 1
        )

        #expect(manager.sessions[0].terminalWindowName == "Window")
        #expect(manager.sessions[0].terminalTabName == "Tab")
    }

    @Test func updateSessionTerminalInfo_updatesAllSessionsSharingTerminalID() {
        let manager = SessionManager()

        // Two tmux panes sharing the same terminal session
        let s1 = Session(
            agentSessionID: "c1", terminalSessionID: "w0t0p0:abc",
            tmuxPane: "%1", terminalType: .iterm2, agent: "claude-code",
            projectPath: "/test/a", state: .idle, startedAt: Date()
        )
        let s2 = Session(
            agentSessionID: "c2", terminalSessionID: "w0t0p0:abc",
            tmuxPane: "%2", terminalType: .iterm2, agent: "claude-code",
            projectPath: "/test/b", state: .idle, startedAt: Date()
        )
        manager.testSetSessions([s1, s2])

        manager.updateSessionTerminalInfo(
            terminalSessionID: "w0t0p0:abc", terminalType: .iterm2, tabName: "Shared Tab", paneIndex: 0, paneCount: 2
        )

        #expect(manager.sessions[0].terminalTabName == "Shared Tab")
        #expect(manager.sessions[1].terminalTabName == "Shared Tab")
    }

    // MARK: - addOrUpdateSession metadata Tests

    @Test @MainActor func addOrUpdateSession_newSession_withAllMetadata() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1",
            tmuxPane: "%1", tmuxSessionName: "dev",
            terminalType: .kitty, agent: "opencode",
            projectPath: "/test/project", state: .working,
            gitBranch: "feature-x", gitRepoName: "my-repo",
            transcriptPath: "/tmp/transcript.jsonl"
        )

        #expect(manager.sessions.count == 1)
        let s = manager.sessions[0]
        #expect(s.id == "kitty:s1:%1")
        #expect(s.tmuxSessionName == "dev")
        #expect(s.terminalType == .kitty)
        #expect(s.agent == "opencode")
        #expect(s.agentShortName == "OC")
        #expect(s.gitBranch == "feature-x")
        #expect(s.gitRepoName == "my-repo")
        #expect(s.transcriptPath == "/tmp/transcript.jsonl")
    }

    @Test @MainActor func addOrUpdateSession_emptyMetadata_treatedAsNil() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1",
            tmuxSessionName: "", projectPath: "/p", state: .idle,
            gitBranch: "", gitRepoName: "", transcriptPath: ""
        )

        let s = manager.sessions[0]
        #expect(s.tmuxSessionName == nil)
        #expect(s.gitBranch == nil)
        #expect(s.gitRepoName == nil)
        #expect(s.transcriptPath == nil)
    }

    @Test @MainActor func addOrUpdateSession_updatesTranscriptPath() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle
        )
        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle,
            transcriptPath: "/new/transcript.jsonl"
        )

        #expect(manager.sessions[0].transcriptPath == "/new/transcript.jsonl")
    }

    @Test @MainActor func addOrUpdateSession_backburnered_updatesMetadata_preservesState() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p",
            state: .backburner
        )
        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1",
            tmuxSessionName: "dev",
            projectPath: "/p", state: .working, event: "Stop",
            gitBranch: "main", gitRepoName: "repo", transcriptPath: "/path"
        )

        let s = manager.sessions[0]
        #expect(s.state == .backburner)
        #expect(s.tmuxSessionName == "dev")
        #expect(s.gitBranch == "main")
        #expect(s.gitRepoName == "repo")
        #expect(s.transcriptPath == "/path")
    }

    // MARK: - cycleForward / cycleBackward Tests

    @Test func cycleForward_returnsNextIdleSession() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        let first = manager.cycleForward()
        #expect(first != nil)

        let second = manager.cycleForward()
        #expect(second != nil)
        #expect(second?.terminalSessionID != first?.terminalSessionID)
    }

    @Test func cycleBackward_returnsSession() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle)
        ])

        let result = manager.cycleBackward()
        #expect(result != nil)
    }

    @Test func cycleForward_afterFocusedSessionRemoved_goesToFirstSession() {
        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("s1", state: .working),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle),
            makeSession("s4", state: .idle)
        ])
        manager.testSetFocusedSessionID("s1")

        #expect(manager.cycleForward()?.terminalSessionID == "s2")
        manager.removeSession(sessionID: "s2")

        #expect(manager.cycleForward()?.terminalSessionID == "s3")
    }

    @MainActor
    @Test func cycleForward_staleTargetRemovedDuringActivation_retryAdvancesFromOrigin() {
        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("s1"), makeSession("s2"), makeSession("stale"), makeSession("s4"), makeSession("s5")
        ])
        manager.testSetFocusedSessionID("s2")

        let target = manager.cycleForward()
        #expect(target?.terminalSessionID == "stale")
        let token = manager.beginActivation(targetSessionID: "stale")
        manager.removeSession(sessionID: "stale")
        manager.endActivation(token)

        #expect(manager.cycleForward()?.terminalSessionID == "s4")
    }

    @MainActor
    @Test func cycleBackward_staleTargetRemovedDuringActivation_retryAdvancesFromOrigin() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1"), makeSession("s2"), makeSession("stale"), makeSession("s4")])
        manager.testSetFocusedSessionID("s4")

        let target = manager.cycleBackward()
        #expect(target?.terminalSessionID == "stale")
        let token = manager.beginActivation(targetSessionID: "stale")
        manager.removeSession(sessionID: "stale")
        manager.endActivation(token)

        #expect(manager.cycleBackward()?.terminalSessionID == "s2")
    }

    @Test func cycleForward_noSessions_returnsNil() {
        let manager = SessionManager()
        let result = manager.cycleForward()
        #expect(result == nil)
    }

    @Test func cycleBackward_noSessions_returnsNil() {
        let manager = SessionManager()
        let result = manager.cycleBackward()
        #expect(result == nil)
    }

    // MARK: - currentSession Tests

    @Test func currentSession_noSessions_returnsNil() {
        let manager = SessionManager()
        #expect(manager.currentSession == nil)
    }

    @Test func currentSession_withSessions_returnsOne() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle)
        ])

        #expect(manager.currentSession != nil)
    }

    @Test func currentSession_allBackburnered_returnsNil() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("s1", state: .backburner)
        ])

        #expect(manager.currentSession == nil)
    }

    // MARK: - isSessionFocused Tests

    @Test func isSessionFocused_noFocusedID_returnsFalse() {
        let manager = SessionManager()

        manager.testSetSessions([makeSession("s1")])

        #expect(manager.isSessionFocused == false)
    }

    // MARK: - renameSession edge cases

    @Test @MainActor func renameSession_nonexistentSession_noOp() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle
        )

        manager.renameSession(terminalSessionID: "nonexistent", customName: "Test")

        #expect(manager.sessions[0].customName == nil)
    }

    @Test @MainActor func renameSession_nilClears() {
        let manager = SessionManager()

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "s1", projectPath: "/p", state: .idle
        )
        manager.renameSession(terminalSessionID: "s1", customName: "Custom")
        #expect(manager.sessions[0].customName == "Custom")

        manager.renameSession(terminalSessionID: "s1", customName: nil)
        #expect(manager.sessions[0].customName == nil)
    }

    // MARK: - lastActiveSessionID (Anchor) Tests

    @Test func lastActiveSessionID_anchorClearedOnCycleForward() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("s1", state: .working),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])
        manager.testSetLastActiveSessionID("s1")
        manager.testSetFocusedSessionID("s1")

        let result = manager.cycleForward()
        #expect(result != nil)
        #expect(manager.lastActiveSessionID == nil)
    }

    @Test func lastActiveSessionID_anchorClearedOnCycleBackward() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .working),
            makeSession("s3", state: .idle)
        ])
        manager.testSetLastActiveSessionID("s2")
        manager.testSetFocusedSessionID("s2")

        let result = manager.cycleBackward()
        #expect(result != nil)
        #expect(manager.lastActiveSessionID == nil)
    }

    @Test func lastActiveSessionID_anchorClearedOnSessionRemoval() {
        let manager = SessionManager()

        manager.testSetSessions([
            makeSession("s1", state: .working),
            makeSession("s2", state: .idle)
        ])
        manager.testSetLastActiveSessionID("s1")

        manager.removeSession(sessionID: "s1")
        #expect(manager.lastActiveSessionID == nil)
    }

    // MARK: - currentReferenceSessionID Tests

    @Test @MainActor func currentReferenceSessionID_focusedSession_returnsFocused() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1"), makeSession("s2")])
        manager.isTerminalAppActive = true
        manager.testSetFocusedSessionID("s1")

        #expect(manager.currentReferenceSessionID == "s1")
    }

    @Test @MainActor func currentReferenceSessionID_anchorPresent_returnsAnchor() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .working), makeSession("s2", state: .idle)])
        manager.testSetLastActiveSessionID("s1")

        #expect(manager.currentReferenceSessionID == "s1")
    }

    @Test @MainActor func currentReferenceSessionID_anchorTakesPriorityOverFocus() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .working), makeSession("s2")])
        manager.isTerminalAppActive = true
        manager.testSetFocusedSessionID("s2")
        manager.testSetLastActiveSessionID("s1")

        #expect(manager.currentReferenceSessionID == "s1")
    }

    @Test @MainActor func currentReferenceSessionID_anchorRemoved_returnsNil() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s2")])
        manager.testSetLastActiveSessionID("s1") // not in sessions

        #expect(manager.currentReferenceSessionID == nil)
    }

    @Test @MainActor func currentReferenceSessionID_noFocusNoAnchor_returnsNil() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1")])

        #expect(manager.currentReferenceSessionID == nil)
    }

    @Test @MainActor func currentReferenceSessionID_anchorRemovedButFocused_fallsBackToFocus() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1")])
        manager.testSetLastActiveSessionID("gone") // not in sessions
        manager.isTerminalAppActive = true
        manager.testSetFocusedSessionID("s1")

        #expect(manager.currentReferenceSessionID == "s1")
    }

    @Test @MainActor func currentReferenceSessionID_focusedButNotCyclable_returnsNil() {
        let manager = SessionManager()
        // Only a backburner session, focused: isSessionFocused is true but
        // currentSession is nil (nothing cyclable), so there's no reference.
        manager.testSetSessions([makeSession("s1", state: .backburner)])
        manager.isTerminalAppActive = true
        manager.testSetFocusedSessionID("s1")

        #expect(manager.currentReferenceSessionID == nil)
    }

    // MARK: - Auto-advance, Auto-restart & Anchor Tests (serialized — shared UserDefaults/NotificationCenter)

    @Suite(.serialized)
    struct AutoAdvanceAndAnchorTests {
        @Test @MainActor func currentSession_autoAdvanceOff_busySessionReturnedViaAnchor() {
            let manager = SessionManager()
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)

            manager.testSetSessions([
                makeSession("s1", state: .working),
                makeSession("s2", state: .idle)
            ])
            manager.testSetLastActiveSessionID("s1")

            let current = manager.currentSession
            #expect(current?.id == "s1")
        }

        @Test @MainActor func currentSession_autoAdvanceOn_busySessionNotReturnedViaAnchor() {
            let manager = SessionManager()
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(true, forKey: AppStorageKeys.autoAdvanceOnBusy)

            manager.testSetSessions([
                makeSession("s1", state: .working),
                makeSession("s2", state: .idle)
            ])
            manager.testSetLastActiveSessionID("s1")

            let current = manager.currentSession
            #expect(current?.id != "s1")
        }

        @Test @MainActor func backburner_anchoredBusySession_clearsAnchor() {
            let manager = SessionManager()
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)

            manager.testSetSessions([
                makeSession("s1", state: .working),
                makeSession("s2", state: .idle)
            ])
            manager.testSetLastActiveSessionID("s1")

            manager.backburnerSession(terminalSessionID: "s1")

            #expect(manager.currentSession?.id == "s2")
        }

        @Test @MainActor func cycleForward_withAnchor_usesAnchorAsEffectiveFocus() {
            let restore = preserveDefaults(AppStorageKeys.queueOrderMode)
            defer { restore() }
            UserDefaults.standard.set(QueueOrderMode.static.rawValue, forKey: AppStorageKeys.queueOrderMode)
            let manager = SessionManager()

            manager.testSetSessions([
                makeSession("s1", state: .idle),
                makeSession("s2", state: .working),
                makeSession("s3", state: .idle)
            ])
            manager.testSetLastActiveSessionID("s2")
            manager.testSetFocusedSessionID("s2")

            let result = manager.cycleForward()
            #expect(result?.id == "s3")
            #expect(manager.lastActiveSessionID == nil) // anchor consumed
        }

        @Test @MainActor func cycleBackward_withAnchor_usesAnchorAsEffectiveFocus() {
            let manager = SessionManager()

            manager.testSetSessions([
                makeSession("s1", state: .idle),
                makeSession("s2", state: .working),
                makeSession("s3", state: .idle)
            ])
            manager.testSetLastActiveSessionID("s2")
            manager.testSetFocusedSessionID("s2")

            let result = manager.cycleBackward()
            #expect(result?.id == "s1")
            #expect(manager.lastActiveSessionID == nil) // anchor consumed
        }

        // MARK: - Auto-advance Tests

        @Test @MainActor func autoAdvance_on_focusedSessionGoesBusy_postsNotification() {
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(true, forKey: AppStorageKeys.autoAdvanceOnBusy)

            var posted = false
            let token = NotificationCenter.default.addObserver(
                forName: .shouldAutoAdvance, object: nil, queue: nil
            ) { _ in posted = true }
            defer { NotificationCenter.default.removeObserver(token) }

            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .idle), makeSession("s2", state: .idle)])
            manager.testSetFocusedSessionID("s1")

            manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working)

            #expect(posted == true)
        }

        @Test @MainActor func autoAdvance_off_focusedSessionGoesBusy_setsAnchor() {
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)

            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .idle), makeSession("s2", state: .idle)])
            manager.testSetFocusedSessionID("s1")

            manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working)

            #expect(manager.lastActiveSessionID == "s1")
        }

        @Test @MainActor func autoAdvance_sessionGoesBusy_notFocused_noAction() {
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(true, forKey: AppStorageKeys.autoAdvanceOnBusy)

            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .idle), makeSession("s2", state: .idle)])
            manager.testSetFocusedSessionID("s2") // focused on s2, not s1

            manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working)

            #expect(manager.lastActiveSessionID == nil)
        }

        @Test @MainActor func autoAdvance_sessionGoesBusy_noFocus_noAction() {
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(true, forKey: AppStorageKeys.autoAdvanceOnBusy)

            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .idle)])
            // No focused session

            manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working)

            #expect(manager.lastActiveSessionID == nil)
        }

        // MARK: - Auto-restart Tests

        @Test @MainActor func autoRestart_on_soleCyclable_postsNotification() {
            let restore = preserveDefaults(AppStorageKeys.autoRestartOnIdle)
            defer { restore() }
            UserDefaults.standard.set(true, forKey: AppStorageKeys.autoRestartOnIdle)

            var postedSessionID: String?
            let token = NotificationCenter.default.addObserver(
                forName: .shouldAutoRestart, object: nil, queue: nil
            ) { note in postedSessionID = note.userInfo?["sessionID"] as? String }
            defer { NotificationCenter.default.removeObserver(token) }

            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .working), makeSession("s2", state: .backburner)])

            manager.testApplyStateChange(sessionID: "s1", from: .working, to: .idle)

            #expect(postedSessionID == "s1")
        }

        @Test @MainActor func autoRestart_on_multipleCyclable_noAutoRestart() {
            let restore = preserveDefaults(AppStorageKeys.autoRestartOnIdle)
            defer { restore() }
            UserDefaults.standard.set(true, forKey: AppStorageKeys.autoRestartOnIdle)

            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .working), makeSession("s2", state: .idle)])

            manager.testApplyStateChange(sessionID: "s1", from: .working, to: .idle)

            // Both are now cyclable — auto-restart guard (cyclableCount == 1) prevents firing
            let cyclable = manager.sessions.filter(\.state.isIncludedInCycle)
            #expect(cyclable.count == 2)
        }

        @Test @MainActor func autoRestart_off_soleCyclable_noAutoRestart() {
            let restore = preserveDefaults(AppStorageKeys.autoRestartOnIdle)
            defer { restore() }
            UserDefaults.standard.set(false, forKey: AppStorageKeys.autoRestartOnIdle)

            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .working)])

            manager.testApplyStateChange(sessionID: "s1", from: .working, to: .idle)

            let s1 = manager.sessions.first { $0.id == "s1" }
            #expect(s1?.state == .idle)
        }

        // MARK: - Anchor Clearing on State Return Tests

        @Test @MainActor func anchorCleared_whenAnchoredSessionBecomesIdle() {
            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .working)])
            manager.testSetLastActiveSessionID("s1")

            manager.testApplyStateChange(sessionID: "s1", from: .working, to: .idle)

            #expect(manager.lastActiveSessionID == nil)
        }

        @Test @MainActor func anchorNotCleared_whenDifferentSessionBecomesIdle() {
            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .idle), makeSession("s2", state: .working)])
            manager.testSetLastActiveSessionID("s1")

            manager.testApplyStateChange(sessionID: "s2", from: .working, to: .idle)

            #expect(manager.lastActiveSessionID == "s1")
        }

        // MARK: - Auto-advance × Auto-restart × Focus Races

        @Test @MainActor func autoAdvance_focusedSessionCompacting_doesNotTriggerAdvance() {
            // The applyStateChange guard only fires on cyclable → non-cyclable, and working →
            // compacting is non-cyclable → non-cyclable.
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(true, forKey: AppStorageKeys.autoAdvanceOnBusy)

            var posted = false
            let token = NotificationCenter.default.addObserver(
                forName: .shouldAutoAdvance, object: nil, queue: nil
            ) { _ in posted = true }
            defer { NotificationCenter.default.removeObserver(token) }

            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .working), makeSession("s2", state: .idle)])
            manager.testSetFocusedSessionID("s1")

            manager.testApplyStateChange(sessionID: "s1", from: .working, to: .compacting)

            #expect(posted == false)
            #expect(manager.lastActiveSessionID == nil)
        }

        @Test @MainActor func autoAdvance_off_anchorCleared_whenAnchoredSessionReturnsIdle_viaPermission() {
            // Permission is cyclable, so it clears the anchor like idle does.
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)

            let manager = SessionManager()
            manager.testSetSessions([makeSession("s1", state: .working)])
            manager.testSetLastActiveSessionID("s1")

            manager.testApplyStateChange(sessionID: "s1", from: .working, to: .permission)

            #expect(manager.lastActiveSessionID == nil)
        }

        @Test @MainActor func autoAdvance_off_anchorNotCleared_whenDifferentSessionGoesBusy() {
            // Anchor is on s1 (working); a different session s2 transitions idle → working.
            // The anchor must remain on s1 — unrelated state changes must not disturb it.
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)

            let manager = SessionManager()
            manager.testSetSessions([
                makeSession("s1", state: .working),
                makeSession("s2", state: .idle)
            ])
            manager.testSetLastActiveSessionID("s1")
            manager.testSetFocusedSessionID(nil) // s2 transition is not focused-driven

            manager.testApplyStateChange(sessionID: "s2", from: .idle, to: .working)

            #expect(manager.lastActiveSessionID == "s1")
        }

        @Test @MainActor func autoRestart_cyclableCountBecomesOne_firesOnce() {
            let restore = preserveDefaults(AppStorageKeys.autoRestartOnIdle)
            defer { restore() }
            UserDefaults.standard.set(true, forKey: AppStorageKeys.autoRestartOnIdle)

            var fireCount = 0
            let token = NotificationCenter.default.addObserver(
                forName: .shouldAutoRestart, object: nil, queue: nil
            ) { _ in fireCount += 1 }
            defer { NotificationCenter.default.removeObserver(token) }

            let manager = SessionManager()
            // 2 busy, 0 cyclable initially
            manager.testSetSessions([
                makeSession("s1", state: .working),
                makeSession("s2", state: .working)
            ])

            // s1 transitions to idle → cyclableCount becomes 1 → should fire exactly once
            manager.testApplyStateChange(sessionID: "s1", from: .working, to: .idle)

            #expect(fireCount == 1)
        }

        @Test @MainActor func autoRestart_cyclableCountBecomesTwo_doesNotFire() {
            let restore = preserveDefaults(AppStorageKeys.autoRestartOnIdle)
            defer { restore() }
            UserDefaults.standard.set(true, forKey: AppStorageKeys.autoRestartOnIdle)

            var fireCount = 0
            let token = NotificationCenter.default.addObserver(
                forName: .shouldAutoRestart, object: nil, queue: nil
            ) { _ in fireCount += 1 }
            defer { NotificationCenter.default.removeObserver(token) }

            let manager = SessionManager()
            // 1 busy + 1 cyclable initially
            manager.testSetSessions([
                makeSession("s1", state: .working),
                makeSession("s2", state: .idle)
            ])

            // s1 transitions to idle → cyclableCount becomes 2 → should NOT fire
            manager.testApplyStateChange(sessionID: "s1", from: .working, to: .idle)

            #expect(fireCount == 0)
        }

        @Test @MainActor func autoAdvance_focusedSessionGoesBusy_withAnchor_anchorStaysOnFocused() {
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)

            let manager = SessionManager()
            manager.testSetSessions([
                makeSession("s1", state: .idle),
                makeSession("s2", state: .idle)
            ])
            manager.testSetFocusedSessionID("s1")

            // User was on s1 and s1 goes working → anchor set to s1
            manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working)
            #expect(manager.lastActiveSessionID == "s1")

            // Unrelated state change on s2 (still cyclable → cyclable, no anchor clearing path)
            // must not disturb the anchor on s1.
            manager.testApplyStateChange(sessionID: "s2", from: .idle, to: .permission)
            #expect(manager.lastActiveSessionID == "s1")
        }

        @Test @MainActor func autoAdvance_multipleFocusChanges_onlyLatestAnchored() {
            let restore = preserveDefaults(AppStorageKeys.autoAdvanceOnBusy)
            defer { restore() }
            UserDefaults.standard.set(false, forKey: AppStorageKeys.autoAdvanceOnBusy)

            let manager = SessionManager()
            manager.testSetSessions([
                makeSession("s1", state: .idle),
                makeSession("s2", state: .idle)
            ])

            // Focus s1, s1 goes working → anchor=s1
            manager.testSetFocusedSessionID("s1")
            manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working)
            #expect(manager.lastActiveSessionID == "s1")

            // Focus switches to s2, s2 goes working → anchor should now be s2 (latest wins)
            manager.testSetFocusedSessionID("s2")
            manager.testApplyStateChange(sessionID: "s2", from: .idle, to: .working)
            #expect(manager.lastActiveSessionID == "s2")
        }

        @Test @MainActor func autoRestart_manualCycle_consumesAnchor() {
            let manager = SessionManager()
            manager.testSetSessions([
                makeSession("s1", state: .working),
                makeSession("s2", state: .idle),
                makeSession("s3", state: .idle)
            ])
            manager.testSetLastActiveSessionID("s1")
            manager.testSetFocusedSessionID("s1")

            // An explicit manual cycle must consume the anchor regardless of auto-restart/advance.
            _ = manager.cycleForward()

            #expect(manager.lastActiveSessionID == nil)
        }
    }

    // MARK: - Snap-back (resolveEffectiveFocus) Tests

    @Test func cycleForward_terminalNotFrontmost_snapsBackToFocused() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .idle), makeSession("s2", state: .idle)])
        manager.testSetFocusedSessionID("s1")

        let result = manager.cycleForward(wasTerminalFrontmost: false)

        #expect(result?.id == "s1") // snap-back, not cycle to s2
    }

    @Test func cycleBackward_terminalNotFrontmost_snapsBackToFocused() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .idle), makeSession("s2", state: .idle)])
        manager.testSetFocusedSessionID("s1")

        let result = manager.cycleBackward(wasTerminalFrontmost: false)

        #expect(result?.id == "s1") // snap-back, not cycle to s2
    }

    @Test func cycleForward_terminalNotFrontmost_focusedNotCyclable_cyclesNormally() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .working), makeSession("s2", state: .idle)])
        manager.testSetFocusedSessionID("s1")

        let result = manager.cycleForward(wasTerminalFrontmost: false)

        // s1 is working (not cyclable), so no snap-back match — normal cycle to s2
        #expect(result?.id == "s2")
    }

    // MARK: - updateFocusedSession Tests

    @MainActor
    @Test func updateFocusedSession_setsFocusedSessionID() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1")])

        manager.updateFocusedSession(terminalSessionID: "s1")

        #expect(manager.focusedSessionID == "s1")
    }

    @MainActor
    @Test func updateFocusedSession_nil_clearsFocus() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1")])
        manager.updateFocusedSession(terminalSessionID: "s1")

        manager.updateFocusedSession(terminalSessionID: nil)

        #expect(manager.focusedSessionID == nil)
    }

    @MainActor
    @Test func updateFocusedSession_bareUUID_normalizedToComposite() {
        let manager = SessionManager()
        let session = Session(
            agentSessionID: "c1", terminalSessionID: "w0t0p0:abc-uuid",
            terminalType: .iterm2, agent: "claude-code",
            projectPath: "/test", state: .idle, startedAt: Date()
        )
        manager.testSetSessions([session])

        manager.updateFocusedSession(terminalSessionID: "w0t0p0:abc-uuid")
        #expect(manager.focusedSessionID == "w0t0p0:abc-uuid")

        // Bare UUID is normalized to the full composite terminalSessionID
        manager.updateFocusedSession(terminalSessionID: "abc-uuid")
        #expect(manager.focusedSessionID == "w0t0p0:abc-uuid")
    }

    @MainActor
    @Test func updateFocusedSession_activationGuard_suppressesIntermediate() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1"), makeSession("s2")])

        manager.beginActivation(targetSessionID: "s2")
        manager.updateFocusedSession(terminalSessionID: "s1")

        #expect(manager.focusedSessionID == nil)
    }

    @MainActor
    @Test func updateFocusedSession_activationGuard_acceptsTargetAndRetainsGuard() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1"), makeSession("s2")])

        let token = manager.beginActivation(targetSessionID: "s2")
        manager.updateFocusedSession(terminalSessionID: "s2")

        #expect(manager.focusedSessionID == "s2")
        #expect(manager.activationTarget == "s2")

        manager.endActivation(token)

        #expect(manager.activationTarget == nil)
    }

    @MainActor
    @Test func isFocusedOnOnlyCyclableSession_focusedOnSingleCyclable_isTrue() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1")])
        manager.updateFocusedSession(terminalSessionID: "s1")

        #expect(manager.isFocusedOnOnlyCyclableSession)
    }

    @MainActor
    @Test func isFocusedOnOnlyCyclableSession_nothingFocused_isFalse() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1")])

        #expect(!manager.isFocusedOnOnlyCyclableSession)
    }

    @MainActor
    @Test func isFocusedOnOnlyCyclableSession_focusedOnBusySession_isFalse() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1"), makeSession("busy", state: .working)])
        manager.updateFocusedSession(terminalSessionID: "busy")

        #expect(!manager.isFocusedOnOnlyCyclableSession)
    }

    @MainActor
    @Test func isFocusedOnOnlyCyclableSession_multipleCyclable_isFalse() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1"), makeSession("s2")])
        manager.updateFocusedSession(terminalSessionID: "s1")

        #expect(!manager.isFocusedOnOnlyCyclableSession)
    }

    @MainActor
    @Test func endActivation_clearsGuard() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1")])

        manager.beginActivation(targetSessionID: "s1")
        manager.endActivation()
        manager.updateFocusedSession(terminalSessionID: "s1")

        #expect(manager.focusedSessionID == "s1")
    }

    // MARK: - Live host-pane binding (remote tmux)

    @Test func resolveLiveHostPaneBinding_notNeeded_returnsCurrent() {
        let result = SessionManager.resolveLiveHostPaneBinding(
            current: "existing", lastFocusedPaneUUID: "pane",
            isHostTerminalFrontmost: true, event: "UserPromptSubmit", needsBinding: false
        )
        #expect(result == "existing")
    }

    @Test func resolveLiveHostPaneBinding_notFrontmost_returnsCurrent() {
        let result = SessionManager.resolveLiveHostPaneBinding(
            current: nil, lastFocusedPaneUUID: "pane",
            isHostTerminalFrontmost: false, event: "UserPromptSubmit", needsBinding: true
        )
        #expect(result == nil)
    }

    @Test func resolveLiveHostPaneBinding_noFocusedPane_returnsCurrent() {
        let result = SessionManager.resolveLiveHostPaneBinding(
            current: "existing", lastFocusedPaneUUID: nil,
            isHostTerminalFrontmost: true, event: "UserPromptSubmit", needsBinding: true
        )
        #expect(result == "existing")
    }

    @Test(arguments: ["UserPromptSubmit", "beforeSubmitPrompt"])
    func resolveLiveHostPaneBinding_promptSubmit_rebindsToFocusedPane(event: String) {
        let result = SessionManager.resolveLiveHostPaneBinding(
            current: "stale-pane", lastFocusedPaneUUID: "live-pane",
            isHostTerminalFrontmost: true, event: event, needsBinding: true
        )
        #expect(result == "live-pane")
    }

    @Test func resolveLiveHostPaneBinding_otherEvent_bootstrapsWhenUnbound() {
        let result = SessionManager.resolveLiveHostPaneBinding(
            current: nil, lastFocusedPaneUUID: "live-pane",
            isHostTerminalFrontmost: true, event: "Stop", needsBinding: true
        )
        #expect(result == "live-pane")
    }

    @Test func resolveLiveHostPaneBinding_otherEvent_doesNotClobberExisting() {
        let result = SessionManager.resolveLiveHostPaneBinding(
            current: "good-pane", lastFocusedPaneUUID: "other-pane",
            isHostTerminalFrontmost: true, event: "Stop", needsBinding: true
        )
        #expect(result == "good-pane")
    }

    @MainActor
    @Test func updateFocusedSession_iTerm2Focus_tracksLivePaneForITerm2() {
        let manager = SessionManager()
        manager.updateFocusedSession(terminalSessionID: "pane-uuid", focusTerminalType: .iterm2)
        #expect(manager.lastFocusedLocalPaneByTerminal[.iterm2] == "pane-uuid")
    }

    @MainActor
    @Test func updateFocusedSession_kittyFocus_tracksLiveWindowForKitty() {
        let manager = SessionManager()
        manager.updateFocusedSession(terminalSessionID: "kitty-window-3", focusTerminalType: .kitty)
        #expect(manager.lastFocusedLocalPaneByTerminal[.kitty] == "kitty-window-3")
        // Kept separate from iTerm2 so the two can never cross-poison.
        #expect(manager.lastFocusedLocalPaneByTerminal[.iterm2] == nil)
    }

    @MainActor
    @Test func updateFocusedSession_untypedFocus_doesNotTrackPane() {
        let manager = SessionManager()
        // Internal focus-reconciliation calls carry no source terminal and must not feed
        // the binding (their ids may be stale).
        manager.updateFocusedSession(terminalSessionID: "some-id")
        #expect(manager.lastFocusedLocalPaneByTerminal.isEmpty)
    }

    @MainActor
    @Test func updateFocusedSession_emptyFocus_doesNotTrackPane() {
        let manager = SessionManager()
        manager.updateFocusedSession(terminalSessionID: "", focusTerminalType: .iterm2)
        #expect(manager.lastFocusedLocalPaneByTerminal.isEmpty)
    }

    @MainActor
    @Test func updateFocusedSession_nil_keepsLivePane() {
        let manager = SessionManager()
        manager.updateFocusedSession(terminalSessionID: "pane-uuid", focusTerminalType: .iterm2)
        manager.updateFocusedSession(terminalSessionID: nil)
        #expect(manager.lastFocusedLocalPaneByTerminal[.iterm2] == "pane-uuid")
    }

    @MainActor
    @Test func updateFocusedSession_matchesRemoteTmuxViaLiveHostPane() {
        let manager = SessionManager()
        var session = Session(
            agentSessionID: "c1", terminalSessionID: "w4t1p0:STALE-UUID",
            tmuxPane: "%11", terminalType: .iterm2, agent: "claude-code",
            projectPath: "/test", state: .idle, startedAt: Date()
        )
        session.remoteHost = "user@host"
        session.liveHostPaneID = "LIVE-UUID"
        manager.testSetSessions([session])

        // The focus event carries the live local pane UUID, which is neither the stale
        // terminalSessionID nor a suffix of it — it is matched via liveHostPaneID and
        // resolved to the session's composite id so downstream highlighting works.
        manager.updateFocusedSession(terminalSessionID: "LIVE-UUID", focusTerminalType: .iterm2)

        #expect(manager.focusedSessionID == "w4t1p0:STALE-UUID:%11")
    }

    @MainActor
    @Test func addOrUpdateSession_remoteTmux_bindsLiveHostPaneOnPromptSubmit() {
        let manager = SessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.updateFocusedSession(terminalSessionID: "LIVE-UUID", focusTerminalType: .iterm2)

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "w4t1p0:STALE",
            tmuxPane: "%11", projectPath: "/test", state: .idle,
            event: "UserPromptSubmit", remoteHost: "user@host"
        )

        #expect(manager.sessions.first?.liveHostPaneID == "LIVE-UUID")
    }

    @MainActor
    @Test func addOrUpdateSession_remoteKittyTmux_bindsLiveWindowFromKittyFocus() {
        let manager = SessionManager()
        manager.frontmostTerminalTypeProvider = { .kitty }
        manager.updateFocusedSession(terminalSessionID: "kitty-win-9", focusTerminalType: .kitty)

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "stale-kitty-id",
            tmuxPane: "%3", terminalType: .kitty, projectPath: "/test", state: .idle,
            event: "UserPromptSubmit", remoteHost: "user@host"
        )

        #expect(manager.sessions.first?.liveHostPaneID == "kitty-win-9")
    }

    @MainActor
    @Test func addOrUpdateSession_remoteTmux_wrongTerminalFrontmost_doesNotBind() {
        let manager = SessionManager()
        // A kitty focus and kitty frontmost must not bind an iTerm2 remote session.
        manager.frontmostTerminalTypeProvider = { .kitty }
        manager.updateFocusedSession(terminalSessionID: "kitty-win-9", focusTerminalType: .kitty)

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "w4t1p0:STALE",
            tmuxPane: "%11", terminalType: .iterm2, projectPath: "/test", state: .idle,
            event: "UserPromptSubmit", remoteHost: "user@host"
        )

        #expect(manager.sessions.first?.liveHostPaneID == nil)
    }

    @MainActor
    @Test func addOrUpdateSession_plainSSH_doesNotBind() {
        let manager = SessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.updateFocusedSession(terminalSessionID: "LIVE-UUID", focusTerminalType: .iterm2)

        // Remote but no tmux → plain ssh, whose terminalSessionID already tracks the pane.
        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "w4t1p0:REAL",
            projectPath: "/test", state: .idle,
            event: "UserPromptSubmit", remoteHost: "user@host"
        )

        #expect(manager.sessions.first?.liveHostPaneID == nil)
    }

    @MainActor
    @Test func addOrUpdateSession_localTmux_doesNotBind() {
        let manager = SessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.updateFocusedSession(terminalSessionID: "LIVE-UUID", focusTerminalType: .iterm2)

        // Local tmux (no remoteHost) keeps its existing composite-id / select-pane path.
        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "w4t1p0:LOCAL",
            tmuxPane: "%2", projectPath: "/test", state: .idle,
            event: "UserPromptSubmit"
        )

        #expect(manager.sessions.first?.liveHostPaneID == nil)
    }

    @MainActor
    @Test func addOrUpdateSession_remoteTmux_notFrontmost_doesNotBind() {
        let manager = SessionManager()
        manager.frontmostTerminalTypeProvider = { nil }
        manager.updateFocusedSession(terminalSessionID: "LIVE-UUID", focusTerminalType: .iterm2)

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "w4t1p0:STALE",
            tmuxPane: "%11", projectPath: "/test", state: .idle,
            event: "UserPromptSubmit", remoteHost: "user@host"
        )

        #expect(manager.sessions.first?.liveHostPaneID == nil)
    }

    @MainActor
    @Test func updateFocusedSession_remoteTmux_acceptsActivationTargetViaLiveHostPane() {
        let manager = SessionManager()
        var session = Session(
            agentSessionID: "c1", terminalSessionID: "w4t1p0:STALE",
            tmuxPane: "%11", terminalType: .iterm2, agent: "claude-code",
            projectPath: "/test", state: .idle, startedAt: Date()
        )
        session.remoteHost = "user@host"
        session.liveHostPaneID = "LIVE-UUID"
        manager.testSetSessions([session])

        // Activation targets the composite id; iTerm2 then reports the bare live pane
        // UUID, which must resolve through liveHostPaneID and match the target.
        manager.beginActivation(targetSessionID: "w4t1p0:STALE:%11")
        manager.updateFocusedSession(terminalSessionID: "LIVE-UUID", focusTerminalType: .iterm2)

        #expect(manager.focusedSessionID == "w4t1p0:STALE:%11")
    }

    @MainActor
    @Test func updateFocusedSession_multipleSessionsShareLiveHostPane_firstWins() {
        let manager = SessionManager()
        func remoteTmux(_ pane: String) -> Session {
            var session = Session(
                agentSessionID: "c-\(pane)", terminalSessionID: "w4t1p0:STALE",
                tmuxPane: pane, terminalType: .iterm2, agent: "claude-code",
                projectPath: "/test", state: .idle, startedAt: Date()
            )
            session.remoteHost = "user@host"
            session.liveHostPaneID = "LIVE-UUID"
            return session
        }
        manager.testSetSessions([remoteTmux("%11"), remoteTmux("%12")])

        // Documented limitation: several tmux panes in one iTerm2 pane can't be told
        // apart from iTerm2's side, so focus resolves to the first array match.
        manager.updateFocusedSession(terminalSessionID: "LIVE-UUID", focusTerminalType: .iterm2)

        #expect(manager.focusedSessionID == "w4t1p0:STALE:%11")
    }

    @MainActor
    @Test func focusedTrackedSession_multipleSessionsShareLiveHostPane_returnsNil() {
        let manager = SessionManager()
        func remoteTmux(_ pane: String) -> Session {
            var session = Session(
                agentSessionID: "c-\(pane)", terminalSessionID: "w4t1p0:STALE",
                tmuxPane: pane, terminalType: .iterm2, agent: "claude-code",
                projectPath: "/test", state: .idle, startedAt: Date()
            )
            session.remoteHost = "user@host"
            session.liveHostPaneID = "LIVE-UUID"
            return session
        }
        manager.testSetSessions([remoteTmux("%11"), remoteTmux("%12")])
        manager.isTerminalAppActive = true
        manager.frontmostTerminalTypeProvider = { .iterm2 }

        manager.updateFocusedSession(terminalSessionID: "LIVE-UUID", focusTerminalType: .iterm2)

        #expect(manager.focusedTrackedSession == nil)
    }

    @MainActor
    @Test func updateSessionTerminalInfo_remoteITerm2Tmux_overridesFocusGuessAndResistsPromptSubmitRebind() {
        let manager = SessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.updateFocusedSession(terminalSessionID: "OTHER-PANE", focusTerminalType: .iterm2)

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "w0t7p2:REAL-PANE",
            tmuxPane: "%54", projectPath: "/test", state: .idle,
            event: "Stop", remoteHost: "user@studio"
        )
        #expect(manager.sessions.first?.liveHostPaneID == "OTHER-PANE")
        #expect(manager.focusedSessionID == "w0t7p2:REAL-PANE:%54")

        manager.updateSessionTerminalInfo(
            terminalSessionID: "w0t7p2:REAL-PANE",
            terminalType: .iterm2,
            tabName: "Studio",
            windowName: "Main",
            paneIndex: 2,
            paneCount: 3
        )
        #expect(manager.sessions.first?.liveHostPaneID == "w0t7p2:REAL-PANE")
        #expect(manager.focusedSessionID == "OTHER-PANE")

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "w0t7p2:REAL-PANE",
            tmuxPane: "%54", projectPath: "/test", state: .working,
            event: "UserPromptSubmit", remoteHost: "user@studio"
        )
        #expect(manager.sessions.first?.liveHostPaneID == "w0t7p2:REAL-PANE")
    }

    @MainActor
    @Test func updateSessionTerminalInfo_remoteITerm2Tmux_sameBareUUIDDoesNotChurnFocusOrHideSuppression() {
        let manager = SessionManager()
        manager.frontmostTerminalTypeProvider = { .iterm2 }
        manager.isTerminalAppActive = true
        manager.updateFocusedSession(terminalSessionID: "REAL-PANE", focusTerminalType: .iterm2)

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "w0t7p2:REAL-PANE",
            tmuxPane: "%54", projectPath: "/test", state: .idle,
            event: "Stop", remoteHost: "user@studio"
        )
        let sessionID = "w0t7p2:REAL-PANE:%54"
        #expect(manager.sessions.first?.liveHostPaneID == "REAL-PANE")
        #expect(manager.focusedSessionID == sessionID)

        manager.setSessionHidden(sessionID: sessionID, isHidden: true)
        #expect(manager.revealedHiddenSessionID == nil)

        manager.updateSessionTerminalInfo(
            terminalSessionID: "w0t7p2:REAL-PANE",
            terminalType: .iterm2,
            tabName: "Studio",
            windowName: "Main",
            paneIndex: 0,
            paneCount: 1
        )
        #expect(manager.sessions.first?.liveHostPaneID == "w0t7p2:REAL-PANE")
        #expect(manager.focusedSessionID == sessionID)
        #expect(manager.revealedHiddenSessionID == nil)
    }

    @MainActor
    @Test func updateSessionTerminalInfo_remoteKittyTmux_keepsFocusBinding() {
        let manager = SessionManager()
        manager.frontmostTerminalTypeProvider = { .kitty }
        manager.updateFocusedSession(terminalSessionID: "kitty-win-9", focusTerminalType: .kitty)

        manager.addOrUpdateSession(
            agentSessionID: "c1", terminalSessionID: "1",
            tmuxPane: "%3", terminalType: .kitty, projectPath: "/test", state: .idle,
            event: "Stop", remoteHost: "user@studio"
        )
        #expect(manager.sessions.first?.liveHostPaneID == "kitty-win-9")

        manager.updateSessionTerminalInfo(
            terminalSessionID: "1",
            terminalType: .kitty,
            tabName: "Local Tab",
            windowName: "Window 1",
            paneIndex: 0,
            paneCount: 1
        )
        #expect(manager.sessions.first?.liveHostPaneID == "kitty-win-9")
    }

    // MARK: - isSessionFocused with isTerminalAppActive Tests

    @MainActor
    @Test func isSessionFocused_terminalActiveAndFocused_returnsTrue() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1")])
        manager.updateFocusedSession(terminalSessionID: "s1")
        manager.isTerminalAppActive = true

        #expect(manager.isSessionFocused == true)
    }

    @MainActor
    @Test func isSessionFocused_terminalNotActive_returnsFalse() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1")])
        manager.updateFocusedSession(terminalSessionID: "s1")
        manager.isTerminalAppActive = false

        #expect(manager.isSessionFocused == false)
    }

    // MARK: - backburnerSession / reactivateSession Tests

    @Test @MainActor func backburnerSession_changesStateToBackburner() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .idle)])

        manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .backburner)

        #expect(manager.sessions.first { $0.id == "s1" }?.state == .backburner)
    }

    @Test @MainActor func reactivateSession_changesStateToIdle() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .backburner)])

        manager.testApplyStateChange(sessionID: "s1", from: .backburner, to: .idle)

        #expect(manager.sessions.first { $0.id == "s1" }?.state == .idle)
    }

    @Test @MainActor func permissionFirst_idleToPermission_movesSessionAheadOfIdleQueue() {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("idle1", state: .idle),
            makeSession("idle2", state: .idle)
        ])

        manager.testApplyStateChange(sessionID: "idle2", from: .idle, to: .permission)

        #expect(manager.sessions.map(\.terminalSessionID) == ["idle2", "idle1"])
    }

    @Test @MainActor func permissionFirst_fairBandTransitionMatchesFullReorder() {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        var permission1 = makeSession("permission1", state: .permission)
        permission1.lastBecameIdle = Date(timeIntervalSince1970: 100)
        var permission2 = makeSession("permission2", state: .permission)
        permission2.lastBecameIdle = Date(timeIntervalSince1970: 200)
        var idle = makeSession("idle", state: .idle)
        idle.lastBecameIdle = Date(timeIntervalSince1970: 50)
        let manager = SessionManager()
        manager.testSetSessions([permission1, permission2, idle])
        let transitionTime = Date(timeIntervalSince1970: 300)

        manager.testApplyStateChange(
            sessionID: "idle",
            from: .idle,
            to: .permission,
            now: transitionTime
        )
        let incrementalOrder = manager.sessions.map(\.terminalSessionID)
        manager.reorderForMode(.fair)

        #expect(incrementalOrder == ["permission1", "permission2", "idle"])
        #expect(manager.sessions.map(\.terminalSessionID) == incrementalOrder)
        #expect(manager.sessions.last?.lastBecameIdle == transitionTime)
    }

    @Test @MainActor func permissionFirst_prioBandTransitionMatchesFullReorder() {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.prio.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        var permission = makeSession("permission", state: .permission)
        permission.lastBecameIdle = Date(timeIntervalSince1970: 50)
        var idle1 = makeSession("idle1", state: .idle)
        idle1.lastBecameIdle = Date(timeIntervalSince1970: 200)
        var idle2 = makeSession("idle2", state: .idle)
        idle2.lastBecameIdle = Date(timeIntervalSince1970: 100)
        let manager = SessionManager()
        manager.testSetSessions([permission, idle1, idle2])
        let transitionTime = Date(timeIntervalSince1970: 300)

        manager.testApplyStateChange(
            sessionID: "permission",
            from: .permission,
            to: .idle,
            now: transitionTime
        )
        let incrementalOrder = manager.sessions.map(\.terminalSessionID)
        manager.reorderForMode(.prio)

        #expect(incrementalOrder == ["permission", "idle1", "idle2"])
        #expect(manager.sessions.map(\.terminalSessionID) == incrementalOrder)
        #expect(manager.sessions.first?.lastBecameIdle == transitionTime)
    }

    @Test @MainActor func permissionFirst_newPermissionSession_movesAheadOfExistingIdleSession() {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        let manager = SessionManager()
        manager.addOrUpdateSession(
            agentSessionID: "idle",
            terminalSessionID: "idle",
            projectPath: "/idle",
            state: .idle
        )
        manager.addOrUpdateSession(
            agentSessionID: "permission",
            terminalSessionID: "permission",
            projectPath: "/permission",
            state: .permission
        )

        #expect(manager.sessions.map(\.terminalSessionID) == ["permission", "idle"])
    }

    // MARK: - reorderForMode Tests

    @Test func reorderForMode_fair_permissionGroupedWithIdle() {
        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("work1", state: .working),
            makeSession("perm1", state: .permission),
            makeSession("idle1", state: .idle)
        ])

        manager.reorderForMode(.fair)

        let states = manager.sessions.map(\.state)
        let firstWorkingIdx = states.firstIndex(of: .working)!
        let idleTypes: Set<SessionState> = [.idle, .permission]
        for i in 0 ..< firstWorkingIdx {
            #expect(idleTypes.contains(states[i]))
        }
    }

    @Test func reorderForMode_fair_compactingGroupedWithWorking() {
        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("idle1", state: .idle),
            makeSession("compact1", state: .compacting),
            makeSession("work1", state: .working),
            makeSession("back1", state: .backburner)
        ])

        manager.reorderForMode(.fair)

        #expect(manager.sessions[0].state == .idle)
        let midStates = Set([manager.sessions[1].state, manager.sessions[2].state])
        #expect(midStates == Set([.working, .compacting]))
        #expect(manager.sessions[3].state == .backburner)
    }

    // MARK: - reconcileFocusForTerminal Tests

    private func makeKittySession(_ id: String, state: SessionState = .idle) -> Session {
        Session(
            agentSessionID: id,
            terminalSessionID: id,
            terminalType: .kitty,
            agent: "claude-code",
            projectPath: "/test/\(id)",
            terminalTabName: nil,
            terminalWindowName: nil,
            customName: nil,
            state: state,
            startedAt: Date()
        )
    }

    @MainActor
    @Test func reconcileFocus_kittyActivated_noSessions_noChange() {
        let manager = SessionManager()
        manager.testSetFocusedSessionID("iterm-session")
        manager.testSetSessions([makeSession("iterm-session")])

        manager.testReconcileFocusForTerminal(bundleID: TerminalType.kitty.bundleIdentifier)

        #expect(manager.focusedSessionID == "iterm-session")
    }

    @MainActor
    @Test func reconcileFocus_kittyActivated_focusAlreadyCorrect_noChange() {
        let manager = SessionManager()
        let kittySession = makeKittySession("kitty1")
        manager.testSetSessions([kittySession, makeSession("iterm1")])
        manager.testSetFocusedSessionID(kittySession.id)

        manager.testReconcileFocusForTerminal(bundleID: TerminalType.kitty.bundleIdentifier)

        #expect(manager.focusedSessionID == kittySession.id)
    }

    @MainActor
    @Test func reconcileFocus_kittyActivated_focusStale_reconcilesToKittySession() {
        let manager = SessionManager()
        let kittySession = makeKittySession("kitty1")
        manager.testSetSessions([kittySession, makeSession("iterm1")])
        // Focus is on an iTerm2 session — stale for Kitty activation
        manager.testSetFocusedSessionID("iterm1")

        manager.testReconcileFocusForTerminal(bundleID: TerminalType.kitty.bundleIdentifier)

        #expect(manager.focusedSessionID == kittySession.id)
    }

    @MainActor
    @Test func reconcileFocus_kittyActivated_focusNil_reconcilesToKittySession() {
        let manager = SessionManager()
        let kittySession = makeKittySession("kitty1")
        manager.testSetSessions([kittySession])

        manager.testReconcileFocusForTerminal(bundleID: TerminalType.kitty.bundleIdentifier)

        #expect(manager.focusedSessionID == kittySession.id)
    }

    @MainActor
    @Test func reconcileFocus_iterm2Activated_noReconciliation() {
        let manager = SessionManager()
        let kittySession = makeKittySession("kitty1")
        manager.testSetSessions([kittySession, makeSession("iterm1")])
        manager.testSetFocusedSessionID(kittySession.id)

        manager.testReconcileFocusForTerminal(bundleID: TerminalType.iterm2.bundleIdentifier)

        #expect(manager.focusedSessionID == kittySession.id)
    }

    @MainActor
    @Test func reconcileFocus_kittySessionCreated_thenActivated_focusesNewSession() {
        let manager = SessionManager()
        manager.testSetSessions([makeSession("iterm1")])
        manager.testSetFocusedSessionID("iterm1")

        let kittySession = makeKittySession("kitty1")
        manager.testSetSessions([makeSession("iterm1"), kittySession])

        manager.testReconcileFocusForTerminal(bundleID: TerminalType.kitty.bundleIdentifier)

        #expect(manager.focusedSessionID == kittySession.id)
    }

    // MARK: - Reorder × Mode × State Transition Matrix

    @Test @MainActor func reorderDuringTransition_idleToBusy_fairMode_movesBelowIdle() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        // s1 goes busy — should move below remaining idle sessions (bottom of busy section)
        manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s3", "s1"])
    }

    @Test @MainActor func reorderDuringTransition_idleToBusy_fairMode_landsBeforeBackburner() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .backburner)
        ])

        // Bottom of busy with a backburner present: s1 lands between idle and backburner.
        manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s1", "s3"])
    }

    @Test @MainActor func reorderDuringTransition_idleToBusy_prioMode_movesBelowIdle() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.prio)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        // Prio treats idle→busy the same as fair: lands at bottom of busy
        manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s3", "s1"])
    }

    @Test @MainActor func reorderDuringTransition_permissionToBusy_fairMode_treatsPermissionAsIdle() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .permission),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        // permission→busy is a wasIdle→!isIdle transition, so s1 drops to bottom of busy
        manager.testApplyStateChange(sessionID: "s1", from: .permission, to: .working)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s3", "s1"])
    }

    @Test @MainActor func reorderDuringTransition_backburnerToIdle_prioMode_toTopOfIdle() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.prio)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .backburner)
        ])

        manager.testApplyStateChange(sessionID: "s3", from: .backburner, to: .idle)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s3", "s1", "s2"])
    }

    @Test @MainActor func reorderDuringTransition_backburnerToIdle_fairMode_toBottomOfIdle() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .backburner)
        ])

        // Fair mode: idle returns go to bottom of idle section (before any busy/backburner)
        manager.testApplyStateChange(sessionID: "s3", from: .backburner, to: .idle)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func reorderDuringTransition_busyToIdle_fairMode_landsBeforeBackburner() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .working),
            makeSession("s3", state: .backburner)
        ])

        // Bottom of idle with a backburner present: s2 slots between s1 and s3.
        manager.testApplyStateChange(sessionID: "s2", from: .working, to: .idle)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func reorderDuringTransition_busyToIdle_prioMode_toTopOfIdle() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.prio)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .working)
        ])

        manager.testApplyStateChange(sessionID: "s3", from: .working, to: .idle)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s3", "s1", "s2"])
    }

    @Test @MainActor func reorderDuringTransition_idleToBackburner_fairMode_toBottomOfBackburner() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .backburner)
        ])

        manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .backburner)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s3", "s1"])
    }

    @Test @MainActor func reorderDuringTransition_busyToBackburner_fairMode_toBottomOfBackburner() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .working),
            makeSession("s3", state: .backburner)
        ])

        // Backburner hotkey on a working session — lands at bottom of backburner
        manager.testApplyStateChange(sessionID: "s2", from: .working, to: .backburner)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s3", "s2"])
    }

    @Test @MainActor func reorderDuringTransition_compactingTreatedAsBusy() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .working)
        ])

        // idle→compacting is a busy transition — s1 should drop to bottom of busy
        manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .compacting)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s1"])
    }

    @Test @MainActor func reorderDuringTransition_compactingToIdle_fairMode_toBottomOfIdle() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .compacting)
        ])

        // compaction completes — s2 returns to bottom of idle
        manager.testApplyStateChange(sessionID: "s2", from: .compacting, to: .idle)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2"])
    }

    @Test @MainActor func reorderDuringTransition_staticMode_noReorderRegardlessOfTransition() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.static)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func reorderDuringTransition_groupedMode_noReorderOnStateChange() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.grouped)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .backburner)
        ])

        manager.testApplyStateChange(sessionID: "s3", from: .backburner, to: .idle)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func reorderDuringTransition_idleToIdleStateRoundtrip_noSpuriousReorder() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        // testApplyStateChange bypasses the `if oldState != state` guard, but
        // handleStateTransition only fires a move when a category boundary is crossed.
        // idle→idle never crosses, so order stays intact.
        manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .idle)

        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    // MARK: - moveSessionToBackOfQueue Tests

    @Test @MainActor func moveToBack_fairMode_allIdle_movesToEnd() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        manager.moveSessionToBackOfQueue(sessionID: "s1")

        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s3", "s1"])
    }

    @Test @MainActor func moveToBack_landsBeforeBusyAndBackburner() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .working),
            makeSession("s4", state: .backburner)
        ])

        manager.moveSessionToBackOfQueue(sessionID: "s1")

        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s1", "s3", "s4"])
    }

    @Test @MainActor func moveToBack_singleIdleSession_unchanged() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([makeSession("s1", state: .idle)])

        manager.moveSessionToBackOfQueue(sessionID: "s1")

        #expect(manager.sessions.map(\.terminalSessionID) == ["s1"])
    }

    @Test @MainActor func moveToBack_nonCyclableSession_isNoOp() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .working),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        manager.moveSessionToBackOfQueue(sessionID: "s1")

        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func moveToBack_doesNotChangeLastBecameIdle() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        var s1 = makeSession("s1", state: .idle)
        s1.lastBecameIdle = Date(timeIntervalSince1970: 0)
        manager.testSetSessions([s1, makeSession("s2", state: .idle), makeSession("s3", state: .idle)])

        manager.moveSessionToBackOfQueue(sessionID: "s1")

        let movedIdle = manager.sessions.first(where: { $0.terminalSessionID == "s1" })?.lastBecameIdle
        #expect(movedIdle == Date(timeIntervalSince1970: 0))
    }

    @Test @MainActor func moveToBack_prioMode_movesToEnd() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.prio)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        #expect(manager.moveSessionToBackOfQueue(sessionID: "s1"))
        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s3", "s1"])
    }

    @Test @MainActor func moveToBack_permissionFirst_staysWithinPermissionBand() {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("permission1", state: .permission),
            makeSession("permission2", state: .permission),
            makeSession("idle", state: .idle)
        ])

        manager.moveSessionToBackOfQueue(sessionID: "permission1")

        #expect(manager.sessions.map(\.terminalSessionID) == ["permission2", "permission1", "idle"])
    }

    @Test @MainActor func moveToBack_permissionFirst_idleStaysBelowPermissions() {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("permission", state: .permission),
            makeSession("idle1", state: .idle),
            makeSession("idle2", state: .idle)
        ])

        manager.moveSessionToBackOfQueue(sessionID: "idle1")

        #expect(manager.sessions.map(\.terminalSessionID) == ["permission", "idle2", "idle1"])
    }

    @Test @MainActor func moveToBack_permissionFirst_survivesUnrelatedStateTransition() {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        var permission1 = makeSession("permission1", state: .permission)
        permission1.lastBecameIdle = Date(timeIntervalSince1970: 1)
        var permission2 = makeSession("permission2", state: .permission)
        permission2.lastBecameIdle = Date(timeIntervalSince1970: 2)
        let manager = SessionManager()
        manager.testSetSessions([
            permission1,
            permission2,
            makeSession("idle", state: .idle)
        ])

        manager.moveSessionToBackOfQueue(sessionID: "permission1")
        manager.testApplyStateChange(sessionID: "idle", from: .idle, to: .working)

        #expect(manager.sessions.map(\.terminalSessionID) == ["permission2", "permission1", "idle"])
    }

    @Test @MainActor func moveToBack_permissionFirst_survivesNewSessionArrival() {
        let restore = preserveDefaults(
            AppStorageKeys.queueOrderMode,
            AppStorageKeys.prioritizePermissionSessions
        )
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        var permission1 = makeSession("permission1", state: .permission)
        permission1.lastBecameIdle = Date(timeIntervalSince1970: 1)
        var permission2 = makeSession("permission2", state: .permission)
        permission2.lastBecameIdle = Date(timeIntervalSince1970: 2)
        let manager = SessionManager()
        manager.testSetSessions([
            permission1,
            permission2,
            makeSession("idle", state: .idle)
        ])
        manager.moveSessionToBackOfQueue(sessionID: "permission1")

        manager.addOrUpdateSession(
            agentSessionID: "permission3",
            terminalSessionID: "permission3",
            projectPath: "/permission3",
            state: .permission
        )

        #expect(manager.sessions.map(\.terminalSessionID)
            == ["permission2", "permission1", "permission3", "idle"])
    }

    @Test @MainActor func moveToBack_staticMode_isNoOp() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.static)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        #expect(manager.moveSessionToBackOfQueue(sessionID: "s1") == false)
        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func moveToBack_groupedMode_isNoOp() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.grouped)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        #expect(manager.moveSessionToBackOfQueue(sessionID: "s1") == false)
        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func moveToBack_alreadyAtBottomOfIdle_isNoOpButApplicable() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .working)
        ])

        #expect(manager.moveSessionToBackOfQueue(sessionID: "s2"))
        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func moveToBack_withNilFocus_anchorsAndAdvancesToNext() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        manager.moveSessionToBackOfQueue(sessionID: "s1")
        manager.updateFocusedSession(terminalSessionID: "s1")
        let next = manager.cycleForward()

        #expect(next?.terminalSessionID == "s2")
    }

    @Test @MainActor func moveToBack_thenCycleForward_advancesToNext() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])
        manager.testSetFocusedSessionID("s1")

        manager.moveSessionToBackOfQueue(sessionID: "s1")
        let next = manager.cycleForward()

        #expect(next?.terminalSessionID == "s2")
        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s3", "s1"])
    }

    // MARK: - sendToBackOfQueue Tests

    @Test @MainActor func sendToBack_middleSession_returnsHeadAndMoves() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        let next = manager.sendToBackOfQueue(sessionID: "s2")

        #expect(next?.terminalSessionID == "s1")
        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s3", "s2"])
    }

    @Test @MainActor func sendToBack_lastSession_returnsHead() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        let next = manager.sendToBackOfQueue(sessionID: "s3")

        #expect(next?.terminalSessionID == "s1")
        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func sendToBack_topSession_returnsNext() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        let next = manager.sendToBackOfQueue(sessionID: "s1")

        #expect(next?.terminalSessionID == "s2")
        #expect(manager.sessions.map(\.terminalSessionID) == ["s2", "s3", "s1"])
    }

    @Test @MainActor func sendToBack_wrapSkipsBusyAndBackburner() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .working),
            makeSession("s4", state: .backburner)
        ])

        let next = manager.sendToBackOfQueue(sessionID: "s2")

        #expect(next?.terminalSessionID == "s1")
        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3", "s4"])
    }

    @Test @MainActor func sendToBack_repeatedFromMiddle_rotatesFromTop() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle),
            makeSession("s4", state: .idle),
            makeSession("s5", state: .idle)
        ])

        var visited: [String] = []
        var current = "s3"
        for _ in 0 ..< 4 {
            guard let next = manager.sendToBackOfQueue(sessionID: current) else { break }
            visited.append(next.terminalSessionID)
            current = next.id
        }

        #expect(visited == ["s1", "s2", "s4", "s5"])
    }

    @Test(arguments: [QueueOrderMode.fair, .prio])
    @MainActor func sendToBack_middleIdle_permissionFirst_returnsPermissionAtTop(mode: QueueOrderMode) {
        let manager = SessionManager()
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode, AppStorageKeys.prioritizePermissionSessions)
        defer { restore() }
        UserDefaults.standard.set(mode.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        manager.testSetSessions([
            makeSession("p1", state: .permission),
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        let next = manager.sendToBackOfQueue(sessionID: "s2")

        #expect(next?.terminalSessionID == "p1")
        #expect(manager.sessions.map(\.terminalSessionID) == ["p1", "s1", "s3", "s2"])
    }

    @Test @MainActor func sendToBack_lastPermission_permissionFirst_returnsFirstIdle() {
        let manager = SessionManager()
        let restore = preserveDefaults(AppStorageKeys.queueOrderMode, AppStorageKeys.prioritizePermissionSessions)
        defer { restore() }
        UserDefaults.standard.set(QueueOrderMode.fair.rawValue, forKey: AppStorageKeys.queueOrderMode)
        UserDefaults.standard.set(true, forKey: AppStorageKeys.prioritizePermissionSessions)

        manager.testSetSessions([
            makeSession("p1", state: .permission),
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle)
        ])

        let next = manager.sendToBackOfQueue(sessionID: "p1")

        #expect(next?.terminalSessionID == "s1")
        #expect(manager.sessions.map(\.terminalSessionID) == ["p1", "s1", "s2"])
    }

    @Test @MainActor func sendToBack_singleSession_returnsItself() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([makeSession("s1", state: .idle)])

        let next = manager.sendToBackOfQueue(sessionID: "s1")

        #expect(next?.terminalSessionID == "s1")
    }

    @Test @MainActor func sendToBack_nonCyclableSession_returnsNil() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .working),
            makeSession("s2", state: .idle)
        ])

        #expect(manager.sendToBackOfQueue(sessionID: "s1") == nil)
        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2"])
    }

    @Test @MainActor func sendToBack_staticMode_returnsNil() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.static)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        #expect(manager.sendToBackOfQueue(sessionID: "s1") == nil)
        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func sendToBack_prioMode_returnsHeadAndMoves() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.prio)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        let next = manager.sendToBackOfQueue(sessionID: "s2")

        #expect(next?.terminalSessionID == "s1")
        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s3", "s2"])
    }

    @Test @MainActor func sendToBack_groupedMode_returnsNil() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.grouped)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        #expect(manager.sendToBackOfQueue(sessionID: "s1") == nil)
        #expect(manager.sessions.map(\.terminalSessionID) == ["s1", "s2", "s3"])
    }

    @Test @MainActor func sendToBack_multipleSessions_advancesColorIndex() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])
        let before = manager.activeColorIndex

        manager.sendToBackOfQueue(sessionID: "s2")

        #expect(manager.activeColorIndex != before)
    }

    @Test @MainActor func sendToBack_singleSession_doesNotAdvanceColorIndex() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([makeSession("s1", state: .idle)])
        let before = manager.activeColorIndex

        manager.sendToBackOfQueue(sessionID: "s1")

        #expect(manager.activeColorIndex == before)
    }

    // MARK: - nextSession(afterSendingOff:) Tests

    @MainActor
    private func makeManagerWithFocusedMiddleBackburnered() -> SessionManager {
        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])
        manager.updateFocusedSession(terminalSessionID: "s2")
        manager.backburnerSession(terminalSessionID: "s2")
        return manager
    }

    @Test @MainActor func nextSessionAfterSendingOff_fair_backburneredMiddle_returnsHeadOfQueue() {
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }
        let manager = makeManagerWithFocusedMiddleBackburnered()

        #expect(manager.nextSession(afterSendingOff: "s2")?.terminalSessionID == "s1")
    }

    @Test @MainActor func focusNextSessionAfterSendingOff_recordsHeadAsCurrentSession() {
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }
        let manager = makeManagerWithFocusedMiddleBackburnered()

        let next = manager.focusNextSession(afterSendingOff: "s2")

        #expect(next?.terminalSessionID == "s1")
        #expect(manager.currentSession?.terminalSessionID == "s1")
    }

    @Test @MainActor func focusNextSessionAfterSendingOff_staleHeadRemoved_recordsNewHead() {
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }
        let manager = makeManagerWithFocusedMiddleBackburnered()
        _ = manager.focusNextSession(afterSendingOff: "s2")

        manager.removeSession(sessionID: "s1")
        let retry = manager.focusNextSession(afterSendingOff: "s2")

        #expect(retry?.terminalSessionID == "s3")
        #expect(manager.currentSession?.terminalSessionID == "s3")
    }

    @Test @MainActor func prepareJumpAfterSendingOff_backburneredMiddle_advancesColorIndex() {
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }
        let manager = makeManagerWithFocusedMiddleBackburnered()
        let before = manager.activeColorIndex

        let next = manager.prepareJump(afterSendingOff: "s2")

        #expect(next?.terminalSessionID == "s1")
        #expect(manager.activeColorIndex != before)
    }

    @Test @MainActor func prepareJumpAfterSendingOff_onlyCyclableIsSentOff_keepsColorIndex() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .working)
        ])
        let before = manager.activeColorIndex

        let next = manager.prepareJump(afterSendingOff: "s1")

        #expect(next?.terminalSessionID == "s1")
        #expect(manager.activeColorIndex == before)
    }

    @Test @MainActor func nextSessionAfterSendingOff_prio_skipsSentOffSessionAtHead() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.prio)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle)
        ])

        #expect(manager.nextSession(afterSendingOff: "s1")?.terminalSessionID == "s2")
    }

    @Test @MainActor func nextSessionAfterSendingOff_onlyCyclableIsSentOff_returnsItself() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .working)
        ])

        #expect(manager.nextSession(afterSendingOff: "s1")?.terminalSessionID == "s1")
    }

    @Test @MainActor func nextSessionAfterSendingOff_noneCyclable_returnsNil() {
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        manager.testSetSessions([
            makeSession("s1", state: .backburner),
            makeSession("s2", state: .working)
        ])

        #expect(manager.nextSession(afterSendingOff: "s1") == nil)
    }

    @Test @MainActor func nextSessionAfterSendingOff_static_keepsPositionalCursor() {
        let restore = overrideQueueOrderMode(.static)
        defer { restore() }
        let manager = makeManagerWithFocusedMiddleBackburnered()

        #expect(manager.nextSession(afterSendingOff: "s2")?.terminalSessionID == "s3")
    }

    // MARK: - Daily stats: rollover & terminate-commit

    private func freshStatsManager(function: String = #function) -> (SessionManager, DailyStatsStore) {
        let store = DailyStatsStore(defaults: TestDefaults.fresh(function: function))
        return (SessionManager(dailyStats: store), store)
    }

    @Test func handleDayRolloverIfNeeded_splitsWorkingSessionAtMidnight() {
        let (manager, store) = freshStatsManager()
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        let lastBecameWorking = yesterday.addingTimeInterval(23 * 3600) // 23:00 yesterday

        var session = makeSession("s1", state: .working)
        session.lastBecameWorking = lastBecameWorking
        session.busyTimeToday = 500
        manager.testSetSessions([session])
        manager.testSetLastSeenDay(yesterday)

        manager.handleDayRolloverIfNeeded(now: today.addingTimeInterval(120)) // 00:02 today

        // 23:00 -> 00:00 = 3600s committed to yesterday's bucket.
        #expect(store.busySeconds(for: yesterday) == 3600)
        #expect(manager.sessions[0].busyTimeToday == 0)
        // Working clock restarted at midnight so post-midnight time accrues to today.
        #expect(manager.sessions[0].lastBecameWorking == today)
    }

    @Test func handleDayRolloverIfNeeded_noopWhenSameDay() {
        let (manager, store) = freshStatsManager()
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))

        var session = makeSession("s1", state: .working)
        session.lastBecameWorking = today.addingTimeInterval(3600)
        session.busyTimeToday = 250
        manager.testSetSessions([session])
        manager.testSetLastSeenDay(today)

        manager.handleDayRolloverIfNeeded(now: today.addingTimeInterval(7200))

        #expect(manager.sessions[0].busyTimeToday == 250) // untouched
        #expect(store.dailyBusySeconds.isEmpty) // nothing committed
    }

    @Test func commitInProgressBusyTime_commitsAndClearsWorkingSessions() {
        let (manager, store) = freshStatsManager()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let now = start.addingTimeInterval(600)

        var working = makeSession("s1", state: .working)
        working.lastBecameWorking = start
        var idle = makeSession("s2", state: .idle)
        idle.lastBecameWorking = nil
        manager.testSetSessions([working, idle])

        manager.commitInProgressBusyTime(now: now)

        #expect(store.busySeconds(for: now) == 600)
        #expect(manager.sessions[0].busyTimeToday == 600)
        #expect(manager.sessions[0].lastBecameWorking == nil)
        // Idle session untouched.
        #expect(manager.sessions[1].busyTimeToday == 0)
    }

    @Test(arguments: [SessionState.working, .compacting])
    @MainActor
    func removeSession_busyState_commitsOpenStretch(state: SessionState) {
        let (manager, store) = freshStatsManager()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(10)
        var session = makeSession("s1", state: state)
        session.lastBecameWorking = start
        manager.testSetSessions([session])

        manager.removeSession(sessionID: "s1", now: end)

        #expect(manager.sessions.isEmpty)
        #expect(store.busySeconds(for: end) == 10)
    }

    @Test @MainActor func removeAfterWorkingToIdle_doesNotDoubleCount() {
        let (manager, store) = freshStatsManager()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(10)
        var session = makeSession("s1", state: .working)
        session.lastBecameWorking = start
        manager.testSetSessions([session])

        manager.testApplyStateChange(sessionID: "s1", from: .working, to: .idle, now: end)
        manager.removeSession(sessionID: "s1", now: end.addingTimeInterval(5))

        #expect(store.busySeconds(for: end) == 10)
    }

    @Test @MainActor func removeSessionsByTerminalID_commitsEveryOpenPaneOnce() {
        let (manager, store) = freshStatsManager()
        let end = Date(timeIntervalSince1970: 1_700_000_100)
        var first = makeSession("terminal", state: .working)
        first.tmuxPane = "%1"
        first.lastBecameWorking = end.addingTimeInterval(-10)
        var second = makeSession("terminal", state: .compacting)
        second.tmuxPane = "%2"
        second.lastBecameWorking = end.addingTimeInterval(-20)
        manager.testSetSessions([first, second])

        manager.removeSessionsByTerminalID("terminal", terminalType: .iterm2, now: end)

        #expect(manager.sessions.isEmpty)
        #expect(store.busySeconds(for: end) == 30)
    }

    @Test @MainActor func removeSession_idleDoesNotAddBusyTime() {
        let (manager, store) = freshStatsManager()
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        manager.testSetSessions([makeSession("s1", state: .idle)])

        manager.removeSession(sessionID: "s1", now: now)

        #expect(manager.sessions.isEmpty)
        #expect(store.busySeconds(for: now) == 0)
    }

    @Test @MainActor func stateTransition_leaveWorking_commitsToBothCounters() {
        let (manager, store) = freshStatsManager()
        let lbw = Date(timeIntervalSince1970: 1_700_000_000)
        let now = lbw.addingTimeInterval(10)

        var session = makeSession("s1", state: .working)
        session.lastBecameWorking = lbw
        manager.testSetSessions([session])

        manager.testApplyStateChange(sessionID: "s1", from: .working, to: .idle, now: now)

        // Deterministic clock → exact 10s, no tolerance needed.
        #expect(manager.sessions[0].busyTimeToday == 10)
        #expect(store.busySeconds(for: now) == 10)
        #expect(manager.sessions[0].busyTimeToday == store.busySeconds(for: now))
        // Working clock cleared so the next leave-working can't double-count.
        #expect(manager.sessions[0].lastBecameWorking == nil)
    }

    @Test @MainActor func stateTransition_enterWorking_setsClockOnly() {
        let (manager, store) = freshStatsManager()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        var session = makeSession("s1", state: .idle)
        session.busyTimeToday = 42
        manager.testSetSessions([session])

        manager.testApplyStateChange(sessionID: "s1", from: .idle, to: .working, now: now)

        #expect(manager.sessions[0].lastBecameWorking == now)
        #expect(manager.sessions[0].busyTimeToday == 42)
        #expect(store.todayBusySeconds == 0)
    }

    @Test @MainActor func removeSession_preservesDailyStats_chartTotalIsSupersetOfRowSum() {
        let (manager, store) = freshStatsManager()
        let lbw = Date(timeIntervalSince1970: 1_700_000_000)
        let now = lbw.addingTimeInterval(10)

        var session = makeSession("s1", state: .working)
        session.lastBecameWorking = lbw
        manager.testSetSessions([session])

        manager.testApplyStateChange(sessionID: "s1", from: .working, to: .idle, now: now)
        let committed = store.busySeconds(for: now)
        #expect(committed == 10)

        manager.removeSession(sessionID: "s1")

        // Session is gone, but dailyStats kept its contribution —
        // chart total (10) ≥ row sum (0).
        #expect(manager.sessions.isEmpty)
        #expect(store.busySeconds(for: now) == committed)
    }

    @Test func restart_persistsDailyStats_butSessionsStartFresh() {
        let defaults = TestDefaults.fresh()

        // "Pre-restart": seed the store with today's bucket.
        let store1 = DailyStatsStore(defaults: defaults)
        store1.addBusyTime(180, on: Date())
        #expect(store1.todayBusySeconds == 180)

        // "Restart": new store reading the same defaults; fresh SessionManager.
        let store2 = DailyStatsStore(defaults: defaults)
        let manager = SessionManager(dailyStats: store2)

        // dailyStats survived the restart.
        #expect(store2.todayBusySeconds == 180)

        // New sessions register with busyTimeToday = 0 — the manager does NOT
        // back-fill per-session counters from the persisted store.
        let session = makeSession("s1", state: .idle)
        manager.testSetSessions([session])
        #expect(manager.sessions[0].busyTimeToday == 0)
    }
}

@Suite("SessionManager dismissal")
struct SessionManagerDismissalTests {
    private let dismissedAt = TestFixtures.date("2026-09-04T12:00:30Z")
    private let beforeDismissal = TestFixtures.date("2026-09-04T12:00:00Z")

    @MainActor
    private func add(
        _ manager: SessionManager,
        terminal: String,
        agentSession: String = "native",
        state: SessionState = .idle,
        binding: String
    ) {
        manager.addOrUpdateSession(
            agentSessionID: agentSession,
            terminalSessionID: terminal,
            projectPath: "/test/project",
            state: state,
            bindingID: binding
        )
    }

    @Test @MainActor func dismissSessionHidesEveryBindingTheRowCarried() {
        let hidden = HiddenBindingStore(defaults: TestDefaults.fresh())
        let manager = TestFixtures.isolatedSessionManager(hiddenBindings: hidden)
        add(manager, terminal: "s1", agentSession: "first", binding: "b1")
        add(manager, terminal: "s1", agentSession: "second", binding: "b2")

        manager.dismissSession(sessionID: "s1", now: dismissedAt)

        #expect(manager.sessions.isEmpty)
        #expect(hidden.hides("b1", observedAt: beforeDismissal))
        #expect(hidden.hides("b2", observedAt: beforeDismissal))
    }

    @Test @MainActor func aNewEventForADismissedBindingBringsTheRowBackAndRevealsIt() {
        let hidden = HiddenBindingStore(defaults: TestDefaults.fresh())
        let manager = TestFixtures.isolatedSessionManager(hiddenBindings: hidden)
        add(manager, terminal: "s1", binding: "b1")
        manager.dismissSession(sessionID: "s1", now: dismissedAt)

        add(manager, terminal: "s1", state: .working, binding: "b1")

        #expect(manager.sessions.map(\.id) == ["s1"])
        #expect(manager.sessions[0].hooklinesinkerBindingIDs == ["b1"])
        #expect(hidden.hides("b1", observedAt: beforeDismissal) == false)
    }

    @Test @MainActor func automaticRemovalDoesNotHideTheBinding() {
        let hidden = HiddenBindingStore(defaults: TestDefaults.fresh())
        let manager = TestFixtures.isolatedSessionManager(hiddenBindings: hidden)
        add(manager, terminal: "s1", binding: "b1")

        manager.removeSession(sessionID: "s1")

        #expect(hidden.hides("b1", observedAt: beforeDismissal) == false)
    }

    @Test @MainActor func clearAllSessionsClearsRowsFocusCyclingAndHiddenBindings() {
        let hidden = HiddenBindingStore(defaults: TestDefaults.fresh())
        let manager = TestFixtures.isolatedSessionManager(hiddenBindings: hidden)
        add(manager, terminal: "s1", binding: "b1")
        add(manager, terminal: "s2", binding: "b2")
        add(manager, terminal: "s3", binding: "b3")
        manager.dismissSession(sessionID: "s3", now: dismissedAt)
        manager.testSetFocusedSessionID("s1")
        _ = manager.cycleForward()
        manager.testSetLastActiveSessionID("s2")
        if let notification = manager.makeNotificationTarget(sessionID: "s2") {
            manager.recordLastNotification(notification)
        }
        #expect(manager.cyclingState != .initial)
        #expect(manager.lastActiveSessionID == "s2")

        manager.clearAllSessions()

        #expect(manager.sessions.isEmpty)
        #expect(manager.focusedSessionID == nil)
        #expect(manager.lastActiveSessionID == nil)
        #expect(manager.lastNotifiedSessionID == nil)
        #expect(manager.cyclingState == .initial)
        #expect(hidden.hides("b3", observedAt: beforeDismissal) == false)
    }

    @Test @MainActor func clearAllSessionsCommitsInProgressBusyTime() {
        let stats = DailyStatsStore(defaults: TestDefaults.fresh("stats"))
        let manager = TestFixtures.isolatedSessionManager(dailyStats: stats)
        let now = Date()
        add(manager, terminal: "s1", state: .working, binding: "b1")
        var working = manager.sessions[0]
        working.lastBecameWorking = now.addingTimeInterval(-60)
        manager.testSetSessions([working])

        manager.clearAllSessions(now: now)

        #expect(stats.busySeconds(for: now) == 60)
    }
}
