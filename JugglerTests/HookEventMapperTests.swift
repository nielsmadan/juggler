@testable import Juggler
import Testing

@Suite("HookEventMapper")
struct HookEventMapperTests {
    @Test func identityEstablishingEvents_areAgentSpecific() {
        #expect(HookEventMapper.establishesSessionIdentity(event: "SessionStart", agent: "claude-code"))
        #expect(HookEventMapper.establishesSessionIdentity(event: "UserPromptSubmit", agent: "codex"))
        #expect(HookEventMapper.establishesSessionIdentity(event: "session.created", agent: "opencode"))
        #expect(HookEventMapper.establishesSessionIdentity(event: "session_start", agent: "pi"))
        #expect(HookEventMapper.establishesSessionIdentity(event: "SessionStart", agent: "antigravity"))
        #expect(HookEventMapper.establishesSessionIdentity(event: "PreInvocation", agent: "antigravity"))
        #expect(HookEventMapper.establishesSessionIdentity(event: "sessionStart", agent: "cursor"))
        #expect(HookEventMapper.establishesSessionIdentity(event: "beforeSubmitPrompt", agent: "cursor"))
    }

    @Test func delayedLifecycleEvents_doNotEstablishSessionIdentity() {
        #expect(!HookEventMapper.establishesSessionIdentity(event: "Stop", agent: "claude-code"))
        #expect(!HookEventMapper.establishesSessionIdentity(event: "PostToolUse", agent: "codex"))
        #expect(!HookEventMapper.establishesSessionIdentity(event: "session.status.idle", agent: "opencode"))
        #expect(!HookEventMapper.establishesSessionIdentity(event: "agent_settled", agent: "pi"))
        #expect(!HookEventMapper.establishesSessionIdentity(event: "Stop", agent: "antigravity"))
        #expect(!HookEventMapper.establishesSessionIdentity(event: "stop", agent: "cursor"))
    }

    // MARK: - Idle State Mappings

    @Test func sessionStart_mapsToIdle() {
        let action = HookEventMapper.map(event: "SessionStart")
        #expect(action == .updateState(.idle))
    }

    @Test func stop_mapsToIdle() {
        let action = HookEventMapper.map(event: "Stop")
        #expect(action == .updateState(.idle))
    }

    @Test func stopFailure_mapsToIdle() {
        let action = HookEventMapper.map(event: "StopFailure")
        #expect(action == .updateState(.idle))
    }

    // MARK: - Working State Mappings

    @Test func userPromptSubmit_mapsToWorking() {
        let action = HookEventMapper.map(event: "UserPromptSubmit")
        #expect(action == .updateState(.working))
    }

    @Test func preToolUse_mapsToWorking() {
        let action = HookEventMapper.map(event: "PreToolUse")
        #expect(action == .updateState(.working))
    }

    @Test func postToolUse_mapsToWorking() {
        let action = HookEventMapper.map(event: "PostToolUse")
        #expect(action == .updateState(.working))
    }

    @Test func postToolUseFailure_mapsToWorking() {
        let action = HookEventMapper.map(event: "PostToolUseFailure")
        #expect(action == .updateState(.working))
    }

    @Test func subagentStart_mapsToWorking() {
        let action = HookEventMapper.map(event: "SubagentStart")
        #expect(action == .updateState(.working))
    }

    // SubagentStop is ignored because it fires asynchronously AFTER Stop,
    // which would incorrectly overwrite the idle state. See docs/tech/hooks.md for details.
    @Test func subagentStop_mapsToIgnore() {
        let action = HookEventMapper.map(event: "SubagentStop")
        #expect(action == .ignore)
    }

    // MARK: - Permission State Mapping

    @Test func permissionRequest_mapsToPermission() {
        let action = HookEventMapper.map(event: "PermissionRequest")
        #expect(action == .updateState(.permission))
    }

    // MARK: - Compacting State Mapping

    @Test func preCompact_mapsToCompacting() {
        let action = HookEventMapper.map(event: "PreCompact")
        #expect(action == .updateState(.compacting))
    }

    // MARK: - Session Removal

    @Test func sessionEnd_mapsToRemoveSession() {
        let action = HookEventMapper.map(event: "SessionEnd")
        #expect(action == .removeSession)
    }

    // MARK: - Unknown Events

    @Test func unknownEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "SomeFutureEvent")
        #expect(action == .ignore)
    }

    @Test func emptyEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "")
        #expect(action == .ignore)
    }

    @Test func lowercaseEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "sessionstart")
        #expect(action == .ignore)
    }

    // MARK: - Codex Mappings

    @Test func codex_sessionStart_mapsToIdle() {
        let action = HookEventMapper.map(event: "SessionStart", agent: "codex")
        #expect(action == .updateState(.idle))
    }

    @Test func codex_stop_mapsToIdle() {
        let action = HookEventMapper.map(event: "Stop", agent: "codex")
        #expect(action == .updateState(.idle))
    }

    @Test func codex_userPromptSubmit_mapsToWorking() {
        let action = HookEventMapper.map(event: "UserPromptSubmit", agent: "codex")
        #expect(action == .updateState(.working))
    }

    @Test func codex_preToolUse_mapsToWorking() {
        let action = HookEventMapper.map(event: "PreToolUse", agent: "codex")
        #expect(action == .updateState(.working))
    }

    @Test func codex_requestUserInputPreToolUse_mapsToIdle() {
        let action = HookEventMapper.map(
            event: "PreToolUse",
            agent: "codex",
            toolName: "request_user_input"
        )
        #expect(action == .updateState(.idle))
    }

    @Test func codex_postToolUse_mapsToWorking() {
        let action = HookEventMapper.map(event: "PostToolUse", agent: "codex")
        #expect(action == .updateState(.working))
    }

    @Test func codex_requestUserInputPostToolUse_mapsToWorking() {
        let action = HookEventMapper.map(
            event: "PostToolUse",
            agent: "codex",
            toolName: "request_user_input"
        )
        #expect(action == .updateState(.working))
    }

    @Test func codex_permissionRequest_mapsToPermission() {
        let action = HookEventMapper.map(event: "PermissionRequest", agent: "codex")
        #expect(action == .updateState(.permission))
    }

    @Test func codex_sessionEnd_mapsToRemoveSession() {
        let action = HookEventMapper.map(event: "SessionEnd", agent: "codex")
        #expect(action == .removeSession)
    }

    @Test func codex_preCompact_mapsToCompacting() {
        let action = HookEventMapper.map(event: "PreCompact", agent: "codex")
        #expect(action == .updateState(.compacting))
    }

    @Test func codex_postCompact_mapsToWorking() {
        let action = HookEventMapper.map(event: "PostCompact", agent: "codex")
        #expect(action == .updateState(.working))
    }

    @Test func codex_unknownEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "SomeFutureEvent", agent: "codex")
        #expect(action == .ignore)
    }

    @Test func codex_lowercaseEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "sessionstart", agent: "codex")
        #expect(action == .ignore)
    }

    // MARK: - Antigravity Mappings

    @Test func antigravity_preInvocation_mapsToWorking() {
        let action = HookEventMapper.map(event: "PreInvocation", agent: "antigravity")
        #expect(action == .updateState(.working))
    }

    @Test func antigravity_stop_mapsToIdle() {
        let action = HookEventMapper.map(event: "Stop", agent: "antigravity")
        #expect(action == .updateState(.idle))
    }

    @Test func antigravity_postToolUse_mapsToIgnore() {
        let action = HookEventMapper.map(event: "PostToolUse", agent: "antigravity")
        #expect(action == .ignore)
    }

    @Test func antigravity_preToolUse_mapsToIgnore() {
        let action = HookEventMapper.map(event: "PreToolUse", agent: "antigravity")
        #expect(action == .ignore)
    }

    @Test func antigravity_unknownEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "SomeFutureEvent", agent: "antigravity")
        #expect(action == .ignore)
    }

    @Test func antigravity_lowercaseEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "stop", agent: "antigravity")
        #expect(action == .ignore)
    }

    // MARK: - OpenCode Mappings

    @Test func opencode_sessionCreated_mapsToIdle() {
        let action = HookEventMapper.map(event: "session.created", agent: "opencode")
        #expect(action == .updateState(.idle))
    }

    @Test func opencode_sessionStatusIdle_mapsToIdle() {
        let action = HookEventMapper.map(event: "session.status.idle", agent: "opencode")
        #expect(action == .updateState(.idle))
    }

    @Test func opencode_sessionIdle_mapsToIdle() {
        let action = HookEventMapper.map(event: "session.idle", agent: "opencode")
        #expect(action == .updateState(.idle))
    }

    @Test func opencode_sessionError_mapsToIdle() {
        let action = HookEventMapper.map(event: "session.error", agent: "opencode")
        #expect(action == .updateState(.idle))
    }

    @Test func opencode_sessionStatusBusy_mapsToWorking() {
        let action = HookEventMapper.map(event: "session.status.busy", agent: "opencode")
        #expect(action == .updateState(.working))
    }

    @Test func opencode_sessionStatusRetry_mapsToWorking() {
        let action = HookEventMapper.map(event: "session.status.retry", agent: "opencode")
        #expect(action == .updateState(.working))
    }

    @Test func opencode_permissionAsked_mapsToPermission() {
        let action = HookEventMapper.map(event: "permission.asked", agent: "opencode")
        #expect(action == .updateState(.permission))
    }

    @Test func opencode_sessionCompacted_mapsToCompacting() {
        let action = HookEventMapper.map(event: "session.compacted", agent: "opencode")
        #expect(action == .updateState(.compacting))
    }

    @Test func opencode_sessionDeleted_mapsToRemoveSession() {
        let action = HookEventMapper.map(event: "session.deleted", agent: "opencode")
        #expect(action == .removeSession)
    }

    @Test func opencode_serverInstanceDisposed_mapsToRemoveSession() {
        let action = HookEventMapper.map(event: "server.instance.disposed", agent: "opencode")
        #expect(action == .removeSession)
    }

    @Test func opencode_unknownEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "session.future", agent: "opencode")
        #expect(action == .ignore)
    }

    @Test func opencode_uppercaseEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "Session.Created", agent: "opencode")
        #expect(action == .ignore)
    }

    // MARK: - Pi Mappings

    @Test func pi_sessionStart_mapsToIdle() {
        let action = HookEventMapper.map(event: "session_start", agent: "pi")
        #expect(action == .updateState(.idle))
    }

    @Test func pi_agentSettled_mapsToIdle() {
        let action = HookEventMapper.map(event: "agent_settled", agent: "pi")
        #expect(action == .updateState(.idle))
    }

    @Test func pi_agentStart_mapsToWorking() {
        let action = HookEventMapper.map(event: "agent_start", agent: "pi")
        #expect(action == .updateState(.working))
    }

    @Test func pi_sessionBeforeCompact_mapsToCompacting() {
        let action = HookEventMapper.map(event: "session_before_compact", agent: "pi")
        #expect(action == .updateState(.compacting))
    }

    @Test func pi_sessionCompactIdle_mapsToIdle() {
        let action = HookEventMapper.map(event: "session_compact_idle", agent: "pi")
        #expect(action == .updateState(.idle))
    }

    @Test func pi_sessionCompactWorking_mapsToWorking() {
        let action = HookEventMapper.map(event: "session_compact_working", agent: "pi")
        #expect(action == .updateState(.working))
    }

    @Test func pi_sessionShutdown_mapsToRemoveSession() {
        let action = HookEventMapper.map(event: "session_shutdown", agent: "pi")
        #expect(action == .removeSession)
    }

    @Test func pi_permissionPrompt_mapsToPermission() {
        let action = HookEventMapper.map(event: "permission_prompt", agent: "pi")
        #expect(action == .updateState(.permission))
    }

    @Test func pi_permissionResolved_mapsToWorking() {
        let action = HookEventMapper.map(event: "permission_resolved", agent: "pi")
        #expect(action == .updateState(.working))
    }

    // Pi core has no native PermissionRequest event; Codex/Claude event names must not leak into Pi.
    @Test func pi_permissionRequest_mapsToIgnore() {
        let action = HookEventMapper.map(event: "PermissionRequest", agent: "pi")
        #expect(action == .ignore)
    }

    @Test func pi_unknownEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "some_future_event", agent: "pi")
        #expect(action == .ignore)
    }

    @Test func pi_uppercaseEvent_mapsToIgnore() {
        let action = HookEventMapper.map(event: "Session_Start", agent: "pi")
        #expect(action == .ignore)
    }
}

/// `HookEventMapper` now serves only the legacy `UnifiedHookPayload` route (which Antigravity
/// still uses). Protocol-v1 events arrive pre-normalized as a phase and are mapped without it.
/// These pin that the phase mapping agrees with what the mapper produced for the equivalent
/// events, so migrating an agent to hooklinesinker can't quietly change its states.
@Suite("HooklinesinkerPhase — state mapping")
struct HooklinesinkerPhaseTests {
    @Test(arguments: [
        (HooklinesinkerPhase.idle, SessionState.idle),
        (HooklinesinkerPhase.working, SessionState.working),
        (HooklinesinkerPhase.permission, SessionState.permission),
        (HooklinesinkerPhase.compacting, SessionState.compacting)
    ])
    func phaseMapsToSessionState(phase: HooklinesinkerPhase, expected: SessionState) {
        #expect(phase.sessionState == expected)
    }

    // Retained for diagnostics, never cycled — a session in an unrecognized phase keeps the
    // state it had.
    @Test func unknownPhaseHasNoSessionState() {
        #expect(HooklinesinkerPhase.unknown.sessionState == nil)
    }

    @Test(arguments: [
        ("SessionStart", HooklinesinkerPhase.idle),
        ("Stop", HooklinesinkerPhase.idle),
        ("UserPromptSubmit", HooklinesinkerPhase.working),
        ("PreToolUse", HooklinesinkerPhase.working),
        ("PermissionRequest", HooklinesinkerPhase.permission),
        ("PreCompact", HooklinesinkerPhase.compacting)
    ])
    func phaseAgreesWithTheLegacyClaudeMapping(event: String, phase: HooklinesinkerPhase) throws {
        let state = try #require(phase.sessionState)
        #expect(HookEventMapper.map(event: event) == .updateState(state))
    }

    // `backburner` is Juggler-internal: hooklinesinker has no phase for it and must never
    // produce one.
    @Test func backburnerIsNotAPhase() {
        #expect(HooklinesinkerPhase.allPhases.compactMap(\.sessionState).contains(.backburner) == false)
    }
}

private extension HooklinesinkerPhase {
    static let allPhases: [HooklinesinkerPhase] = [.idle, .working, .permission, .compacting, .unknown]
}
