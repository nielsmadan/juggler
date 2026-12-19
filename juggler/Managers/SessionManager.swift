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
    @ObservationIgnored private var hookObservations: [HookBindingIdentity: HookObservation] = [:]
    @ObservationIgnored private var hookObservationSequence: UInt64 = 0
    private(set) var scriptedQueueRevision = 0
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
        guard let session = focusedTrackedSession(in: liveFocus.terminalType), session.isHidden,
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

    private struct HookObservation {
        let observedAt: Date
        let sequence: UInt64
        let wasLive: Bool
        var claim: HookAddressClaim?
        var terminalHasMoved: Bool
    }

    private struct HookAddressClaim {
        let rowID: String
        let terminalID: String
        let terminalType: TerminalType
        let remoteHost: String?
        let observedAt: Date
        let wasLive: Bool
    }

    private static let retainedHookObservations = 4096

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
    private struct RememberedFocus {
        let id: String
        let selectedByCycle: Bool
    }

    private var rememberedFocus: RememberedFocus?

    private var rememberedFocusID: String? {
        rememberedFocus?.id ?? focusedSessionID
    }

    private var cycleSelectedFocusID: String? {
        rememberedFocus?.selectedByCycle == true ? rememberedFocus?.id : nil
    }

    private func setFocusedSession(_ id: String?, fromCycle: Bool = false) {
        let cycleSelectedID = activationToken == nil || activationToken?.trigger == .cycleHotkey
            ? cycleSelectedFocusID : nil
        let focus: RememberedFocus?
        if let id, !sessions.contains(where: { $0.id == id }) {
            let matches = focusAliases(for: id)
            let alias = matches.first { $0.id == rememberedFocusID }
                ?? matches.first(where: \.isCycleEligible) ?? matches.first
            focus = alias.map { RememberedFocus(id: $0.id, selectedByCycle: $0.id == cycleSelectedID) }
        } else if let id, id == cycleSelectedID {
            focus = rememberedFocus
        } else {
            focus = nil
        }
        recordFocus(id, remembered: focus, fromCycle: fromCycle)
    }

    private func recordCycleFocus(_ id: String) {
        recordFocus(id, remembered: RememberedFocus(id: id, selectedByCycle: true), fromCycle: true)
    }

    private func recordFocus(_ id: String?, remembered: RememberedFocus?, fromCycle: Bool) {
        rememberedFocus = remembered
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

    /// Last focused local pane per terminal, used as a fallback for inherited remote tmux terminal IDs.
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
            identity: session.noteKey,
            token: session.notificationToken, sequence: notificationSequence
        )
    }

    func session(for target: SessionNotificationTarget) -> Session? {
        sessions.first {
            !$0.isHidden && $0.notificationToken == target.token && $0.noteKey == target.identity
        }
    }

    func recordLastNotification(_ target: SessionNotificationTarget) {
        guard session(for: target) != nil, target.sequence > lastDeliveredNotificationSequence else { return }
        lastDeliveredNotificationSequence = target.sequence
        lastNotificationTarget = target
    }

    private func invalidateDeferredWork(at index: Int) {
        let id = sessions[index].id
        if lastNotificationTarget?.token == sessions[index].notificationToken { lastNotificationTarget = nil }
        sessions[index].notificationToken = UUID()
        sessions[index].automationToken = UUID()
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
        let scriptID: UUID
        let identity: AgentSessionIdentity
        let source: Source
    }

    private(set) var monitorReveal: MonitorReveal?

    func revealCycledSessionInMonitor(_ session: Session) {
        monitorReveal = makeMonitorReveal(for: session, source: .cycle)
    }

    private func makeMonitorReveal(for session: Session, source: MonitorReveal.Source) -> MonitorReveal? {
        guard listedSessions.contains(where: { $0.scriptID == session.scriptID }) else { return nil }
        return MonitorReveal(scriptID: session.scriptID, identity: session.agentSessionIdentity, source: source)
    }

    func session(for reveal: MonitorReveal) -> Session? {
        guard monitorReveal == reveal, let session = listedSessions.first(where: { $0.scriptID == reveal.scriptID }),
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
                guard $0.terminalType == terminalType, let peer = $0.liveHostPaneID else { return false }
                return Session.sameTerminalPane(peer, liveHostPaneID, type: terminalType)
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
    private var lastCycleStep: (targetID: UUID, originID: UUID?)?
    private var lastForwardCycle: (targetID: UUID, originID: UUID, at: Date)?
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

    private struct QueueOrderSettings: Equatable {
        let mode: QueueOrderMode
        let prioritizePermission: Bool

        static func stored() -> Self {
            Self(
                mode: .stored(),
                prioritizePermission: UserDefaults.standard.bool(forKey: AppStorageKeys.prioritizePermissionSessions)
            )
        }
    }

    @ObservationIgnored private var lastAppliedQueueSettings: QueueOrderSettings
    private var scriptedWindowGroupOrder: [String]?

    private var queueOrderMode: QueueOrderMode {
        QueueOrderMode.stored()
    }

    private var prioritizePermissionSessions: Bool {
        UserDefaults.standard.bool(forKey: AppStorageKeys.prioritizePermissionSessions)
    }

    /// Fallback group label for sessions with no `terminalWindowName` (Grouped mode).
    static let unknownWindowGroup = "Unknown"
    private static let queueSections: [SectionType] = [.idle, .working, .backburner]

    /// Visual sections (idle → working → backburner) with the sessions currently
    /// shown in each, by `effectiveSection`. The single source for the Fair/Prio
    /// section order — consumed by both the monitor's section rows and navigation.
    func sessionsBySection() -> [(section: SectionType, sessions: [Session])] {
        let listed = listedSessions
        guard !listed.isEmpty else { return [] }
        return Self.queueSections.map { section in
            (section, listed.filter { animationController.effectiveSection(for: $0) == section })
        }
    }

    /// Sessions grouped by terminal window in Grouped-mode render order.
    func sessionsByWindowGroup() -> [(key: String, sessions: [Session])] {
        let groups = Dictionary(grouping: listedSessions, by: Self.windowGroupKey)
        if queueOrderMode == .grouped, let scriptedWindowGroupOrder {
            return scriptedWindowGroupOrder.compactMap { key in
                groups[key].map { (key: key, sessions: $0) }
            }
        }
        return groups
            .map { (key: $0.key, sessions: $0.value.sorted { $0.startedAt < $1.startedAt }) }
            .sorted { $0.key < $1.key }
    }

    private static func windowGroupKey(for session: Session) -> String {
        session.terminalWindowName ?? unknownWindowGroup
    }

    private static func windowGroupOrder(in rows: [Session], keeping previous: [String] = []) -> [String] {
        let keys = rows.map(windowGroupKey)
        let existing = Set(keys)
        let retained = previous.filter(existing.contains)
        var seen = Set(retained)
        return retained + keys.filter { seen.insert($0).inserted }
    }

    private func refreshScriptedWindowGroups() {
        guard let scriptedWindowGroupOrder else { return }
        self.scriptedWindowGroupOrder = !sessions.isEmpty && queueOrderMode == .grouped
            ? Self.windowGroupOrder(in: sessions, keeping: scriptedWindowGroupOrder)
            : nil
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
        lastAppliedQueueSettings = .stored()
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
        applyStateChange(at: index, from: oldState, to: newState, now: now,
                         allowsAutomation: allowsAutomation, allowsAnimation: allowsAnimation)
    }

    @MainActor
    private func applyStateChange(
        at index: Int,
        from oldState: SessionState,
        to newState: SessionState,
        now: Date,
        allowsAutomation: Bool,
        allowsAnimation: Bool
    ) {
        let sessionID = sessions[index].id

        logDebug(.session, "\(sessions[index].displayName): \(oldState.rawValue) → \(newState.rawValue)")

        // Must precede the state change so effectiveSection keeps the row in its old section.
        let wasCyclable = sessions[index].isCycleEligible
        let isHidden = sessions[index].isHidden
        if oldState != newState { sessions[index].automationToken = UUID() }
        if !allowsAnimation {
            animationController.cancel(sessionID: sessionID)
        } else if !isHidden {
            animationController.animateTransition(
                sessionID: sessions[index].id,
                from: oldState,
                to: newState
            )
        }

        let fromSection = SectionType(from: oldState)
        let toSection = SectionType(from: newState)
        let isUpMove = toSection.rawValue < fromSection.rawValue

        func transition() -> Bool {
            sessions[index].state = newState
            let isCyclable = sessions[index].isCycleEligible
            handleStateTransition(at: index, from: oldState, to: newState, now: now)
            return isCyclable
        }

        let isCyclable = if isUpMove, !isHidden, allowsAnimation {
            withAnimation(.easeInOut(duration: SectionAnimationTiming.upMoveDuration), transition)
        } else {
            transition()
        }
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
                    || session.matchesTerminalFocus(fid)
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

    func applyQueueOrderSettings() {
        let settings = QueueOrderSettings.stored()
        guard settings != lastAppliedQueueSettings else { return }
        let previous = lastAppliedQueueSettings
        lastAppliedQueueSettings = settings
        if settings.mode != previous.mode {
            reorderForMode(settings.mode, prioritizePermission: settings.prioritizePermission)
        } else {
            reorderForPermissionPriority(settings.prioritizePermission, mode: settings.mode)
        }
    }

    func reorderForMode(_ mode: QueueOrderMode) {
        reorderForMode(mode, prioritizePermission: prioritizePermissionSessions)
    }

    private func reorderForMode(_ mode: QueueOrderMode, prioritizePermission: Bool) {
        scriptedWindowGroupOrder = nil
        guard mode.reordersQueue else {
            sessions.sort { $0.startedAt < $1.startedAt }
            return
        }

        let sections = Self.sessionsByStateSection(sessions)

        let sortedIdle = sections[.idle, default: []].sorted {
            if prioritizePermission, $0.state != $1.state {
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

        sessions = sortedIdle + sections[.working, default: []] + sections[.backburner, default: []]
    }

    func reorderForPermissionPriority(_ enabled: Bool, mode: QueueOrderMode) {
        guard mode.supportsPermissionPriority else { return }
        guard enabled else {
            reorderForMode(mode, prioritizePermission: false)
            return
        }

        let sections = Self.sessionsByStateSection(sessions)
        let waiting = sections[.idle, default: []]
        let permission = waiting.filter { $0.state == .permission }
        let idle = waiting.filter { $0.state != .permission }
        sessions = permission + idle + sections[.working, default: []] + sections[.backburner, default: []]
    }

    private static func sessionsByStateSection(_ sessions: [Session]) -> [SectionType: [Session]] {
        Dictionary(grouping: sessions) { SectionType(from: $0.state) }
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
        return session.id == focusedSessionID || session.terminalFocusID == focusedSessionID
    }

    private func focusAliases(for paneID: String) -> [Session] {
        sessions.filter {
            $0.matchesTerminalFocus(paneID)
        }
    }

    var resolvedFocusedSession: Session? {
        guard let focusedSessionID else { return nil }
        if let exact = sessions.first(where: { $0.id == focusedSessionID }) { return exact }

        let matches = focusAliases(for: focusedSessionID)
        let remembered = matches.first { $0.id == rememberedFocusID }
        if let remembered, remembered.isCycleEligible { return remembered }
        return matches.first(where: \.isCycleEligible) ?? remembered ?? matches.first
    }

    var focusedCommandSession: Session? {
        guard isTerminalAppActive, !isFocusedSessionHidden else { return nil }
        return resolvedFocusedSession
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
        if let focused = resolvedFocusedSession, focused.isCycleEligible { return focused }
        let cyclable = cyclableSessions
        guard !cyclable.isEmpty else { return nil }
        let fallback = cyclable[cyclingState.currentIndex % cyclable.count]
        guard let focusedID = focusedSessionID else { return fallback }

        return cyclable.first { $0.matchesTerminalFocus(focusedID) }
            ?? fallback
    }

    /// Whether the single cyclable session is the one the cycle's focus signal
    /// points at — cycling then wraps back to the same session rather than
    /// arriving at it for the first time.
    var isFocusedOnOnlyCyclableSession: Bool {
        let cyclable = cyclableSessions
        guard cyclable.count == 1, let onlySession = cyclable.first,
              let activeID = lastActiveSessionID ?? resolvedFocusedSession?.id else {
            return false
        }
        return onlySession.id == activeID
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

    func isCurrentActivation(_ token: ActivationToken, for target: Session) -> Bool {
        guard activationToken == token, activationTarget == target.id,
              let current = sessions.first(where: { $0.scriptID == target.scriptID }),
              current.id == target.id, current.terminalType == target.terminalType else { return false }
        return Session.sameTerminalPane(
            current.liveHostPaneID.nonEmpty ?? current.terminalSessionID,
            target.liveHostPaneID.nonEmpty ?? target.terminalSessionID, type: current.terminalType
        )
    }

    private func matchesTrackedSession(_ terminalSessionID: String) -> Bool {
        sessions.contains(where: {
            $0.id == terminalSessionID
                || $0.terminalFocusID == terminalSessionID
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
           kittySessions.contains(where: { $0.id == focusedID || $0.terminalFocusID == focusedID }) {
            logDebug(.kitty, "Reconcile: already focused on kitty session, no change needed")
            return
        }

        if let session = kittySessions.first {
            logDebug(.kitty, "Reconcile: setting focus to \(session.terminalSessionID)")
            updateFocusedSession(terminalSessionID: session.terminalFocusID)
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
        let resolved: String? = if let newID = terminalSessionID, !newID.isEmpty {
            resolveFocusAddress(newID, terminalType: focusTerminalType)
        } else {
            terminalSessionID
        }

        let matchesActivationTarget = sessions.contains {
            $0.id == activationTarget && (resolved == $0.id || resolved == $0.terminalFocusID)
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
                focusedSessionID: rememberedFocusID,
                state: cyclingState
            )
        } else {
            logDebug(.session, "Focus cleared → isSessionFocused=\(isSessionFocused)")
        }

        updateMonitorRevealFromFocus(foregroundTerminal: foregroundTerminal)
    }

    private func resolveFocusAddress(_ paneID: String, terminalType: TerminalType?) -> String {
        let candidates = sessions.filter { terminalType == nil || $0.terminalType == terminalType }
        let qualifiedID = terminalType.map { Session.rowID(
            terminalSessionID: paneID, tmuxPane: nil, terminalType: $0
        ) } ?? paneID
        if candidates.contains(where: { $0.id == qualifiedID || $0.terminalFocusID == qualifiedID }) {
            return qualifiedID
        }
        if let session = candidates.first(where: { $0.matchesTerminalFocus(qualifiedID) }) {
            return session.terminalFocusID
        }
        if let session = candidates.first(where: { row in
            guard let livePane = row.liveHostPaneID else { return false }
            return Session.sameTerminalPane(livePane, paneID, type: row.terminalType)
        }) {
            return session.id
        }
        return qualifiedID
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

    /// A reported terminal move takes precedence over focus-based guesses for inherited IDs.
    @MainActor
    private func applyLiveHostPaneBinding(at index: Int, event: String?) {
        let session = sessions[index]
        let needsBinding = (session.remoteHost?.isEmpty == false) && (session.tmuxPane != nil)
        let newBinding = if needsBinding, session.hasMovedHookTerminal {
            session.terminalSessionID
        } else {
            Self.resolveLiveHostPaneBinding(
                current: session.liveHostPaneID,
                lastFocusedPaneUUID: lastFocusedLocalPaneByTerminal[session.terminalType],
                isHostTerminalFrontmost: frontmostTerminalTypeProvider() == session.terminalType,
                event: event,
                needsBinding: needsBinding
            )
        }
        if newBinding != session.liveHostPaneID {
            sessions[index].liveHostPaneID = newBinding
        }
    }

    private func refreshBindings(at index: Int, event: String?, bindingID: String?, incoming: AgentSessionIdentity) {
        if let bindingID = bindingID.nonEmpty {
            hiddenBindings.reveal(bindingID)
            sessions[index].hooklinesinkerBindingIDs.insert(bindingID)
            if let binding = HookBindingIdentity(id: bindingID, conversation: incoming) {
                sessions[index].recordHookBinding(
                    binding,
                    terminalHasMoved: hookObservations[binding]?.terminalHasMoved == true
                )
            }
        }
        applyLiveHostPaneBinding(at: index, event: event)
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

    private struct TransitionEffects {
        let allowsAutomation: Bool
        let allowsAnimation: Bool
    }

    private struct DispositionBatch {
        let rowsByIdentity: [AgentSessionIdentity: [Session]]
        let stationaryIndices: [String: Int]
    }

    private func dispositionRows(for target: Session, batch: DispositionBatch?) -> [Session] {
        let identity = target.agentSessionIdentity
        guard identity.isPersistent else { return [target] }
        return batch?.rowsByIdentity[identity]
            ?? sessions.filter { $0.agentSessionIdentity == identity }
    }

    private func sessionIndex(for id: String, batch: DispositionBatch?) -> Int? {
        if let index = batch?.stationaryIndices[id], sessions.indices.contains(index), sessions[index].id == id {
            return index
        }
        return sessions.firstIndex { $0.id == id }
    }

    private func synchronizeDisposition(
        _ disposition: SessionDisposition,
        sessionID: String,
        wakeState: SessionState? = nil,
        now: Date = Date(),
        allowsAutomation: Bool = true,
        allowsAnimation: Bool = true,
        batch: DispositionBatch? = nil
    ) {
        guard let targetIndex = sessionIndex(for: sessionID, batch: batch) else { return }
        let target = sessions[targetIndex]
        let identity = target.agentSessionIdentity
        dispositionStore.setDisposition(disposition, for: identity)
        let matchingIDs = [sessionID] + dispositionRows(for: target, batch: batch)
            .filter { $0.id != sessionID }.map(\.id)
        for id in matchingIDs {
            guard let index = sessionIndex(for: id, batch: batch) else { continue }
            if disposition.isHidden, !sessions[index].isHidden {
                invalidateDeferredWork(at: index)
                if lastActiveSessionID == id { lastActiveSessionID = nil }
                if isFocused(sessions[index]) { suppressReveal(of: id) }
            }
            let wasPrioritized = sessions[index].isPrioritized
            let dispositionChanged = sessions[index].disposition != disposition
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
                applyStateChange(at: index, from: oldState, to: newState, now: now,
                                 allowsAutomation: allowsAutomation && id == sessionID,
                                 allowsAnimation: allowsAnimation)
            } else if !allowsAnimation, dispositionChanged {
                animationController.cancel(sessionID: id)
            }
            if wasPrioritized != disposition.isPrioritized {
                reconcilePrioritizedPlacement(sessionID: id, wasPrioritized: wasPrioritized, now: now,
                                              allowsAnimation: allowsAnimation)
            }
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

    private func backburnerDisposition(for session: Session, now: Date,
                                       batch: DispositionBatch?) -> BackburnerDisposition {
        let matching = dispositionRows(for: session, batch: batch)
        var observations: [String: BindingTurnObservation] = [:]
        for row in matching {
            observations.merge(row.bindingTurnObservations) { $0.merging($1) }
        }
        return BackburnerDisposition(
            wasAwaitingUser: session.state.isIncludedInCycle, backburneredAt: now,
            turnsByBinding: observations.compactMapValues(\.turns)
        )
    }

    func session(forHookBinding binding: HookBindingIdentity?) -> Session? {
        guard let binding else { return nil }
        return sessions.first { $0.currentHookBinding == binding }
    }

    func resolveHookHost(_ status: HooklinesinkerStatus) -> HooklinesinkerStatus {
        guard status.remoteHost.nonEmpty == nil, let binding = status.bindingIdentity else { return status }
        var resolved = status
        resolved.remoteHost = session(forHookBinding: binding)?.remoteHost.nonEmpty
            ?? hookObservations[binding]?.claim?.remoteHost
            ?? sessions.first {
                $0.id == status.rowID && $0.agentSessionIdentity == status.agentSessionIdentity
            }?.remoteHost.nonEmpty
        return resolved
    }

    @discardableResult
    func recordHookObservation(_ status: HooklinesinkerStatus, source: StatusSource) -> Bool {
        guard let binding = status.bindingIdentity else { return true }
        let previous = hookObservations[binding]
        guard let observedAt = status.observedDate else { return previous == nil }
        if let previous {
            guard observedAt >= previous.observedAt else { return false }
            if source == .hydration, previous.wasLive, observedAt == previous.observedAt { return false }
        }
        hookObservationSequence &+= 1
        hookObservations[binding] = HookObservation(
            observedAt: observedAt,
            sequence: hookObservationSequence,
            wasLive: source == .live || (previous?.observedAt == observedAt && previous?.wasLive == true),
            claim: previous?.claim,
            terminalHasMoved: previous?.terminalHasMoved == true
        )
        pruneHookObservations(keeping: binding)
        return true
    }

    private func recordAppliedHookAddress(_ status: HooklinesinkerStatus, remoteHost: String?) {
        guard let binding = status.bindingIdentity, var observation = hookObservations[binding] else { return }
        if let previous = observation.claim,
           previous.terminalType != status.resolvedTerminalType
           || !Session.sameTerminalPane(previous.terminalID, status.terminalSessionID, type: previous.terminalType) {
            observation.terminalHasMoved = true
        }
        observation.claim = HookAddressClaim(
            rowID: status.rowID, terminalID: status.terminalSessionID,
            terminalType: status.resolvedTerminalType, remoteHost: remoteHost.nonEmpty,
            observedAt: observation.observedAt, wasLive: observation.wasLive
        )
        hookObservations[binding] = observation
    }

    private func pruneHookObservations(keeping binding: HookBindingIdentity) {
        let excess = hookObservations.count - Self.retainedHookObservations
        guard excess > 0 else { return }
        let active = Set(sessions.compactMap(\.currentHookBinding)).union([binding])
        let inactive = hookObservations.lazy.filter { !active.contains($0.key) }
        if excess == 1 {
            if let oldest = inactive.min(by: { $0.value.sequence < $1.value.sequence }) {
                hookObservations.removeValue(forKey: oldest.key)
            }
        } else {
            let oldest = inactive.sorted { $0.value.sequence < $1.value.sequence }
            for (binding, _) in oldest.prefix(excess) { hookObservations.removeValue(forKey: binding) }
        }
    }

    private func canClaimHookAddress(_ status: HooklinesinkerStatus, occupant: Session, source: StatusSource) -> Bool {
        guard let binding = status.bindingIdentity, let current = occupant.currentHookBinding, current != binding,
              let incoming = hookObservations[binding], let claim = hookObservations[current]?.claim,
              claim.rowID == occupant.id, claim.remoteHost == status.remoteHost.nonEmpty else { return true }
        return incoming.observedAt > claim.observedAt
            || (incoming.observedAt == claim.observedAt && (source != .hydration || !claim.wasLive))
    }

    private func canDisplaceHookOccupant(_ occupant: Session, status: HooklinesinkerStatus,
                                         source: StatusSource) -> Bool {
        guard canClaimHookAddress(status, occupant: occupant, source: source),
              occupant.remoteHost.nonEmpty == status.remoteHost.nonEmpty else { return false }
        let transition = SessionIdentityTransition.resolve(
            current: occupant.agentSessionIdentity, incoming: status.agentSessionIdentity,
            event: status.event, source: source
        )
        if transition != .rejected { return true }
        guard let current = occupant.currentHookBinding, let claim = hookObservations[current]?.claim,
              let binding = status.bindingIdentity, let incoming = hookObservations[binding] else { return false }
        return incoming.observedAt >= claim.observedAt
    }

    private func removeHookOccupant(_ occupant: Session) {
        let preservesLiveFocus = focusedSessionID == occupant.id && liveFocus?.generation == focusGeneration
            && liveFocus?.terminalType == occupant.terminalType
        let fromCycle = isFocusFromCycle
        removeSession(sessionID: occupant.id)
        if preservesLiveFocus {
            let pane = lastFocusedLocalPaneByTerminal[occupant.terminalType]
                ?? occupant.liveHostPaneID ?? occupant.terminalSessionID
            setFocusedSession(resolveFocusAddress(pane, terminalType: occupant.terminalType), fromCycle: fromCycle)
            liveFocus = LiveFocus(generation: focusGeneration, terminalType: occupant.terminalType)
        }
    }

    func prepareHookAddress(_ status: HooklinesinkerStatus, source: StatusSource) -> Bool {
        let bound = session(forHookBinding: status.bindingIdentity)
        if let occupant = sessions
            .first(where: { $0.id == status.rowID && $0.scriptID != bound?.scriptID }) {
            guard canClaimHookAddress(status, occupant: occupant, source: source) else { return false }
            let previous = status.bindingIdentity.flatMap { hookObservations[$0]?.claim }
            let isKnownMove = bound != nil || (previous != nil && previous?.rowID != status.rowID)
            if isKnownMove {
                guard source != .hydration, canDisplaceHookOccupant(occupant, status: status, source: source) else {
                    return false
                }
                removeHookOccupant(occupant)
            }
        }
        guard let bound, bound.id != status.rowID else { return true }
        guard source != .hydration else { return false }
        relocateHookSession(bound, to: status)
        return true
    }

    private func relocateHookSession(_ session: Session, to status: HooklinesinkerStatus) {
        guard let index = sessions.firstIndex(where: { $0.scriptID == session.scriptID }) else { return }
        sessions[index].automationToken = UUID()
        animationController.cancel(sessionID: session.id)
        if activationTarget == session.id { endActivation() }

        sessions[index].relocateTerminal(to: status)
        let moved = sessions[index]
        refreshScriptedWindowGroups()
        reconcileNavigationAfterRelocation(previous: session, moved: moved)
    }

    func applySuppressedHookStatus(_ status: HooklinesinkerStatus, source: StatusSource) -> Bool {
        guard let bound = session(forHookBinding: status.bindingIdentity),
              prepareHookAddress(status, source: source),
              let index = sessions.firstIndex(where: { $0.scriptID == bound.scriptID }) else { return false }
        recordAppliedHookAddress(status, remoteHost: sessions[index].remoteHost)
        sessions[index].hookUpdateToken = UUID()
        return true
    }

    private func reconcileNavigationAfterRelocation(previous: Session, moved: Session) {
        let oldID = previous.id
        let newID = moved.id
        if lastActiveSessionID == oldID { lastActiveSessionID = newID }
        let reveal = monitorReveal
        let suppression = hideSuppression?.generation == focusGeneration ? hideSuppression : nil
        let liveTerminalType = liveFocus?.generation == focusGeneration ? liveFocus?.terminalType : nil
        if focusedSessionID == oldID {
            if liveTerminalType == nil, isFocusFromCycle {
                recordCycleFocus(newID)
            } else {
                let type = liveTerminalType ?? previous.terminalType
                let pane = liveTerminalType.flatMap { lastFocusedLocalPaneByTerminal[$0] }
                    ?? previous.liveHostPaneID ?? previous.terminalSessionID
                setFocusedSession(resolveFocusAddress(pane, terminalType: type), fromCycle: isFocusFromCycle)
            }
        } else if rememberedFocus?.id == oldID {
            setFocusedSession(focusedSessionID, fromCycle: isFocusFromCycle)
        }
        if let liveTerminalType {
            liveFocus = LiveFocus(generation: focusGeneration, terminalType: liveTerminalType)
        }
        reconcileFocus(forNewSession: moved)
        if let suppression {
            var ids = suppression.sessionIDs
            if ids.remove(oldID) != nil { ids.insert(newID) }
            hideSuppression = HideSuppression(generation: focusGeneration, sessionIDs: ids)
        }
        if let reveal, reveal.scriptID == moved.scriptID {
            if session(for: reveal) != nil { return }
            monitorReveal = nil
        }
        if let liveTerminalType, frontmostTerminalTypeProvider() == liveTerminalType,
           focusedTrackedSession(in: liveTerminalType)?.scriptID == moved.scriptID {
            monitorReveal = makeMonitorReveal(for: moved, source: .terminalFocus)
        }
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
        detailsChange: DetailsChange? = nil,
        hookStatus: HooklinesinkerStatus? = nil
    ) -> Bool {
        let compositeID = Session.rowID(terminalSessionID: terminalSessionID, tmuxPane: tmuxPane,
                                        terminalType: terminalType)
        let incomingIdentity = AgentSessionIdentity(agent: agent, agentSessionID: agentSessionID)

        if let index = sessions.firstIndex(where: { $0.id == compositeID }) {
            let oldState = sessions[index].state
            let wasPrioritized = sessions[index].isPrioritized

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
            if let hookStatus { recordAppliedHookAddress(hookStatus, remoteHost: sessions[index].remoteHost) }
            // Backburnered remote sessions still need a live pane for activation.
            refreshBindings(at: index, event: event, bindingID: bindingID, incoming: incomingIdentity)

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
            refreshScriptedWindowGroups()
            if let hookStatus { recordAppliedHookAddress(hookStatus, remoteHost: session.remoteHost) }
            refreshBindings(at: sessions.count - 1, event: event, bindingID: bindingID, incoming: incomingIdentity)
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
        updateFocusedSession(terminalSessionID: session.terminalFocusID)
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
        guard liveTerminalType == nil || liveTerminalType == session.terminalType,
              let focusedID = focusedSessionID else { return }
        let livePaneKey = session.liveHostPaneID.map {
            Session.rowID(terminalSessionID: $0, tmuxPane: nil, terminalType: session.terminalType)
        }
        if focusedID == livePaneKey {
            setFocusedSession(session.id, fromCycle: isFocusFromCycle)
        } else if session.matchesTerminalFocus(focusedID) && focusedID != session.id {
            setFocusedSession(session.terminalFocusID, fromCycle: isFocusFromCycle)
        }
        if let focusedID = focusedSessionID, session.id == focusedID || session.matchesTerminalFocus(focusedID) {
            setFocusedSession(focusedID, fromCycle: isFocusFromCycle)
            cyclingState = cyclingEngine.syncStateToFocus(
                sessions: sessions,
                focusedSessionID: rememberedFocusID,
                state: cyclingState
            )
        }
    }

    @MainActor
    func updateSessionState(
        sessionID: String,
        state: SessionState,
        now: Date = Date(),
        allowsAutomation: Bool = true
    ) {
        updateSessionState(
            sessionID: sessionID, state: state, now: now,
            effects: TransitionEffects(allowsAutomation: allowsAutomation, allowsAnimation: true)
        )
    }

    @MainActor
    private func updateSessionState(
        sessionID: String,
        state: SessionState,
        now: Date,
        effects: TransitionEffects,
        batch: DispositionBatch? = nil
    ) {
        guard let index = sessionIndex(for: sessionID, batch: batch) else { return }
        let oldState = sessions[index].state
        if state == .backburner || oldState == .backburner || state == .idle {
            var disposition = sessions[index].disposition
            if state == .backburner {
                disposition.backburner = disposition.backburner
                    ?? backburnerDisposition(for: sessions[index], now: now, batch: batch)
            } else {
                disposition.backburner = nil
            }
            if !sessions[index].agentSessionIdentity.isPersistent {
                sessions[index].transientDispositionOverrides.backburner = .set(disposition.backburner)
            }
            synchronizeDisposition(
                disposition, sessionID: sessionID, wakeState: state, now: now,
                allowsAutomation: effects.allowsAutomation, allowsAnimation: effects.allowsAnimation, batch: batch
            )
        }
        if let index = sessionIndex(for: sessionID, batch: batch), sessions[index].state != state {
            applyStateChange(
                at: index, from: sessions[index].state, to: state, now: now,
                allowsAutomation: effects.allowsAutomation, allowsAnimation: effects.allowsAnimation
            )
        }
    }

    func updateSessionTerminalInfo(
        terminalSessionID: String,
        terminalType: TerminalType,
        tabName: String?,
        windowName: String? = nil,
        paneIndex: Int,
        paneCount: Int
    ) {
        guard !terminalSessionID.isEmpty else { return }
        let windowGroup = windowName ?? Self.unknownWindowGroup
        var changedWindowGroup = false
        // Multiple tmux panes share the outer terminal's metadata.
        for index in sessions.indices where sessions[index].terminalType == terminalType
            && Session.matchesTerminalID(sessions[index].terminalSessionID, reportedID: terminalSessionID) {
            changedWindowGroup = changedWindowGroup || Self.windowGroupKey(for: sessions[index]) != windowGroup
            sessions[index].terminalTabName = tabName
            sessions[index].terminalWindowName = windowName
            sessions[index].paneIndex = paneIndex
            sessions[index].paneCount = paneCount
        }
        if changedWindowGroup { refreshScriptedWindowGroups() }
    }

    func renameSession(terminalSessionID: String, customName: String?) {
        guard let session = sessions.first(where: { $0.id == terminalSessionID }) else { return }
        renameSession(for: session, customName: customName)
    }

    func sessionForEditor(_ target: Session) -> Session? {
        guard let index = rowIndexForIdentity(target.scriptID) else { return nil }
        let current = sessions[index]
        guard target.noteKey == nil || current.noteKey == target.noteKey else { return nil }
        return current
    }

    private func rowIndexForIdentity(_ scriptID: UUID) -> Int? {
        sessions.firstIndex { $0.scriptID == scriptID || $0.provisionalScriptID == scriptID }
    }

    @discardableResult
    func renameSession(for target: Session, customName: String?) -> Bool {
        let index = rowIndexForIdentity(target.scriptID)
        let normalized = SessionNoteStore.normalize(customName)
        if let key = target.noteKey ?? index.flatMap({ sessions[$0].noteKey }) {
            nameStore.setName(normalized, for: key)
            for index in sessions.indices where sessions[index].noteKey == key {
                sessions[index].customName = normalized
            }
            return true
        }
        guard let index else { return false }
        sessions[index].customName = normalized
        return true
    }

    @discardableResult
    func updateNote(for target: Session, note: String?) -> Bool {
        let index = rowIndexForIdentity(target.scriptID)
        let normalized = SessionNoteStore.normalize(note)
        if let key = target.noteKey ?? index.flatMap({ sessions[$0].noteKey }) {
            noteStore.setNote(normalized, for: key)
            for index in sessions.indices where sessions[index].noteKey == key {
                sessions[index].note = normalized
            }
            return true
        }
        guard let index else { return false }
        sessions[index].note = normalized
        return true
    }

    func removeSessionsByTerminalID(_ terminalSessionID: String, terminalType: TerminalType,
                                    now: Date = Date()) {
        guard !terminalSessionID.isEmpty else { return }
        let matching = sessions.filter {
            $0.terminalType == terminalType
                && Session.matchesTerminalID($0.terminalSessionID, reportedID: terminalSessionID)
        }
        guard !matching.isEmpty else { return }
        for session in matching {
            removeSession(sessionID: session.id, now: now, refreshWindowGroups: false)
        }
        refreshScriptedWindowGroups()
    }

    func removeSession(sessionID: String, now: Date = Date()) {
        removeSession(sessionID: sessionID, now: now, refreshWindowGroups: true)
    }

    private func removeSession(sessionID: String, now: Date, refreshWindowGroups: Bool) {
        let wasActivationTarget = activationTarget == sessionID
        let removedRow = sessions.first(where: { $0.id == sessionID })
        if wasActivationTarget { endActivation() }
        animationController.cancel(sessionID: sessionID)
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            let session = sessions[index]
            if lastNotificationTarget?.token == session.notificationToken { lastNotificationTarget = nil }
            let isBusy = session.state == .working || session.state == .compacting
            if isBusy {
                closeOpenBusyStretch(at: index, through: now, creditedOn: now)
            }
            let name = sessions[index].displayName
            Task { @MainActor in
                logInfo(.session, "Session removed: \(name)")
            }
            sessions.remove(at: index)
            if refreshWindowGroups { refreshScriptedWindowGroups() }
        }
        if focusedSessionID == sessionID {
            setFocusedSession(cycleOriginToRestore(
                removedRow: removedRow,
                wasActivationTarget: wasActivationTarget
            ), fromCycle: isFocusFromCycle)
        } else if rememberedFocus?.id == sessionID {
            setFocusedSession(focusedSessionID, fromCycle: isFocusFromCycle)
        }
        if lastActiveSessionID == sessionID {
            lastActiveSessionID = nil
        }
    }

    /// Removes the row and hides its bindings from hydration until they report new activity.
    func dismissSession(sessionID: String, now: Date = Date()) {
        dismissSession(sessionID: sessionID, now: now, refreshWindowGroups: true)
    }

    private func dismissSession(sessionID: String, now: Date, refreshWindowGroups: Bool) {
        if let session = sessions.first(where: { $0.id == sessionID }) {
            let otherLiveBindings = Set(sessions.filter { $0.scriptID != session.scriptID }
                .compactMap { $0.currentHookBinding?.id })
            let bindings = session.hooklinesinkerBindingIDs.subtracting(otherLiveBindings)
            hiddenBindings.hide(bindings, at: now)
            logInfo(
                .session,
                "Session dismissed: \(session.displayName); hiding \(bindings.count) binding(s) until they report activity"
            )
        }
        removeSession(sessionID: sessionID, now: now, refreshWindowGroups: refreshWindowGroups)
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
        hookObservations.removeAll()
        hookObservationSequence = 0
        scriptedWindowGroupOrder = nil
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
    private func cycleOriginToRestore(removedRow: Session?, wasActivationTarget: Bool) -> String? {
        guard wasActivationTarget, let step = lastCycleStep, let removedRow,
              removedRow.scriptID == step.targetID || removedRow.provisionalScriptID == step.targetID,
              let originID = step.originID, let index = rowIndexForIdentity(originID) else { return nil }
        return sessions[index].id
    }

    private func scriptIDForFocus(_ focusID: String?) -> UUID? {
        guard let focusID else { return nil }
        return (sessions.first { $0.id == focusID } ?? sessions.first { $0.matchesTerminalFocus(focusID) })?.scriptID
    }

    /// Resolve the effective focus ID for cycling, consuming `lastActiveSessionID` as an anchor.
    /// Returns an early-return session if the user should be returned to a previously focused session
    /// (e.g., terminal wasn't frontmost, or focused pane isn't a tracked session).
    private func resolveEffectiveFocus(
        wasTerminalFrontmost: Bool,
        direction: String
    ) -> (effectiveFocusID: String?, paneFocusID: String?, earlyReturn: Session?) {
        clearUnfocusedHiddenAnchor()
        let anchor = isFocusedSessionHidden ? nil : lastActiveSessionID
        let focused = anchor == nil ? resolvedFocusedSession : nil
        let paneFocusID: String? = if let anchor {
            anchor
        } else if let focused, focused.id == cycleSelectedFocusID {
            nil
        } else {
            focusedSessionID
        }
        let effectiveFocusID = anchor ?? focused?.id ?? focusedSessionID
        if lastActiveSessionID != nil {
            lastActiveSessionID = nil
        }

        let focusedIsTracked = focused != nil || effectiveFocusID.map(matchesTrackedSession) == true
        if let focusedID = effectiveFocusID, !wasTerminalFrontmost || !focusedIsTracked {
            let returnTarget: Session? = if let focused, focused.isCycleEligible {
                focused
            } else {
                sessions.first { $0.isCycleEligible && ($0.id == focusedID || $0.terminalFocusID == focusedID) }
            }
            if let session = returnTarget {
                logDebug(
                    .hotkey,
                    "cycle\(direction): returning to focused session \(session.id) (terminalFrontmost=\(wasTerminalFrontmost), focusedIsTracked=\(focusedIsTracked))"
                )
                recordCycleFocus(session.id)
                return (effectiveFocusID, paneFocusID, session)
            }
        }
        return (effectiveFocusID, paneFocusID, nil)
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
        let (effectiveFocusID, paneFocusID, earlyReturn) = resolveEffectiveFocus(
            wasTerminalFrontmost: wasTerminalFrontmost, direction: "Forward"
        )
        if let session = earlyReturn { return session }

        let cyclable = cyclableSessions
        logDebug(
            .hotkey,
            "cycleForward: focused=\(effectiveFocusID ?? "nil") stateIdx=\(cyclingState.currentIndex) cyclable=\(cyclable.map { "\($0.id)(\($0.terminalType.displayName))" })"
        )

        let startsAtHead = queueOrderMode.reordersQueue && sessions.contains {
            ($0.id == effectiveFocusID || $0.terminalFocusID == paneFocusID)
                && SectionType(from: $0.state) == .working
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
            recordCycleFocus(target.id)
            let originID = scriptIDForFocus(effectiveFocusID)
            lastCycleStep = (target.scriptID, originID)
            lastForwardCycle = if let originID, originID != target.scriptID {
                (target.scriptID, originID, now)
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
              let targetIndex = rowIndexForIdentity(step.targetID),
              scriptIDForFocus(rememberedFocusID) == sessions[targetIndex].scriptID,
              let originIndex = rowIndexForIdentity(step.originID) else { return nil }
        let origin = sessions[originIndex]
        guard !origin.isHidden, origin.state != .backburner else { return nil }
        lastActiveSessionID = nil
        lastCycleStep = (origin.scriptID, sessions[targetIndex].scriptID)
        recordCycleFocus(origin.id)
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
        let (effectiveFocusID, _, earlyReturn) = resolveEffectiveFocus(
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
            recordCycleFocus(target.id)
            lastCycleStep = (target.scriptID, scriptIDForFocus(effectiveFocusID))
        }
        return result.targetSession
    }

    func disambiguatedDisplayName(for session: Session, titleMode: SessionTitleMode = .tabTitle) -> String {
        let baseName = session.title(for: titleMode)
        let sessionsWithSameName = listedSessions.filter { $0.title(for: titleMode) == baseName }

        guard sessionsWithSameName.count > 1 else {
            return baseName
        }

        let sorted = sessionsWithSameName.sorted {
            ($0.paneIndex, $0.startedAt, $0.id) < ($1.paneIndex, $1.startedAt, $1.id)
        }
        if let index = sorted.firstIndex(where: { $0.id == session.id }) {
            return "\(baseName) (\(index + 1))"
        }
        return baseName
    }

    func backburnerSession(terminalSessionID: String, now: Date = Date()) {
        updateSessionState(sessionID: terminalSessionID, state: .backburner, now: now)
    }

    @discardableResult
    @MainActor
    func moveSessionToBackOfQueue(sessionID: String) -> Bool {
        moveSessionToBackOfQueue(sessionID: sessionID, allowsAnimation: true)
    }

    @discardableResult
    @MainActor
    private func moveSessionToBackOfQueue(sessionID: String, allowsAnimation: Bool) -> Bool {
        guard queueOrderMode.reordersQueue else { return false }
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return false }
        guard sessions[index].isCycleEligible else { return false }

        let position = QueuePosition.bottomOfEligibleWaiting(waitingBand(for: sessions[index].state))
        if allowsAnimation {
            withAnimation(.easeInOut(duration: SectionAnimationTiming.upMoveDuration)) {
                moveSession(at: index, to: position)
            }
        } else {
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
        updateSessionState(sessionID: terminalSessionID, state: .idle)
    }

    @MainActor
    func reactivateAllBackburnered(allowsAutomation: Bool = true) {
        reactivateAllBackburnered(effects: TransitionEffects(allowsAutomation: allowsAutomation, allowsAnimation: true))
    }

    @MainActor
    private func reactivateAllBackburnered(effects: TransitionEffects) {
        dispositionStore.withBatch {
            dispositionStore.clearBackburners()
            applyBatchState(.idle, to: sessions.filter { $0.state == .backburner }, effects: effects)
        }
    }

    private static func batchInitiatorIDs(in selected: [Session]) -> [String] {
        var conversations: Set<AgentSessionIdentity> = []
        return selected.compactMap { session in
            let identity = session.agentSessionIdentity
            if identity.isPersistent, !conversations.insert(identity).inserted { return nil }
            return session.id
        }
    }

    private func makeDispositionBatch(for selected: [Session]) -> DispositionBatch {
        let selectedIdentities = Set(selected.map(\.agentSessionIdentity).filter(\.isPersistent))
        let selectedConversationRows = sessions.filter { selectedIdentities.contains($0.agentSessionIdentity) }
        let rowsByIdentity = Dictionary(grouping: selectedConversationRows, by: \.agentSessionIdentity)
        let stationaryIndices = queueOrderMode.reordersQueue ? [:] : Dictionary(
            sessions.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first }
        )
        return DispositionBatch(rowsByIdentity: rowsByIdentity, stationaryIndices: stationaryIndices)
    }

    @MainActor
    private func applyBatchState(_ state: SessionState, to selected: [Session], effects: TransitionEffects) {
        let ids = Self.batchInitiatorIDs(in: selected)
        guard !ids.isEmpty else { return }
        let now = Date()
        let batch = makeDispositionBatch(for: selected)
        dispositionStore.withBatch {
            dailyStats.withBatch {
                for id in ids {
                    updateSessionState(sessionID: id, state: state, now: now, effects: effects, batch: batch)
                }
            }
        }
    }
}

@MainActor
extension SessionManager {
    func execute(_ command: ScriptCommand) throws -> ScriptResponse {
        switch command {
        case .list:
            return .snapshot(scriptSnapshot())
        case let .order(ids):
            try orderFromScript(ids)
            return .snapshot(scriptSnapshot())
        case let .patchSessions(selection, patch):
            try patchSessionsFromScript(selection, patch: patch)
            return .snapshot(scriptSnapshot())
        case let .dismissSessions(selection):
            try dismissSessionsFromScript(selection)
            return .snapshot(scriptSnapshot())
        case let .sendToBack(id):
            try sendToBackFromScript(id)
            return .snapshot(scriptSnapshot())
        case .getControls:
            return .controls(scriptControls())
        case let .patchControls(patch):
            patchControlsFromScript(patch)
            return .controls(scriptControls())
        }
    }

    private func scriptSnapshot() -> ScriptSnapshot {
        ScriptSnapshot(mode: queueOrderMode, sessions: sessions, focusedSessionID: resolvedFocusedSession?.id)
    }

    private func scriptControls() -> ScriptControls {
        let defaults = UserDefaults.standard
        return ScriptControls(
            mode: ScriptQueueMode(queueOrderMode),
            permissionFirst: defaults.bool(forKey: AppStorageKeys.prioritizePermissionSessions),
            autoNext: defaults.bool(forKey: AppStorageKeys.autoAdvanceOnBusy),
            autoRestart: defaults.bool(forKey: AppStorageKeys.autoRestartOnIdle),
            beacon: defaults.bool(forKey: AppStorageKeys.beaconEnabled),
            showsHidden: showsHiddenSessions
        )
    }

    private func orderFromScript(_ ids: [UUID]) throws {
        guard Set(ids).count == ids.count else { throw ScriptError.invalidRequest }
        let currentRows = Dictionary(uniqueKeysWithValues: sessions.map { ($0.scriptID, $0) })
        let ordered = ids.compactMap { currentRows[$0] }
        guard ordered.count == sessions.count, ordered.count == ids.count else { throw ScriptError.staleSessions }

        preserveScriptNavigation {
            let settings = QueueOrderSettings.stored()
            lastAppliedQueueSettings = settings
            animationController.cancelAll()

            switch settings.mode {
            case .fair, .prio:
                scriptedWindowGroupOrder = nil
                let grouped = Self.sessionsByStateSection(ordered)
                sessions = Self.queueSections.flatMap { grouped[$0] ?? [] }
            case .static:
                scriptedWindowGroupOrder = nil
                sessions = ordered
            case .grouped:
                let groups = Dictionary(grouping: ordered, by: Self.windowGroupKey)
                let keys = Self.windowGroupOrder(in: ordered)
                scriptedWindowGroupOrder = keys.isEmpty ? nil : keys
                sessions = keys.flatMap { groups[$0] ?? [] }
            }
        }
    }

    private func selectForScript(_ selection: ScriptSelection) throws -> [Session] {
        switch selection {
        case .all:
            return sessions
        case let .ids(ids):
            let requestedIDs = Set(ids)
            guard requestedIDs.count == ids.count else { throw ScriptError.invalidRequest }
            let selected = sessions.filter { requestedIDs.contains($0.scriptID) }
            guard selected.count == ids.count else { throw ScriptError.staleSessions }
            return selected
        }
    }

    private func patchSessionsFromScript(_ selection: ScriptSelection, patch: ScriptSessionPatch) throws {
        let selected = try selectForScript(selection)
        let clearsAllBackburners = selection == .all && patch.backburnered == false
        guard !selected.isEmpty || clearsAllBackburners else { return }

        preserveScriptNavigation {
            dispositionStore.withBatch {
                dailyStats.withBatch {
                    nameStore.withBatch {
                        noteStore.withBatch {
                            if clearsAllBackburners {
                                dispositionStore.clearBackburners()
                            }
                            applyScriptedPatch(patch, to: selected)
                        }
                    }
                }
            }
        }
    }

    private struct ResolvedScriptedDisposition {
        let disposition: SessionDisposition
        let wakeState: SessionState?
        let transientOverrides: TransientDispositionOverrides
    }

    private func applyScriptedPatch(_ patch: ScriptSessionPatch, to selected: [Session]) {
        let ids = Self.batchInitiatorIDs(in: selected)
        guard !ids.isEmpty else { return }

        if patch.backburnered != nil || patch.isHidden != nil || patch.isPrioritized != nil {
            applyScriptedDispositions(patch, initiatorIDs: ids, selected: selected, now: Date())
        }
        patch.customName.ifChanged { customName in
            for id in ids {
                renameSession(terminalSessionID: id, customName: customName)
            }
        }
        patch.note.ifChanged { note in
            for id in ids {
                guard let session = sessions.first(where: { $0.id == id }) else { continue }
                updateNote(for: session, note: note)
            }
        }
    }

    private func applyScriptedDispositions(
        _ patch: ScriptSessionPatch,
        initiatorIDs: [String],
        selected: [Session],
        now: Date
    ) {
        let batch = makeDispositionBatch(for: selected)
        for id in initiatorIDs {
            guard let index = sessionIndex(for: id, batch: batch) else { continue }
            let resolved = resolvedScriptedDisposition(patch, for: sessions[index], now: now, batch: batch)
            if !sessions[index].agentSessionIdentity.isPersistent {
                sessions[index].transientDispositionOverrides = resolved.transientOverrides
            }
            synchronizeDisposition(
                resolved.disposition,
                sessionID: id,
                wakeState: resolved.wakeState,
                now: now,
                allowsAutomation: false,
                allowsAnimation: false,
                batch: batch
            )
        }
    }

    private func resolvedScriptedDisposition(
        _ patch: ScriptSessionPatch,
        for session: Session,
        now: Date,
        batch: DispositionBatch
    ) -> ResolvedScriptedDisposition {
        var disposition = session.disposition
        var overrides = session.transientDispositionOverrides
        var wakeState: SessionState?

        if let backburnered = patch.backburnered {
            if backburnered {
                if disposition.backburner == nil {
                    disposition.backburner = backburnerDisposition(for: session, now: now, batch: batch)
                }
                overrides.backburner = .set(disposition.backburner)
            } else {
                if disposition.backburner != nil || session.state == .backburner {
                    disposition.backburner = nil
                    wakeState = .idle
                }
                overrides.backburner = .set(nil)
            }
        }
        if let isHidden = patch.isHidden {
            disposition.isHidden = isHidden
            overrides.isHidden = isHidden
        }
        if let isPrioritized = patch.isPrioritized {
            disposition.isPrioritized = isPrioritized
            overrides.isPrioritized = isPrioritized
        }
        return ResolvedScriptedDisposition(
            disposition: disposition,
            wakeState: wakeState,
            transientOverrides: overrides
        )
    }

    private func dismissSessionsFromScript(_ selection: ScriptSelection) throws {
        let selected = try selectForScript(selection)
        guard !selected.isEmpty else { return }
        let now = Date()

        preserveScriptNavigation {
            hiddenBindings.withBatch {
                dailyStats.withBatch {
                    for session in selected {
                        dismissSession(sessionID: session.id, now: now, refreshWindowGroups: false)
                    }
                    refreshScriptedWindowGroups()
                }
            }
        }
    }

    private func sendToBackFromScript(_ id: UUID) throws {
        guard let session = try selectForScript(.ids([id])).first else { throw ScriptError.staleSessions }
        guard queueOrderMode.reordersQueue, session.isCycleEligible else { return }

        preserveScriptNavigation {
            animationController.cancel(sessionID: session.id)
            _ = moveSessionToBackOfQueue(sessionID: session.id, allowsAnimation: false)
        }
    }

    private func patchControlsFromScript(_ patch: ScriptControlsPatch) {
        preserveScriptNavigation {
            let defaults = UserDefaults.standard
            if let mode = patch.mode {
                defaults.set(mode.queueOrderMode.rawValue, forKey: AppStorageKeys.queueOrderMode)
            }
            if let permissionFirst = patch.permissionFirst {
                defaults.set(permissionFirst, forKey: AppStorageKeys.prioritizePermissionSessions)
            }
            if let autoNext = patch.autoNext {
                defaults.set(autoNext, forKey: AppStorageKeys.autoAdvanceOnBusy)
            }
            if let autoRestart = patch.autoRestart {
                defaults.set(autoRestart, forKey: AppStorageKeys.autoRestartOnIdle)
            }
            if let beacon = patch.beacon {
                defaults.set(beacon, forKey: AppStorageKeys.beaconEnabled)
            }
            if let showsHidden = patch.showsHidden {
                showsHiddenSessions = showsHidden
            }
            if patch.mode != nil || patch.permissionFirst != nil,
               QueueOrderSettings.stored() != lastAppliedQueueSettings {
                animationController.cancelAll()
                applyQueueOrderSettings()
            }
        }
    }

    private func preserveScriptNavigation(_ update: () -> Void) {
        let currentID = currentCyclableSession?.id
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            update()
            let cyclable = cyclableSessions
            let fallbackIndex = cyclable.isEmpty ? 0 : cyclingState.currentIndex % cyclable.count
            let index = cyclable.firstIndex { $0.id == currentID } ?? fallbackIndex
            cyclingState = CyclingState(currentIndex: index)
            scriptedQueueRevision &+= 1
        }
    }
}

extension Notification.Name {
    static let shouldAutoAdvance = Notification.Name("shouldAutoAdvance")
    static let shouldAutoRestart = Notification.Name("shouldAutoRestart")
}
