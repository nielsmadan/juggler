import Foundation

nonisolated struct ScriptSession: Encodable, Sendable {
    let id: UUID
    let agent: String
    let state: String
    let isHidden: Bool
    let isPrioritized: Bool
    let terminalType: String
    let terminalSessionID: String
    let layoutPaneID: String?
    let tmuxPane: String?
    let displayName: String
    let projectPath: String
    let terminalWindowName: String?
    let terminalTabName: String?
}

@MainActor
extension ScriptSession {
    init(_ session: Session) {
        id = session.scriptID
        agent = session.agent
        state = switch session.state {
        case .working: "working"
        case .idle: "idle"
        case .permission: "permission"
        case .backburner: "backburner"
        case .compacting: "compacting"
        }
        isHidden = session.isHidden
        isPrioritized = session.isPrioritized
        terminalType = switch session.terminalType {
        case .iterm2: "iterm2"
        case .kitty: "kitty"
        case .ghostty: "ghostty"
        case .wezterm: "wezterm"
        }
        terminalSessionID = session.terminalSessionID
        layoutPaneID = Self.layoutPaneID(for: session)
        tmuxPane = session.tmuxPane
        displayName = session.displayName
        projectPath = session.projectPath
        terminalWindowName = session.terminalWindowName
        terminalTabName = session.terminalTabName
    }

    private static func layoutPaneID(for session: Session) -> String? {
        guard session.terminalType == .iterm2 else { return nil }
        let isRemoteTmux = session.tmuxPane != nil && session.remoteHost.nonEmpty != nil
        let paneID = session.liveHostPaneID.nonEmpty ?? (isRemoteTmux ? nil : session.terminalSessionID)
        return paneID?.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            .last.map(String.init).nonEmpty
    }
}

nonisolated struct ScriptSnapshot: Encodable, Sendable {
    let mode: String
    let sessions: [ScriptSession]
}

@MainActor
extension ScriptSnapshot {
    init(mode: QueueOrderMode, sessions: [Session]) {
        self.mode = switch mode {
        case .fair: "fair"
        case .prio: "prio"
        case .static: "static"
        case .grouped: "grouped"
        }
        self.sessions = sessions.map(ScriptSession.init)
    }
}

nonisolated enum ScriptSelection: Sendable {
    case all
    case ids([UUID])
}

nonisolated enum ScriptCommand: Sendable {
    case list
    case order([UUID])
    case backburner(ScriptSelection)
    case reactivate(ScriptSelection)
}

nonisolated enum ScriptError: Error, Equatable {
    case invalidRequest
    case staleSessions
}
