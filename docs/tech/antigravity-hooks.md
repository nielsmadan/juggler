# Antigravity Hooks

Juggler integrates with the [Antigravity CLI](https://antigravity.google/docs/cli/features) (`agy`, Google's terminal coding agent) through **hooklinesinker** — the same shared binary and protocol-1 status pipeline used by Claude Code, Codex, OpenCode, Pi, Factory Droid, Qwen Code, Kimi Code, Cursor CLI and Devin CLI.

Requires Antigravity CLI ≥ 1.5.22 (which added `rootConversationId` so hooklinesinker can filter out child-agent callbacks). Support is **experimental / provisional** in hooklinesinker: hooks can still miss completion after background work or cancellation.

## Installation

Antigravity uses the shared `HookAgentSetup` flow (in onboarding's Integration Hub and Settings → Integration), which calls `IntegrationSync.installAgentHooks(.antigravity)`:

1. Runs `hooklinesinker hooks install --agent antigravity`, writing a top-level `"hooklinesinker"` key into `~/.gemini/config/hooks.json` while preserving foreign keys.
2. Runs `AntigravityLegacyHooks.removeLegacyHooks()` to remove any pre-migration Juggler `"juggler"` key, `~/.gemini/hooks/juggler/`, and `~/.gemini/config/hooks.json.juggler-backup`.
3. `hooks status --agent antigravity --json` drives the UI's Installed/Not Installed indicator and `IntegrationSync`'s launch drift check.

`~/.gemini/config/hooks.json` is shared with the Antigravity IDE. hooklinesinker verifies an `agy`/`antigravity` CLI ancestor process and CLI transcript path, so IDE sessions never appear in Juggler.

## Hook Events

hooklinesinker subscribes four events for Antigravity, each with a 5-second timeout:

| Event | Mapped Phase |
|-------|--------------|
| `SessionStart` | `idle` |
| `PreInvocation` | `working` |
| `PostToolUse` (matcher `.*`) | *(refreshes details)* |
| `Stop` (`fullyIdle: true`) | `idle` |
| `Stop` (`fullyIdle: false`) | `working` |

hooklinesinker writes the required stdout response (`{"decision":"allow"}` for `Stop`, `{}` for the other events) unconditionally on handled errors so a sink failure never traps the agent loop.

## Session details

hooklinesinker forwards `modelName` as `session.model` and attaches process identity (`process.startedAt` → Run Time). It does not forward `terminationReason` as `activity.problem`, and `PreInvocation` is not counted as a user turn start in hooklinesinker (`activity.turns` remains `0`). See [Agent Session Metadata in Hooks](../reference/agent-session-metadata.md#row-slots-per-agent).

## Legacy migration & reset

Older Juggler versions installed a bundled `notify.sh` at `~/.gemini/hooks/juggler/notify.sh` and a top-level `"juggler"` key in `~/.gemini/config/hooks.json`. Because hooklinesinker v1.8.0 only manages the `"hooklinesinker"` namespace, Juggler keeps a temporary migration shim in `AntigravityLegacyHooks` (`Services/AntigravityLegacyHooks.swift`):

- At launch, `IntegrationSync.migrateLegacyAntigravityHooks` checks for legacy artifacts:
  - If `"juggler"` is registered in `~/.gemini/config/hooks.json`, it runs `IntegrationSync.installAgentHooks(.antigravity)` and removes the legacy key, script directory, and backup only if the hooklinesinker install succeeds.
  - If only orphaned legacy files (`notify.sh` or backup) exist without a `"juggler"` registration, it removes them without running an uninvited install.
- Symlinked `hooks.json` files and restrictive POSIX permissions are preserved via permission-preserving atomic replacement; invalid JSON is left untouched and reported as an error.
- This shim can be retired once older Juggler installs have cycled out or hooklinesinker cleans up legacy `"juggler"` entries itself.

`uninstall.sh` (`integration_cleanup.py`) runs `hooklinesinker uninstall --consumer juggler` and keeps `clean_antigravity` to remove any leftover pre-migration files on Reset Integrations or Homebrew zap.

## Known Quirks

### Provisional lifecycle reliability

hooklinesinker marks Antigravity hook status as provisional: hooks can miss turn completion after background work or cancellation, and there is no `SessionEnd` event (stopped sessions linger until their terminal pane closes or the process is swept).

### No permission or compaction state

Antigravity exposes no permission-prompt or compaction hook, so `permission` and `compacting` states are never produced for Antigravity sessions.

### Backburner auto-reactivation is idle-origin only

Antigravity has no `UserPromptSubmit` event. A backburnered Antigravity session wakes on its next live `working` event **only if it was awaiting the user when backburnered**; one shelved while working stays put until explicit Reactivate. The awaiting-user flag is persisted in `BackburnerDisposition`, exposed by `Session.wasAwaitingUserBeforeBackburner`. Snapshot hydration also requires a strictly newer observation; see [backburner handling](session-management.md#backburner-handling).

---

[← Back to Tech Overview](overview.md)
