import Foundation

/// Hooklinesinker's protocol-v1 status event. Both the HTTP sink (`POST /hook`) and
/// `hooklinesinker sessions --json` speak this shape; `HookServer` maps it straight to a
/// `SessionState` from `phase`; `HookEventMapper` only classifies its raw `event` names.
nonisolated struct HooklinesinkerStatus: Sendable {
    static let supportedProtocol = 1

    let `protocol`: Int
    let bindingId: String
    let agent: String
    let event: String
    let phase: HooklinesinkerPhase
    let running: Bool
    let observedAt: String
    let session: SessionIdentity
    let process: ProcessIdentity?
    let terminal: TerminalIdentity?
    let tmux: TmuxIdentity?
    let git: GitIdentity?
    var remoteHost: String?
    let activity: Activity?

    struct SessionIdentity: Sendable {
        let id: String
        let cwd: String
        let transcriptPath: String?
        let title: String?
        let model: String?
        let effort: String?
        let permissionMode: String?
    }

    struct Activity: Sendable, Equatable {
        let tool: String?
        let problem: String?
        let subagents: Int
        let contextPercent: Int?
        let turns: Int
        let reportedTurns: Int?

        init(tool: String?, problem: String?, subagents: Int, contextPercent: Int?, turns: Int) {
            self.tool = tool
            self.problem = problem
            self.subagents = subagents
            self.contextPercent = contextPercent
            self.turns = turns
            reportedTurns = turns >= 0 ? turns : nil
        }
    }

    struct ProcessIdentity: Sendable {
        let pid: Int
        let startedAt: String
        let host: String
    }

    /// Note the asymmetry with the legacy payload: `cwd` lives on `session`, not here.
    struct TerminalIdentity: Sendable {
        let sessionId: String?
        let terminalType: String?
        let kittyListenOn: String?
        let kittyPid: String?
    }

    struct TmuxIdentity: Sendable {
        let pane: String?
        let sessionName: String?
    }

    struct GitIdentity: Sendable {
        let branch: String?
        let repo: String?
    }

    /// Hooklinesinker spells Claude Code `claude`; Juggler's `Session.agent` has always
    /// spelled it `claude-code`, and display names and stats keys are derived from it.
    var jugglerAgent: String {
        agent == "claude" ? "claude-code" : agent
    }

    var agentSessionIdentity: AgentSessionIdentity {
        AgentSessionIdentity(agent: jugglerAgent, agentSessionID: session.id)
    }

    var bindingIdentity: HookBindingIdentity? {
        HookBindingIdentity(id: bindingId, conversation: agentSessionIdentity)
    }

    var isFromSupportedAgent: Bool {
        HooklinesinkerAgent(rawValue: agent) != nil
    }

    var terminalSessionID: String {
        terminal?.sessionId ?? ""
    }

    var rowID: String {
        Session.rowID(terminalSessionID: terminalSessionID, tmuxPane: tmux?.pane.nonEmpty,
                      terminalType: resolvedTerminalType)
    }

    var resolvedTerminalType: TerminalType {
        terminal?.terminalType.flatMap(TerminalType.init(rawValue:)) ?? .iterm2
    }

    var observedDate: Date? {
        try? Date(observedAt, strategy: .iso8601)
    }

    var sessionDetails: SessionDetails {
        SessionDetails(
            agentTitle: session.title,
            model: session.model,
            effort: session.effort,
            permissionMode: session.permissionMode,
            currentTool: activity?.tool,
            lastProblem: activity?.problem,
            subagentCount: activity?.subagents ?? 0,
            contextPercent: activity?.contextPercent,
            turns: activity?.turns,
            reportedTurns: activity?.reportedTurns,
            processStartedAt: process.flatMap { try? Date($0.startedAt, strategy: .iso8601) },
            observedAt: observedDate
        )
    }
}

nonisolated struct HookBindingIdentity: Hashable {
    let id: String
    let conversation: AgentSessionIdentity

    init?(id: String?, conversation: AgentSessionIdentity) {
        guard let id = id.nonEmpty, conversation.isPersistent else { return nil }
        self.id = id
        self.conversation = conversation
    }
}

/// `unknown` is carried for diagnostics but never cycles a session — see `sessionState`.
nonisolated enum HooklinesinkerPhase: String, Sendable {
    case idle
    case working
    case permission
    case compacting
    case unknown

    var sessionState: SessionState? {
        switch self {
        case .idle: .idle
        case .working: .working
        case .permission: .permission
        case .compacting: .compacting
        case .unknown: nil
        }
    }
}

nonisolated extension HooklinesinkerPhase: Decodable {
    // A phase spelling from a newer producer degrades to `unknown` rather than failing the
    // whole decode, which would drop the event and its identity along with it.
    nonisolated init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = HooklinesinkerPhase(rawValue: raw) ?? .unknown
    }
}

nonisolated extension HooklinesinkerStatus: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        `protocol` = try container.decode(Int.self, forKey: .protocol)
        bindingId = try container.decode(String.self, forKey: .bindingId)
        agent = try container.decode(String.self, forKey: .agent)
        event = try container.decode(String.self, forKey: .event)
        phase = try container.decode(HooklinesinkerPhase.self, forKey: .phase)
        running = try container.decode(Bool.self, forKey: .running)
        observedAt = try container.decode(String.self, forKey: .observedAt)
        session = try container.decode(SessionIdentity.self, forKey: .session)
        process = try container.decodeIfPresent(ProcessIdentity.self, forKey: .process)
        terminal = try container.decodeIfPresent(TerminalIdentity.self, forKey: .terminal)
        tmux = try container.decodeIfPresent(TmuxIdentity.self, forKey: .tmux)
        git = try container.decodeIfPresent(GitIdentity.self, forKey: .git)
        remoteHost = try container.decodeIfPresent(String.self, forKey: .remoteHost)
        activity = try? container.decodeIfPresent(Activity.self, forKey: .activity)
        let addressFields = [session.id, terminal?.sessionId, tmux?.pane, remoteHost].compactMap { $0 }
        guard bindingId.utf8.count <= 64, addressFields.allSatisfy({ $0.utf8.count <= 4096 }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Hook binding or address exceeds size limit"))
        }
    }

    enum CodingKeys: String, CodingKey {
        case `protocol`, bindingId, agent, event, phase, running, observedAt
        case session, process, terminal, tmux, git, remoteHost, activity
    }
}

nonisolated extension HooklinesinkerStatus.SessionIdentity: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        cwd = try container.decode(String.self, forKey: .cwd)
        transcriptPath = try container.decodeIfPresent(String.self, forKey: .transcriptPath)
        title = try? container.decodeIfPresent(String.self, forKey: .title)
        model = try? container.decodeIfPresent(String.self, forKey: .model)
        effort = try? container.decodeIfPresent(String.self, forKey: .effort)
        permissionMode = try? container.decodeIfPresent(String.self, forKey: .permissionMode)
    }

    enum CodingKeys: String, CodingKey {
        case id, cwd, transcriptPath, title, model, effort, permissionMode
    }
}

nonisolated extension HooklinesinkerStatus.Activity: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tool = try? container.decodeIfPresent(String.self, forKey: .tool)
        problem = try? container.decodeIfPresent(String.self, forKey: .problem)
        subagents = (try? container.decodeIfPresent(Int.self, forKey: .subagents)) ?? 0
        let percent = try? container.decodeIfPresent(Int.self, forKey: .contextPercent)
        contextPercent = percent.map { min(max($0, 0), 100) }
        let count = try? container.decode(Int.self, forKey: .turns)
        turns = count ?? 0
        reportedTurns = count.flatMap { $0 >= 0 ? $0 : nil }
    }

    enum CodingKeys: String, CodingKey {
        case tool, problem, subagents, contextPercent, turns
    }
}

nonisolated extension HooklinesinkerStatus.ProcessIdentity: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pid = try container.decode(Int.self, forKey: .pid)
        startedAt = try container.decode(String.self, forKey: .startedAt)
        host = try container.decode(String.self, forKey: .host)
    }

    enum CodingKeys: String, CodingKey {
        case pid, startedAt, host
    }
}

nonisolated extension HooklinesinkerStatus.TerminalIdentity: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
        terminalType = try container.decodeIfPresent(String.self, forKey: .terminalType)
        kittyListenOn = try container.decodeIfPresent(String.self, forKey: .kittyListenOn)
        kittyPid = try container.decodeIfPresent(String.self, forKey: .kittyPid)
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, terminalType, kittyListenOn, kittyPid
    }
}

nonisolated extension HooklinesinkerStatus.TmuxIdentity: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pane = try container.decodeIfPresent(String.self, forKey: .pane)
        sessionName = try container.decodeIfPresent(String.self, forKey: .sessionName)
    }

    enum CodingKeys: String, CodingKey {
        case pane, sessionName
    }
}

nonisolated extension HooklinesinkerStatus.GitIdentity: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        branch = try container.decodeIfPresent(String.self, forKey: .branch)
        repo = try container.decodeIfPresent(String.self, forKey: .repo)
    }

    enum CodingKeys: String, CodingKey {
        case branch, repo
    }
}
