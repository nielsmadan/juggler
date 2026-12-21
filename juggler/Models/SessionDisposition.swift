import Foundation

nonisolated struct BackburnerDisposition: Codable, Equatable {
    let wasAwaitingUser: Bool
    let backburneredAt: Date
    let turnsByBinding: [String: Int]

    init(wasAwaitingUser: Bool, backburneredAt: Date, turnsByBinding: [String: Int] = [:]) {
        self.wasAwaitingUser = wasAwaitingUser
        self.backburneredAt = backburneredAt
        self.turnsByBinding = turnsByBinding.filter { !$0.key.isEmpty && $0.value >= 0 }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        wasAwaitingUser = try container.decode(Bool.self, forKey: .wasAwaitingUser)
        backburneredAt = try container.decode(Date.self, forKey: .backburneredAt)
        let counts = (try? container.decode([String: DecodedTurnCount].self, forKey: .turnsByBinding)) ?? [:]
        turnsByBinding = counts.compactMapValues(\.value).filter { !$0.key.isEmpty }
    }

    private struct DecodedTurnCount: Decodable {
        let value: Int?

        init(from decoder: any Decoder) throws {
            let count = try? decoder.singleValueContainer().decode(Int.self)
            value = count.flatMap { $0 >= 0 ? $0 : nil }
        }
    }
}

nonisolated struct SnoozeDisposition: Codable, Equatable {
    let until: Date
    let setAt: Date
    let wasAwaitingUser: Bool
    let turnsByBinding: [String: Int]
    let awaitingByBinding: [String: Bool]
    let observedAtByBinding: [String: Date]

    var isValid: Bool {
        until.timeIntervalSinceReferenceDate.isFinite && setAt.timeIntervalSinceReferenceDate.isFinite
            && until > setAt
    }

    init(until: Date, setAt: Date, wasAwaitingUser: Bool,
         turnsByBinding: [String: Int] = [:], awaitingByBinding: [String: Bool] = [:],
         observedAtByBinding: [String: Date] = [:]) {
        self.until = until
        self.setAt = setAt
        self.wasAwaitingUser = wasAwaitingUser
        self.turnsByBinding = turnsByBinding.filter { !$0.key.isEmpty && $0.value >= 0 }
        self.awaitingByBinding = awaitingByBinding.filter { !$0.key.isEmpty }
        self.observedAtByBinding = observedAtByBinding.filter {
            !$0.key.isEmpty && $0.value.timeIntervalSinceReferenceDate.isFinite
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            until: container.decode(Date.self, forKey: .until),
            setAt: container.decode(Date.self, forKey: .setAt),
            wasAwaitingUser: container.decode(Bool.self, forKey: .wasAwaitingUser),
            turnsByBinding: container.decodeIfPresent([String: Int].self, forKey: .turnsByBinding) ?? [:],
            awaitingByBinding: container.decodeIfPresent([String: Bool].self, forKey: .awaitingByBinding) ?? [:],
            observedAtByBinding: container.decodeIfPresent([String: Date].self, forKey: .observedAtByBinding) ?? [:]
        )
        guard isValid else {
            throw DecodingError.dataCorruptedError(forKey: .until, in: container, debugDescription: "Invalid snooze")
        }
    }
}

nonisolated struct SessionDisposition: Codable, Equatable {
    var isHidden: Bool
    var isPrioritized: Bool
    var backburner: BackburnerDisposition? {
        didSet {
            if backburner != nil { snooze = nil }
        }
    }

    var snooze: SnoozeDisposition? {
        didSet {
            if snooze?.isValid == false { snooze = nil }
            if snooze != nil { backburner = nil }
        }
    }

    static let empty = SessionDisposition(isHidden: false, backburner: nil)

    init(isHidden: Bool, isPrioritized: Bool = false, backburner: BackburnerDisposition? = nil,
         snooze: SnoozeDisposition? = nil) {
        self.isHidden = isHidden
        self.isPrioritized = isPrioritized
        self.snooze = snooze.flatMap { $0.isValid ? $0 : nil }
        self.backburner = self.snooze == nil ? backburner : nil
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            isHidden: container.decode(Bool.self, forKey: .isHidden),
            isPrioritized: container.decodeIfPresent(Bool.self, forKey: .isPrioritized) ?? false,
            backburner: container.decodeIfPresent(BackburnerDisposition.self, forKey: .backburner),
            snooze: try? container.decodeIfPresent(SnoozeDisposition.self, forKey: .snooze)
        )
    }

    @MainActor
    func projectedState(actual: SessionState) -> SessionState {
        if backburner != nil || (snooze != nil && actual.isIncludedInCycle) { return .backburner }
        return actual
    }
}

nonisolated struct TransientDispositionOverrides: Equatable {
    private enum Backburner: Equatable {
        case unchanged
        case set(BackburnerDisposition?)
    }

    private enum Snooze: Equatable {
        case unchanged
        case set(SnoozeDisposition?)
    }

    var isHidden: Bool?
    var isPrioritized: Bool?
    private var backburner: Backburner = .unchanged
    private var snooze: Snooze = .unchanged

    init() {}

    mutating func setBackburner(_ disposition: BackburnerDisposition?) {
        backburner = .set(disposition)
        if disposition != nil { snooze = .set(nil) }
    }

    mutating func setSnooze(_ disposition: SnoozeDisposition?) {
        snooze = .set(disposition)
        if disposition != nil { backburner = .set(nil) }
    }

    func applying(to stored: SessionDisposition) -> SessionDisposition {
        var result = stored
        if let isHidden { result.isHidden = isHidden }
        if let isPrioritized { result.isPrioritized = isPrioritized }
        if case let .set(backburner) = backburner { result.backburner = backburner }
        if case let .set(snooze) = snooze { result.snooze = snooze }
        return result
    }
}

enum SessionIdentityTransition: Equatable {
    case unchanged
    case filledMissing(previous: AgentSessionIdentity, current: AgentSessionIdentity)
    case replaced(previous: AgentSessionIdentity, current: AgentSessionIdentity)
    case rejected

    static func resolve(
        current: AgentSessionIdentity,
        incoming: AgentSessionIdentity,
        event: String?,
        source: StatusSource = .live
    ) -> Self {
        if current == incoming || (current.agent == incoming.agent && incoming.agentSessionID.isEmpty) {
            return .unchanged
        }
        if current.agent == incoming.agent, !current.isPersistent, incoming.isPersistent {
            return .filledMissing(previous: current, current: incoming)
        }
        let establishesIdentity = source == .reconciliation || (event.map {
            HookEventMapper.establishesSessionIdentity(event: $0, agent: incoming.agent)
        } ?? true)
        return establishesIdentity ? .replaced(previous: current, current: incoming) : .rejected
    }
}

extension BackburnerDisposition {
    func shouldWake(agent: String, state: SessionState, event: String?, source: StatusSource,
                    details: SessionDetails, bindingID: String?) -> Bool {
        let isAntigravityResume = agent == "antigravity" && wasAwaitingUser && state == .working
        if source == .live { return HookEventMapper.isPromptSubmit(event) || isAntigravityResume }
        guard let observedAt = details.observedAt, observedAt > backburneredAt else { return false }
        if let bindingID, let baseline = turnsByBinding[bindingID],
           let turns = details.reportedTurns, turns > baseline { return true }
        return HookEventMapper.isPromptSubmit(event) || isAntigravityResume
    }
}
