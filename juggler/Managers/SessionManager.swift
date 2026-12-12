import Foundation
import SwiftUI

enum QueuePosition: Equatable {
    case topOfIdle
    case topOfIdleBelowPermission
    case bottomOfPermission
    case bottomOfIdle
    case bottomOfBusy
    case bottomOfBackburner
    case bottomOfPrioritized(WaitingBand)
    case bottomOfEligibleWaiting(WaitingBand)
}

enum WaitingBand: Equatable {
    case permission
    case idle
    case all

    func contains(_ state: SessionState) -> Bool {
        switch self {
        case .permission: state == .permission
        case .idle: state == .idle
        case .all: state.isIncludedInCycle
        }
    }
}

@Observable
final class SessionManager {
    static let shared = SessionManager(
        dispositionStore: SessionDispositionStore(defaults: .standard),
        nameStore: SessionNameStore(defaults: .standard)
    )

    private(set) var sessions: [Session] = []
    @ObservationIgnored private(set) var sessionResetGeneration = 0
    var showsHiddenSessions = false

    var listedSessions: [Session] {
        let showsHidden = showsHiddenSessions
        let revealedID = revealedHiddenSessionID
        return sessions.filter { showsHidden || !$0.isHidden || $0.id == revealedID }
    }

    func listedSession(id: String) -> Session? {
        guard let session = sessions.first(where: { $0.id == id }),
              showsHiddenSessions || !session.isHidden || revealedHiddenSessionID == id else { return nil }
        return session
    }

    var revealedHiddenSessionID: String? {
        guard let liveFocus, liveFocus.generation == focusGeneration else { return nil }
        let focused = sessions.filter(isFocused)
        guard focused.count == 1, let session = focused.first, session.isHidden,
              session.terminalType == liveFocus.terminalType,
              !isRevealSuppressed(session.id) else { return nil }
        return session.id
    }

    private func isRevealSuppressed(_ sessionID: String) -> Bool {
        guard let hideSuppression, hideSuppression.generation == focusGeneration else { return false }
        return hideSuppression.sessionIDs.contains(sessionID)
    }

    private struct LiveFocus: Equatable {
        let generation: Int
        let terminalType: TerminalType
    }

    private struct HideSuppression: Equatable {
        let generation: Int
        var sessionIDs: Set<String>
    }

    private var focusGeneration = 0
    private var liveFocus: LiveFocus?
    private var hideSuppression: HideSuppression?

    var listEmptyState: SessionListEmptyState? {
        if sessions.isEmpty { return .noSessions }
        return listedSessions.isEmpty ? .allHidden : nil
    }

    /// Persisted per-day busy-time totals. Fed by state transitions and rollover.
    let dailyStats: DailyStatsStore
    let noteStore: SessionNoteStore
    let dispositionStore: SessionDispositionStore
    let nameStore: SessionNameStore

    private let hiddenBindings: HiddenBindingStore

    /// Start-of-day of the last day we observed, for detecting midnight rollover.
    private var lastSeenDay: Date

    func testSetSessions(_ newSessions: [Session]) {
        sessions = newSessions
    }

    func testSetFocusedSessionID(_ id: String?) {
        setFocusedSession(id)
    }

    func testSetLastActiveSessionID(_ id: String?) {
        lastActiveSessionID = id
    }

    func testSetLastSeenDay(_ date: Date) {
        lastSeenDay = date
    }

    /// Test-only: synchronously apply a state change (bypasses Task dispatch).
    @MainActor
    func testApplyStateChange(
        sessionID: String,
        from oldState: SessionState,
        to newState: SessionState,
        now: Date = Date()
    ) {
        applyStateChange(sessionID: sessionID, from: oldState, to: newState, now: now)
    }

    @MainActor
    func testReconcileFocusForTerminal(bundleID: String) {
        reconcileFocusForTerminal(bundleID: bundleID)
    }

    private(set) var cyclingState = CyclingState.initial
    // Resolved by updateFocusedSession to a session's terminalSessionID or composite id.
    private(set) var focusedSessionID: String? {
        didSet {
            if focusedSessionID != oldValue {
                automationContextToken = UUID()
                focusGeneration &+= 1
            }
        }
    }

    private(set) var isFocusFromCycle = false

    private func setFocusedSession(_ id: String?, fromCycle: Bool = false) {
        isFocusFromCycle = fromCycle
        focusedSessionID = id
    }

    var isTerminalAppActive = false {
        didSet {
            guard isTerminalAppActive != oldValue else { return }
            if !isTerminalAppActive, monitorReveal?.source == .terminalFocus { monitorReveal = nil }
            let preservesFocusCommit = isTerminalAppActive && activationToken != nil
                && activationFocusContextToken == automationContextToken
            automationContextToken = UUID()
            if preservesFocusCommit { activationFocusContextToken = automationContextToken }
        }
    }

    private var automationContextToken = UUID()

    /// Live local handle (iTerm2 pane UUID / kitty window id) of the most recently
    /// focused pane per terminal, captured from that terminal's own focus events. Used
    /// to bind remote tmux sessions — whose remote-captured `terminalSessionID` is stale
    /// — to the live local pane/window hosting their tmux client. Keyed by terminal so a
    /// kitty focus can never be mistaken for an iTerm2 one (and vice versa).
    private(set) var lastFocusedLocalPaneByTerminal: [TerminalType: String] = [:]

    /// The frontmost app's terminal type, or nil if the frontmost app isn't a terminal.
    /// Injectable so the binding logic is testable without a live `NSWorkspace`.
    @ObservationIgnored
    var frontmostTerminalTypeProvider: () -> TerminalType? = {
        guard let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return nil }
        return TerminalType.allCases.first { $0.bundleIdentifier == bundleID }
    }

    /// Tracks the session the user was last focused on, even after it goes busy.
    /// Used when auto-advance is OFF to keep the busy session highlighted as "current".
    private(set) var lastActiveSessionID: String? {
        didSet {
            if lastActiveSessionID != oldValue { automationContextToken = UUID() }
        }
    }

    private(set) var lastNotificationTarget: SessionNotificationTarget?
    private var notificationSequence: UInt64 = 0
    private var lastDeliveredNotificationSequence: UInt64 = 0

    var lastNotifiedSessionID: String? {
        lastNotificationTarget.flatMap { session(for: $0)?.id }
    }

    func makeNotificationTarget(sessionID: String) -> SessionNotificationTarget? {
        guard let session = sessions.first(where: { $0.id == sessionID }), !session.isHidden else { return nil }
        notificationSequence += 1
        return SessionNotificationTarget(
            sessionID: session.id, identity: session.noteKey,
            token: session.notificationToken, sequence: notificationSequence
        )
    }

    func session(for target: SessionNotificationTarget) -> Session? {
        sessions.first {
            $0.id == target.sessionID && !$0.isHidden
                && $0.notificationToken == target.token && $0.noteKey == target.identity
        }
    }

    func recordLastNotification(_ target: SessionNotificationTarget) {
        guard session(for: target) != nil, target.sequence > lastDeliveredNotificationSequence else { return }
        lastDeliveredNotificationSequence = target.sequence
        lastNotificationTarget = target
    }

    private func invalidateDeferredWork(at index: Int) {
        let id = sessions[index].id
        sessions[index].notificationToken = UUID()
        sessions[index].automationToken = UUID()
        if lastNotificationTarget?.sessionID == id { lastNotificationTarget = nil }
        animationController.cancel(sessionID: id)
    }

    func makeAutomaticActivation(
        _ kind: SessionAutomaticActivation.Kind,
        sessionID: String
    ) -> SessionAutomaticActivation? {
        guard let source = sessions.first(where: { $0.id == sessionID }) else { return nil }
        let request = SessionAutomaticActivation(
            kind: kind, sourceID: source.id, sourceIdentity: source.agentSessionIdentity,
            sourceToken: source.automationToken, contextToken: automationContextToken
        )
        return isValidAutomaticActivation(request) ? request : nil
    }

    func isValidAutomaticActivation(_ request: SessionAutomaticActivation) -> Bool {
        guard request.contextToken == automationContextToken,
              let source = sessions.first(where: { $0.id == request.sourceID }),
              source.agentSessionIdentity == request.sourceIdentity,
              source.automationToken == request.sourceToken, !source.isHidden else { return false }
        switch request.kind {
        case .advance:
            return (source.state == .working || source.state == .compacting)
                && isFocused(source)
                && (lastActiveSessionID == nil || lastActiveSessionID == source.id)
        case .restart:
            return source.isCycleEligible
        }
    }

    func nextAutomaticSession(for request: SessionAutomaticActivation) -> Session? {
        guard isValidAutomaticActivation(request) else { return nil }
        switch request.kind {
        case .advance:
            return cyclingEngine.cycleForward(
                sessions: sessions, focusedSessionID: request.sourceID, state: cyclingState
            ).targetSession
        case .restart:
            return sessions.first { $0.id == request.sourceID && $0.isCycleEligible }
        }
    }

    func prepareAutomaticActivation(_ request: SessionAutomaticActivation, target: Session) {
        guard request.kind == .advance,
              let index = cyclableSessions.firstIndex(where: { $0.id == target.id }) else { return }
        cyclingState = CyclingState(currentIndex: index)
        if cyclableSessions.count > 1 { advanceColorIndex(by: 1) }
    }

    func finishAutomaticActivation(
        _ request: SessionAutomaticActivation,
        target: Session,
        token: ActivationToken
    ) {
        guard request.kind == .advance, activationToken == token, activationTarget == target.id,
              activationFocusContextToken == automationContextToken,
              sessions.contains(where: {
                  $0.id == target.id && $0.agentSessionIdentity == target.agentSessionIdentity
                      && $0.automationToken == target.automationToken
              }) else { return }
        lastActiveSessionID = nil
        setFocusedSession(target.id)
    }

    /// Check whether a terminal app is currently the frontmost application (live check, no caching).
    func isTerminalFrontmost() -> Bool {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontmost.bundleIdentifier
        else { return false }
        return TerminalType.allCases.contains { $0.bundleIdentifier == bundleID }
    }

    private let cyclingEngine: CyclingEngine
    private var appFocusObserver: NSObjectProtocol?

    /// True when a tracked session is focused in an active terminal app.
    var isSessionFocused: Bool {
        guard isTerminalAppActive, let focusedID = focusedSessionID else { return false }
        return matchesTrackedSession(focusedID)
    }

    var isListedSessionFocused: Bool {
        isSessionFocused && listedSessions.contains(where: isFocused)
    }

    struct MonitorReveal: Equatable {
        enum Source {
            case cycle
            case terminalFocus
        }

        let id = UUID()
        let sessionID: String
        let identity: AgentSessionIdentity
        let source: Source
    }

    private(set) var monitorReveal: MonitorReveal?

    func revealCycledSessionInMonitor(_ session: Session) {
        monitorReveal = makeMonitorReveal(for: session, source: .cycle)
    }

    private func makeMonitorReveal(for session: Session, source: MonitorReveal.Source) -> MonitorReveal? {
        guard listedSession(id: session.id)?.agentSessionIdentity == session.agentSessionIdentity else { return nil }
        return MonitorReveal(sessionID: session.id, identity: session.agentSessionIdentity, source: source)
    }

    func session(for reveal: MonitorReveal) -> Session? {
        guard monitorReveal == reveal, let session = listedSession(id: reveal.sessionID),
              session.agentSessionIdentity == reveal.identity else { return nil }
        if reveal.source == .terminalFocus {
            guard isFocused(session), frontmostTerminalTypeProvider() == session.terminalType else { return nil }
        }
        return session
    }

    var focusedTrackedSession: Session? {
        guard isTerminalAppActive, focusedSessionID != nil,
              let frontmostTerminalType = frontmostTerminalTypeProvider() else { return nil }
        return focusedTrackedSession(in: frontmostTerminalType)
    }

    private func focusedTrackedSession(in terminalType: TerminalType) -> Session? {
        let matches = sessions.filter { $0.terminalType == terminalType && isFocused($0) }
        guard matches.count == 1, let match = matches.first else { return nil }
        if let liveHostPaneID = match.liveHostPaneID {
            let liveMatches = sessions.filter {
                $0.terminalType == terminalType && $0.liveHostPaneID == liveHostPaneID
            }
            guard liveMatches.count == 1 else { return nil }
        }
        return match
    }

    /// No auto-advance flag check needed: the `lastActiveSessionID` anchor is only ever
    /// set while auto-advance is off — see `applyStateChange`.
    var currentReferenceSessionID: String? {
        if isFocusedSessionHidden { return isSessionFocused ? revealedHiddenSessionID : nil }
        if let lastActive = lastActiveSessionID, sessions.contains(where: { $0.id == lastActive && !$0.isHidden }) {
            return lastActive
        }
        if isSessionFocused { return currentSession?.id }
        return nil
    }

    /// Set during session activation to suppress intermediate focus events from terminals.
    /// When non-nil, `updateFocusedSession` ignores focus events that don't match this target.
    private(set) var activationTarget: String?
    private var activationToken: ActivationToken?
    private var activationFocusContextToken: UUID?
    private var lastCycleStep: (targetID: String, originID: String?)?
    private var lastForwardCycle: (targetID: String, originID: String, at: Date)?
    static let cycleBackUndoWindow: TimeInterval = 5

    struct ActivationToken: Equatable {
        fileprivate let id = UUID()
        fileprivate let trigger: ActivationTrigger
    }

    private(set) var activeColorIndex: Int = 0

    var activeColor: Color {
        CyclingColors.palette[activeColorIndex % CyclingColors.palette.count]
    }

    func advanceColorIndex(by delta: Int = 1) {
        let count = CyclingColors.palette.count
        activeColorIndex = (activeColorIndex + delta + count) % count
    }

    func setColorIndex(to index: Int) {
        activeColorIndex = index % CyclingColors.palette.count
    }

    func clearColorIndex() {
        activeColorIndex = 0
    }

    func syncColorIndex(toSessionID sessionID: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }),
              activeColorIndex != index else { return }
        setColorIndex(to: index)
    }

    let animationController: SectionAnimationController

    private var queueOrderMode: QueueOrderMode {
        QueueOrderMode.stored()
    }

    private var prioritizePermissionSessions: Bool {
        UserDefaults.standard.bool(forKey: AppStorageKeys.prioritizePermissionSessions)
    }

    /// Fallback group label for sessions with no `terminalWindowName` (Grouped mode).
    static let unknownWindowGroup = "Unknown"

    /// Visual sections (idle → working → backburner) with the sessions currently
    /// shown in each, by `effectiveSection`. The single source for the Fair/Prio
    /// section order — consumed by both the monitor's section rows and navigation.
    func sessionsBySection() -> [(section: SectionType, sessions: [Session])] {
        let listed = listedSessions
        guard !listed.isEmpty else { return [] }
        let sections: [SectionType] = [.idle, .working, .backburner]
        return sections.map { section in
            (section, listed.filter { animationController.effectiveSection(for: $0) == section })
        }
    }

    /// Sessions grouped by terminal window, in Grouped-mode render order (keys
    /// sorted, each group by `startedAt`). The single source for that ordering.
    func sessionsByWindowGroup() -> [(key: String, sessions: [Session])] {
        Dictionary(grouping: listedSessions) { $0.terminalWindowName ?? Self.unknownWindowGroup }
            .map { (key: $0.key, sessions: $0.value.sorted { $0.startedAt < $1.startedAt }) }
            .sorted { $0.key < $1.key }
    }

    /// Use this for navigation, not the raw `sessions` array, which drifts out of section
    /// order and disagrees with the render during section animations.
    func orderedVisibleSessions() -> [Session] {
        switch queueOrderMode {
        case .fair, .prio:
            sessionsBySection().flatMap(\.sessions)
        case .static:
            listedSessions
        case .grouped:
            sessionsByWindowGroup().flatMap(\.sessions)
        }
    }

    init(
        dailyStats: DailyStatsStore = DailyStatsStore(),
        noteStore: SessionNoteStore = SessionNoteStore(),
        hiddenBindings: HiddenBindingStore = HiddenBindingStore(),
        dispositionStore: SessionDispositionStore = SessionDispositionStore(),
        nameStore: SessionNameStore = SessionNameStore(),
        reducesMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        cyclingEngine = DefaultCyclingEngine()
        animationController = SectionAnimationController(reducesMotion: reducesMotion)
        self.dailyStats = dailyStats
        self.noteStore = noteStore
        self.hiddenBindings = hiddenBindings
        self.dispositionStore = dispositionStore
        self.nameStore = nameStore
        lastSeenDay = Calendar.current.startOfDay(for: Date())
        Self.migrateLegacyQueueOrderModeValues(in: .standard)
    }

    static func migrateLegacyQueueOrderModeValues(in defaults: UserDefaults) {
        guard let raw = defaults.string(forKey: "queueOrderMode") else { return }
        if raw == "filo" {
            defaults.set(QueueOrderMode.fair.rawValue, forKey: "queueOrderMode")
        } else if raw == "fifo" {
            defaults.set(QueueOrderMode.prio.rawValue, forKey: "queueOrderMode")
        }
    }

    // MARK: - State Transitions

    nonisolated static func isNewTurn(old: SessionState?, new: SessionState, event: String?) -> Bool {
        guard new == .working, HookEventMapper.isTurnStart(event) else { return false }
        switch old {
        case nil, .idle: return true
        case .backburner: return HookEventMapper.isPromptSubmit(event)
        case .working, .permission, .compacting: return false
        }
    }

    private func handleStateTransition(
        at index: Int,
        from oldState: SessionState,
        to newState: SessionState,
        now: Date = Date()
    ) {
        let wasIdle = oldState == .idle || oldState == .permission
        let isIdle = newState == .idle || newState == .permission

        let changedPriorityBand = separatesPermissionBand
            && wasIdle
            && isIdle
            && oldState != newState
        if isIdle, !wasIdle || changedPriorityBand {
            sessions[index].lastBecameIdle = now
        }

        let wasWorking = oldState == .working || oldState == .compacting
        let isWorking = newState == .working || newState == .compacting

        if wasWorking, !isWorking {
            closeOpenBusyStretch(at: index, through: now, creditedOn: now)
        }

        if isWorking, !wasWorking {
            sessions[index].lastBecameWorking = now
        }

        guard queueOrderMode.reordersQueue else { return }

        let wasBusy = oldState == .working || oldState == .compacting
        let isBusy = newState == .working || newState == .compacting
        let isBackburner = newState == .backburner
        let wasBackburner = oldState == .backburner

        var targetPosition: QueuePosition?
        if prioritizePermissionSessions, newState == .permission, oldState != .permission {
            targetPosition = queueOrderMode == .prio ? .topOfIdle : .bottomOfPermission
        } else if prioritizePermissionSessions, newState == .idle, oldState != .idle {
            targetPosition = queueOrderMode == .prio ? .topOfIdleBelowPermission : .bottomOfIdle
        } else if isBackburner, !wasBackburner {
            targetPosition = .bottomOfBackburner
        } else if isBusy, !wasBusy {
            targetPosition = .bottomOfBusy
        } else if isIdle, !wasIdle {
            targetPosition = queueOrderMode == .prio ? .topOfIdle : .bottomOfIdle
        }
        if let position = targetPosition.map({ prioritizedPosition(for: sessions[index]) ?? $0 }) {
            moveSession(at: index, to: position)
        }
    }

    private func moveSession(at index: Int, to position: QueuePosition) {
        let targetIdx = targetIndex(for: position, in: sessions, excluding: index)
        // Removing at `index` shifts later elements left by 1, so when moving forward
        // (index < targetIdx) the desired insertion slot is targetIdx - 1.
        let insertIdx = index < targetIdx ? targetIdx - 1 : targetIdx
        guard index != insertIdx else { return }
        let session = sessions.remove(at: index)
        sessions.insert(session, at: insertIdx)
    }

    private var separatesPermissionBand: Bool {
        prioritizePermissionSessions && queueOrderMode.supportsPermissionPriority
    }

    private func waitingBand(for state: SessionState) -> WaitingBand {
        guard separatesPermissionBand else { return .all }
        return state == .permission ? .permission : .idle
    }

    private func prioritizedPosition(for session: Session) -> QueuePosition? {
        guard queueOrderMode.supportsPrioritizedSessions, session.isPrioritized,
              session.state.isIncludedInCycle else { return nil }
        return .bottomOfPrioritized(waitingBand(for: session.state))
    }

    private func reconcilePrioritizedPlacement(
        sessionID: String,
        wasPrioritized: Bool,
        now: Date,
        allowsAnimation: Bool
    ) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }),
              sessions[index].isPrioritized != wasPrioritized,
              queueOrderMode.supportsPrioritizedSessions,
              sessions[index].state.isIncludedInCycle else { return }
        let position = QueuePosition.bottomOfPrioritized(waitingBand(for: sessions[index].state))
        if sessions[index].isPrioritized {
            sessions[index].lastBecameIdle = now
        } else if targetIndex(for: position, in: sessions, excluding: index) <= index {
            return
        }
        guard allowsAnimation, !sessions[index].isHidden else {
            moveSession(at: index, to: position)
            return
        }
        withAnimation(.easeInOut(duration: SectionAnimationTiming.upMoveDuration)) {
            moveSession(at: index, to: position)
        }
    }

    private func closeOpenBusyStretch(
        at index: Int,
        through end: Date,
        creditedOn date: Date,
        restartAt: Date? = nil
    ) {
        defer { sessions[index].lastBecameWorking = restartAt }
        guard let start = sessions[index].lastBecameWorking else { return }
        let elapsed = end.timeIntervalSince(start)
        guard elapsed > 0 else { return }
        sessions[index].busyTimeToday += elapsed
        dailyStats.addBusyTime(elapsed, on: date)
    }

    @MainActor
    private func applyStateChange(
        sessionID: String,
        from oldState: SessionState,
        to newState: SessionState,
        now: Date = Date(),
        allowsAutomation: Bool = true,
        allowsAnimation: Bool = true
    ) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }

        logDebug(.session, "\(sessions[index].displayName): \(oldState.rawValue) → \(newState.rawValue)")

        // Must precede the state change so effectiveSection keeps the row in its old section.
        let wasCyclable = sessions[index].isCycleEligible
        let isHidden = sessions[index].isHidden
        if oldState != newState { sessions[index].automationToken = UUID() }
        if !isHidden, allowsAnimation {
            animationController.animateTransition(
                sessionID: sessions[index].id,
                from: oldState,
                to: newState
            )
        }

        let fromSection = SectionType(from: oldState)
        let toSection = SectionType(from: newState)
        let isUpMove = toSection.rawValue < fromSection.rawValue

        if isUpMove, !isHidden, allowsAnimation {
            withAnimation(.easeInOut(duration: SectionAnimationTiming.upMoveDuration)) {
                sessions[index].state = newState
                handleStateTransition(at: index, from: oldState, to: newState, now: now)
            }
        } else {
            sessions[index].state = newState
            handleStateTransition(at: index, from: oldState, to: newState, now: now)
        }

        let isCyclable = sessions.first(where: { $0.id == sessionID })?.isCycleEligible == true
        if isCyclable || newState == .backburner, lastActiveSessionID == sessionID {
            lastActiveSessionID = nil
        }
        guard allowsAutomation, !isHidden else { return }

        // Handle auto-advance when a session goes busy (not backburner — that's a deliberate user action
        // handled by HotkeyManager.handleBackburner directly)
        if wasCyclable, !isCyclable, newState != .backburner {
            // Only act if the user is still focused on this session.
            // If they already cycled away, the hook arrived late — don't yank them.
            // Re-find the session after handleStateTransition may have reordered the array.
            let isStillFocused: Bool = if let fid = focusedSessionID,
                                          let session = sessions.first(where: { $0.id == sessionID }) {
                session.id == fid
                    || session.terminalSessionID == fid
                    || session.terminalSessionID.hasSuffix(":\(fid)")
            } else {
                false
            }

            if isStillFocused {
                let autoAdvance = UserDefaults.standard.bool(forKey: AppStorageKeys.autoAdvanceOnBusy)
                if autoAdvance {
                    logDebug(.session, "Auto-advance triggered for \(sessionID)")
                    if let request = makeAutomaticActivation(.advance, sessionID: sessionID) {
                        NotificationCenter.default.post(
                            name: .shouldAutoAdvance, object: nil, userInfo: ["request": request]
                        )
                    }
                } else {
                    logDebug(.session, "Anchored lastActiveSessionID to \(sessionID)")
                    lastActiveSessionID = sessionID
                }
            }
        }

        if !wasCyclable, isCyclable {
            let autoRestart = UserDefaults.standard.bool(forKey: AppStorageKeys.autoRestartOnIdle)
            if autoRestart {
                let cyclableCount = cyclableSessions.count
                if cyclableCount == 1, let request = makeAutomaticActivation(.restart, sessionID: sessionID) {
                    logDebug(.session, "Auto-restart triggered for \(sessionID)")
                    NotificationCenter.default.post(
                        name: .shouldAutoRestart,
                        object: nil,
                        userInfo: ["sessionID": sessionID, "request": request]
                    )
                }
            }
        }
    }

    /// Detects local-midnight rollover (called from the monitor view's periodic
    /// tick). On a new day: splits each still-working session's in-progress
    /// stretch at midnight (the pre-midnight portion is committed to the
    /// previous day) and resets every session's `busyTimeToday`.
    func handleDayRolloverIfNeeded(now: Date) {
        let newDay = Calendar.current.startOfDay(for: now)
        guard newDay > lastSeenDay else { return }

        for index in sessions.indices {
            let isBusy = sessions[index].state == .working || sessions[index].state == .compacting
            if isBusy,
               let lastBecameWorking = sessions[index].lastBecameWorking,
               lastBecameWorking < newDay {
                closeOpenBusyStretch(
                    at: index,
                    through: newDay,
                    creditedOn: lastSeenDay,
                    restartAt: newDay
                )
            }
            sessions[index].busyTimeToday = 0
        }

        lastSeenDay = newDay
    }

    /// Best-effort commit of in-progress busy time, e.g. on app termination.
    /// For each still-working session, commits the elapsed turn and clears the
    /// working clock so it can't be double-counted.
    func commitInProgressBusyTime(now: Date = Date()) {
        for index in sessions.indices {
            let isBusy = sessions[index].state == .working || sessions[index].state == .compacting
            guard isBusy else { continue }
            closeOpenBusyStretch(at: index, through: now, creditedOn: now)
        }
    }

    private func targetIndex(for position: QueuePosition, in sessions: [Session], excluding index: Int? = nil) -> Int {
        switch position {
        case .topOfIdle:
            0
        case .topOfIdleBelowPermission, .bottomOfPermission:
            sessions.indices.last(where: { $0 != index && sessions[$0].state == .permission })
                .map { $0 + 1 } ?? 0
        case .bottomOfIdle:
            sessions.indices.last(where: { $0 != index && sessions[$0].state.isIncludedInCycle })
                .map { $0 + 1 } ?? 0
        case .bottomOfBusy:
            sessions.indices.last(where: {
                $0 != index && (sessions[$0].state == .working || sessions[$0].state == .compacting)
            }).map { $0 + 1 } ?? targetIndex(for: .bottomOfIdle, in: sessions, excluding: index)
        case .bottomOfBackburner:
            sessions.count
        case let .bottomOfPrioritized(band):
            indexBelowPrioritized(in: band, sessions: sessions, excluding: index)
        case let .bottomOfEligibleWaiting(band):
            sessions.indices.last(where: {
                sessions[$0].isCycleEligible && band.contains(sessions[$0].state)
            }).map { $0 + 1 } ?? sessions.count
        }
    }

    private func indexBelowPrioritized(in band: WaitingBand, sessions: [Session], excluding index: Int?) -> Int {
        if let firstPlain = sessions.indices.first(where: {
            $0 != index && band.contains(sessions[$0].state) && !sessions[$0].isPrioritized
        }) {
            return firstPlain
        }
        return targetIndex(
            for: band == .permission ? .bottomOfPermission : .bottomOfIdle,
            in: sessions,
            excluding: index
        )
    }

    func reorderForMode(_ mode: QueueOrderMode) {
        guard mode.reordersQueue else {
            sessions.sort { $0.startedAt < $1.startedAt }
            return
        }

        let idle = sessions.filter { $0.state == .idle || $0.state == .permission }
        let working = sessions.filter { $0.state == .working || $0.state == .compacting }
        let backburner = sessions.filter { $0.state == .backburner }

        let sortedIdle = idle.sorted {
            if prioritizePermissionSessions, $0.state != $1.state {
                return $0.state == .permission
            }
            if mode.supportsPrioritizedSessions, $0.isPrioritized != $1.isPrioritized {
                return $0.isPrioritized
            }
            return switch mode {
            case .fair:
                ($0.lastBecameIdle ?? .distantPast) < ($1.lastBecameIdle ?? .distantPast)
            case .prio:
                ($0.lastBecameIdle ?? .distantPast) > ($1.lastBecameIdle ?? .distantPast)
            case .static, .grouped:
                $0.startedAt < $1.startedAt
            }
        }

        sessions = sortedIdle + working + backburner
    }

    func reorderForPermissionPriority(_ enabled: Bool, mode: QueueOrderMode) {
        guard mode.supportsPermissionPriority else { return }
        guard enabled else {
            reorderForMode(mode)
            return
        }

        let permission = sessions.filter { $0.state == .permission }
        let idle = sessions.filter { $0.state == .idle }
        let working = sessions.filter { $0.state == .working || $0.state == .compacting }
        let backburner = sessions.filter { $0.state == .backburner }
        sessions = permission + idle + working + backburner
    }

    private func positionForNewSession(_ state: SessionState) -> QueuePosition {
        switch state {
        case .permission:
            queueOrderMode == .prio ? .topOfIdle : (separatesPermissionBand ? .bottomOfPermission : .bottomOfIdle)
        case .idle:
            queueOrderMode == .prio ? (separatesPermissionBand ? .topOfIdleBelowPermission : .topOfIdle) : .bottomOfIdle
        case .working, .compacting:
            .bottomOfBusy
        case .backburner:
            .bottomOfBackburner
        }
    }

    private func reorderNewSessionIfNeeded(sessionID: String) {
        guard queueOrderMode.reordersQueue,
              let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let position = prioritizedPosition(for: sessions[index]) ?? positionForNewSession(sessions[index].state)
        moveSession(at: index, to: position)
    }

    var cyclableSessions: [Session] {
        sessions.filter(\.isCycleEligible)
    }

    private var isFocusedSessionHidden: Bool {
        sessions.contains { $0.isHidden && isFocused($0) }
    }

    private func isFocused(_ session: Session) -> Bool {
        guard let focusedSessionID else { return false }
        return session.id == focusedSessionID || session.terminalSessionID == focusedSessionID
    }

    var focusedCommandSession: Session? {
        guard isTerminalAppActive, let focusedSessionID, !isFocusedSessionHidden else { return nil }
        let matches = sessions.filter {
            $0.id == focusedSessionID || $0.terminalSessionID == focusedSessionID
                || $0.terminalSessionID.hasSuffix(":\(focusedSessionID)")
        }
        return matches.first(where: \.isCycleEligible) ?? matches.first
    }

    var currentSession: Session? {
        // Auto-advance off: keep a just-busied session current so the highlight doesn't jump.
        let autoAdvance = UserDefaults.standard.bool(forKey: AppStorageKeys.autoAdvanceOnBusy)
        if !autoAdvance, let lastID = lastActiveSessionID,
           let session = sessions.first(where: { $0.id == lastID }),
           !session.isHidden, !session.isCycleEligible {
            return session
        }

        return currentCyclableSession
    }

    var currentCyclableSession: Session? {
        let cyclable = cyclableSessions
        guard !cyclable.isEmpty else { return nil }

        if let focusedID = focusedSessionID,
           let session = cyclable.first(where: {
               $0.id == focusedID || $0.terminalSessionID == focusedID
                   || $0.terminalSessionID.hasSuffix(":\(focusedID)")
           }) {
            return session
        }

        let safeIndex = cyclingState.currentIndex % cyclable.count
        return cyclable[safeIndex]
    }

    /// Whether the single cyclable session is the one the cycle's focus signal
    /// points at — cycling then wraps back to the same session rather than
    /// arriving at it for the first time.
    var isFocusedOnOnlyCyclableSession: Bool {
        guard cyclableSessions.count == 1, let onlySession = cyclableSessions.first,
              let activeID = lastActiveSessionID ?? focusedSessionID else {
            return false
        }
        return onlySession.id == activeID
            || onlySession.terminalSessionID == activeID
            || onlySession.terminalSessionID.hasSuffix(":\(activeID)")
    }

    @MainActor
    @discardableResult
    func beginActivation(targetSessionID: String, trigger: ActivationTrigger = .hotkey) -> ActivationToken {
        let token = ActivationToken(trigger: trigger)
        activationTarget = targetSessionID
        activationToken = token
        activationFocusContextToken = automationContextToken
        return token
    }

    /// Called after activation completes (success or failure) to resume normal focus tracking.
    @MainActor
    func endActivation() {
        activationTarget = nil
        activationToken = nil
        activationFocusContextToken = nil
    }

    @MainActor
    func endActivation(_ token: ActivationToken) {
        guard activationToken == token else { return }
        endActivation()
    }

    private func matchesTrackedSession(_ terminalSessionID: String) -> Bool {
        sessions.contains(where: {
            $0.id == terminalSessionID
                || $0.terminalSessionID == terminalSessionID
        })
    }

    /// Observe app activation to track whether a terminal app is frontmost.
    @MainActor
    func startAppFocusObserver() {
        if let existing = appFocusObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(existing)
        }

        let terminalBundleIDs = Set(TerminalType.allCases.map(\.bundleIdentifier))

        appFocusObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier
            else { return }
            let isTerminal = terminalBundleIDs.contains(bundleID)
            MainActor.assumeIsolated {
                guard let self else { return }
                logDebug(.session, "App focus: \(bundleID) activated, isTerminal=\(isTerminal)")
                self.isTerminalAppActive = isTerminal
                if isTerminal {
                    self.reconcileFocusForTerminal(bundleID: bundleID)
                }
            }
        }

        if let frontmost = NSWorkspace.shared.frontmostApplication,
           let bundleID = frontmost.bundleIdentifier {
            isTerminalAppActive = terminalBundleIDs.contains(bundleID)
            if isTerminalAppActive {
                reconcileFocusForTerminal(bundleID: bundleID)
            }
        }
    }

    /// When a terminal app is activated, ensure focusedSessionID points to a session
    /// in that terminal. Kitty uses fire-and-forget focus events (curl from a watcher script)
    /// with no persistent connection or retry, so events can be lost. This reconciles state
    /// on every app activation so a single missed event can't permanently break highlighting.
    @MainActor
    private func reconcileFocusForTerminal(bundleID: String) {
        guard let terminalType = TerminalType.allCases.first(where: { $0.bundleIdentifier == bundleID })
        else { return }

        guard terminalType == .kitty else { return }

        let kittySessions = sessions.filter { $0.terminalType == terminalType }
        logDebug(
            .kitty,
            "Reconcile: focusedSessionID=\(focusedSessionID ?? "nil"), "
                + "kittySessions=\(kittySessions.map(\.terminalSessionID)), "
                + "isSessionFocused=\(isSessionFocused)"
        )

        if let focusedID = focusedSessionID,
           kittySessions.contains(where: { $0.id == focusedID || $0.terminalSessionID == focusedID }) {
            logDebug(.kitty, "Reconcile: already focused on kitty session, no change needed")
            return
        }

        if let session = kittySessions.first {
            logDebug(.kitty, "Reconcile: setting focus to \(session.terminalSessionID)")
            updateFocusedSession(terminalSessionID: session.terminalSessionID)
        } else {
            logDebug(.kitty, "Reconcile: no kitty sessions to reconcile")
        }
    }

    @MainActor
    func updateFocusedSession(terminalSessionID: String?, focusTerminalType: TerminalType? = nil) {
        // Remember the live local handle so remote tmux sessions can be bound to the pane
        // hosting them later (see resolveLiveHostPaneBinding). Capture only genuine live
        // focus events tagged with their source terminal (iTerm2 daemon / kitty watcher);
        // internal focus-reconciliation calls pass a nil type and must not feed the
        // binding, since they carry stored — possibly stale — ids. Empty ids are ignored,
        // and a nil event (focus cleared) leaves the last known handle in place. Live events
        // also let a focused hidden session be listed (see revealedHiddenSessionID).
        if let type = focusTerminalType, let newID = terminalSessionID, !newID.isEmpty {
            lastFocusedLocalPaneByTerminal[type] = newID
        }

        // Normalize: resolve bare UUIDs to the full terminalSessionID, and a remote tmux
        // session's stale id via its learned liveHostPaneID to the session's composite id,
        // so downstream matching can use exact equality instead of hasSuffix.
        let resolved: String? = if let newID = terminalSessionID {
            if sessions.contains(where: { $0.id == newID || $0.terminalSessionID == newID }) {
                newID
            } else if let session = sessions.first(where: { $0.liveHostPaneID == newID }) {
                session.id
            } else if !newID.isEmpty,
                      let session = sessions.first(where: { $0.terminalSessionID.hasSuffix(":\(newID)") }) {
                session.terminalSessionID
            } else {
                newID
            }
        } else {
            nil
        }

        let matchesActivationTarget = sessions.contains {
            $0.id == activationTarget && (resolved == $0.id || resolved == $0.terminalSessionID)
        }
        let preservesFocusCommit = matchesActivationTarget && activationToken != nil
            && activationFocusContextToken == automationContextToken
        if resolved != focusedSessionID { automationContextToken = UUID() }

        // During session activation, ignore focus events that don't match the target.
        // This prevents intermediate events (e.g., iTerm2 briefly focusing the wrong tab
        // as the app comes to foreground) from causing UI flicker.
        if let target = activationTarget, let newID = resolved {
            if matchesActivationTarget {
                // Focus arrived at our target — accept it while retaining the guard
                // until the terminal operation completes.
            } else {
                logDebug(.hotkey, "Suppressed intermediate focus event for \(newID) during activation of \(target)")
                return
            }
        }

        let foregroundTerminal = focusTerminalType.flatMap { type in
            frontmostTerminalTypeProvider() == type ? type : nil
        }
        let keepsCycleFocus = focusTerminalType != nil && foregroundTerminal == nil && isFocusFromCycle
        let fromCycle = activationToken.map { $0.trigger == .cycleHotkey } ?? keepsCycleFocus
        setFocusedSession(resolved, fromCycle: fromCycle)
        if let focusTerminalType {
            liveFocus = LiveFocus(generation: focusGeneration, terminalType: focusTerminalType)
        }
        clearUnfocusedHiddenAnchor()
        if preservesFocusCommit { activationFocusContextToken = automationContextToken }

        if let newID = resolved {
            logDebug(.session, "Focus updated to \(newID) → isSessionFocused=\(isSessionFocused)")
            cyclingState = cyclingEngine.syncStateToFocus(
                sessions: sessions,
                focusedSessionID: resolved,
                state: cyclingState
            )
        } else {
            logDebug(.session, "Focus cleared → isSessionFocused=\(isSessionFocused)")
        }

        updateMonitorRevealFromFocus(foregroundTerminal: foregroundTerminal)
    }

    private func updateMonitorRevealFromFocus(foregroundTerminal: TerminalType?) {
        guard activationTarget == nil else { return }
        if let foregroundTerminal {
            monitorReveal = focusedTrackedSession(in: foregroundTerminal).flatMap {
                makeMonitorReveal(for: $0, source: .terminalFocus)
            }
        } else if let reveal = monitorReveal, reveal.source == .terminalFocus, session(for: reveal) == nil {
            monitorReveal = nil
        }
    }

    private func mergeSessionMetadata(
        at index: Int,
        tmuxSessionName: String?,
        gitBranch: String?,
        gitRepoName: String?,
        transcriptPath: String?,
        remoteHost: String?
    ) {
        if let tmuxSessionName, !tmuxSessionName.isEmpty {
            sessions[index].tmuxSessionName = tmuxSessionName
        }
        if let gitBranch, !gitBranch.isEmpty {
            sessions[index].gitBranch = gitBranch
        }
        if let gitRepoName, !gitRepoName.isEmpty {
            sessions[index].gitRepoName = gitRepoName
        }
        if let transcriptPath, !transcriptPath.isEmpty {
            sessions[index].transcriptPath = transcriptPath
        }
        if let remoteHost, !remoteHost.isEmpty {
            sessions[index].remoteHost = remoteHost
        }
    }

    /// A prompt submit fires in the pane the user is typing in, so it always (re)binds;
    /// other events only bootstrap an unbound session so they can't clobber a good binding.
    static func resolveLiveHostPaneBinding(
        current: String?,
        lastFocusedPaneUUID: String?,
        isHostTerminalFrontmost: Bool,
        event: String?,
        needsBinding: Bool
    ) -> String? {
        guard needsBinding, isHostTerminalFrontmost, let uuid = lastFocusedPaneUUID else {
            return current
        }
        if HookEventMapper.isPromptSubmit(event) {
            return uuid
        }
        return current ?? uuid
    }

    /// Re-evaluates and applies the live host-pane binding for the session at `index`.
    /// Binds against the last focused handle from the session's own terminal, and only
    /// while that terminal is frontmost — so a remote tmux session is pinned to the pane
    /// the user is actually looking at.
    @MainActor
    private func applyLiveHostPaneBinding(at index: Int, event: String?) {
        let session = sessions[index]
        let needsBinding = (session.remoteHost?.isEmpty == false) && (session.tmuxPane != nil)
        let newBinding = Self.resolveLiveHostPaneBinding(
            current: session.liveHostPaneID,
            lastFocusedPaneUUID: lastFocusedLocalPaneByTerminal[session.terminalType],
            isHostTerminalFrontmost: frontmostTerminalTypeProvider() == session.terminalType,
            event: event,
            needsBinding: needsBinding
        )
        if newBinding != session.liveHostPaneID {
            sessions[index].liveHostPaneID = newBinding
        }
    }

    private func refreshBindingsRevealingHidden(at index: Int, event: String?, bindingID: String?) {
        applyLiveHostPaneBinding(at: index, event: event)
        guard let bindingID else { return }
        hiddenBindings.reveal(bindingID)
        sessions[index].hooklinesinkerBindingIDs.insert(bindingID)
    }

    private func updateAgentSessionIdentity(
        at index: Int,
        incoming: AgentSessionIdentity,
        event: String?,
        source: StatusSource
    ) -> SessionIdentityTransition {
        let current = sessions[index].agentSessionIdentity
        let transientNote = sessions[index].note
        let transientName = sessions[index].customName
        let transition = SessionIdentityTransition.resolve(
            current: current, incoming: incoming, event: event, source: source
        )
        switch transition {
        case .unchanged, .rejected:
            return transition
        case .filledMissing:
            invalidateDeferredWork(at: index)
            sessions[index].replaceAgentSessionIdentity(with: incoming)
            sessions[index].disposition = sessions[index].transientDispositionOverrides
                .applying(to: dispositionStore.disposition(for: incoming))
            clearUnfocusedHiddenAnchor()
            if let transientNote {
                let normalized = noteStore.setNote(transientNote, for: incoming)
                for matchingIndex in sessions.indices where sessions[matchingIndex].noteKey == incoming {
                    sessions[matchingIndex].note = normalized
                }
            } else {
                sessions[index].note = noteStore.note(for: incoming)
            }
            if let transientName {
                let normalizedName = nameStore.setName(transientName, for: incoming)
                for matchingIndex in sessions.indices where sessions[matchingIndex].noteKey == incoming {
                    sessions[matchingIndex].customName = normalizedName
                }
            } else {
                sessions[index].customName = nameStore.name(for: incoming)
            }
        case .replaced:
            let sessionID = sessions[index].id
            if lastActiveSessionID == sessionID { lastActiveSessionID = nil }
            invalidateDeferredWork(at: index)
            if activationTarget == sessionID { endActivation() }
            sessions[index].replaceAgentSessionIdentity(with: incoming)
            sessions[index].note = noteStore.note(for: incoming)
            sessions[index].customName = nameStore.name(for: incoming)
            sessions[index].disposition = dispositionStore.disposition(for: incoming)
            sessions[index].gitBranch = nil
            sessions[index].gitRepoName = nil
            sessions[index].transcriptPath = nil
            sessions[index].details = SessionDetails()
            sessions[index].bindingTurnObservations = [:]
            sessions[index].turnCount = 0
        }
        sessions[index].transientDispositionOverrides = TransientDispositionOverrides()
        return transition
    }

    func setSessionHidden(sessionID: String, isHidden: Bool) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        var disposition = sessions[index].disposition
        disposition.isHidden = isHidden
        if !sessions[index].agentSessionIdentity.isPersistent {
            sessions[index].transientDispositionOverrides.isHidden = isHidden
        }
        synchronizeDisposition(disposition, sessionID: sessionID)
    }

    func toggleSessionHidden(sessionID: String) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        setSessionHidden(sessionID: sessionID, isHidden: !session.isHidden)
    }

    func setSessionPrioritized(sessionID: String, isPrioritized: Bool) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        var disposition = sessions[index].disposition
        disposition.isPrioritized = isPrioritized
        if !sessions[index].agentSessionIdentity.isPersistent {
            sessions[index].transientDispositionOverrides.isPrioritized = isPrioritized
        }
        synchronizeDisposition(disposition, sessionID: sessionID)
    }

    func toggleSessionPrioritized(sessionID: String) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        setSessionPrioritized(sessionID: sessionID, isPrioritized: !session.isPrioritized)
    }

    private func synchronizeDisposition(
        _ disposition: SessionDisposition,
        sessionID: String,
        wakeState: SessionState? = nil,
        now: Date = Date(),
        allowsAutomation: Bool = true,
        allowsAnimation: Bool = true
    ) {
        guard let target = sessions.first(where: { $0.id == sessionID }) else { return }
        let identity = target.agentSessionIdentity
        dispositionStore.setDisposition(disposition, for: identity)
        let matchingIDs = [sessionID] + sessions.filter {
            $0.id != sessionID && identity.isPersistent && $0.agentSessionIdentity == identity
        }.map(\.id)
        for id in matchingIDs {
            guard let index = sessions.firstIndex(where: { $0.id == id }) else { continue }
            if disposition.isHidden, !sessions[index].isHidden {
                invalidateDeferredWork(at: index)
                if lastActiveSessionID == id { lastActiveSessionID = nil }
                if isFocused(sessions[index]) { suppressReveal(of: id) }
            }
            let wasPrioritized = sessions[index].isPrioritized
            sessions[index].disposition = disposition
            let oldState = sessions[index].state
            let newState: SessionState = if disposition.backburner != nil {
                .backburner
            } else if oldState == .backburner, let wakeState {
                wakeState
            } else {
                oldState
            }
            if oldState != newState {
                applyStateChange(sessionID: id, from: oldState, to: newState, now: now,
                                 allowsAutomation: allowsAutomation && id == sessionID,
                                 allowsAnimation: allowsAnimation)
            }
            reconcilePrioritizedPlacement(sessionID: id, wasPrioritized: wasPrioritized, now: now,
                                          allowsAnimation: allowsAnimation)
        }
    }

    private func applyIncomingState(
        sessionID: String,
        state: SessionState,
        event: String?,
        source: StatusSource,
        detailsChange: DetailsChange?,
        bindingID: String?,
        allowsAnimation: Bool
    ) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        var disposition = sessions[index].disposition
        let evidence: SessionDetails = if case let .replace(details)? = detailsChange {
            details
        } else {
            SessionDetails()
        }
        if let backburner = disposition.backburner,
           backburner.shouldWake(agent: sessions[index].agent, state: state, event: event,
                                 source: source, details: evidence, bindingID: bindingID) {
            disposition.backburner = nil
            if !sessions[index].agentSessionIdentity.isPersistent {
                sessions[index].transientDispositionOverrides.backburner = .set(nil)
            }
        }
        synchronizeDisposition(disposition, sessionID: sessionID, wakeState: state, allowsAutomation: source == .live,
                               allowsAnimation: allowsAnimation)
        guard disposition.backburner == nil,
              let session = sessions.first(where: { $0.id == sessionID }), session.state != state else { return }
        applyStateChange(sessionID: sessionID, from: session.state, to: state, allowsAutomation: source == .live,
                         allowsAnimation: allowsAnimation)
    }

    private func hydrateStoredConversationFields(for session: inout Session) {
        guard let key = session.noteKey else { return }
        session.note = noteStore.note(for: key)
        session.customName = nameStore.name(for: key)
    }

    private func hydrateDisposition(
        for session: inout Session,
        event: String?,
        source: StatusSource,
        bindingID: String?,
        now: Date
    ) {
        session.disposition = dispositionStore.disposition(for: session.agentSessionIdentity)
        if session.state == .backburner, session.disposition.backburner == nil {
            session.disposition.backburner = BackburnerDisposition(
                wasAwaitingUser: false, backburneredAt: now,
                turnsByBinding: session.bindingTurnObservations.compactMapValues(\.turns)
            )
        }
        if let backburner = session.disposition.backburner,
           backburner.shouldWake(agent: session.agent, state: session.state, event: event,
                                 source: source, details: session.details, bindingID: bindingID) {
            session.disposition.backburner = nil
        }
        if session.disposition.backburner != nil { session.state = .backburner }
    }

    private func backburnerDisposition(for session: Session, now: Date) -> BackburnerDisposition {
        let identity = session.agentSessionIdentity
        let matching = sessions.filter {
            $0.id == session.id || (identity.isPersistent && $0.agentSessionIdentity == identity)
        }
        var observations: [String: BindingTurnObservation] = [:]
        for row in matching {
            observations.merge(row.bindingTurnObservations) { $0.merging($1) }
        }
        return BackburnerDisposition(
            wasAwaitingUser: session.state.isIncludedInCycle, backburneredAt: now,
            turnsByBinding: observations.compactMapValues(\.turns)
        )
    }

    @MainActor
    @discardableResult
    func addOrUpdateSession(
        agentSessionID: String,
        terminalSessionID: String,
        tmuxPane: String? = nil,
        tmuxSessionName: String? = nil,
        terminalType: TerminalType = .iterm2,
        agent: String = "claude-code",
        projectPath: String,
        state: SessionState,
        event: String? = nil,
        gitBranch: String? = nil,
        gitRepoName: String? = nil,
        transcriptPath: String? = nil,
        remoteHost: String? = nil,
        bindingID: String? = nil,
        source: StatusSource = .live,
        detailsChange: DetailsChange? = nil
    ) -> Bool {
        let compositeID = tmuxPane.map { "\(terminalSessionID):\($0)" } ?? terminalSessionID

        if let index = sessions.firstIndex(where: { $0.id == compositeID }) {
            let oldState = sessions[index].state
            let wasPrioritized = sessions[index].isPrioritized

            let incomingIdentity = AgentSessionIdentity(agent: agent, agentSessionID: agentSessionID)
            let transition = updateAgentSessionIdentity(
                at: index,
                incoming: incomingIdentity,
                event: event,
                source: source
            )
            guard transition != .rejected else { return false }
            let isReplacement = if case .replaced = transition { true } else { false }
            if isReplacement { sessions[index].projectPath = projectPath }
            sessions[index].hookUpdateToken = UUID()

            // Backburnered remote sessions still need a live pane for activation.
            refreshBindingsRevealingHidden(at: index, event: event, bindingID: bindingID)
            sessions[index].details = detailsChange?.applied(to: sessions[index].details) ?? sessions[index].details
            sessions[index].recordBindingTurns(bindingID: bindingID, detailsChange: detailsChange)

            mergeSessionMetadata(
                at: index,
                tmuxSessionName: tmuxSessionName,
                gitBranch: gitBranch,
                gitRepoName: gitRepoName,
                transcriptPath: transcriptPath,
                remoteHost: remoteHost
            )

            applyIncomingState(sessionID: compositeID, state: state, event: event, source: source,
                               detailsChange: detailsChange, bindingID: bindingID, allowsAnimation: !isReplacement)
            reconcilePrioritizedPlacement(sessionID: compositeID, wasPrioritized: wasPrioritized, now: Date(),
                                          allowsAnimation: !isReplacement)
            let turnOrigin: SessionState? = isReplacement ? nil : oldState
            if source == .live, let updatedIndex = sessions.firstIndex(where: { $0.id == compositeID }),
               Self.isNewTurn(old: turnOrigin, new: sessions[updatedIndex].state, event: event) {
                sessions[updatedIndex].turnCount += 1
            }
            return true
        } else {
            let now = Date()
            var session = Session(
                agentSessionID: agentSessionID,
                terminalSessionID: terminalSessionID,
                tmuxPane: tmuxPane,
                terminalType: terminalType,
                agent: agent,
                projectPath: projectPath,
                terminalTabName: nil,
                terminalWindowName: nil,
                customName: nil,
                state: state,
                startedAt: now
            )
            session.tmuxSessionName = tmuxSessionName?.isEmpty == true ? nil : tmuxSessionName
            session.gitBranch = gitBranch?.isEmpty == true ? nil : gitBranch
            session.gitRepoName = gitRepoName?.isEmpty == true ? nil : gitRepoName
            session.transcriptPath = transcriptPath?.isEmpty == true ? nil : transcriptPath
            hydrateStoredConversationFields(for: &session)
            session.details = detailsChange?.applied(to: session.details) ?? session.details
            session.recordBindingTurns(bindingID: bindingID, detailsChange: detailsChange)
            hydrateDisposition(for: &session, event: event, source: source, bindingID: bindingID, now: now)
            // Initialize the state-entry timestamp so the first observed state
            // has a sensible reference (no transition fires for new sessions).
            // For idle/permission this also seeds the Fair/Prio queue sort key
            // (`lastBecameIdle`) — see `reorderForMode`.
            switch session.state {
            case .working, .compacting:
                session.lastBecameWorking = now
            case .idle, .permission:
                session.lastBecameIdle = now
            case .backburner:
                break
            }
            session.remoteHost = remoteHost?.isEmpty == true ? nil : remoteHost
            session.turnCount = source == .live && Self.isNewTurn(old: nil, new: session.state, event: event) ? 1 : 0
            sessions.append(session)
            refreshBindingsRevealingHidden(at: sessions.count - 1, event: event, bindingID: bindingID)
            // Reconcile against the stored (now-bound) element, not the local copy, so a
            // focus event that arrived before this remote session existed can resolve.
            reconcileFocus(forNewSession: sessions[sessions.count - 1])
            synchronizeDisposition(session.disposition, sessionID: session.id, wakeState: state,
                                   allowsAutomation: source == .live)

            // Highlight immediately without waiting for the next app switch
            focusNewKittySessionIfFrontmost(session)

            logInfo(.session, "New session added: \(session.displayName)")
            reorderNewSessionIfNeeded(sessionID: session.id)
            return true
        }
    }

    private func focusNewKittySessionIfFrontmost(_ session: Session) {
        guard session.terminalType == .kitty,
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == TerminalType.kitty.bundleIdentifier
        else { return }
        logDebug(
            .kitty,
            "New kitty session \(session.terminalSessionID) created while kitty is frontmost, setting focus"
        )
        updateFocusedSession(terminalSessionID: session.terminalSessionID)
    }

    /// Reconciles focus state for a session that was just appended. Focus events can
    /// arrive before the session exists, leaving a bare UUID stored — re-point it at
    /// the session's id, then re-sync the cycling cursor to that focus.
    @MainActor
    private func reconcileFocus(forNewSession session: Session) {
        let liveTerminalType = liveFocus?.generation == focusGeneration ? liveFocus?.terminalType : nil
        defer {
            if let liveTerminalType {
                liveFocus = LiveFocus(generation: focusGeneration, terminalType: liveTerminalType)
            }
        }
        // A remote tmux session's live pane UUID matches neither terminalSessionID nor a
        // suffix of it, so resolve it through the learned liveHostPaneID first.
        if let focusedID = focusedSessionID, focusedID == session.liveHostPaneID {
            setFocusedSession(session.id, fromCycle: isFocusFromCycle)
        } else if let focusedID = focusedSessionID,
                  focusedID != session.terminalSessionID,
                  session.terminalSessionID.hasSuffix(":\(focusedID)") {
            setFocusedSession(session.terminalSessionID, fromCycle: isFocusFromCycle)
        }

        if let focusedID = focusedSessionID,
           session.terminalSessionID == focusedID || session.id == focusedID
           || session.terminalSessionID.hasSuffix(":\(focusedID)") {
            cyclingState = cyclingEngine.syncStateToFocus(
                sessions: sessions,
                focusedSessionID: focusedID,
                state: cyclingState
            )
        }
    }

    @MainActor
    func updateSessionState(
        terminalSessionID: String, state: SessionState, now: Date = Date(), allowsAutomation: Bool = true
    ) {
        guard let index = sessions.firstIndex(where: { $0.id == terminalSessionID }) else { return }
        let oldState = sessions[index].state
        if state == .backburner || oldState == .backburner || state == .idle {
            var disposition = sessions[index].disposition
            if state == .backburner {
                disposition.backburner = disposition.backburner ?? backburnerDisposition(for: sessions[index], now: now)
            } else {
                disposition.backburner = nil
            }
            if !sessions[index].agentSessionIdentity.isPersistent {
                sessions[index].transientDispositionOverrides.backburner = .set(disposition.backburner)
            }
            synchronizeDisposition(
                disposition, sessionID: terminalSessionID, wakeState: state, now: now,
                allowsAutomation: allowsAutomation
            )
        }
        guard let session = sessions.first(where: { $0.id == terminalSessionID }) else { return }
        if session.state != state {
            applyStateChange(
                sessionID: terminalSessionID, from: session.state, to: state, now: now,
                allowsAutomation: allowsAutomation
            )
        }
    }

    func updateSessionTerminalInfo(
        terminalSessionID: String,
        tabName: String?,
        windowName: String? = nil,
        paneIndex: Int,
        paneCount: Int
    ) {
        // Update all sessions sharing this iTerm2 session (multiple tmux panes may share one)
        for index in sessions.indices where sessions[index].terminalSessionID == terminalSessionID {
            sessions[index].terminalTabName = tabName
            sessions[index].terminalWindowName = windowName
            sessions[index].paneIndex = paneIndex
            sessions[index].paneCount = paneCount
        }
    }

    func renameSession(terminalSessionID: String, customName: String?) {
        guard let index = sessions.firstIndex(where: { $0.id == terminalSessionID }) else { return }
        let normalized = SessionNoteStore.normalize(customName)
        sessions[index].customName = normalized
        guard let key = sessions[index].noteKey else { return }
        nameStore.setName(normalized, for: key)
        for matchingIndex in sessions.indices where sessions[matchingIndex].noteKey == key {
            sessions[matchingIndex].customName = normalized
        }
    }

    @discardableResult
    func updateNote(for target: Session, note: String?) -> Bool {
        let normalized = SessionNoteStore.normalize(note)

        if let key = target.noteKey {
            noteStore.setNote(normalized, for: key)
            for index in sessions.indices where sessions[index].noteKey == key {
                sessions[index].note = normalized
            }
            return true
        }

        guard let index = sessions.firstIndex(where: {
            $0.id == target.id && $0.agent == target.agent
        }) else { return false }

        sessions[index].note = normalized
        if let key = sessions[index].noteKey {
            noteStore.setNote(normalized, for: key)
            for matchingIndex in sessions.indices where sessions[matchingIndex].noteKey == key {
                sessions[matchingIndex].note = normalized
            }
        }
        return true
    }

    func removeSessionsByTerminalID(_ terminalSessionID: String, now: Date = Date()) {
        guard !terminalSessionID.isEmpty else { return }
        let matching = sessions.filter {
            Session.matchesTerminalID($0.terminalSessionID, reportedID: terminalSessionID)
        }
        for session in matching {
            removeSession(sessionID: session.id, now: now)
        }
    }

    func removeSession(sessionID: String, now: Date = Date()) {
        let wasActivationTarget = activationTarget == sessionID
        if wasActivationTarget { endActivation() }
        animationController.cancel(sessionID: sessionID)
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            let session = sessions[index]
            let isBusy = session.state == .working || session.state == .compacting
            if isBusy {
                closeOpenBusyStretch(at: index, through: now, creditedOn: now)
            }
            let name = sessions[index].displayName
            Task { @MainActor in
                logInfo(.session, "Session removed: \(name)")
            }
            sessions.remove(at: index)
        }
        if focusedSessionID == sessionID {
            setFocusedSession(cycleOriginToRestore(
                removedSessionID: sessionID,
                wasActivationTarget: wasActivationTarget
            ), fromCycle: isFocusFromCycle)
        }
        if lastActiveSessionID == sessionID {
            lastActiveSessionID = nil
        }
        if lastNotificationTarget?.sessionID == sessionID {
            lastNotificationTarget = nil
        }
    }

    /// Removes the row and hides its bindings from hydration until they report new activity.
    func dismissSession(sessionID: String, now: Date = Date()) {
        if let session = sessions.first(where: { $0.id == sessionID }) {
            hiddenBindings.hide(session.hooklinesinkerBindingIDs, at: now)
            logInfo(
                .session,
                "Session dismissed: \(session.displayName); hiding \(session.hooklinesinkerBindingIDs.count) binding(s) until they report activity"
            )
        }
        removeSession(sessionID: sessionID)
    }

    func isHiddenFromHydration(_ status: HooklinesinkerStatus) -> Bool {
        hiddenBindings.hides(status.bindingId, observedAt: status.observedDate)
    }

    func pruneHiddenBindings(keeping bindingIDs: Set<String>) {
        hiddenBindings.prune(keeping: bindingIDs)
    }

    /// Clears Juggler's rows only; `SessionReset` pairs it with clearing the ledger they hydrate from.
    func clearAllSessions(now: Date = Date()) {
        sessionResetGeneration += 1
        endActivation()
        commitInProgressBusyTime(now: now)
        sessions.forEach { animationController.cancel(sessionID: $0.id) }
        sessions = []
        setFocusedSession(nil)
        liveFocus = nil
        hideSuppression = nil
        monitorReveal = nil
        lastActiveSessionID = nil
        lastNotificationTarget = nil
        lastCycleStep = nil
        lastForwardCycle = nil
        cyclingState = .initial
        hiddenBindings.revealAll()
        logInfo(.session, "Cleared all sessions")
    }

    func completeSessionReset(now: Date = Date()) {
        clearAllSessions(now: now)
        dispositionStore.clear()
    }

    // The activator retries a stale cycle target; it must advance from the cycle's origin, not from no focus.
    private func cycleOriginToRestore(removedSessionID: String, wasActivationTarget: Bool) -> String? {
        guard wasActivationTarget,
              let step = lastCycleStep, step.targetID == removedSessionID,
              let originID = step.originID,
              sessions.contains(where: { $0.id == originID || $0.terminalSessionID == originID })
        else { return nil }
        return originID
    }

    /// Resolve the effective focus ID for cycling, consuming `lastActiveSessionID` as an anchor.
    /// Returns an early-return session if the user should be returned to a previously focused session
    /// (e.g., terminal wasn't frontmost, or focused pane isn't a tracked session).
    private func resolveEffectiveFocus(
        wasTerminalFrontmost: Bool,
        direction: String
    ) -> (effectiveFocusID: String?, earlyReturn: Session?) {
        clearUnfocusedHiddenAnchor()
        let effectiveFocusID = isFocusedSessionHidden ? focusedSessionID : (lastActiveSessionID ?? focusedSessionID)
        if lastActiveSessionID != nil {
            lastActiveSessionID = nil
        }

        let focusedIsTracked = effectiveFocusID.map { matchesTrackedSession($0) } ?? false
        if let focusedID = effectiveFocusID, !wasTerminalFrontmost || !focusedIsTracked {
            let cyclable = cyclableSessions
            if let session = cyclable.first(where: {
                $0.id == focusedID || $0.terminalSessionID == focusedID
            }) {
                logDebug(
                    .hotkey,
                    "cycle\(direction): returning to focused session \(session.id) (terminalFrontmost=\(wasTerminalFrontmost), focusedIsTracked=\(focusedIsTracked))"
                )
                setFocusedSession(session.id, fromCycle: true)
                return (effectiveFocusID, session)
            }
        }
        return (effectiveFocusID, nil)
    }

    private func clearUnfocusedHiddenAnchor() {
        guard let anchor = lastActiveSessionID,
              let session = sessions.first(where: { $0.id == anchor }), session.isHidden,
              !isFocused(session) else { return }
        lastActiveSessionID = nil
    }

    private func suppressReveal(of sessionID: String) {
        var ids = hideSuppression?.generation == focusGeneration ? hideSuppression?.sessionIDs ?? [] : []
        ids.insert(sessionID)
        hideSuppression = HideSuppression(generation: focusGeneration, sessionIDs: ids)
    }

    func cycleForward(wasTerminalFrontmost: Bool = true, now: Date = Date()) -> Session? {
        let (effectiveFocusID, earlyReturn) = resolveEffectiveFocus(
            wasTerminalFrontmost: wasTerminalFrontmost, direction: "Forward"
        )
        if let session = earlyReturn { return session }

        let cyclable = cyclableSessions
        logDebug(
            .hotkey,
            "cycleForward: focused=\(effectiveFocusID ?? "nil") stateIdx=\(cyclingState.currentIndex) cyclable=\(cyclable.map { "\($0.id)(\($0.terminalType.displayName))" })"
        )

        let startsAtHead = queueOrderMode.reordersQueue && sessions.contains {
            ($0.id == effectiveFocusID || $0.terminalSessionID == effectiveFocusID)
                && ($0.state == .working || $0.state == .compacting)
        }
        let result = cyclingEngine.cycleForward(
            sessions: sessions,
            focusedSessionID: startsAtHead ? nil : effectiveFocusID,
            state: cyclingState
        )
        cyclingState = result.newState
        if result.didMove { advanceColorIndex(by: 1) }

        logDebug(
            .hotkey,
            "cycleForward -> target=\(result.targetSession?.id ?? "nil") newIdx=\(result.newState.currentIndex)"
        )

        if let target = result.targetSession {
            setFocusedSession(target.id, fromCycle: true)
            lastCycleStep = (target.id, effectiveFocusID)
            lastForwardCycle = if let effectiveFocusID, effectiveFocusID != target.id {
                (target.id, effectiveFocusID, now)
            } else {
                nil
            }
        } else {
            lastForwardCycle = nil
        }
        return result.targetSession
    }

    @MainActor
    func cycleBackToForwardOrigin(now: Date = Date()) -> Session? {
        guard let step = lastForwardCycle else { return nil }
        defer { lastForwardCycle = nil }
        guard now.timeIntervalSince(step.at) <= Self.cycleBackUndoWindow,
              let focusedID = focusedSessionID,
              sessions.contains(where: {
                  ($0.id == step.targetID || $0.terminalSessionID == step.targetID)
                      && ($0.id == focusedID || $0.terminalSessionID == focusedID)
              }),
              let origin = sessions.first(where: {
                  $0.id == step.originID || $0.terminalSessionID == step.originID
              }),
              !origin.isHidden, origin.state != .backburner else { return nil }
        lastActiveSessionID = nil
        lastCycleStep = (origin.id, focusedID)
        setFocusedSession(origin.id, fromCycle: true)
        cyclingState = cyclingEngine.syncStateToFocus(
            sessions: sessions,
            focusedSessionID: focusedSessionID,
            state: cyclingState
        )
        advanceColorIndex(by: -1)
        return origin
    }

    func cycleBackward(wasTerminalFrontmost: Bool = true) -> Session? {
        lastForwardCycle = nil
        let (effectiveFocusID, earlyReturn) = resolveEffectiveFocus(
            wasTerminalFrontmost: wasTerminalFrontmost, direction: "Backward"
        )
        if let session = earlyReturn { return session }

        let cyclable = cyclableSessions
        logDebug(
            .hotkey,
            "cycleBackward: focused=\(effectiveFocusID ?? "nil") stateIdx=\(cyclingState.currentIndex) cyclable=\(cyclable.map { "\($0.id)(\($0.terminalType.displayName))" })"
        )

        let result = cyclingEngine.cycleBackward(
            sessions: sessions,
            focusedSessionID: effectiveFocusID,
            state: cyclingState
        )
        cyclingState = result.newState
        if result.didMove { advanceColorIndex(by: -1) }

        logDebug(
            .hotkey,
            "cycleBackward -> target=\(result.targetSession?.id ?? "nil") newIdx=\(result.newState.currentIndex)"
        )

        if let target = result.targetSession {
            setFocusedSession(target.id, fromCycle: true)
            lastCycleStep = (target.id, effectiveFocusID)
        }
        return result.targetSession
    }

    func disambiguatedDisplayName(for session: Session, titleMode: SessionTitleMode = .tabTitle) -> String {
        let baseName = session.title(for: titleMode)
        let sessionsWithSameName = listedSessions.filter { $0.title(for: titleMode) == baseName }

        guard sessionsWithSameName.count > 1 else {
            return baseName
        }

        // Sort by paneIndex for stable, deterministic numbering
        let sorted = sessionsWithSameName.sorted { $0.paneIndex < $1.paneIndex }
        if let index = sorted.firstIndex(where: { $0.id == session.id }) {
            return "\(baseName) (\(index + 1))"
        }
        return baseName
    }

    func backburnerSession(terminalSessionID: String, now: Date = Date()) {
        updateSessionState(terminalSessionID: terminalSessionID, state: .backburner, now: now)
    }

    @discardableResult
    @MainActor
    func moveSessionToBackOfQueue(sessionID: String) -> Bool {
        guard queueOrderMode.reordersQueue else { return false }
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return false }
        guard sessions[index].isCycleEligible else { return false }

        let position = QueuePosition.bottomOfEligibleWaiting(waitingBand(for: sessions[index].state))
        withAnimation(.easeInOut(duration: SectionAnimationTiming.upMoveDuration)) {
            moveSession(at: index, to: position)
        }
        return true
    }

    /// Fair/Prio: the head of the queue other than `sessionID`; Static/Grouped: `currentCyclableSession`.
    func nextSession(afterSendingOff sessionID: String) -> Session? {
        guard queueOrderMode.reordersQueue else { return currentCyclableSession }
        let cyclable = cyclableSessions
        return cyclable.first { $0.id != sessionID } ?? cyclable.first
    }

    /// Records the result as focused, since some terminals (WezTerm) send no focus event.
    @MainActor
    func focusNextSession(afterSendingOff sessionID: String) -> Session? {
        guard let next = nextSession(afterSendingOff: sessionID) else { return nil }
        updateFocusedSession(terminalSessionID: next.id)
        return next
    }

    func focusFirstCyclableSession() -> Session? {
        guard let first = cyclableSessions.first else { return nil }
        lastActiveSessionID = nil
        lastCycleStep = nil
        updateFocusedSession(terminalSessionID: first.id)
        syncColorIndex(toSessionID: first.id)
        return first
    }

    /// Advances the cycling colour when the jump leaves `sessionID`; nil when there is nowhere to jump.
    @discardableResult
    @MainActor
    func prepareJump(afterSendingOff sessionID: String) -> Session? {
        guard let next = nextSession(afterSendingOff: sessionID) else { return nil }
        if next.id != sessionID {
            advanceColorIndex(by: 1)
        }
        return next
    }

    /// Returns the session to jump to next, or nil when the move doesn't apply (static/grouped, not cyclable).
    @discardableResult
    @MainActor
    func sendToBackOfQueue(sessionID: String) -> Session? {
        guard moveSessionToBackOfQueue(sessionID: sessionID) else { return nil }
        return prepareJump(afterSendingOff: sessionID)
    }

    func reactivateSession(terminalSessionID: String) {
        updateSessionState(terminalSessionID: terminalSessionID, state: .idle)
    }

    @MainActor
    func reactivateAllBackburnered(allowsAutomation: Bool = true) {
        dispositionStore.clearBackburners()
        let backburneredIDs = sessions.filter { $0.state == .backburner }.map(\.id)
        for id in backburneredIDs {
            updateSessionState(terminalSessionID: id, state: .idle, allowsAutomation: allowsAutomation)
        }
    }
}

extension Notification.Name {
    static let shouldAutoAdvance = Notification.Name("shouldAutoAdvance")
    static let shouldAutoRestart = Notification.Name("shouldAutoRestart")
}
