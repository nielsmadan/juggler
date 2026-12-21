import Foundation

struct SnoozeWorkEvidence {
    let agent: String
    let state: SessionState
    let event: String?
    let source: StatusSource
    let details: SessionDetails
    let bindingID: String?
    let previous: Session?
    let hasAttributedPhase: Bool

    init(
        agent: String, state: SessionState, event: String?, source: StatusSource,
        detailsChange: DetailsChange?, bindingID: String?, hookStatus: HooklinesinkerStatus?, previous: Session?
    ) {
        self.agent = agent
        self.state = state
        self.event = event
        self.source = source
        self.previous = previous
        details = if case let .replace(details)? = detailsChange {
            details
        } else {
            SessionDetails()
        }
        self.bindingID = if let hookStatus { hookStatus.bindingIdentity?.id } else { bindingID.nonEmpty }
        hasAttributedPhase = hookStatus == nil || self.bindingID != nil
    }

    var reportedTurns: Int? { details.reportedTurns.flatMap { $0 >= 0 ? $0 : nil } }

    var phase: SessionHookPhase {
        SessionHookPhase(
            state: state == .backburner ? .idle : state, source: source, bindingID: bindingID,
            observation: BindingTurnObservation(turns: reportedTurns, observedAt: details.observedAt),
            isReliable: hasAttributedPhase && !hasConflictingPhaseReplay
        )
    }

    private var hasConflictingPhaseReplay: Bool {
        guard let phase = previous?.attributedHookPhase, phase.bindingID == bindingID,
              let observedAt = details.observedAt, observedAt == phase.observation.observedAt else { return false }
        return !phase.isReliable || phase.state != state
    }

    var previousState: SessionState? {
        guard let previous else { return nil }
        if let phase = previous.attributedHookPhase {
            guard phase.bindingID == nil || phase.bindingID == bindingID else { return nil }
            return phase.state
        }
        guard previous.actualHookState == nil,
              previous.currentHookBinding == nil || previous.currentHookBinding?.id == bindingID else { return nil }
        return previous.actualState
    }

    var previousObservation: BindingTurnObservation? {
        let observation = bindingID.flatMap { previous?.bindingTurnObservations[$0] }
        let phaseObservation = if let phase = previous?.attributedHookPhase, phase.bindingID == bindingID {
            phase.observation
        } else {
            nil as BindingTurnObservation?
        }
        if let observation, let phaseObservation { return observation.merging(phaseObservation) }
        return observation ?? phaseObservation
    }

    var isBusy: Bool { state == .working || state == .compacting }

    func isNewer(than date: Date?) -> Bool {
        guard let date else { return true }
        return details.observedAt.map { $0 > date } ?? false
    }
}

@MainActor
extension SnoozeDisposition {
    private func awaitingAtSet(bindingID: String?) -> Bool {
        if let bindingID, !awaitingByBinding.isEmpty {
            return awaitingByBinding[bindingID] == true
        }
        return wasAwaitingUser
    }

    private func baselineObservation(_ evidence: SnoozeWorkEvidence) -> Date? {
        evidence.bindingID.flatMap { observedAtByBinding[$0] }
    }

    func isFresh(_ evidence: SnoozeWorkEvidence) -> Bool {
        guard evidence.hasAttributedPhase else { return false }
        let baseline = baselineObservation(evidence)
        let previous = evidence.previousObservation?.observedAt
        guard evidence.isNewer(than: baseline), evidence.isNewer(than: previous) else { return false }
        if let observedAt = evidence.details.observedAt {
            guard observedAt.timeIntervalSinceReferenceDate.isFinite else { return false }
            return observedAt > setAt
                || (evidence.source == .live && evidence.previousState != nil && previous != nil)
        }
        return evidence.source == .live
    }

    private func hasReliablePreviousPhase(_ evidence: SnoozeWorkEvidence) -> Bool {
        guard let previous = evidence.previous, let state = evidence.previousState else { return false }
        guard previous.attributedHookPhase?.isReliable != false else { return false }
        let observedAt = previous.attributedHookPhase?.observation.observedAt
        let matchesBaseline = state.isIncludedInCycle == awaitingAtSet(bindingID: evidence.bindingID)
        if let baseline = baselineObservation(evidence) {
            guard let observedAt, observedAt >= baseline else { return false }
            if observedAt == baseline, !matchesBaseline { return false }
        }
        if let source = previous.attributedHookPhase?.source, source != .live {
            return matchesBaseline || (observedAt.map { $0 > setAt } ?? false)
        }
        if previous.startedAt > setAt, let observedAt, observedAt <= setAt {
            return matchesBaseline
        }
        return true
    }

    private func hasDistinctReportedTurn(_ evidence: SnoozeWorkEvidence) -> Bool {
        guard let bindingID = evidence.bindingID, let turns = evidence.reportedTurns,
              let observedAt = evidence.details.observedAt else { return false }
        let scheduledCount = turnsByBinding[bindingID]
        let prior = evidence.previousObservation
        let canUsePriorCount = scheduledCount != nil || (prior?.observedAt.map { $0 > setAt } ?? false)
        let counts = [scheduledCount, canUsePriorCount ? prior?.knownTurns : nil].compactMap { $0 }
        guard let baseline = counts.max(), turns > baseline else { return false }
        return observedAt > setAt || (evidence.isBusy && hasReliablePreviousPhase(evidence))
    }

    func shouldWake(_ evidence: SnoozeWorkEvidence) -> Bool {
        guard isFresh(evidence) else { return false }
        if hasDistinctReportedTurn(evidence) { return true }
        guard evidence.isBusy else { return false }
        let isPrompt = HookEventMapper.isPromptSubmit(evidence.event)
        if evidence.previousState.map({ !$0.isIncludedInCycle }) == true {
            return isPrompt && evidence.details.observedAt != nil
        }
        if hasReliablePreviousPhase(evidence) {
            return evidence.previousState?.isIncludedInCycle == true || (isPrompt && evidence.details.observedAt != nil)
        }
        if evidence.previous?.attributedHookPhase?.isReliable == false {
            return isPrompt && evidence.details.observedAt != nil
        }
        if evidence.isNewer(than: setAt) {
            return isPrompt || awaitingAtSet(bindingID: evidence.bindingID)
        }
        return evidence.source == .live && evidence.agent == "antigravity"
            && evidence.bindingID == nil && evidence.details.observedAt == nil
            && awaitingAtSet(bindingID: nil)
    }

    func countsLiveTurn(_ evidence: SnoozeWorkEvidence) -> Bool {
        guard evidence.source == .live, evidence.state == .working, isFresh(evidence) else { return false }
        if hasDistinctReportedTurn(evidence) {
            return true
        }
        if hasReliablePreviousPhase(evidence) {
            let previous = evidence.previousState
            if previous == .idle { return HookEventMapper.isTurnStart(evidence.event) }
            return evidence.details.observedAt != nil && HookEventMapper.isPromptSubmit(evidence.event)
                && (previous == .working || previous == .compacting)
        }
        return shouldWake(evidence) && HookEventMapper.isTurnStart(evidence.event)
    }
}
