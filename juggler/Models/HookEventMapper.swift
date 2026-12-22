import Foundation

enum HookEventMapper {
    enum MappedAction: Equatable {
        case updateState(SessionState)
        case removeSession
        case ignore
    }

    nonisolated static func map(
        event: String,
        agent: String = "claude-code",
        toolName: String? = nil
    ) -> MappedAction {
        switch agent {
        case "opencode":
            mapOpenCode(event: event)
        case "codex":
            mapCodex(event: event, toolName: toolName)
        case "pi":
            mapPi(event: event)
        case "antigravity":
            mapAntigravity(event: event)
        default:
            mapClaudeCode(event: event)
        }
    }

    private nonisolated static let promptSubmitEvents: Set<String> = ["UserPromptSubmit", "beforeSubmitPrompt"]
    private nonisolated static let turnStartEvents = promptSubmitEvents.union([
        "TurnStarted",
        "agent_start",
        "PreInvocation"
    ])

    nonisolated static func isPromptSubmit(_ event: String?) -> Bool {
        event.map(promptSubmitEvents.contains) ?? false
    }

    nonisolated static func isTurnStart(_ event: String?) -> Bool {
        event.map(turnStartEvents.contains) ?? false
    }

    nonisolated static func establishesSessionIdentity(event: String, agent: String) -> Bool {
        switch agent {
        case "opencode":
            event == "session.created"
        case "pi":
            event == "session_start"
        case "antigravity":
            event == "SessionStart" || event == "PreInvocation"
        case "cursor":
            event == "sessionStart" || event == "beforeSubmitPrompt"
        default:
            event == "SessionStart" || event == "UserPromptSubmit"
        }
    }

    private nonisolated static func mapClaudeCode(event: String) -> MappedAction {
        switch event {
        case "SessionStart", "Stop", "StopFailure":
            .updateState(.idle)
        case "UserPromptSubmit", "PreToolUse", "PostToolUse",
             "PostToolUseFailure", "SubagentStart":
            .updateState(.working)
        // SubagentStop fires asynchronously after the main Stop event,
        // which would incorrectly overwrite the idle state back to working.
        case "SubagentStop":
            .ignore
        case "PermissionRequest":
            .updateState(.permission)
        case "PreCompact":
            .updateState(.compacting)
        case "SessionEnd":
            .removeSession
        default:
            .ignore
        }
    }

    private nonisolated static func mapCodex(event: String, toolName: String?) -> MappedAction {
        switch event {
        case "SessionStart", "Stop":
            .updateState(.idle)
        case "PreToolUse" where toolName == "request_user_input":
            .updateState(.idle)
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostCompact":
            .updateState(.working)
        case "PermissionRequest":
            .updateState(.permission)
        case "PreCompact":
            .updateState(.compacting)
        case "SessionEnd":
            .removeSession
        default:
            .ignore
        }
    }

    private nonisolated static func mapPi(event: String) -> MappedAction {
        switch event {
        case "session_start", "agent_settled", "session_compact_idle":
            .updateState(.idle)
        case "agent_start", "session_compact_working", "permission_resolved":
            .updateState(.working)
        case "permission_prompt":
            .updateState(.permission)
        case "session_before_compact":
            .updateState(.compacting)
        case "session_shutdown":
            .removeSession
        default:
            .ignore
        }
    }

    private nonisolated static func mapAntigravity(event: String) -> MappedAction {
        switch event {
        case "Stop":
            .updateState(.idle)
        case "PreInvocation":
            .updateState(.working)
        default:
            .ignore
        }
    }

    static func antigravityDetails(
        _ details: SessionDetails,
        event: String,
        model: String?,
        terminationReason: String?
    ) -> SessionDetails {
        var result = details
        if let model = model.nonEmpty { result.model = model }
        if event == "PreInvocation" {
            result.lastProblem = nil
        } else if let reason = terminationReason.nonEmpty, reason != "model_stop" {
            result.lastProblem = reason
        }
        return result
    }

    private nonisolated static func mapOpenCode(event: String) -> MappedAction {
        switch event {
        case "session.created", "session.status.idle", "session.idle", "session.error":
            .updateState(.idle)
        case "session.status.busy", "session.status.retry":
            .updateState(.working)
        case "permission.asked":
            .updateState(.permission)
        case "session.compacted":
            .updateState(.compacting)
        case "session.deleted", "server.instance.disposed":
            .removeSession
        default:
            .ignore
        }
    }
}
