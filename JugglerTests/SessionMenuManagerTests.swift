import AppKit
import Carbon.HIToolbox
@testable import Juggler
import ShortcutKit
import SwiftUI
import Testing

@Suite("SessionMenuManager", .serialized)
@MainActor
struct SessionMenuManagerTests {
    private let escape = UInt16(kVK_Escape)
    private let keyC = UInt16(kVK_ANSI_C)
    private let keyX = UInt16(kVK_ANSI_X)
    private let snoozeNow = TestFixtures.date("2026-12-20T12:00:00Z")

    private func session(_ id: String, conversation: String = "") -> Session {
        Session(
            agentSessionID: conversation,
            terminalSessionID: id,
            terminalType: .iterm2,
            agent: "codex",
            projectPath: "/test/\(id)",
            state: .idle,
            startedAt: Date()
        )
    }

    private func focusedManager(
        _ sessions: [Session],
        focused: String,
        noteStore: SessionNoteStore? = nil
    ) -> SessionManager {
        let sessionManager = TestFixtures.isolatedSessionManager(noteStore: noteStore)
        sessionManager.testSetSessions(sessions)
        sessionManager.isTerminalAppActive = true
        sessionManager.testSetFocusedSessionID(focused)
        sessionManager.frontmostTerminalTypeProvider = { .iterm2 }
        return sessionManager
    }

    private func menu(
        _ sessionManager: SessionManager,
        mode: QueueOrderMode = .fair,
        activator: SessionActivator? = nil,
        beacons: @escaping (String) -> Void = { _ in },
        presented: @escaping (SessionMenuController) -> Void = { _ in }
    ) -> SessionMenuManager {
        SessionMenuManager(
            sessionManager: sessionManager,
            queueOrderMode: { mode },
            titleMode: { .default },
            activator: activator ?? SessionActivator(
                sessionManager: sessionManager,
                registry: TerminalBridgeRegistry(),
                presentBeacon: { _, _, _, _ in }
            ),
            showBeacon: beacons,
            presentationHandler: presented
        )
    }

    private func openController(_ menu: SessionMenuManager) throws -> SessionMenuController {
        menu.toggleForFocusedSession()
        return try #require(menu.controller)
    }

    @Test func noFocusedTrackedSessionShowsNoActiveSessionBeacon() {
        let sessionManager = focusedManager([session("available")], focused: "unknown")
        var beacons: [String] = []
        let menu = menu(sessionManager, beacons: { beacons.append($0) })

        menu.toggleForFocusedSession()

        #expect(beacons == ["No Active Session"])
        #expect(menu.controller == nil)
    }

    @Test func opensForTheFocusedSession() throws {
        let sessionManager = focusedManager([session("first"), session("focused")], focused: "focused")
        var presented: [String] = []
        let menu = menu(sessionManager, presented: { presented.append($0.target.id) })

        let controller = try openController(menu)

        #expect(presented == ["focused"])
        #expect(controller.mode == .menu)
    }

    @Test func prioTogglesOnceAndCloses() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let menu = menu(sessionManager)
        let controller = try openController(menu)

        controller.perform(.prio)
        controller.perform(.prio)

        #expect(sessionManager.sessions[0].isPrioritized)
        #expect(controller.isClosed)
        #expect(menu.controller == nil)
    }

    @Test func hideTogglesOnceAndCloses() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let menu = menu(sessionManager)
        let controller = try openController(menu)

        controller.perform(.hide)
        controller.perform(.hide)

        #expect(sessionManager.sessions[0].isHidden)
        #expect(menu.controller == nil)
    }

    @Test(arguments: [
        (RowActionShortcut.monitor(.toggleSelectedPrioritized), SessionRowAction.prio),
        (.monitor(.toggleSelectedHidden), .hide),
        (.list(.rename), .rename),
        (.list(.editNote), .note),
        (.list(.snooze), .snooze)
    ])
    func monitorShortcutsDriveTheMatchingAction(shortcut: RowActionShortcut, action: SessionRowAction) throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let controller = try openController(menu(sessionManager))

        controller.perform(shortcut)

        switch action {
        case .prio: #expect(sessionManager.sessions[0].isPrioritized)
        case .hide: #expect(sessionManager.sessions[0].isHidden)
        case .rename: #expect(controller.mode == .rename)
        case .note: #expect(controller.mode == .note)
        case .snooze: #expect(controller.mode == .snooze)
        }
    }

    @Test(arguments: [
        RowActionShortcut.list(.backburner), .list(.sendToBack), .list(.activate), .monitor(.toggleHiddenVisibility)
    ])
    func unmappedShortcutsLeaveTheSessionAndMenuAlone(shortcut: RowActionShortcut) throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let menu = menu(sessionManager)
        let controller = try openController(menu)

        controller.perform(shortcut)

        #expect(sessionManager.sessions[0].state == .idle)
        #expect(!sessionManager.showsHiddenSessions)
        #expect(menu.controller === controller)
        #expect(controller.mode == .menu)
    }

    @Test(arguments: [QueueOrderMode.prio, .static, .grouped])
    func prioOutsideFairModeNeitherTogglesNorCloses(mode: QueueOrderMode) throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let menu = menu(sessionManager, mode: mode)
        let controller = try openController(menu)

        controller.perform(.prio)

        #expect(!controller.isAvailable(.prio))
        #expect(!sessionManager.sessions[0].isPrioritized)
        #expect(menu.controller === controller)
    }

    @Test func storedQueueOrderModeFallsBackToFair() {
        let defaults = TestDefaults.fresh()
        #expect(QueueOrderMode.stored(in: defaults) == .fair)
        defaults.set(QueueOrderMode.grouped.rawValue, forKey: AppStorageKeys.queueOrderMode)
        #expect(QueueOrderMode.stored(in: defaults) == .grouped)
    }

    @Test func renameFollowsTheBindingWhenItsTerminalMoves() async throws {
        let sessionManager = focusedManager([], focused: "pane")
        let server = HookServer(sessionManager: sessionManager, terminalBridgeRegistry: TerminalBridgeRegistry())
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "binding", agent: "codex", sessionID: "conversation", terminalSessionID: "pane"
        ))
        let sessionMenu = menu(sessionManager)
        let controller = try openController(sessionMenu)
        controller.perform(.rename)
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "binding", agent: "codex", observedAt: "2026-09-04T12:00:01Z",
            sessionID: "conversation", terminalSessionID: "moved"
        ))
        controller.save("Relocated")
        #expect(controller.isClosed)
        #expect(sessionManager.sessions.first?.terminalSessionID == "moved")
        #expect(sessionManager.sessions.first?.customName == "Relocated")
        await server.stop()
    }

    @Test func aProvisionalMenuNoteFollowsIdentityAssignmentAndRelocation() async throws {
        let sessionManager = focusedManager([], focused: "pane")
        let server = HookServer(sessionManager: sessionManager, terminalBridgeRegistry: TerminalBridgeRegistry())
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "binding", agent: "codex", sessionID: "", terminalSessionID: "pane"
        ))
        let sessionMenu = menu(sessionManager)
        let controller = try openController(sessionMenu)
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "binding", agent: "codex", observedAt: "2026-09-04T12:00:01Z",
            sessionID: "conversation", terminalSessionID: "pane"
        ))
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "binding", agent: "codex", observedAt: "2026-09-04T12:00:02Z",
            sessionID: "conversation", terminalSessionID: "moved"
        ))
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "other", agent: "codex", observedAt: "2026-09-04T12:00:03Z",
            sessionID: "other", terminalSessionID: "pane"
        ))
        let other = try #require(sessionManager.sessions.first { $0.agentSessionID == "other" })
        #expect(sessionManager.updateNote(for: other, note: "Other note"))
        controller.perform(.note)
        #expect(controller.mode == .note)
        controller.save("Relocated note")
        #expect(sessionManager.sessions.first { $0.agentSessionID == "conversation" }?.note == "Relocated note")
        #expect(sessionManager.sessions.first { $0.agentSessionID == "other" }?.note == "Other note")
        await server.stop()
    }

    @Test func renameSavesAndCloses() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let menu = menu(sessionManager)
        let controller = try openController(menu)

        controller.perform(.rename)
        controller.save("Parser work")

        #expect(sessionManager.sessions[0].customName == "Parser work")
        #expect(menu.controller == nil)
    }

    @Test func clearRemovesTheCustomName() throws {
        var renamed = session("focused")
        renamed.customName = "Old name"
        let sessionManager = focusedManager([renamed], focused: "focused")
        let controller = try openController(menu(sessionManager))

        controller.perform(.rename)
        controller.clearName()

        #expect(sessionManager.sessions[0].customName == nil)
    }

    @Test func noteSavesAndCloses() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let menu = menu(sessionManager)
        let controller = try openController(menu)

        controller.perform(.note)
        controller.save("Finish parser")

        #expect(sessionManager.sessions[0].note == "Finish parser")
        #expect(menu.controller == nil)
    }

    @Test func snoozeOpensAnEmptyEditorAndEscapeReturnsWithoutChangingState() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let menu = menu(sessionManager)
        let controller = try openController(menu)

        controller.perform(.list(.snooze))
        let editor = try #require(controller.snoozeEditor)
        #expect(controller.mode == .snooze)
        #expect(editor.draft.text == "")
        #expect(!controller.acceptsShortcuts)
        controller.perform(.list(.snooze))
        #expect(controller.snoozeEditor === editor)
        #expect(controller.keyDisposition(keyCode: UInt16(kVK_Return), modifiers: [], isRepeat: false,
                                          hasMarkedText: false) == .passThrough)
        controller.apply(controller.keyDisposition(keyCode: escape, modifiers: [], isRepeat: false,
                                                   hasMarkedText: false))
        #expect(controller.mode == .menu)
        #expect(controller.acceptsShortcuts)
        #expect(!editor.isActive)
        #expect(sessionManager.sessions[0].state == .idle)
        #expect(controller.saveSnooze(.until(snoozeNow + 60), for: editor, now: snoozeNow) == .unavailable)
    }

    @Test(arguments: [false, true])
    func snoozeSaveUsesTheBackburnerJumpPreference(goToNext: Bool) async throws {
        let restore = preserveDefaults(AppStorageKeys.goToNextOnBackburner, AppStorageKeys.queueOrderMode)
        defer { restore() }
        UserDefaults.standard.set(goToNext, forKey: AppStorageKeys.goToNextOnBackburner)
        UserDefaults.standard.set("fair", forKey: AppStorageKeys.queueOrderMode)
        let sessionManager = focusedManager([session("first"), session("focused")], focused: "focused")
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(
            sessionManager: sessionManager, registry: registry, presentBeacon: { _, _, _, _ in }
        )
        let menu = menu(sessionManager, activator: activator)
        let controller = try openController(menu)
        controller.perform(.snooze)
        let editor = try #require(controller.snoozeEditor)
        let deadline = snoozeNow + 3600

        #expect(controller.saveSnooze(.until(deadline), for: editor, now: snoozeNow) == .saved)
        #expect(menu.controller == nil)
        #expect(!editor.isActive)
        await controller.pendingActivation?.value
        #expect(sessionManager.sessions.first { $0.id == "focused" }?.snoozedUntil == deadline)
        #expect(await bridge.recordedActivationCalls() == (goToNext ? ["first"] : []))
    }

    @Test func openingAnActiveSnoozeStartsWithClearAndClearDoesNotJump() async throws {
        let restore = preserveDefaults(AppStorageKeys.goToNextOnBackburner)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.goToNextOnBackburner)
        let sessionManager = focusedManager([session("first"), session("focused")], focused: "focused")
        let target = try #require(sessionManager.sessions.last)
        #expect(sessionManager.setSessionSnooze(for: target, until: snoozeNow + 3600, now: snoozeNow))
        let controller = try openController(menu(sessionManager))
        controller.perform(.snooze)
        let editor = try #require(controller.snoozeEditor)

        #expect(editor.draft.text == "Clear snooze")
        let choice = try #require(editor.draft.choiceForSubmission(now: snoozeNow))
        #expect(choice == .clear)
        #expect(controller.saveSnooze(choice, for: editor, now: snoozeNow) == .saved)
        #expect(controller.isClosed)
        #expect(controller.pendingActivation == nil)
        #expect(sessionManager.sessions.first { $0.id == "focused" }?.state == .idle)
        #expect(sessionManager.sessions.first { $0.id == "focused" }?.snoozedUntil == nil)
    }

    @Test func invalidDeadlineKeepsTheEditorOpenAndTypingReschedulesTheConversation() throws {
        let restore = preserveDefaults(AppStorageKeys.goToNextOnBackburner)
        defer { restore() }
        UserDefaults.standard.set(false, forKey: AppStorageKeys.goToNextOnBackburner)
        let sessionManager = focusedManager([session("focused", conversation: "first")], focused: "focused")
        let target = sessionManager.sessions[0]
        #expect(sessionManager.setSessionSnooze(for: target, until: snoozeNow + 1800, now: snoozeNow))
        let menu = menu(sessionManager)
        let controller = try openController(menu)
        controller.perform(.snooze)
        let editor = try #require(controller.snoozeEditor)
        editor.draft.updateText("2 hours", now: snoozeNow)
        let choice = try #require(editor.draft.choiceForSubmission(now: snoozeNow + 60))

        #expect(controller.saveSnooze(.until(snoozeNow), for: editor, now: snoozeNow) == .invalidDate)
        #expect(menu.controller === controller)
        #expect(sessionManager.sessions[0].snoozedUntil == snoozeNow + 1800)
        #expect(controller.saveSnooze(choice, for: editor, now: snoozeNow + 60) == .saved)
        #expect(sessionManager.sessions[0].snoozedUntil == snoozeNow + 7200)
        #expect(sessionManager.sessions[0].disposition.snooze?.setAt == snoozeNow + 60)
    }

    @Test func quickSnoozeReschedulesWhileClearIsSelected() throws {
        let restore = preserveDefaults(AppStorageKeys.goToNextOnBackburner)
        defer { restore() }
        UserDefaults.standard.set(false, forKey: AppStorageKeys.goToNextOnBackburner)
        let sessionManager = focusedManager([session("focused", conversation: "first")], focused: "focused")
        let target = sessionManager.sessions[0]
        #expect(sessionManager.setSessionSnooze(for: target, until: snoozeNow + 1800, now: snoozeNow))
        let controller = try openController(menu(sessionManager))
        controller.perform(.snooze)
        let editor = try #require(controller.snoozeEditor)
        let now = snoozeNow + 120

        #expect(editor.draft.selected?.choice == .clear)
        let choice = try #require(editor.draft.choiceForSubmission(now: now, quickDuration: .hour))
        #expect(controller.saveSnooze(choice, for: editor, now: now) == .saved)
        #expect(controller.isClosed)
        #expect(sessionManager.sessions[0].snoozedUntil == now + 3600)
    }

    @Test func hostedQuickSnoozeUsesTheActiveEditorAndSubmissionTime() async throws {
        var target = session("focused")
        target.disposition.snooze = .init(until: snoozeNow + 1800, setAt: snoozeNow, wasAwaitingUser: true)
        var now = snoozeNow
        let presentation = SnoozeEditorPresentation(target: target, resetGeneration: 0, currentTime: { now })
        let center = ShortcutCenter.shared
        let context = center.snoozeEditorContext
        var choices: [SnoozeChoice] = []
        var submissionTimes: [Date] = []
        let hosted = HostedSnoozeEditor(presentation: presentation) { choice, time in
            choices.append(choice)
            submissionTimes.append(time)
            return .saved
        }
        defer { hosted.close() }

        await hosted.settleLayout()
        #expect(presentation.ownWindow === hosted.window)
        #expect(presentation.draft.selected?.choice == .clear)
        context.dispatch(.hour)
        #expect(choices.isEmpty)

        hosted.window.setKeyState(true)
        await hosted.settleLayout()
        #expect(center.registry.activationSnapshot.entries.contains { $0.contextID == context.id })
        let field = try #require(hosted.textField())
        let editor = try #require(field.currentEditor() as? SnoozeFieldEditor)
        #expect(hosted.window.firstResponder === editor)
        now += 120
        context.dispatch(.hour)
        let expected = [SnoozeChoice.until(now + 3600)]
        #expect(choices == expected)
        #expect(submissionTimes == [now])

        hosted.window.setKeyState(false)
        context.dispatch(.minute)
        await hosted.settleLayout()
        #expect(!center.registry.activationSnapshot.entries.contains { $0.contextID == context.id })
        context.dispatch(.day)
        #expect(choices == expected)

        hosted.window.setKeyState(true)
        await hosted.settleLayout()
        #expect(center.registry.activationSnapshot.entries.contains { $0.contextID == context.id })
        presentation.dismiss()
        context.dispatch(.minute)
        await hosted.settleLayout()
        #expect(!center.registry.activationSnapshot.entries.contains { $0.contextID == context.id })
        #expect(choices == expected)
        #expect(hosted.window.isVisible == false)
    }

    @Test func offlineSaveTargetsTheOriginalConversationWithoutJumpingFromItsReplacement() throws {
        let restore = preserveDefaults(AppStorageKeys.goToNextOnBackburner)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.goToNextOnBackburner)
        let sessionManager = focusedManager([session("pane", conversation: "first"), session("next")], focused: "pane")
        let controller = try openController(menu(sessionManager))
        controller.perform(.snooze)
        let editor = try #require(controller.snoozeEditor)
        sessionManager.testSetSessions([session("pane", conversation: "replacement"), session("next")])

        #expect(controller.saveSnooze(.until(snoozeNow + 3600), for: editor, now: snoozeNow) == .saved)
        #expect(controller.pendingActivation == nil)
        #expect(sessionManager.sessions[0].state == .idle)
        #expect(sessionManager.dispositionStore.disposition(for: .init(agent: "codex", agentSessionID: "first"))
            .snooze?.until == snoozeNow + 3600)
    }

    @Test func snoozeAdvanceRevalidatesTheOriginalFocusWhenItsTaskStarts() async throws {
        let restore = preserveDefaults(AppStorageKeys.goToNextOnBackburner)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.goToNextOnBackburner)
        let sessionManager = focusedManager([session("pane", conversation: "first"), session("other")], focused: "pane")
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(
            sessionManager: sessionManager, registry: registry, presentBeacon: { _, _, _, _ in }
        )
        let controller = try openController(menu(sessionManager, activator: activator))
        controller.perform(.snooze)
        let editor = try #require(controller.snoozeEditor)

        #expect(controller.saveSnooze(.until(snoozeNow + 3600), for: editor, now: snoozeNow) == .saved)
        let advance = try #require(controller.pendingActivation)
        sessionManager.testSetFocusedSessionID("other")
        await advance.value

        #expect(sessionManager.focusedSessionID == "other")
        #expect(await bridge.recordedActivationCalls().isEmpty)
    }

    @Test func snoozeFollowsRelocationAndJumpsFromTheNewLiveFocusedRow() async throws {
        let restore = preserveDefaults(AppStorageKeys.goToNextOnBackburner, AppStorageKeys.queueOrderMode)
        defer { restore() }
        UserDefaults.standard.set(true, forKey: AppStorageKeys.goToNextOnBackburner)
        UserDefaults.standard.set("fair", forKey: AppStorageKeys.queueOrderMode)
        let sessionManager = focusedManager([], focused: "pane")
        let server = HookServer(sessionManager: sessionManager, terminalBridgeRegistry: TerminalBridgeRegistry())
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "binding", agent: "codex", sessionID: "conversation", terminalSessionID: "pane"
        ))
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(
            sessionManager: sessionManager, registry: registry, presentBeacon: { _, _, _, _ in }
        )
        let controller = try openController(menu(sessionManager, activator: activator))
        controller.perform(.snooze)
        let editor = try #require(controller.snoozeEditor)
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "binding", agent: "codex", observedAt: "2026-09-04T12:00:01Z",
            sessionID: "conversation", terminalSessionID: "moved"
        ))
        await server.handleStatusForTesting(TestFixtures.statusJSON(
            bindingId: "replacement", agent: "codex", observedAt: "2026-09-04T12:00:02Z",
            sessionID: "replacement", terminalSessionID: "pane"
        ))
        sessionManager.testSetFocusedSessionID("moved")

        #expect(controller.saveSnooze(.until(snoozeNow + 3600), for: editor, now: snoozeNow) == .saved)
        await controller.pendingActivation?.value
        #expect(sessionManager.sessions.first { $0.id == "moved" }?.snoozedUntil == snoozeNow + 3600)
        #expect(sessionManager.sessions.first { $0.id == "pane" }?.state == .idle)
        #expect(await bridge.recordedActivationCalls() == ["pane"])
        await server.stop()
    }

    @Test func resetInvalidatesAnOpenSnoozeEditor() throws {
        let sessionManager = focusedManager([session("pane", conversation: "first")], focused: "pane")
        var beacons: [String] = []
        let controller = try openController(menu(sessionManager, beacons: { beacons.append($0) }))
        controller.perform(.snooze)
        let editor = try #require(controller.snoozeEditor)
        sessionManager.completeSessionReset(now: snoozeNow)
        sessionManager.testSetSessions([session("pane", conversation: "first")])

        #expect(controller.saveSnooze(.until(snoozeNow + 3600), for: editor, now: snoozeNow) == .unavailable)
        #expect(controller.isClosed)
        #expect(beacons == ["Session No Longer Available"])
        #expect(sessionManager.dispositionStore.dispositions.isEmpty)
    }

    @Test func noteStaysWithTheConversationWhenAnotherTakesOverThePane() throws {
        let notes = SessionNoteStore(defaults: TestDefaults.fresh("notes"))
        let sessionManager = focusedManager([session("pane", conversation: "first")], focused: "pane",
                                            noteStore: notes)
        let controller = try openController(menu(sessionManager))

        controller.perform(.note)
        sessionManager.testSetSessions([session("pane", conversation: "second")])
        controller.save("For the first conversation")

        #expect(sessionManager.sessions[0].note == nil)
        #expect(notes.note(for: .init(agent: "codex", agentSessionID: "first")) == "For the first conversation")
    }

    @Test func togglesSkipAConversationThatTookOverThePane() throws {
        var beacons: [String] = []
        let sessionManager = focusedManager([session("pane", conversation: "first")], focused: "pane")
        let controller = try openController(menu(sessionManager, beacons: { beacons.append($0) }))

        sessionManager.testSetSessions([session("pane", conversation: "second")])
        controller.perform(.prio)

        #expect(!sessionManager.sessions[0].isPrioritized)
        #expect(beacons == ["Session No Longer Available"])
    }

    @Test func escapeStepsBackFromTheEditorThenCloses() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let menu = menu(sessionManager)
        let controller = try openController(menu)
        controller.perform(.note)

        controller.apply(controller.keyDisposition(keyCode: escape, modifiers: [], isRepeat: false,
                                                   hasMarkedText: false))
        #expect(controller.mode == .menu)
        controller.apply(controller.keyDisposition(keyCode: escape, modifiers: [], isRepeat: false,
                                                   hasMarkedText: false))
        #expect(menu.controller == nil)
    }

    @Test func heldEscapeDoesNotCloseAfterSteppingBack() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let controller = try openController(menu(sessionManager))

        #expect(controller.keyDisposition(keyCode: escape, modifiers: [], isRepeat: true, hasMarkedText: false)
            == .swallow)
    }

    @Test(arguments: [NSEvent.ModifierFlags.control, [.control, .capsLock]])
    func controlCClosesFromTheEditor(modifiers: NSEvent.ModifierFlags) throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let controller = try openController(menu(sessionManager))
        controller.perform(.rename)

        #expect(controller.keyDisposition(keyCode: keyC, modifiers: modifiers, isRepeat: false,
                                          hasMarkedText: false) == .close)
    }

    @Test func composingTextKeepsEscapeAndControlCInTheField() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let controller = try openController(menu(sessionManager))
        controller.perform(.note)

        #expect(controller.keyDisposition(keyCode: escape, modifiers: [], isRepeat: false, hasMarkedText: true)
            == .passThrough)
        #expect(controller.keyDisposition(keyCode: keyC, modifiers: .control, isRepeat: false, hasMarkedText: true)
            == .passThrough)
    }

    @Test func menuSwallowsUnboundKeys() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let controller = try openController(menu(sessionManager))

        #expect(controller.keyDisposition(keyCode: keyX, modifiers: [], isRepeat: false, hasMarkedText: false)
            == .swallow)
    }

    @Test func editorPassesTypingAndCommandKeysToTheField() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        let controller = try openController(menu(sessionManager))
        controller.perform(.note)

        #expect(controller.keyDisposition(keyCode: keyX, modifiers: [], isRepeat: false, hasMarkedText: false)
            == .passThrough)
        #expect(controller.keyDisposition(keyCode: keyC, modifiers: .command, isRepeat: false, hasMarkedText: false)
            == .passThrough)
    }

    @Test func commandShortcutsMapToTextEditingActions() {
        #expect(SessionMenuPanel.textEditingAction(characters: "v", modifiers: .command)
            == #selector(NSText.paste(_:)))
        #expect(SessionMenuPanel.textEditingAction(characters: "z", modifiers: [.command, .shift])
            == Selector(("redo:")))
        #expect(SessionMenuPanel.textEditingAction(characters: "q", modifiers: .command) == nil)
    }

    @Test func snoozeFieldInterpretsOnlyUnmodifiedNavigationAndConfirmationCommands() {
        #expect(SnoozeEditorCommand.interpreted(#selector(NSResponder.moveDown(_:)), modifiers: .numericPad,
                                                isRepeat: true, hasMarkedText: false) == .move(1))
        #expect(SnoozeEditorCommand.interpreted(#selector(NSResponder.moveUp(_:)), modifiers: [],
                                                isRepeat: false, hasMarkedText: false) == .move(-1))
        #expect(SnoozeEditorCommand.interpreted(#selector(NSResponder.insertNewline(_:)), modifiers: [],
                                                isRepeat: false, hasMarkedText: false) == .submit)
        #expect(SnoozeEditorCommand.interpreted(#selector(NSResponder.insertNewline(_:)), modifiers: [],
                                                isRepeat: true, hasMarkedText: false) == .consume)
        #expect(SnoozeEditorCommand.interpreted(#selector(NSResponder.cancelOperation(_:)), modifiers: [],
                                                isRepeat: false, hasMarkedText: false) == .cancel)
        #expect(SnoozeEditorCommand.interpreted(#selector(NSResponder.cancelOperation(_:)), modifiers: [],
                                                isRepeat: true, hasMarkedText: false) == .consume)
        #expect(SnoozeEditorCommand.interpreted(#selector(NSResponder.moveUp(_:)), modifiers: .shift,
                                                isRepeat: false, hasMarkedText: false) == nil)
        #expect(SnoozeEditorCommand.interpreted(#selector(NSResponder.insertNewline(_:)), modifiers: [],
                                                isRepeat: false, hasMarkedText: true) == nil)
        #expect(SnoozeEditorCommand.interpreted(#selector(NSResponder.moveDown(_:)), modifiers: [],
                                                isRepeat: false, hasMarkedText: true) == nil)
        #expect(SnoozeEditorCommand.interpreted(#selector(NSResponder.insertTab(_:)), modifiers: [],
                                                isRepeat: false, hasMarkedText: false) == nil)
    }

    @Test func hostedSnoozeCompositionReservesKeyboardUntilCommitFocusLossOrDismissal() async throws {
        let presentation = SnoozeEditorPresentation(target: session("focused"), resetGeneration: 0,
                                                    currentTime: { snoozeNow })
        var choices: [SnoozeChoice] = []
        let hosted = HostedSnoozeEditor(presentation: presentation) { choice, _ in
            choices.append(choice)
            return .saved
        }
        defer { hosted.close() }
        hosted.window.setKeyState(true)
        await hosted.settleLayout()
        let field = try #require(hosted.textField())
        let editor = try #require(field.currentEditor() as? SnoozeFieldEditor)
        #expect(editor.presentation === presentation)
        #expect(hosted.window.firstResponder === editor)
        let context = ShortcutCenter.shared.snoozeEditorContext
        var interruptions = 0
        let dispatcher = ShortcutEventDispatcher.shared
        let listener = UUID()
        dispatcher.register(id: listener, onInterruption: { interruptions += 1 }, handler: { _ in .ignored })
        defer { dispatcher.unregister(id: listener) }

        let insertion = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("候", selectedRange: NSRange(location: 1, length: 0), replacementRange: insertion)
        #expect(editor.hasMarkedText())
        #expect(interruptions == 1)
        context.dispatch(.minute)
        #expect(choices.isEmpty)
        editor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0), replacementRange: insertion)
        #expect(interruptions == 1)
        editor.unmarkText()
        #expect(!editor.hasMarkedText())
        #expect(interruptions == 2)

        editor.setMarkedText("次", selectedRange: NSRange(location: 1, length: 0), replacementRange: insertion)
        #expect(interruptions == 3)
        #expect(hosted.window.makeFirstResponder(hosted.window))
        #expect(hosted.window.firstResponder === hosted.window)
        #expect(interruptions == 4)
        context.dispatch(.minute)
        #expect(choices == [.until(snoozeNow + 60)])

        field.selectText(nil)
        #expect(hosted.window.firstResponder === editor)
        editor.setMarkedText("新", selectedRange: NSRange(location: 1, length: 0), replacementRange: insertion)
        #expect(interruptions == 5)
        editor.unmarkText()
        #expect(interruptions == 6)
        context.dispatch(.hour)
        #expect(choices == [.until(snoozeNow + 60), .until(snoozeNow + 3600)])

        editor.setMarkedText("終", selectedRange: NSRange(location: 1, length: 0), replacementRange: insertion)
        #expect(interruptions == 7)
        presentation.dismiss()
        #expect(interruptions == 8)
        #expect(hosted.window.isVisible == false)
    }

    @Test func pressingTheShortcutAgainClosesTheMenu() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        var presented = 0
        let menu = menu(sessionManager, presented: { _ in presented += 1 })

        menu.toggleForFocusedSession()
        menu.toggleForFocusedSession()

        #expect(presented == 1)
        #expect(menu.controller == nil)
    }

    @Test func reopensAfterClosing() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        var presented = 0
        let menu = menu(sessionManager, presented: { _ in presented += 1 })

        try openController(menu).close()
        menu.toggleForFocusedSession()

        #expect(presented == 2)
        #expect(menu.controller?.target.id == "focused")
    }

    @Test func pressingTheShortcutFromAnotherFocusedSessionRetargets() throws {
        let sessionManager = focusedManager([session("first"), session("second")], focused: "first")
        var presented: [String] = []
        let menu = menu(sessionManager, presented: { presented.append($0.target.id) })

        let first = try openController(menu)
        sessionManager.testSetFocusedSessionID("second")
        let second = try openController(menu)
        second.perform(.note)
        second.save("Second task")

        #expect(presented == ["first", "second"])
        #expect(first.isClosed)
        #expect(sessionManager.sessions.map(\.note) == [nil, "Second task"])
    }

    @Test func closingAStaleControllerLeavesTheCurrentMenuOpen() throws {
        let sessionManager = focusedManager([session("first"), session("second")], focused: "first")
        let menu = menu(sessionManager)

        let first = try openController(menu)
        sessionManager.testSetFocusedSessionID("second")
        let second = try openController(menu)
        first.close()

        #expect(menu.controller === second)
    }

    @Test func actingOnASessionThatHasGoneShowsABeacon() throws {
        let sessionManager = focusedManager([session("focused")], focused: "focused")
        var beacons: [String] = []
        let menu = menu(sessionManager, beacons: { beacons.append($0) })
        let controller = try openController(menu)

        sessionManager.testSetSessions([])
        controller.perform(.hide)

        #expect(beacons == ["Session No Longer Available"])
        #expect(menu.controller == nil)
    }

    @Test func hidingActivatesTheFirstRemainingSession() async throws {
        let sessionManager = focusedManager([session("a"), session("b"), session("c")], focused: "b")
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(
            sessionManager: sessionManager, registry: registry, presentBeacon: { _, _, _, _ in }
        )
        let controller = try openController(menu(sessionManager, activator: activator))

        controller.perform(.hide)
        await controller.pendingActivation?.value

        #expect(sessionManager.sessions.first { $0.id == "b" }?.isHidden == true)
        #expect(await bridge.recordedActivationCalls() == ["a"])
    }

    @Test func hidingTheLastSessionReportsAllAtWork() async throws {
        let sessionManager = focusedManager([session("a")], focused: "a")
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        var beacons: [String] = []
        let activator = SessionActivator(
            sessionManager: sessionManager, registry: registry,
            presentBeacon: { title, _, _, _ in beacons.append(title) }
        )
        let controller = try openController(menu(sessionManager, activator: activator))

        controller.perform(.hide)
        await controller.pendingActivation?.value

        #expect(beacons == ["All At Work"])
        #expect(await bridge.recordedActivationCalls().isEmpty)
    }

    @Test func unhidingDoesNotActivate() async throws {
        var hidden = session("b")
        hidden.disposition.isHidden = true
        let sessionManager = focusedManager([session("a"), hidden], focused: "b")
        let registry = TerminalBridgeRegistry()
        let bridge = SessionActivatorMockBridge()
        await registry.register(bridge, for: .iterm2)
        let activator = SessionActivator(
            sessionManager: sessionManager, registry: registry, presentBeacon: { _, _, _, _ in }
        )
        let controller = try openController(menu(sessionManager, activator: activator))

        controller.perform(.hide)

        #expect(sessionManager.sessions.first { $0.id == "b" }?.isHidden == false)
        #expect(controller.pendingActivation == nil)
        #expect(await bridge.recordedActivationCalls().isEmpty)
    }

    @Test func infoLinesListTheSessionDetailsWithoutRepeatingTheFolder() {
        var detailed = session("focused")
        detailed.gitBranch = "main"
        detailed.details.model = "opus"

        let lines = SessionMenuInfoLine.lines(for: detailed, now: Date(), abbreviateHome: false)

        #expect(lines.map(\.slot) == [.folderPath, .gitBranch, .model])
        #expect(lines.map(\.text) == ["/test/focused", "main", "opus"])
    }

    @Test func shortcutHintsFollowTheMonitorBindings() {
        let list = ShortcutContext<SessionListAction>("hudTestList")
        let monitor = ShortcutContext<SessionMonitorAction>("hudTestMonitor")
        let registry = ShortcutRegistry(contexts: [list, monitor], store: MemoryShortcutStore())

        list.setShortcuts([Shortcut("n")], for: .editNote)
        list.setShortcuts([Shortcut("t")], for: .snooze)
        monitor.setShortcuts([Shortcut("u")], for: .toggleSelectedPrioritized)

        #expect(SessionRowAction.allCases.map { $0.shortcutDisplayString(list: list, monitor: monitor) } == [
            Shortcut("r").displayString,
            Shortcut("n").displayString,
            Shortcut("e").displayString,
            Shortcut("u").displayString,
            Shortcut("t").displayString
        ])
        withExtendedLifetime(registry) {}
    }
}

@MainActor
private final class SnoozeEditorTestWindow: NSWindow {
    private var testKeyState = false

    override var isKeyWindow: Bool { testKeyState }

    func setKeyState(_ isKey: Bool) {
        guard testKeyState != isKey else { return }
        testKeyState = isKey
        NotificationCenter.default.post(
            name: isKey ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification,
            object: self
        )
    }
}

@MainActor
private final class HostedSnoozeEditor {
    let window: SnoozeEditorTestWindow
    private let presentation: SnoozeEditorPresentation
    private let hosting: NSHostingView<AnyView>

    init(presentation: SnoozeEditorPresentation, onSave: @escaping (SnoozeChoice, Date) -> SnoozeSaveResult) {
        _ = NSApplication.shared
        self.presentation = presentation
        window = SnoozeEditorTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 480), styleMask: [.titled],
            backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        hosting = NSHostingView(rootView: AnyView(
            SnoozeEditorView(presentation: presentation, currentDeadline: presentation.target.snoozedUntil,
                             onSave: onSave, onCancel: {})
        ))
        window.contentView = hosting
    }

    func settleLayout() async {
        for _ in 0 ..< 4 {
            hosting.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    func textField() -> NSTextField? {
        var views: [NSView] = [hosting]
        while let view = views.popLast() {
            if let field = view as? NSTextField, field.placeholderString == "Date or duration, e.g. 2 hours" {
                return field
            }
            views.append(contentsOf: view.subviews)
        }
        return nil
    }

    func close() {
        presentation.dismiss()
        window.setKeyState(false)
        window.makeFirstResponder(window)
        hosting.rootView = AnyView(EmptyView())
        hosting.layoutSubtreeIfNeeded()
        window.contentView = nil
        window.close()
    }
}
