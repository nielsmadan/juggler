import AppKit
@testable import Juggler
import Testing

@Suite("SessionListController", .serialized)
struct SessionListControllerTests {
    // MARK: - moveSelection Tests

    // Selection is id-based and moves within the *visible* (rendered) order passed
    // in — not the raw `sessions` array index — so navigation follows what's on
    // screen even when the backing array drifts out of section order.

    @Test func moveSelection_fromNil_downGoesToFirst() {
        let controller = SessionListController()
        let visible = [makeSession("A"), makeSession("B"), makeSession("C")]
        #expect(controller.selectedSessionID == nil)

        controller.moveSelection(by: 1, in: visible)

        #expect(controller.selectedSessionID == "A")
    }

    @Test func moveSelection_fromNil_upGoesToLast() {
        let controller = SessionListController()
        let visible = [makeSession("A"), makeSession("B"), makeSession("C")]

        controller.moveSelection(by: -1, in: visible)

        #expect(controller.selectedSessionID == "C")
    }

    @Test func moveSelection_wrapsForward() {
        let controller = SessionListController()
        let visible = [makeSession("A"), makeSession("B"), makeSession("C")]
        controller.moveSelection(by: 1, in: visible)
        controller.moveSelection(by: 1, in: visible)
        controller.moveSelection(by: 1, in: visible)
        controller.moveSelection(by: 1, in: visible)

        #expect(controller.selectedSessionID == "A")
    }

    @Test func moveSelection_wrapsBackward() {
        let controller = SessionListController()
        let visible = [makeSession("A"), makeSession("B"), makeSession("C")]
        controller.moveSelection(by: 1, in: visible)
        controller.moveSelection(by: -1, in: visible)

        #expect(controller.selectedSessionID == "C")
    }

    @Test func moveSelection_emptyVisible_noOp() {
        let controller = SessionListController()

        controller.moveSelection(by: 1, in: [])

        #expect(controller.selectedSessionID == nil)
    }

    /// The core regression, end-to-end: the raw `sessions` array is deliberately
    /// NOT section-grouped (idle, working, idle), but driving `moveSelection` with
    /// `orderedVisibleSessions()` walks the *rendered* (grouped) order rather than the raw
    /// array order.
    @Test @MainActor func moveSelection_followsVisibleOrder_notRawArrayOrder() {
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }

        let controller = SessionListController()
        let manager = SessionManager()
        // Raw order: idle, working, idle.
        manager.testSetSessions([
            makeSession("idleA", state: .idle),
            makeSession("work1", state: .working),
            makeSession("idleB", state: .idle)
        ])

        var seen: [String] = []
        for _ in 0 ..< 3 {
            controller.moveSelection(by: 1, in: manager.orderedVisibleSessions())
            seen.append(controller.selectedSessionID ?? "nil")
        }

        #expect(manager.sessions.map(\.terminalSessionID) == ["idleA", "work1", "idleB"])
        #expect(seen == ["idleA", "idleB", "work1"])
    }

    /// When the selected session is temporarily absent from the visible list (e.g.
    /// mid section-animation), moving holds the selection instead of jumping to
    /// first/last.
    @Test func moveSelection_holdsWhenSelectionNotInVisible() {
        let controller = SessionListController()
        controller.moveSelection(by: 1, in: [makeSession("A"), makeSession("B")]) // A
        #expect(controller.selectedSessionID == "A")

        // "A" no longer in the visible list — selection must not jump.
        controller.moveSelection(by: 1, in: [makeSession("B"), makeSession("C")])
        #expect(controller.selectedSessionID == "A")
    }

    // MARK: - syncSelection Tests

    @Test func syncSelection_keepsSelection_acrossReorder() {
        let controller = SessionListController()
        let sessions = [makeSession("A"), makeSession("B"), makeSession("C")]

        controller.moveSelection(by: 1, in: sessions) // A
        controller.moveSelection(by: 1, in: sessions) // B
        #expect(controller.selectedSessionID == "B")

        // Reorder — id-based selection is inherently stable.
        let reordered = [sessions[1], sessions[0], sessions[2]] // B, A, C
        controller.syncSelection(sessions: reordered)

        #expect(controller.selectedSessionID == "B")
    }

    @Test func syncSelection_fallsBackToFirst_whenSelectionLost() {
        let controller = SessionListController()
        let sessions = [makeSession("A"), makeSession("B")]

        controller.moveSelection(by: 1, in: sessions) // A
        controller.moveSelection(by: 1, in: sessions) // B

        // Session B removed.
        let reduced = [makeSession("A")]
        controller.syncSelection(sessions: reduced)

        #expect(controller.selectedSessionID == "A")
    }

    @Test func syncSelection_emptySessions_clearsSelection() {
        let controller = SessionListController()
        let sessions = [makeSession("A")]

        controller.moveSelection(by: 1, in: sessions)
        #expect(controller.selectedSessionID == "A")

        controller.syncSelection(sessions: [])

        #expect(controller.selectedSessionID == nil)
    }

    // MARK: - Session Editing Tests

    @Test func editNoteSelected_validSelectionSetsTarget() {
        let controller = SessionListController()
        let sessions = [makeSession("s1"), makeSession("s2")]
        controller.setSelection(toSessionID: "s2", syncColor: false)

        controller.editNoteSelected(sessions: sessions)

        #expect(controller.sessionToEditNote?.id == "s2")
    }

    @Test func editNoteSelected_noSelectionDoesNothing() {
        let controller = SessionListController()
        controller.editNoteSelected(sessions: [makeSession("s1")])
        #expect(controller.sessionToEditNote == nil)
    }

    @Test @MainActor func snoozeSelectedKeepsTheCapturedConversationThroughSelectionChanges() throws {
        let now = TestFixtures.date("2026-12-20T12:00:00Z")
        let controller = SessionListController()
        let manager = TestFixtures.isolatedSessionManager()
        manager.testSetSessions([makeSession("first"), makeSession("second")])
        controller.setSelection(toSessionID: "second", sessionManager: manager)

        controller.snoozeSelected(sessionManager: manager)
        let editor = try #require(controller.sessionToSnooze)
        #expect(editor.target.id == "second")
        #expect(!controller.acceptsShortcuts)
        controller.setSelection(toSessionID: "first", sessionManager: manager)
        editor.draft.updateText("15m", now: now)
        let choice = try #require(editor.draft.choiceForSubmission(now: now + 5))

        #expect(controller.saveSnooze(choice, for: editor, now: now + 5, sessionManager: manager) == .saved)
        #expect(controller.sessionToSnooze == nil)
        #expect(controller.acceptsShortcuts)
        #expect(!editor.isActive)
        #expect(manager.sessions.first { $0.id == "first" }?.state == .idle)
        #expect(manager.sessions.first { $0.id == "second" }?.snoozedUntil == now + 900)
    }

    @Test @MainActor func clickedMonitorActionUsesClickedRowRatherThanSelection() throws {
        let controller = SessionListController()
        let manager = TestFixtures.isolatedSessionManager()
        let sessions = [makeSession("selected"), makeSession("clicked")]
        manager.testSetSessions(sessions)
        controller.setSelection(toSessionID: "selected", sessionManager: manager)

        controller.editSnooze(for: sessions[1], sessionManager: manager)
        let editor = try #require(controller.sessionToSnooze)
        #expect(editor.target.id == "clicked")
        #expect(controller.selectedSessionID == "selected")
        controller.cancelSnooze(editor)
        #expect(controller.acceptsShortcuts)
        #expect(manager.sessions.map(\.state) == [.idle, .idle])
    }

    @Test @MainActor func popoverContextSnoozeUsesClickedRowAndCannotBeRetargetedMidEdit() throws {
        let controller = SessionListController()
        let manager = TestFixtures.isolatedSessionManager()
        let sessions = [makeSession("selected"), makeSession("clicked")]
        manager.testSetSessions(sessions)
        controller.setSelection(toSessionID: "selected", sessionManager: manager)

        #expect(controller.performContextAction(.snooze, on: sessions[1], sessionManager: manager) == .snooze)
        let editor = try #require(controller.sessionToSnooze)
        #expect(controller.selectedSessionID == "clicked")
        #expect(editor.target.id == "clicked")
        controller.editSnooze(for: sessions[0], sessionManager: manager)
        #expect(controller.sessionToSnooze === editor)
        controller.cancelSnooze(editor)
        #expect(controller.sessionToSnooze == nil)
    }

    @Test @MainActor func staleContextActionsFollowRelocation() async throws {
        let now = TestFixtures.date("2026-12-20T12:00:00Z")
        let manager = TestFixtures.isolatedSessionManager()
        let controller = SessionListController()
        let server = HookServer(sessionManager: manager, terminalBridgeRegistry: TerminalBridgeRegistry())
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "binding", agent: "codex", sessionID: "original", terminalSessionID: "pane"
        ))
        let original = try #require(manager.sessions.first)
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "binding", agent: "codex", observedAt: "2026-09-04T12:00:01Z",
            sessionID: "original", terminalSessionID: "moved"
        ))
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "replacement", agent: "codex", observedAt: "2026-09-04T12:00:02Z",
            sessionID: "replacement", terminalSessionID: "pane"
        ))
        let replacement = try #require(manager.sessions.first { $0.id == "pane" })
        #expect(manager.setSessionSnooze(for: original, until: now + 3600, now: now))
        #expect(manager.setSessionSnooze(for: replacement, until: now + 7200, now: now))

        #expect(controller.performContextAction(.snooze, on: original, sessionManager: manager) == .snooze)
        let editor = try #require(controller.sessionToSnooze)
        #expect(editor.target.id == "moved")
        controller.cancelSnooze(editor)
        #expect(controller.selectedSessionID == "moved")
        #expect(controller
            .performContextAction(.reactivate, on: original, sessionManager: manager) == .reactivateSelected)
        #expect(manager.sessions.first { $0.id == "moved" }?.state == .idle)
        #expect(controller.performContextAction(.backburner, on: original, sessionManager: manager) == .backburner)
        #expect(manager.sessions.first { $0.id == "moved" }?.isManuallyBackburnered == true)
        #expect(manager.sessions.first { $0.id == "pane" }?.snoozedUntil == now + 7200)
        await server.stop()
    }

    @Test @MainActor func unavailableContextActionsDoNotTargetReplacement() {
        let controller = SessionListController()
        let manager = TestFixtures.isolatedSessionManager()
        let original = makeSession("pane", agentSessionID: "original")
        let replacement = makeSession("pane", agentSessionID: "replacement")
        let selected = makeSession("selected")
        let now = TestFixtures.date("2026-12-20T12:00:00Z")
        manager.testSetSessions([replacement, selected])
        controller.setSelection(toSessionID: selected.id, sessionManager: manager)
        #expect(manager.setSessionSnooze(for: replacement, until: now + 7200, now: now))
        for action in [SessionRowContextAction.reactivate, .backburner, .snooze] {
            #expect(controller.performContextAction(action, on: original, sessionManager: manager) == nil)
        }
        #expect(controller.selectedSessionID == selected.id)
        #expect(manager.sessions.first { $0.id == "pane" }?.snoozedUntil == now + 7200)
        #expect(controller.sessionToSnooze == nil)
    }

    @Test(arguments: [SessionState.working, .compacting])
    @MainActor func staleReactivateAfterExpiryLeavesBusyRowAndSelectionIntact(state: SessionState) throws {
        let controller = SessionListController()
        let manager = TestFixtures.isolatedSessionManager()
        let now = TestFixtures.date("2026-12-20T12:00:00Z")
        manager.addOrUpdateSession(agentSessionID: "busy", terminalSessionID: "busy", projectPath: "/test",
                                   state: state, now: now)
        manager.addOrUpdateSession(agentSessionID: "selected", terminalSessionID: "selected", projectPath: "/test",
                                   state: .idle, now: now)
        let busy = try #require(manager.sessions.first { $0.id == "busy" })
        #expect(manager.setSessionSnooze(for: busy, until: now + 60, now: now))
        let captured = try #require(manager.sessions.first { $0.id == "busy" })
        controller.setSelection(toSessionID: "selected", sessionManager: manager)
        #expect(SessionRowContextAction.reactivate.isAvailable(for: captured))

        manager.expireSnoozes(now: now + 60)
        #expect(controller.performContextAction(.reactivate, on: captured, sessionManager: manager) == nil)
        #expect(controller.selectedSessionID == "selected")
        let current = try #require(manager.sessions.first { $0.id == "busy" })
        #expect(current.state == state)
        #expect(current.lastBecameWorking == now)
        #expect(current.busyTimeToday == 0)

        manager.backburnerSession(terminalSessionID: current.id, now: now + 61)
        let manual = try #require(manager.sessions.first { $0.id == "busy" })
        #expect(controller
            .performContextAction(.reactivate, on: manual, sessionManager: manager) == .reactivateSelected)
        #expect(controller.selectedSessionID == "busy")
        #expect(manager.sessions.first { $0.id == "busy" }?.state == .idle)
    }

    @Test @MainActor func openEditorDisplaysCurrentPersistedDeadlineWithoutChangingDraft() throws {
        let controller = SessionListController()
        let manager = TestFixtures.isolatedSessionManager()
        let now = TestFixtures.date("2026-12-20T12:00:00Z")
        let target = makeSession("pane")
        manager.testSetSessions([target])
        #expect(manager.setSessionSnooze(for: target, until: now + 900, now: now))
        controller.editSnooze(for: target, sessionManager: manager)
        let editor = try #require(controller.sessionToSnooze)
        #expect(editor.currentDeadline(sessionManager: manager) == now + 900)
        #expect(editor.draft.text == "Clear snooze")
        editor.draft.updateText("2h", now: now)
        #expect(manager.setSessionSnooze(for: target, until: now + 1800, now: now))
        #expect(editor.currentDeadline(sessionManager: manager) == now + 1800)
        manager.testSetSessions([makeSession("pane", agentSessionID: "replacement")])
        #expect(editor.currentDeadline(sessionManager: manager) == now + 1800)
        manager.expireSnoozes(now: now + 1800)
        #expect(editor.currentDeadline(sessionManager: manager) == nil)
        #expect(editor.draft.text == "2h")
        #expect(editor.draft.selected?.choice == .until(now + 7200))
    }

    @Test @MainActor func canceledOrResetSnoozeSheetCannotSave() throws {
        let now = TestFixtures.date("2026-12-20T12:00:00Z")
        let controller = SessionListController()
        let manager = TestFixtures.isolatedSessionManager()
        let target = makeSession("pane")
        manager.testSetSessions([target])

        controller.editSnooze(for: target, sessionManager: manager)
        let canceled = try #require(controller.sessionToSnooze)
        controller.cancelSnooze(canceled)
        controller.editSnooze(for: target, sessionManager: manager)
        let editor = try #require(controller.sessionToSnooze)
        #expect(controller
            .saveSnooze(.until(now + 60), for: canceled, now: now, sessionManager: manager) == .unavailable)
        #expect(controller.sessionToSnooze === editor)
        manager.completeSessionReset(now: now)
        manager.testSetSessions([makeSession("pane")])

        #expect(controller.saveSnooze(.until(now + 60), for: editor, now: now, sessionManager: manager) == .unavailable)
        #expect(controller.acceptsShortcuts)
        #expect(manager.sessions[0].state == .idle)
        #expect(manager.dispositionStore.dispositions.isEmpty)
    }

    @Test @MainActor func clearingAnExpiredEditorDeadlineIsIdempotent() throws {
        let controller = SessionListController()
        let manager = TestFixtures.isolatedSessionManager()
        let now = TestFixtures.date("2026-12-20T12:00:00Z")
        let target = makeSession("pane", state: .permission)
        manager.testSetSessions([target])
        #expect(manager.setSessionSnooze(for: target, until: now + 60, now: now))
        controller.editSnooze(for: target, sessionManager: manager)
        let editor = try #require(controller.sessionToSnooze)
        manager.expireSnoozes(now: now + 60)
        let choice = try #require(editor.draft.choiceForSubmission(now: now + 61))
        let before = manager.sessions

        #expect(choice == .clear)
        #expect(controller.saveSnooze(choice, for: editor, now: now + 61, sessionManager: manager) == .saved)
        #expect(controller.acceptsShortcuts)
        #expect(manager.sessions == before)
        #expect(manager.dispositionStore.disposition(for: target.agentSessionIdentity) == .empty)
    }

    @Test @MainActor func listSnoozeEditingAndExplicitActionsPreserveBusyState() throws {
        let controller = SessionListController()
        let manager = TestFixtures.isolatedSessionManager()
        let now = TestFixtures.date("2026-12-20T12:00:00Z")
        let busy = makeSession("busy", state: .working)
        manager.testSetSessions([busy])
        #expect(manager.setSessionSnooze(for: busy, until: now + 3600, now: now))
        controller.setSelection(toSessionID: busy.id, sessionManager: manager)

        controller.snoozeSelected(sessionManager: manager)
        let editor = try #require(controller.sessionToSnooze)
        #expect(editor.draft.text == "Clear snooze")
        #expect(controller.saveSnooze(.clear, for: editor, now: now + 1, sessionManager: manager) == .saved)
        #expect(manager.sessions[0].state == .working)
        #expect(manager.sessions[0].snoozedUntil == nil)

        #expect(manager.setSessionSnooze(for: manager.sessions[0], until: now + 3600, now: now + 2))
        controller.reactivateSelected(sessionManager: manager)
        #expect(manager.sessions[0].state == .working)
        #expect(manager.sessions[0].snoozedUntil == nil)

        #expect(manager.setSessionSnooze(for: manager.sessions[0], until: now + 3600, now: now + 3))
        controller.backburnerSelected(sessionManager: manager)
        #expect(manager.sessions[0].isManuallyBackburnered)
        #expect(manager.sessions[0].snoozedUntil == nil)
    }

    // MARK: - cycleMode Tests

    @Test func cycleMode_forward_fairToPrio() {
        let controller = SessionListController()

        let result = controller.cycleMode(forward: true, currentMode: "fair")

        #expect(result == "prio")
    }

    @Test func cycleMode_forward_staticToGrouped() {
        let controller = SessionListController()

        let result = controller.cycleMode(forward: true, currentMode: "static")

        #expect(result == "grouped")
    }

    @Test func cycleMode_forward_wrapsGroupedToFair() {
        let controller = SessionListController()

        let result = controller.cycleMode(forward: true, currentMode: "grouped")

        #expect(result == "fair")
    }

    @Test func cycleMode_backward_fairToGrouped() {
        let controller = SessionListController()

        let result = controller.cycleMode(forward: false, currentMode: "fair")

        #expect(result == "grouped")
    }

    @Test func cycleMode_invalidMode_returnsUnchanged() {
        let controller = SessionListController()

        let result = controller.cycleMode(forward: true, currentMode: "nonexistent")

        #expect(result == "nonexistent")
    }

    // MARK: - backburnerSelected Tests

    @Test @MainActor func backburnerSelected_validSelection_backburners() {
        let controller = SessionListController()
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .idle), makeSession("s2", state: .idle)])

        controller.moveSelection(by: 1, in: manager.sessions) // s1
        #expect(controller.selectedSessionID == "s1")
        controller.backburnerSelected(sessionManager: manager)

        #expect(manager.sessions.first { $0.id == "s1" }?.state == .backburner)
    }

    @Test func backburnerSelected_noSelection_noOp() {
        let controller = SessionListController()
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1")])

        controller.backburnerSelected(sessionManager: manager)

        #expect(manager.sessions[0].state == .idle)
    }

    // MARK: - sendToBackSelected Tests

    @Test @MainActor func sendToBackSelected_middleSelection_movesAndSelectsHead() {
        let controller = SessionListController()
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }
        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        controller.setSelection(toSessionID: "s2")
        controller.sendToBackSelected(sessionManager: manager)

        #expect(manager.sessions.map(\.id) == ["s1", "s3", "s2"])
        #expect(controller.selectedSessionID == "s1")
    }

    @Test @MainActor func sendToBackSelected_lastSelection_selectsHead() {
        let controller = SessionListController()
        let manager = SessionManager()
        let restore = overrideQueueOrderMode(.fair)
        defer { restore() }
        manager.testSetSessions([
            makeSession("s1", state: .idle),
            makeSession("s2", state: .idle),
            makeSession("s3", state: .idle)
        ])

        controller.setSelection(toSessionID: "s3")
        controller.sendToBackSelected(sessionManager: manager)

        #expect(manager.sessions.map(\.id) == ["s1", "s2", "s3"])
        #expect(controller.selectedSessionID == "s1")
    }

    @Test @MainActor func sendToBackSelected_noSelection_noOp() {
        let controller = SessionListController()
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .idle), makeSession("s2", state: .idle)])

        controller.sendToBackSelected(sessionManager: manager)

        #expect(manager.sessions.map(\.id) == ["s1", "s2"])
    }

    // MARK: - reactivateSelected Tests

    @Test @MainActor func reactivateSelected_validSelection_reactivates() {
        let controller = SessionListController()
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .backburner)])

        controller.moveSelection(by: 1, in: manager.sessions) // s1
        controller.reactivateSelected(sessionManager: manager)

        #expect(manager.sessions.first { $0.id == "s1" }?.state == .idle)
    }

    @Test func reactivateSelected_noSelection_noOp() {
        let controller = SessionListController()
        let manager = SessionManager()
        manager.testSetSessions([makeSession("s1", state: .backburner)])

        controller.reactivateSelected(sessionManager: manager)

        #expect(manager.sessions[0].state == .backburner)
    }

    // MARK: - renameSelected Tests

    @Test func renameSelected_validSelection_setsSessionToRename() {
        let controller = SessionListController()
        let sessions = [makeSession("s1"), makeSession("s2")]

        controller.moveSelection(by: 1, in: sessions) // s1
        controller.renameSelected(sessions: sessions)

        #expect(controller.sessionToRename?.terminalSessionID == "s1")
    }

    @Test func renameSelected_noSelection_noOp() {
        let controller = SessionListController()
        let sessions = [makeSession("s1")]

        controller.renameSelected(sessions: sessions)

        #expect(controller.sessionToRename == nil)
    }

    @Test @MainActor func contextRename_selectsAndRenamesClickedSession() {
        let controller = SessionListController()
        let manager = SessionManager()
        let sessions = [makeSession("selected"), makeSession("clicked")]
        manager.testSetSessions(sessions)
        controller.setSelection(toSessionID: "selected")

        let shortcutAction = controller.performContextAction(.rename, on: sessions[1], sessionManager: manager)

        #expect(controller.selectedSessionID == "clicked")
        #expect(controller.sessionToRename?.id == "clicked")
        #expect(shortcutAction == .rename)
    }

    @Test @MainActor func contextEditNote_selectsClickedSessionAndUsesParentEditorTarget() {
        let controller = SessionListController()
        let manager = SessionManager()
        let sessions = [makeSession("selected"), makeSession("clicked")]
        manager.testSetSessions(sessions)
        controller.setSelection(toSessionID: "selected")

        let shortcutAction = controller.performContextAction(.editNote, on: sessions[1], sessionManager: manager)

        #expect(controller.selectedSessionID == "clicked")
        #expect(controller.sessionToEditNote?.id == "clicked")
        #expect(shortcutAction == .editNote)
    }

    @Test @MainActor func contextBackburner_selectsAndChangesOnlyClickedSession() {
        let controller = SessionListController()
        let manager = SessionManager()
        let sessions = [makeSession("selected"), makeSession("clicked")]
        manager.testSetSessions(sessions)
        controller.setSelection(toSessionID: "selected")

        let shortcutAction = controller.performContextAction(.backburner, on: sessions[1], sessionManager: manager)

        #expect(controller.selectedSessionID == "clicked")
        #expect(manager.sessions.first { $0.id == "selected" }?.state == .idle)
        #expect(manager.sessions.first { $0.id == "clicked" }?.state == .backburner)
        #expect(shortcutAction == .backburner)
    }

    @Test @MainActor func contextReactivate_selectsAndChangesClickedSession() {
        let controller = SessionListController()
        let manager = SessionManager()
        let sessions = [makeSession("selected"), makeSession("clicked", state: .backburner)]
        manager.testSetSessions(sessions)
        controller.setSelection(toSessionID: "selected")

        let shortcutAction = controller.performContextAction(.reactivate, on: sessions[1], sessionManager: manager)

        #expect(controller.selectedSessionID == "clicked")
        #expect(manager.sessions.first { $0.id == "clicked" }?.state == .idle)
        #expect(shortcutAction == .reactivateSelected)
    }

    // MARK: - reactivateAll Tests

    @Test @MainActor func reactivateAll_reactivatesBackburneredSessions() {
        let controller = SessionListController()
        let manager = SessionManager()
        manager.testSetSessions([
            makeSession("s1", state: .backburner),
            makeSession("s2", state: .backburner)
        ])

        controller.reactivateAll(sessionManager: manager)

        #expect(manager.sessions.allSatisfy { $0.state == .idle })
    }

    // MARK: - activeColorIndex Tests (color is an independent cycling counter)

    @Test @MainActor func moveSelection_advancesActiveColorIndex() {
        let manager = SessionManager.shared
        manager.clearColorIndex()
        let controller = SessionListController()
        let visible = (1 ... 5).map { makeSession("s\($0)") }

        controller.moveSelection(by: 1, in: visible)
        #expect(manager.activeColorIndex == 1)

        controller.moveSelection(by: 1, in: visible)
        #expect(manager.activeColorIndex == 2)

        controller.moveSelection(by: -1, in: visible)
        #expect(manager.activeColorIndex == 1)
    }

    @Test @MainActor func activeColorIndex_wrapsAtPaletteBoundary() {
        let manager = SessionManager()

        for _ in 0 ..< 6 {
            manager.advanceColorIndex(by: 1)
        }
        // 6 steps from 0: (0+6) % 5 = 1
        #expect(manager.activeColorIndex == 1)
    }

    @Test @MainActor func activeColorIndex_wrapsBackwardFromZero() {
        let manager = SessionManager()

        manager.advanceColorIndex(by: -1)
        #expect(manager.activeColorIndex == 4)
    }

    @Test @MainActor func setColorIndex_setsValue() {
        let manager = SessionManager()

        manager.setColorIndex(to: 3)
        #expect(manager.activeColorIndex == 3)
    }

    @Test @MainActor func setColorIndex_clampsToRange() {
        let manager = SessionManager()

        manager.setColorIndex(to: 7)
        #expect(manager.activeColorIndex == 2) // 7 % 5
    }

    @Test @MainActor func syncSelection_reorder_preservesActiveColor() {
        let manager = SessionManager.shared
        manager.clearColorIndex()
        let controller = SessionListController()
        let sessions = [makeSession("A"), makeSession("B"), makeSession("C")]

        controller.moveSelection(by: 1, in: sessions) // A, color → 1
        #expect(manager.activeColorIndex == 1)

        // Reorder: A moves to the end. Selection stays "A" (by id); color preserved.
        let reordered = [sessions[1], sessions[2], sessions[0]]
        controller.syncSelection(sessions: reordered)

        #expect(controller.selectedSessionID == "A")
        #expect(manager.activeColorIndex == 1)
    }

    @Test @MainActor func syncSelection_sessionRemoved_fallsBackToFirst() {
        let manager = SessionManager.shared
        manager.clearColorIndex()
        let controller = SessionListController()
        let sessions = [makeSession("A"), makeSession("B")]

        controller.moveSelection(by: 1, in: sessions) // A
        controller.moveSelection(by: 1, in: sessions) // B

        controller.syncSelection(sessions: [sessions[0]]) // B removed
        #expect(controller.selectedSessionID == "A")
    }

    @Test @MainActor func syncSelection_empty_resetsActiveColor() {
        let manager = SessionManager.shared
        manager.clearColorIndex()
        let controller = SessionListController()
        let sessions = [makeSession("A")]

        controller.moveSelection(by: 1, in: sessions)

        controller.syncSelection(sessions: [])
        #expect(controller.selectedSessionID == nil)
        #expect(manager.activeColorIndex == 0)
    }

    @Test @MainActor func setSelection_setsColorToSessionRowIndex() {
        let manager = SessionManager.shared
        manager.clearColorIndex()
        let sessions = [makeSession("A"), makeSession("B"), makeSession("C")]
        manager.testSetSessions(sessions)
        let controller = SessionListController()

        controller.setSelection(toSessionID: sessions[2].id)

        #expect(controller.selectedSessionID == sessions[2].id)
        #expect(manager.activeColorIndex == 2)
    }

    @Test @MainActor func setSelection_unknownSession_setsIDAndLeavesColorUnchanged() {
        let manager = SessionManager.shared
        manager.clearColorIndex()
        manager.testSetSessions([makeSession("A")])
        manager.setColorIndex(to: 3)
        let controller = SessionListController()

        // An id not present in any session still becomes the selection; the color
        // sync is a no-op for an unknown id (so the counter is left untouched).
        controller.setSelection(toSessionID: "does-not-exist")

        #expect(controller.selectedSessionID == "does-not-exist")
        #expect(manager.activeColorIndex == 3)
    }

    @Test @MainActor func setSelection_sameSession_preservesActiveColor() {
        let manager = SessionManager.shared
        manager.clearColorIndex()
        let sessions = [makeSession("A"), makeSession("B")]
        manager.testSetSessions(sessions)
        let controller = SessionListController()

        // Navigate to "A" via arrow key (color advances to 1).
        controller.moveSelection(by: 1, in: sessions)
        #expect(controller.selectedSessionID == "A")
        #expect(manager.activeColorIndex == 1)

        // External focus to the same session — color should NOT change.
        controller.setSelection(toSessionID: "A")
        #expect(manager.activeColorIndex == 1)
    }

    @Test @MainActor func syncColorIndex_toKnownSession_setsToItsRowIndex() {
        let manager = SessionManager.shared
        manager.clearColorIndex()
        let sessions = [makeSession("A"), makeSession("B"), makeSession("C")]
        manager.testSetSessions(sessions)

        manager.syncColorIndex(toSessionID: sessions[2].id)
        #expect(manager.activeColorIndex == 2)

        manager.syncColorIndex(toSessionID: sessions[0].id)
        #expect(manager.activeColorIndex == 0)
    }

    @Test @MainActor func syncColorIndex_unknownSession_isNoOp() {
        let manager = SessionManager.shared
        manager.clearColorIndex()
        let sessions = [makeSession("A")]
        manager.testSetSessions(sessions)
        manager.setColorIndex(to: 3)

        manager.syncColorIndex(toSessionID: "does-not-exist")

        #expect(manager.activeColorIndex == 3)
    }
}
