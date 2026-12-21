import AppKit
import Carbon.HIToolbox
import Observation

@MainActor
@Observable
final class SessionMenuController {
    enum Mode: Equatable {
        case menu
        case rename
        case note
        case snooze
    }

    enum KeyDisposition: Equatable {
        case close
        case back
        case swallow
        case passThrough
    }

    static let actions: [SessionRowAction] = [.prio, .hide, .rename, .note, .snooze]

    let target: Session
    let sessionName: String
    private(set) var mode: Mode = .menu
    private(set) var isClosed = false
    private(set) var pendingActivation: Task<Void, Never>?
    private(set) var snoozeEditor: SnoozeEditorPresentation?
    private let sessionManager: SessionManager
    private let queueOrderMode: () -> QueueOrderMode
    private let activator: SessionActivator
    private let showBeacon: (String) -> Void
    private let onClose: (SessionMenuController) -> Void

    init(
        target: Session,
        sessionName: String,
        sessionManager: SessionManager,
        queueOrderMode: @escaping () -> QueueOrderMode,
        activator: SessionActivator,
        showBeacon: @escaping (String) -> Void,
        onClose: @escaping (SessionMenuController) -> Void
    ) {
        self.target = target
        self.sessionName = sessionName
        self.sessionManager = sessionManager
        self.queueOrderMode = queueOrderMode
        self.activator = activator
        self.showBeacon = showBeacon
        self.onClose = onClose
    }

    static func isSameConversation(_ session: Session, as target: Session) -> Bool {
        guard let key = target.noteKey else {
            return session.scriptID == target.scriptID || session.provisionalScriptID == target.scriptID
        }
        return session.noteKey == key
    }

    var session: Session? {
        sessionManager.sessionForEditor(target)
    }

    var snoozeDeadline: Date? {
        snoozeEditor?.currentDeadline(sessionManager: sessionManager)
    }

    var acceptsShortcuts: Bool {
        !isClosed && mode == .menu
    }

    func isAvailable(_ action: SessionRowAction) -> Bool {
        action.isAvailable(in: queueOrderMode())
    }

    func perform(_ action: SessionRowAction) {
        guard acceptsShortcuts, isAvailable(action) else { return }
        guard let session else { return closeAsUnavailable() }
        switch action {
        case .prio:
            sessionManager.toggleSessionPrioritized(sessionID: session.id)
            close()
        case .hide:
            let wasHidden = session.isHidden
            sessionManager.toggleSessionHidden(sessionID: session.id)
            close()
            guard !wasHidden else { return }
            let sessionID = session.id
            sessionManager.prepareJump(afterSendingOff: sessionID)
            pendingActivation = Task { [sessionManager, activator] in
                _ = await activator.activateFirstAvailable(trigger: .hotkey, presentation: .hideAdvance) {
                    sessionManager.focusNextSession(afterSendingOff: sessionID)
                }
            }
        case .rename:
            mode = .rename
        case .note:
            mode = .note
        case .snooze:
            snoozeEditor = SnoozeEditorPresentation(
                target: session,
                resetGeneration: sessionManager.sessionResetGeneration,
                currentTime: sessionManager.currentSnoozeTime
            )
            mode = .snooze
        }
    }

    func perform(_ shortcut: RowActionShortcut) {
        guard let action = SessionRowAction(shortcut) else { return }
        perform(action)
    }

    func save(_ draft: String) {
        guard !isClosed else { return }
        switch mode {
        case .menu, .snooze:
            return
        case .rename:
            guard let session else { return closeAsUnavailable() }
            sessionManager.renameSession(for: session, customName: draft)
            close()
        case .note:
            guard sessionManager.updateNote(for: target, note: draft) else { return closeAsUnavailable() }
            close()
        }
    }

    @discardableResult
    func saveSnooze(
        _ choice: SnoozeChoice, for editor: SnoozeEditorPresentation, now: Date
    ) -> SnoozeSaveResult {
        guard !isClosed, mode == .snooze, snoozeEditor === editor else { return .unavailable }
        let result = editor.save(choice, now: now, sessionManager: sessionManager)
        switch result {
        case .invalidDate: break
        case .unavailable: closeAsUnavailable()
        case .saved:
            close()
            if choice.deadline != nil { advanceAfterSnooze(editor) }
        }
        return result
    }

    private static func focusedSnoozedRow(for editor: SnoozeEditorPresentation,
                                          in manager: SessionManager) -> Session? {
        guard manager.sessionResetGeneration == editor.resetGeneration,
              let focused = manager.focusedTrackedSession, focused.isSnoozed else { return nil }
        let target = manager.sessionForEditor(editor.target) ?? editor.target
        return isSameConversation(focused, as: target) ? focused : nil
    }

    private func advanceAfterSnooze(_ editor: SnoozeEditorPresentation) {
        guard UserDefaults.standard.bool(forKey: AppStorageKeys.goToNextOnBackburner),
              Self.focusedSnoozedRow(for: editor, in: sessionManager) != nil else { return }
        pendingActivation = Task { [sessionManager, activator, showBeacon] in
            var source: Session?
            let outcome = await activator.activateFirstAvailable(trigger: .hotkey, presentation: .failureOnly) {
                guard sessionManager.sessionResetGeneration == editor.resetGeneration else { return nil }
                if let source {
                    guard let current = sessionManager.sessionForEditor(source), current.isSnoozed else { return nil }
                    return sessionManager.focusNextSession(afterSendingOff: current.id)
                }
                guard let focused = Self.focusedSnoozedRow(for: editor, in: sessionManager) else { return nil }
                source = focused
                guard sessionManager.prepareJump(afterSendingOff: focused.id) != nil else { return nil }
                return sessionManager.focusNextSession(afterSendingOff: focused.id)
            }
            if case .unavailable = outcome, source != nil { showBeacon("Snoozed") }
        }
    }

    func clearName() {
        guard !isClosed, mode == .rename else { return }
        guard let session else { return closeAsUnavailable() }
        sessionManager.renameSession(for: session, customName: nil)
        close()
    }

    func keyDisposition(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isRepeat: Bool,
        hasMarkedText: Bool
    ) -> KeyDisposition {
        if hasMarkedText { return .passThrough }
        let modifiers = modifiers.intersection([.command, .option, .control, .shift])
        if modifiers == .control, keyCode == UInt16(kVK_ANSI_C) { return .close }
        if modifiers.isEmpty, keyCode == UInt16(kVK_Escape) {
            if isRepeat { return .swallow }
            return mode == .menu ? .close : .back
        }
        return mode == .menu ? .swallow : .passThrough
    }

    func apply(_ disposition: KeyDisposition) {
        switch disposition {
        case .close: close()
        case .back:
            dismissSnoozeEditor()
            mode = .menu
        case .swallow, .passThrough: break
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        dismissSnoozeEditor()
        onClose(self)
    }

    private func dismissSnoozeEditor() {
        snoozeEditor?.dismiss()
        snoozeEditor = nil
    }

    private func closeAsUnavailable() {
        close()
        showBeacon("Session No Longer Available")
    }
}
