import Foundation

nonisolated struct ScriptSession: Encodable, Sendable {
    let id: UUID
    let agent: String
    let state: String
    let snoozedUntil: String?
    let isHidden: Bool
    let isPrioritized: Bool
    let isFocused: Bool
    let terminalType: String
    let terminalSessionID: String
    let layoutPaneID: String?
    let tmuxPane: String?
    let displayName: String
    let customName: String?
    let note: String?
    let projectPath: String
    let terminalWindowName: String?
    let terminalTabName: String?
}

@MainActor
extension ScriptSession {
    init(_ session: Session, isFocused: Bool = false) {
        id = session.scriptID
        agent = session.agent
        state = switch session.state {
        case .working: "working"
        case .idle: "idle"
        case .permission: "permission"
        case .backburner: "backburner"
        case .compacting: "compacting"
        }
        snoozedUntil = session.snoozedUntil.map(ScriptTimestamp.format)
        isHidden = session.isHidden
        isPrioritized = session.isPrioritized
        self.isFocused = isFocused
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
        customName = session.customName
        note = session.note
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
    init(mode: QueueOrderMode, sessions: [Session], focusedSessionID: String? = nil) {
        self.mode = ScriptQueueMode(mode).rawValue
        self.sessions = sessions.map { ScriptSession($0, isFocused: $0.id == focusedSessionID) }
    }
}

nonisolated enum ScriptQueueMode: String, Codable, Sendable, Equatable {
    case fair
    case prio
    case `static`
    case grouped
}

@MainActor
extension ScriptQueueMode {
    init(_ mode: QueueOrderMode) {
        self = switch mode {
        case .fair: .fair
        case .prio: .prio
        case .static: .static
        case .grouped: .grouped
        }
    }

    var queueOrderMode: QueueOrderMode {
        switch self {
        case .fair: .fair
        case .prio: .prio
        case .static: .static
        case .grouped: .grouped
        }
    }
}

nonisolated struct ScriptControls: Encodable, Equatable, Sendable {
    let mode: ScriptQueueMode
    let permissionFirst: Bool
    let autoNext: Bool
    let autoRestart: Bool
    let beacon: Bool
    let showsHidden: Bool
}

nonisolated enum ScriptOptionalPatch<Value: Equatable & Sendable>: Equatable, Sendable {
    case unchanged
    case clear
    case set(Value)

    var isChanged: Bool {
        if case .unchanged = self { return false }
        return true
    }

    func ifChanged(_ body: (Value?) -> Void) {
        switch self {
        case .unchanged: break
        case .clear: body(nil)
        case let .set(value): body(value)
        }
    }
}

nonisolated struct ScriptSessionPatch: Equatable, Sendable {
    var backburnered: Bool?
    var isHidden: Bool?
    var isPrioritized: Bool?
    var customName: ScriptOptionalPatch<String> = .unchanged
    var note: ScriptOptionalPatch<String> = .unchanged
    var snoozedUntil: ScriptOptionalPatch<Date> = .unchanged

    var isEmpty: Bool {
        backburnered == nil && isHidden == nil && isPrioritized == nil
            && !customName.isChanged && !note.isChanged && !snoozedUntil.isChanged
    }
}

nonisolated struct ScriptControlsPatch: Equatable, Sendable {
    var mode: ScriptQueueMode?
    var permissionFirst: Bool?
    var autoNext: Bool?
    var autoRestart: Bool?
    var beacon: Bool?
    var showsHidden: Bool?

    var isEmpty: Bool {
        mode == nil && permissionFirst == nil && autoNext == nil
            && autoRestart == nil && beacon == nil && showsHidden == nil
    }
}

nonisolated enum ScriptSelection: Equatable, Sendable {
    case all
    case ids([UUID])
}

nonisolated enum ScriptCommand: Equatable, Sendable {
    case list
    case order([UUID])
    case patchSessions(ScriptSelection, ScriptSessionPatch)
    case dismissSessions(ScriptSelection)
    case sendToBack(UUID)
    case getControls
    case patchControls(ScriptControlsPatch)
}

nonisolated enum ScriptResponse: Sendable {
    case snapshot(ScriptSnapshot)
    case controls(ScriptControls)
}

nonisolated enum ScriptError: Error, Equatable {
    case invalidRequest
    case staleSessions
}

nonisolated enum ScriptTimestamp {
    private static let wireRange: ClosedRange<Date>? = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        guard let first = formatter.date(from: "0001-01-01T00:00:00.000Z"),
              let last = formatter.date(from: "9999-12-31T23:59:59.999Z") else { return nil }
        return first ... last
    }()

    static func isRepresentable(_ date: Date) -> Bool {
        date.timeIntervalSinceReferenceDate.isFinite && wireRange?.contains(date) == true
    }

    static func parse(_ text: String) -> Date? {
        let pattern = #"^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]{1,3})?(Z|[+-]([01][0-9]|2[0-3]):[0-5][0-9])$"#
        guard text.range(of: pattern, options: .regularExpression) == text.startIndex ..< text.endIndex else {
            return nil
        }
        let dateParts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard dateParts.count == 3, dateParts[0] > 0 else { return nil }
        let year = dateParts[0]
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard dateParts[2] <= days[dateParts[1] - 1] else { return nil }
        let formatter = ISO8601DateFormatter()
        if text.contains(".") {
            formatter.formatOptions.insert(.withFractionalSeconds)
        }
        guard let date = formatter.date(from: text), isRepresentable(date) else { return nil }
        return date
    }

    @MainActor private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter
    }()

    @MainActor
    static func format(_ date: Date) -> String {
        formatter.string(from: date)
    }
}
