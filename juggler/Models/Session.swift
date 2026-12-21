import Foundation

struct SnoozeEndObservation {
    let state: SessionState
    let endedAt: Date
}

struct SessionDetails: Equatable, Sendable {
    var agentTitle: String?
    var model: String?
    var effort: String?
    var permissionMode: String?
    var currentTool: String?
    var lastProblem: String?
    var subagentCount: Int = 0
    var contextPercent: Int?
    var turns: Int?
    var reportedTurns: Int?
    var processStartedAt: Date?
    var observedAt: Date?

    func replaced(by incoming: SessionDetails) -> SessionDetails {
        if let current = observedAt, let next = incoming.observedAt, next < current { return self }
        var result = incoming
        result.processStartedAt = incoming.processStartedAt ?? processStartedAt
        return result
    }
}

nonisolated struct BindingTurnObservation: Equatable, Sendable {
    let turns: Int?
    let observedAt: Date?
    var highestReportedTurns: Int?

    var knownTurns: Int? { [turns, highestReportedTurns].compactMap { $0 }.max() }

    func merging(_ incoming: Self) -> Self {
        let highest = [knownTurns, incoming.knownTurns].compactMap { $0 }.max()
        if let currentTime = observedAt, let incomingTime = incoming.observedAt, currentTime != incomingTime {
            var latest = currentTime > incomingTime ? self : incoming
            latest.highestReportedTurns = highest
            return latest
        }
        let count = if let turns, let incomingTurns = incoming.turns { max(turns, incomingTurns) } else { nil as Int? }
        return Self(turns: count, observedAt: observedAt == incoming.observedAt ? observedAt : nil,
                    highestReportedTurns: highest)
    }
}

nonisolated struct SessionHookPhase {
    let state: SessionState
    let source: StatusSource
    let bindingID: String?
    let observation: BindingTurnObservation
    var isReliable = true
}

nonisolated enum DetailsChange: Sendable {
    case replace(SessionDetails)
    case antigravity(event: String, model: String?, terminationReason: String?)

    @MainActor
    func applied(to details: SessionDetails) -> SessionDetails {
        switch self {
        case let .replace(incoming):
            details.replaced(by: incoming)
        case let .antigravity(event, model, terminationReason):
            HookEventMapper.antigravityDetails(
                details, event: event, model: model, terminationReason: terminationReason
            )
        }
    }
}

nonisolated enum StatusSource: Sendable {
    case live
    case hydration
    case reconciliation
}

extension String? {
    nonisolated var nonEmpty: String? {
        guard let text = self, !text.isEmpty else { return nil }
        return text
    }
}

struct Session: Identifiable, Codable, Equatable {
    private(set) var agentSessionID: String // May be shared across split panes
    private(set) var terminalSessionID: String // e.g., "w0t0p0:UUID"
    var tmuxPane: String? // e.g., "%1", nil if not inside tmux

    var id: String {
        Self.rowID(terminalSessionID: terminalSessionID, tmuxPane: tmuxPane, terminalType: terminalType)
    }

    var terminalFocusID: String {
        Self.rowID(terminalSessionID: terminalSessionID, tmuxPane: nil, terminalType: terminalType)
    }

    private(set) var terminalType: TerminalType
    private(set) var agent: String
    var projectPath: String
    var terminalTabName: String?
    var terminalWindowName: String?
    var tmuxSessionName: String?
    var customName: String?
    var note: String?
    var state: SessionState
    var startedAt: Date
    var lastBecameIdle: Date?
    var lastBecameWorking: Date?
    var busyTimeToday: TimeInterval = 0
    var paneIndex: Int = 0
    var paneCount: Int = 1

    var gitBranch: String?
    var gitRepoName: String?
    var transcriptPath: String?
    var remoteHost: String?

    // Live local pane handle for remote tmux, learned from focus, live iTerm2 verification, or a relocated binding.
    var liveHostPaneID: String?

    var disposition = SessionDisposition.empty
    var transientDispositionOverrides = TransientDispositionOverrides()
    private(set) var actualHookState: SessionState?
    private(set) var attributedHookPhase: SessionHookPhase?

    var isHidden: Bool { disposition.isHidden }
    var isPrioritized: Bool { disposition.isPrioritized }
    var snoozedUntil: Date? { disposition.snooze?.until }
    var isSnoozed: Bool { snoozedUntil != nil }
    var isManuallyBackburnered: Bool { !isSnoozed && (disposition.backburner != nil || state == .backburner) }
    var isCycleEligible: Bool { state.isIncludedInCycle && !isHidden && !isSnoozed }
    var isCycleUndoEligible: Bool { state != .backburner && !isHidden && !isSnoozed }
    var actualState: SessionState { actualHookState ?? (state == .backburner ? .idle : state) }
    var isReliablyAwaitingUser: Bool {
        actualState.isIncludedInCycle
            && (attributedHookPhase.map { $0.isReliable && $0.state.isIncludedInCycle } ?? (actualHookState == nil))
    }

    private(set) var scriptID = UUID()
    private(set) var provisionalScriptID: UUID?
    var notificationToken = UUID()
    var automationToken = UUID()
    var snoozeEndObservation: SnoozeEndObservation?
    var snoozeNavigationContext = SnoozeNavigationContext()
    var hookUpdateToken = UUID()
    var wasAwaitingUserBeforeBackburner: Bool { disposition.backburner?.wasAwaitingUser ?? false }

    var hooklinesinkerBindingIDs: Set<String> = []
    private(set) var currentHookBinding: HookBindingIdentity?
    private(set) var hasMovedHookTerminal = false
    private(set) var hasVerifiedLiveTerminal = false
    var bindingTurnObservations: [String: BindingTurnObservation] = [:]

    var needsLiveHostPaneBinding: Bool {
        remoteHost?.isEmpty == false && tmuxPane != nil
    }

    var trustsReportedTerminalID: Bool {
        hasMovedHookTerminal || hasVerifiedLiveTerminal
    }

    var details = SessionDetails()
    var turnCount: Int = 0

    var agentShortName: String {
        switch agent {
        case "opencode": "OC"
        case "codex": "CX"
        case "pi": "PI"
        case "antigravity": "AG"
        case "droid": "DR"
        case "qwen": "QW"
        case "kimi": "KM"
        case "cursor": "CU"
        case "devin": "DV"
        default: "CC"
        }
    }

    var agentDisplayName: String {
        switch agent {
        case "claude-code": "Claude Code"
        case "opencode": "OpenCode"
        case "codex": "Codex"
        case "pi": "Pi"
        case "antigravity": "Antigravity"
        case "droid": "Factory Droid"
        case "qwen": "Qwen Code"
        case "kimi": "Kimi Code"
        case "cursor": "Cursor CLI"
        case "devin": "Devin CLI"
        default: agent
        }
    }

    var displayName: String {
        if tmuxPane != nil {
            return customName ?? tmuxSessionName ?? projectFolderName
        }
        return customName ?? terminalTabName ?? projectFolderName
    }

    var projectFolderName: String {
        String(projectPath.split(separator: "/").last ?? "Unknown")
    }

    var parentAndFolderName: String {
        let components = projectPath.split(separator: "/")
        if components.count >= 2 {
            return "\(components[components.count - 2])/\(components[components.count - 1])"
        }
        return projectFolderName
    }

    func title(for mode: SessionTitleMode) -> String {
        if let customName { return customName }
        switch mode {
        case .tabTitle:
            if tmuxPane != nil { return tmuxSessionName ?? projectFolderName }
            return terminalTabName ?? projectFolderName
        case .windowTitle:
            return terminalWindowName ?? projectFolderName
        case .windowAndTabTitle:
            if let window = terminalWindowName, let tab = terminalTabName {
                return "\(window)/\(tab)"
            }
            return terminalWindowName ?? terminalTabName ?? projectFolderName
        case .folderName:
            return projectFolderName
        case .parentAndFolderName:
            return parentAndFolderName
        case .agentTitle:
            return details.agentTitle.nonEmpty ?? parentAndFolderName
        }
    }

    enum CodingKeys: String, CodingKey {
        case agentSessionID, terminalSessionID, tmuxPane, terminalType, agent, projectPath
        case terminalTabName, terminalWindowName, tmuxSessionName, customName, note, state, startedAt
        case lastBecameIdle, lastBecameWorking, busyTimeToday
        case paneIndex, paneCount, gitBranch, gitRepoName, transcriptPath, remoteHost
    }

    // Exclude volatile hook timing and bookkeeping to avoid redundant session-list change callbacks.
    static func == (lhs: Session, rhs: Session) -> Bool {
        lhs.agentSessionID == rhs.agentSessionID &&
            lhs.terminalSessionID == rhs.terminalSessionID &&
            lhs.tmuxPane == rhs.tmuxPane &&
            lhs.terminalType == rhs.terminalType &&
            lhs.agent == rhs.agent &&
            lhs.projectPath == rhs.projectPath &&
            lhs.terminalTabName == rhs.terminalTabName &&
            lhs.terminalWindowName == rhs.terminalWindowName &&
            lhs.tmuxSessionName == rhs.tmuxSessionName &&
            lhs.customName == rhs.customName &&
            lhs.note == rhs.note &&
            lhs.disposition == rhs.disposition &&
            lhs.state == rhs.state &&
            lhs.startedAt == rhs.startedAt &&
            lhs.paneIndex == rhs.paneIndex &&
            lhs.paneCount == rhs.paneCount &&
            lhs.gitBranch == rhs.gitBranch &&
            lhs.gitRepoName == rhs.gitRepoName &&
            lhs.transcriptPath == rhs.transcriptPath &&
            lhs.remoteHost == rhs.remoteHost &&
            lhs.details.agentTitle == rhs.details.agentTitle
    }

    var fullDisplayName: String {
        if paneCount > 1 {
            return "\(displayName) (\(paneIndex + 1)/\(paneCount))"
        }
        return displayName
    }

    var currentWorkingDuration: TimeInterval? {
        guard state == .working || state == .compacting,
              let lastBecameWorking else { return nil }
        return Date().timeIntervalSince(lastBecameWorking)
    }

    var busyTimeTodayLive: TimeInterval {
        busyTimeToday + (currentWorkingDuration ?? 0)
    }
}

extension Session {
    mutating func recordHookPhase(_ phase: SessionHookPhase, attributed: Bool) {
        actualHookState = phase.state
        if attributed { attributedHookPhase = phase }
    }

    mutating func resetHookPhase() {
        actualHookState = nil
        attributedHookPhase = nil
    }

    mutating func preserveActualState() {
        guard actualHookState == nil else { return }
        let phase = SessionHookPhase(
            state: actualState, source: .live, bindingID: currentHookBinding?.id,
            observation: BindingTurnObservation(turns: details.reportedTurns, observedAt: details.observedAt)
        )
        recordHookPhase(phase, attributed: true)
    }

    nonisolated static func rowID(terminalSessionID: String, tmuxPane: String?, terminalType: TerminalType) -> String {
        let terminalID = if terminalType == .iterm2, !hasTerminalNamespace(terminalSessionID) {
            terminalSessionID
        } else {
            "\(terminalType.rawValue):\(terminalSessionID)"
        }
        return tmuxPane.map { "\(terminalID):\($0)" } ?? terminalID
    }

    private nonisolated static func hasTerminalNamespace(_ id: String) -> Bool {
        TerminalType.allCases.contains { id.hasPrefix("\($0.rawValue):") }
    }

    nonisolated static func matchesTerminalID(_ terminalID: String, reportedID: String) -> Bool {
        terminalID == reportedID || terminalID.hasSuffix(":\(reportedID)")
    }

    nonisolated static func sameTerminalPane(_ lhs: String, _ rhs: String, type: TerminalType) -> Bool {
        if type == .iterm2 {
            return matchesTerminalID(lhs, reportedID: rhs) || matchesTerminalID(rhs, reportedID: lhs)
        }
        return lhs == rhs
    }

    func matchesTerminalFocus(_ focusID: String) -> Bool {
        terminalFocusID == focusID ||
            (terminalType == .iterm2 && !Self.hasTerminalNamespace(focusID) && Self.matchesTerminalID(
                terminalSessionID,
                reportedID: focusID
            ))
    }

    var agentSessionIdentity: AgentSessionIdentity {
        AgentSessionIdentity(agent: agent, agentSessionID: agentSessionID)
    }

    var noteKey: SessionNoteKey? {
        let identity = agentSessionIdentity
        return identity.isPersistent ? identity : nil
    }

    mutating func replaceAgentSessionIdentity(with identity: AgentSessionIdentity) {
        provisionalScriptID = agent == identity.agent && agentSessionID.isEmpty && identity.isPersistent
            ? scriptID : nil
        agent = identity.agent
        agentSessionID = identity.agentSessionID
        scriptID = UUID()
        snoozeEndObservation = nil
        currentHookBinding = nil
        hasMovedHookTerminal = false
    }

    mutating func recordHookBinding(_ binding: HookBindingIdentity, terminalHasMoved: Bool) {
        if currentHookBinding != binding {
            currentHookBinding = binding
            hasMovedHookTerminal = terminalHasMoved
        } else if terminalHasMoved {
            hasMovedHookTerminal = true
        }
    }

    func canRemove(for binding: HookBindingIdentity?) -> Bool {
        guard let binding, let currentHookBinding else { return true }
        return binding == currentHookBinding
    }

    mutating func confirmLiveTerminalPane() {
        hasVerifiedLiveTerminal = true
        if needsLiveHostPaneBinding {
            liveHostPaneID = terminalSessionID
        }
    }

    mutating func relocateTerminal(to status: HooklinesinkerStatus) {
        let terminalChanged = terminalType != status.resolvedTerminalType
            || !Self.sameTerminalPane(terminalSessionID, status.terminalSessionID, type: terminalType)
        let samePane = tmuxPane == status.tmux?.pane.nonEmpty
        terminalSessionID = status.terminalSessionID
        terminalType = status.resolvedTerminalType
        tmuxPane = status.tmux?.pane.nonEmpty
        tmuxSessionName = status.tmux?.sessionName.nonEmpty ?? (samePane ? tmuxSessionName : nil)
        remoteHost = status.remoteHost.nonEmpty ?? remoteHost
        terminalTabName = nil
        terminalWindowName = nil
        paneIndex = 0
        paneCount = 1
        if terminalChanged {
            hasMovedHookTerminal = true
            hasVerifiedLiveTerminal = false
        }
        if !needsLiveHostPaneBinding {
            liveHostPaneID = nil
        } else if terminalChanged {
            liveHostPaneID = terminalSessionID
        }
    }

    mutating func recordBindingTurns(bindingID: String?, detailsChange: DetailsChange?) {
        guard agentSessionIdentity.isPersistent, let bindingID, !bindingID.isEmpty,
              case let .replace(details)? = detailsChange else { return }
        let count = details.reportedTurns.flatMap { $0 >= 0 ? $0 : nil }
        let incoming = BindingTurnObservation(turns: count, observedAt: details.observedAt)
        bindingTurnObservations[bindingID] = bindingTurnObservations[bindingID]?.merging(incoming) ?? incoming
    }
}
