# Hook Server

The HookServer is an HTTP server running on `localhost:7483` that receives state change notifications from Claude Code, OpenCode, Codex, Pi, and Antigravity hooks.

## Implementation

**File:** `Services/HookServer.swift`

- Swift actor for thread safety
- Network framework-based HTTP server
- Parses incoming JSON payloads
- Updates SessionManager with new state

## Port override and test instances

`TestInstanceConfig` (`Models/TestInstanceConfig.swift`) reads an optional `hookPort` default,
usually passed as the `-hookPort <n>` launch argument. A valid override changes the HookServer
listener and the sink URL Juggler registers with hooklinesinker from port 7483 to the supplied
port. It also changes the iTerm2 daemon filename from `iterm2_daemon.sock` to
`iterm2_daemon_<port>.sock` and the [scripting socket](scripting.md) filename from
`api.sock` to `api_<port>.sock`.

Debug builds launched with `-performanceTesting` skip the single-instance check in
`JugglerApp.swift`, so a test instance can run next to the user's Juggler. The
[idle-CPU test](../tests/idle-cpu/README.md) uses both arguments.

The override does not isolate the hooklinesinker registration. The test instance re-registers
the shared `juggler` consumer, and hooklinesinker replaces the registration with that name. As a
result, hook events go to the test port until the normal instance registers again at its next
launch.

## Unified API

All hooks use a single endpoint. Hooklinesinker sends [protocol 1 status records](hooks.md#payload-contract).
Antigravity sends a legacy unified hook payload.

### Endpoint

```
POST /hook
```

### Legacy Request Body

```json
{
  "agent": "claude-code",
  "event": "PreToolUse",
  "hookInput": {
    "session_id": "abc123",
    "transcript_path": "~/.claude/projects/.../session.jsonl",
    "tool_name": "Bash"
  },
  "terminal": {
    "sessionId": "w0t0p0:UUID",
    "cwd": "/Users/name/project"
  },
  "git": {
    "branch": "main",
    "repo": "project-name"
  }
}
```

### Response

```json
{"status": "ok"}
```

Or on error:
```json
{"status": "error", "message": "Invalid JSON"}
```

Valid requests are acknowledged immediately after decoding. Session updates and notifications then run on a bounded
ordered queue, while terminal addressing and metadata lookups run in coalesced tasks keyed by terminal type and raw terminal ID. Slow
terminal I/O cannot hold up an agent hook or delay later state changes. The queue retains at most 256 actions and drops
the oldest pending action if saturated. Protocol 1 statuses additionally pass the
[binding freshness and relocation checks](hooks.md#live-binding-relocation-and-ordering) in `SessionManager`.

A running event whose `terminal.sessionId` is empty has no activation address and is dropped without creating a session.
Protocol 1 end and detach events can remove a tracked binding without an activation address. Malformed,
unsupported and oversized protocol statuses are rejected before queue admission.
Headless runs (cron jobs, `claude -p`, agent-spawned one-shots) hit this on every event, so the warning is emitted
once per `agent`+`cwd` source per app run and includes `remote=` to distinguish an ssh session Juggler could not map
to a pane from a job with no terminal at all.

## Event Types

| Event | Mapped State | Description |
|-------|--------------|-------------|
| `SessionStart` | `idle` | New session started |
| `Stop` | `idle` | Agent finished, waiting for input |
| `StopFailure` | `idle` | Turn ended with an API error |
| `UserPromptSubmit` | `working` | User submitted prompt |
| `PreToolUse` | `working` | About to use a tool |
| `PostToolUse` | `working` | Just used a tool |
| `PostToolUseFailure` | `working` | Tool use failed |
| `SubagentStart` | `working` | Started a subagent |
| `SubagentStop` | (ignored) | Subagent finished |
| `PermissionRequest` | `permission` | Needs user permission |
| `PreCompact` | `compacting` | Context compaction |
| `SessionEnd` | (removed) | Session terminated |

## Event Mapping

`HookEventMapper.map(event:agent:)` (`Models/HookEventMapper.swift`) converts each event to a `MappedAction`, dispatching to per-agent mappers (`mapClaudeCode` / `mapOpenCode` / `mapCodex` / `mapPi` / `mapAntigravity`) by the `agent` parameter. The Claude Code mapping is the Event Types table above; the other agents map as follows (canonical source: `HookEventMapper.swift`).

OpenCode:

| Event | Mapped State |
|-------|--------------|
| `session.created`, `session.status.idle`, `session.idle`, `session.error` | `idle` |
| `session.status.busy`, `session.status.retry` | `working` |
| `permission.asked` | `permission` |
| `session.compacted` | `compacting` |
| `session.deleted`, `server.instance.disposed` | (removed) |

Codex:

| Event | Mapped State |
|-------|--------------|
| `SessionStart`, `Stop` | `idle` |
| `UserPromptSubmit`, `PostToolUse`, `PostCompact`, other `PreToolUse` | `working` |
| `PreToolUse` with `tool_name: request_user_input` | `idle` |
| `PermissionRequest` | `permission`, or ignored by user preference |
| `PreCompact` | `compacting` |
| `SessionEnd` | *(removed)* |
| `Interrupt` | `idle` (session stays live) |
| `SubagentStart`, `SubagentStop` | child tracked on the parent; parent keeps its own phase while a child works |

Codex hooks register under `~/.codex/hooks.json` and require `features.hooks = true`
in `~/.codex/config.toml`. Juggler registers ten hook events with the pinned
hooklinesinker 1.0.3 - `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`,
`PreCompact`, `PostCompact`, `PermissionRequest`, `Stop`, `Interrupt`, `SessionEnd` -
and twelve once the pin moves to the child-tracking release, which adds
`SubagentStart` and `SubagentStop`. `SessionEnd` removes the session; before it
existed, that relied on terminal bridge cleanup at window close. With child
tracking, a tracked Codex subagent keeps the root's aggregate phase `working` (or
`permission`) while the child runs, even across the root's own events.

Codex gates user-installed hooks behind a trust review (`/hooks` in its TUI).
`CodexHooksInstaller` writes `[hooks.state."<hooksJSONPath>:<event>:<groupIndex>:0"]`
trust entries to `config.toml` directly - a `trusted_hash` (SHA-256 of Codex's
canonical hook fingerprint) - so the hooks run without manual review. The
`<groupIndex>` is resolved at install time from `hooks.json` (it is not always
`0` - a user's preexisting hook for the same event pushes Juggler's group to a
higher index). See [Codex Hooks](codex-hooks.md) for the full mechanism.
Requires Codex CLI ≥ v0.114; `SessionEnd` additionally requires ≥ v0.145.

Codex hook input does not distinguish an automatic approval review from a manual approval prompt. When
`AppStorageKeys.codexIgnorePermissionEvents` is true, `HookServer` ignores Codex `PermissionRequest`,
`child:PermissionRequest` and `resend:PermissionRequest` events and logs the suppression as intentional. It
remembers the binding (`suppressedCodexPermissionBindings`) and also ignores that binding's later `permission`-phase
statuses until one leaves `permission`, so child activity during an ignored prompt cannot flip the row. A
`permission` status with no suppressed request before it is not dropped, so a tracked child's `request_user_input`
still surfaces through the root's other events.
Other agents keep their immediate permission mapping.

Pi:

| Event | Mapped State |
|-------|--------------|
| `session_start`, `agent_settled`, `session_compact_idle` | `idle` |
| `agent_start`, `session_compact_working`, `permission_resolved` | `working` |
| `permission_prompt` | `permission` |
| `session_before_compact` | `compacting` |
| `session_shutdown` | (removed) |

Pi integrates via a TypeScript extension (like OpenCode), not shell hooks — no
trust step, no feature flag. Pi core has no native permission event, but the extension
observes the public `permissions:ui_prompt` and `permissions:decision` broadcasts from
the optional `@gotgenes/pi-permission-system` package and synthesizes
`permission_prompt`/`permission_resolved`. Without that package, no permission events
are produced. The `session_compact_idle`/`session_compact_working` split is synthesized
from Pi's `session_compact` `reason`. Only a real `quit` removes the session
(new/resume/reload/fork keep the terminal session). See [Pi Extension](pi-extension.md)
for the full mechanism.

Antigravity:

| Event | Mapped State |
|-------|--------------|
| `PreInvocation` | `working` |
| `Stop` | `idle` |

Antigravity (agy) registers shell hooks under a `"juggler"` key in
`~/.gemini/config/hooks.json` — no trust step, no feature flag. Only two of its five
events are registered; it has no session-start/end, permission, or compaction event,
so a session first appears as `working` and is removed via terminal-bridge cleanup.
`Stop` requires the hook to return a `decision`, so the notify script always emits an
allow. See [Antigravity Hooks](antigravity-hooks.md) for the full mechanism.

## Backburner Protection

Backburnered rows still merge metadata while preserving their shelved state. Live `UserPromptSubmit` (Cursor: `beforeSubmitPrompt`) or
explicit Reactivate wakes them; Antigravity can wake on a working event only when it was awaiting the user when shelved.
Conversation dispositions persist across launch hydration, which requires strictly newer wake evidence.
Hidden rows continue receiving hooks and busy-time updates while notifications and automation remain suppressed.
See [conversation dispositions](session-management.md#conversation-dispositions) and
[backburner handling](session-management.md#backburner-handling).

## Testing with curl

```bash
# Simulate session start
curl -X POST "http://localhost:7483/hook" \
  -H "Content-Type: application/json" \
  -d '{
    "agent": "claude-code",
    "event": "SessionStart",
    "terminal": {"sessionId": "test123", "cwd": "/tmp"},
    "hookInput": {"session_id": "abc123"}
  }'

# Simulate idle
curl -X POST "http://localhost:7483/hook" \
  -H "Content-Type: application/json" \
  -d '{
    "agent": "claude-code",
    "event": "Stop",
    "terminal": {"sessionId": "test123", "cwd": "/tmp"},
    "hookInput": {"session_id": "abc123"}
  }'
```

## Kitty Event Endpoint

```
POST /kitty-event
```

Receives events from the Kitty watcher script (`juggler_watcher.py`):

```json
{"event": "focus_changed", "window_id": "123"}
```

```json
{"event": "session_terminated", "window_id": "123"}
```

| Event | Action |
|-------|--------|
| `focus_changed` | Update focused session tracking |
| `session_terminated` | Remove session from SessionManager |

---

[← Back to Tech Overview](overview.md)
