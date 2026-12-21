import AppKit
import SwiftUI

@Observable
final class SessionListController {
    struct SelectionSource: Equatable {
        let currentSessionID: String?
        let listedSessionIDs: [String]
        let hiddenSessionIDs: Set<String>
        let scriptedQueueRevision: Int

        init(currentSessionID: String?, listedSessions: [Session], scriptedQueueRevision: Int = 0) {
            self.currentSessionID = currentSessionID
            listedSessionIDs = listedSessions.map(\.id)
            hiddenSessionIDs = Set(listedSessions.filter(\.isHidden).map(\.id))
            self.scriptedQueueRevision = scriptedQueueRevision
        }

        init(sessionManager: SessionManager) {
            let listed = sessionManager.listedSessions
            let focused = SessionListController.monitorFocusedSession(sessionManager: sessionManager, in: listed)
            self.init(
                currentSessionID: focused?.id ?? sessionManager.currentSession?.id,
                listedSessions: listed, scriptedQueueRevision: sessionManager.scriptedQueueRevision
            )
        }
    }

    /// Selection uses the rendered row address and follows its UUID across moves.
    var selectedSessionID: String? {
        didSet {
            if selectedSessionID != oldValue { selectedScriptID = nil }
        }
    }

    private var selectedScriptID: UUID?
    var sessionToRename: Session?
    var sessionToEditNote: Session?
    var sessionToSnooze: SnoozeEditorPresentation? {
        didSet {
            if oldValue !== sessionToSnooze { oldValue?.dismiss() }
        }
    }

    var acceptsShortcuts: Bool {
        sessionToRename == nil && sessionToEditNote == nil && sessionToSnooze == nil
    }

    private struct RenderedRow {
        let id: String
        let scriptID: UUID

        init(_ session: Session) {
            id = session.id
            scriptID = session.scriptID
        }
    }

    private var renderedRows: [RenderedRow] = []

    private var renderedSessionIDs: [String] { renderedRows.map(\.id) }

    /// The window hosting this controller's view. Set by `WindowAccessor`; used
    /// by the view to gate session-list shortcut activation on key-window state.
    @ObservationIgnored weak var ownWindow: NSWindow?

    // Debug label identifying which view owns this controller (e.g. "Monitor"
    // vs "MenuBar"), so logs disambiguate the two instances.
    @ObservationIgnored var ownerLabel = ""

    init() {}

    // MARK: - Selection

    /// Move the selection within the given visible (rendered) session order (see
    /// `orderedVisibleSessions`).
    func moveSelection(by delta: Int, in visible: [Session]) {
        let previousID = selectedSessionID
        guard !visible.isEmpty else {
            logDebug(.navigation, "moveSelection(by: \(delta)) ignored — no visible sessions")
            return
        }
        let ids = visible.map(\.id)
        // If the selected session exists but isn't currently rendered (e.g. it's
        // mid section-animation, so it's absent from the visible list), don't jump
        // to first/last — hold the selection until the row reappears.
        if let currentID = selectedSessionID, !ids.contains(currentID) {
            logDebug(
                .navigation,
                "moveSelection[\(ownerLabel)](by: \(delta)) held — selected \(currentID) not in visible"
            )
            return
        }
        renderedRows = visible.map(RenderedRow.init)
        let newID: String = if let currentID = selectedSessionID, let idx = ids.firstIndex(of: currentID) {
            ids[(idx + delta + ids.count) % ids.count]
        } else {
            delta > 0 ? ids[0] : ids[ids.count - 1]
        }
        rememberSelection(visible.first { $0.id == newID })
        SessionManager.shared.advanceColorIndex(by: delta > 0 ? 1 : -1)
        logDebug(
            .navigation,
            "moveSelection[\(ownerLabel)](by: \(delta)): \(previousID ?? "nil") → \(newID) "
                + "(visible=\(ids.count), colorIndex=\(SessionManager.shared.activeColorIndex))"
        )
    }

    func syncSelection(
        sessions: [Session],
        renderedSessions: [Session]? = nil,
        clearsColorWhenEmpty: Bool = true
    ) {
        let previousID = selectedSessionID
        let rendered = renderedSessions ?? sessions
        let renderedIDs = rendered.map(\.id)
        let selectedUUID = selectedScriptID ?? renderedRows.first { $0.id == previousID }?.scriptID
        if sessions.isEmpty {
            rememberSelection(nil)
            if clearsColorWhenEmpty { SessionManager.shared.clearColorIndex() }
        } else if let selectedUUID, let current = sessions.first(where: { $0.scriptID == selectedUUID }) {
            rememberSelection(current)
        } else if let current = sessions.first(where: { $0.id == previousID }) {
            rememberSelection(current)
        } else {
            let replacementID = replacementSelection(in: renderedIDs) ?? sessions.first?.id
            rememberSelection(sessions.first { $0.id == replacementID })
        }
        if selectedSessionID == nil || renderedIDs.contains(where: { $0 == selectedSessionID }) {
            renderedRows = rendered.map(RenderedRow.init)
        }
        if previousID != selectedSessionID {
            logDebug(.navigation, "syncSelection: \(previousID ?? "nil") → \(selectedSessionID ?? "nil")")
        }
    }

    private func replacementSelection(in availableIDs: [String]) -> String? {
        guard let selectedSessionID, let index = renderedSessionIDs.firstIndex(of: selectedSessionID) else {
            return availableIDs.first
        }
        let available = Set(availableIDs)
        return renderedSessionIDs.dropFirst(index + 1).first(where: { available.contains($0) })
            ?? renderedSessionIDs.prefix(index).reversed().first(where: { available.contains($0) })
            ?? availableIDs.first
    }

    func syncMonitorSelection(sessionManager: SessionManager) {
        syncSelection(
            sessions: sessionManager.listedSessions,
            renderedSessions: sessionManager.orderedVisibleSessions(),
            clearsColorWhenEmpty: false
        )
        if sessionManager.listedSessions.isEmpty { sessionManager.clearColorIndex() }
    }

    func selectListedSession(matching id: String?, in sessions: [Session], syncColor: Bool = true) {
        guard let session = Self.listedSession(matching: id, in: sessions) else { return }
        setSelection(to: session, syncColor: syncColor)
    }

    private static func listedSession(matching id: String?, in sessions: [Session]) -> Session? {
        guard let id else { return nil }
        return sessions.first(where: { $0.id == id })
            ?? sessions.first(where: { $0.matchesTerminalFocus(id) })
    }

    private static func resolvedListedFocus(sessionManager: SessionManager, in listed: [Session]) -> Session? {
        guard let id = sessionManager.resolvedFocusedSession?.id else { return nil }
        return listed.first { $0.id == id }
    }

    private static func monitorFocusedSession(sessionManager: SessionManager, in listed: [Session]) -> Session? {
        resolvedListedFocus(sessionManager: sessionManager, in: listed)
            ?? listedSession(matching: sessionManager.focusedSessionID, in: listed)
    }

    func syncMonitorFocus(sessionManager: SessionManager) {
        guard let focused = Self.monitorFocusedSession(
            sessionManager: sessionManager,
            in: sessionManager.listedSessions
        )
        else { return }
        setSelection(to: focused, sessionManager: sessionManager)
    }

    func syncPopoverSelection(sessionManager: SessionManager) {
        let listed = sessionManager.listedSessions
        syncSelection(sessions: listed, clearsColorWhenEmpty: false)
        let target = Self.resolvedListedFocus(sessionManager: sessionManager, in: listed)
            ?? Self.listedSession(matching: sessionManager.currentReferenceSessionID, in: listed)
        if let target { setSelection(to: target, syncColor: false, sessionManager: sessionManager) }
    }

    func syncCurrentSelection(from previous: SelectionSource, to current: SelectionSource, sessions: [Session]) {
        guard previous.currentSessionID != current.currentSessionID,
              previous.listedSessionIDs == current.listedSessionIDs,
              previous.hiddenSessionIDs == current.hiddenSessionIDs,
              previous.scriptedQueueRevision == current.scriptedQueueRevision else { return }
        selectListedSession(matching: current.currentSessionID, in: sessions)
    }

    func selectedSession(in sessions: [Session]) -> Session? {
        if let selectedScriptID { return sessions.first { $0.scriptID == selectedScriptID } }
        return sessions.first { $0.id == selectedSessionID }
    }

    private func rememberSelection(_ session: Session?) {
        selectedSessionID = session?.id
        selectedScriptID = session?.scriptID
    }

    func toggleHidden(sessionID: String, sessionManager: SessionManager) {
        guard sessionManager.listedSessions.contains(where: { $0.id == sessionID }) else { return }
        syncMonitorSelection(sessionManager: sessionManager)
        sessionManager.toggleSessionHidden(sessionID: sessionID)
        syncMonitorSelection(sessionManager: sessionManager)
    }

    func togglePrioritized(sessionID: String, mode: QueueOrderMode?, sessionManager: SessionManager) {
        guard SessionRowAction.prio.isAvailable(in: mode),
              sessionManager.listedSessions.contains(where: { $0.id == sessionID }) else { return }
        sessionManager.toggleSessionPrioritized(sessionID: sessionID)
    }

    func toggleHiddenVisibility(sessionManager: SessionManager) {
        syncMonitorSelection(sessionManager: sessionManager)
        sessionManager.showsHiddenSessions.toggle()
        syncMonitorSelection(sessionManager: sessionManager)
    }

    /// Set selection explicitly to a session (e.g., from external focus changes).
    /// Skips the color reset when an activation is in flight (hotkey or click
    /// already set the color) or when the selection didn't actually change.
    ///
    /// `syncColor: false` sets selection without touching the global cycling
    /// `activeColorIndex` — used on popover open so a passive open doesn't retint
    /// the main monitor / beacon / terminal-tab highlight.
    func setSelection(toSessionID id: String, syncColor: Bool = true, sessionManager: SessionManager = .shared) {
        updateSelection(id: id, scriptID: sessionManager.sessions.first { $0.id == id }?.scriptID,
                        syncColor: syncColor, sessionManager: sessionManager)
    }

    private func setSelection(to session: Session, syncColor: Bool = true, sessionManager: SessionManager = .shared) {
        updateSelection(
            id: session.id,
            scriptID: session.scriptID,
            syncColor: syncColor,
            sessionManager: sessionManager
        )
    }

    private func updateSelection(id: String, scriptID: UUID?, syncColor: Bool, sessionManager: SessionManager) {
        let previousID = selectedSessionID
        let activationInFlight = sessionManager.activationTarget != nil
        var resetColor = false
        if syncColor, selectedSessionID != id, !activationInFlight {
            sessionManager.syncColorIndex(toSessionID: id)
            resetColor = true
        }
        selectedSessionID = id
        selectedScriptID = scriptID
        logDebug(
            .navigation,
            "setSelection(toSessionID: \(id)): \(previousID ?? "nil") → \(id) "
                + "(resetColor=\(resetColor), activationInFlight=\(activationInFlight), "
                + "colorIndex=\(sessionManager.activeColorIndex))"
        )
    }

    // MARK: - Actions

    func backburnerSelected(sessionManager: SessionManager) {
        guard let session = selectedSession(in: sessionManager.sessions) else { return }
        sessionManager.backburnerSession(terminalSessionID: session.id)
    }

    func sendToBackSelected(sessionManager: SessionManager) {
        guard let session = selectedSession(in: sessionManager.sessions),
              let next = sessionManager.sendToBackOfQueue(sessionID: session.id) else { return }
        rememberSelection(next)
    }

    func reactivateSelected(sessionManager: SessionManager) {
        guard let session = selectedSession(in: sessionManager.sessions) else { return }
        sessionManager.reactivateSession(terminalSessionID: session.id)
    }

    func reactivateAll(sessionManager: SessionManager) {
        sessionManager.reactivateAllBackburnered()
    }

    func renameSelected(sessions: [Session]) {
        guard let session = selectedSession(in: sessions) else { return }
        sessionToRename = session
    }

    func editNoteSelected(sessions: [Session]) {
        guard let session = selectedSession(in: sessions) else { return }
        sessionToEditNote = session
    }

    func snoozeSelected(sessionManager: SessionManager) {
        guard let session = selectedSession(in: sessionManager.listedSessions) else { return }
        editSnooze(for: session, sessionManager: sessionManager)
    }

    func editSnooze(for target: Session, sessionManager: SessionManager) {
        guard acceptsShortcuts, let current = sessionManager.sessionForEditor(target) else { return }
        sessionToSnooze = SnoozeEditorPresentation(
            target: current,
            resetGeneration: sessionManager.sessionResetGeneration,
            currentTime: sessionManager.currentSnoozeTime
        )
    }

    func cancelSnooze(_ editor: SnoozeEditorPresentation) {
        if sessionToSnooze === editor { sessionToSnooze = nil }
    }

    func saveSnooze(
        _ choice: SnoozeChoice, for editor: SnoozeEditorPresentation, now: Date, sessionManager: SessionManager
    ) -> SnoozeSaveResult {
        guard sessionToSnooze === editor else { return .unavailable }
        let result = editor.save(choice, now: now, sessionManager: sessionManager)
        if result != .invalidDate { cancelSnooze(editor) }
        return result
    }

    @discardableResult
    func performContextAction(
        _ action: SessionRowContextAction,
        on session: Session,
        sessionManager: SessionManager
    ) -> SessionListAction? {
        guard let session = sessionManager.sessionForEditor(session),
              action.isAvailable(for: session) else { return nil }
        setSelection(to: session, syncColor: false, sessionManager: sessionManager)
        switch action {
        case .rename:
            sessionToRename = session
        case .editNote:
            sessionToEditNote = session
        case .backburner:
            sessionManager.backburnerSession(terminalSessionID: session.id)
        case .reactivate:
            sessionManager.reactivateSession(terminalSessionID: session.id)
        case .snooze:
            editSnooze(for: session, sessionManager: sessionManager)
        }
        return action.shortcutAction
    }

    func cycleMode(forward: Bool, currentMode: String) -> String {
        let modes = QueueOrderMode.allCases
        guard let current = QueueOrderMode(rawValue: currentMode),
              let currentIdx = modes.firstIndex(of: current)
        else { return currentMode }
        let newIdx = forward
            ? (currentIdx + 1) % modes.count
            : (currentIdx - 1 + modes.count) % modes.count
        return modes[newIdx].rawValue
    }
}
