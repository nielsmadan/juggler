# Claude Code Hooks

Juggler learns what Claude Code is doing from **hooklinesinker**, a small shared binary that
owns the status hooks for Claude Code, Codex, OpenCode, Pi, Factory Droid, Qwen Code, Kimi Code, Cursor CLI and Devin CLI. Juggler ships it inside the app
bundle — there is **no separate Brew (or npm, or pip) dependency to install**. Antigravity is
the one agent still on Juggler's own hooks; see [Antigravity Hooks](antigravity-hooks.md).

Per-agent specifics: [OpenCode Plugin](opencode-plugin.md), [Codex Hooks](codex-hooks.md),
[Pi Extension](pi-extension.md).

Cursor CLI support is experimental: Cursor has no hook that fires when it opens a permission
prompt, so a waiting Cursor session stays `working` until the tool call finishes.

Devin CLI support is experimental: hooklinesinker's Devin hooks are checked against Devin's docs
but not yet against live delivery. Devin's `PostCompaction` only annotates, so a Devin session
never shows `compacting`, and a permission wait is kept until the next prompt, `Stop` or
`SessionStart`. Devin also runs imported Claude hooks; hooklinesinker drops those for Devin
sessions, so Devin rows come only from its own hooks.

## Installation

`HooklinesinkerClient` (`Services/HooklinesinkerClient.swift`) runs the bundled binary:

1. At launch, `install --consumer juggler --sink http://127.0.0.1:<hookPort>/hook` registers
   Juggler as a consumer and promotes the binary to
   `~/.local/share/hooklinesinker/bin/hooklinesinker` (`$XDG_DATA_HOME` honored).
2. The Integration Hub's per-agent buttons run `hooks install --agent claude`, which writes
   the hook entries into `~/.claude/settings.json`.
3. `hooks status --agent claude --json` is what the UI's Installed/Not Installed indicator
   and `IntegrationSync`'s drift check read.

Everything after step 1 runs the **promoted** binary, because that is the path the installed
hook commands point at. The bundle copy lives at `Juggler.app/Contents/MacOS/hooklinesinker`
(`just build` compiles and stages the pinned source for this Mac before Xcode embeds and signs it).
An already installed, newer protocol-compatible version stays active. App startup needs no
download; see [release packaging](release.md) for the build-time source and version pins.

The hooks call `hooklinesinker ingest --agent claude --event <Event>`. No script is copied into
`~/.claude/hooks/juggler/` any more, and the app ships no `notify.sh`.

## Payload contract

The hook writes a protocol-1 status record; hooklinesinker POSTs it to Juggler's sink as it
happens. `Models/HooklinesinkerStatus.swift` decodes it, and `HookServer.routeRequest` tries
that decode **first** for `/hook` bodies, falling back to the legacy `UnifiedHookPayload`
(which is what Antigravity still sends).

```json
{
  "protocol": 1,
  "bindingId": "…",
  "agent": "claude",
  "event": "UserPromptSubmit",
  "phase": "working",
  "running": true,
  "observedAt": "2026-09-04T00:00:00Z",
  "session": { "id": "…", "cwd": "/path", "transcriptPath": "…", "title": "…", "model": "…", "effort": "…", "permissionMode": "…" },
  "process": { "pid": 42, "startedAt": "…", "host": "…" },
  "terminal": { "sessionId": "w0t0p0:UUID", "terminalType": "iterm2", "kittyListenOn": null, "kittyPid": null },
  "tmux": { "pane": "%0", "sessionName": "work" },
  "git": { "branch": "main", "repo": "app" },
  "remoteHost": null,
  "activity": { "tool": "Bash", "subagents": 0, "contextPercent": 42, "turns": 3 }
}
```

Notes that matter when reading Juggler's code:

- `cwd` sits on `session`, not on `terminal` — the opposite of the legacy payload.
- The wire agent is `claude`; `HooklinesinkerStatus.jugglerAgent` maps it to Juggler's
  long-standing `claude-code`, so stats keys and display names are unchanged.
- `phase` maps directly to `idle`, `working`, `permission`, or `compacting`. `HookEventMapper`
  classifies event names for identity changes and turn handling. An unrecognized phase decodes
  as `unknown` and Juggler logs and skips the update.
- Rows use a terminal-qualified address derived from `terminal` and `tmux`. iTerm2 retains its
  `terminalSessionID[:tmuxPane]` key unless the ID starts with a reserved terminal prefix. Other terminals
  prefix the key with their type.
  The terminal bridge receives the raw terminal ID. A nonempty `bindingId` for a known conversation
  identifies its running process binding across terminal changes and is also what startup hydration
  deduplicates on. Binding IDs are limited to 64 UTF-8 bytes and the session ID, terminal ID, tmux pane
  and remote host to 4,096 bytes each when decoding status records.
- `running: false` removes the current row for the binding, including when the end event carries
  a different terminal address or omits it. The agent and conversation must agree.
- A status with a tmux pane but no `terminal` removes that session's row in that pane:
  hooklinesinker withholds the terminal once the pane's tmux session has no attached client,
  because the inherited terminal variables name whichever tab started the tmux server. With no
  matching row, it falls through to the once-per-source empty-terminal warning, since tmux
  inside a terminal hooklinesinker cannot identify looks the same.

- `session.title`, `model`, `effort`, `permissionMode` and `activity` are optional session details.
  `HooklinesinkerStatus` decodes each leniently (a wrong-typed value becomes absent, `subagents` and
  `turns` default to 0, `contextPercent` is clamped to 0-100), `sessionDetails` maps them to
  `SessionDetails`, and `handleStatus` passes them to `SessionManager.addOrUpdateSession` as a
  `DetailsChange.replace`. `SessionDetails.replaced(by:)`
  replaces the stored details wholesale, because hooklinesinker already merged them with its stored
  record, but keeps the previous process start time when the record has none and drops a record
  whose `observedAt` is older than the one held. Records without a session ID do not update
  details. Which agents fill which fields is in
  [Agent Session Metadata in Hooks](../reference/agent-session-metadata.md); the merge rules are in
  hooklinesinker's `docs/status-lifecycle.md`.
- Offline backburner and snooze wake evidence retains `activity.turns` separately as `reportedTurns`: only an explicitly
  supplied nonnegative integer qualifies, never the display's default zero. See
  [backburner handling](session-management.md#backburner-handling) and
  [snooze handling](session-management.md#snooze-handling).
- The Turns slot shows `activity.turns`, hooklinesinker's per-binding count of turn starts,
  whenever the record carries `activity`. Juggler still keeps its own `Session.turnCount`, which
  the slot falls back to for Antigravity and for records without `activity`:
  `SessionManager.isNewTurn` counts a turn-start event (`UserPromptSubmit`, `beforeSubmitPrompt`,
  `TurnStarted`, `agent_start`, `PreInvocation`) that moves a row from `idle` to `working` or
  creates it `working`, and for a backburnered row only a prompt submit (`UserPromptSubmit`, or
  Cursor's `beforeSubmitPrompt`). A timed snooze uses its attributed work evidence to count live
  turns; hydration replays do not count.
  See [Agent Session Metadata in Hooks](../reference/agent-session-metadata.md#turns-and-run-time).
- A record can arrive with the same `phase` as the row already has, for example a `child:` or
  `resend:` event that only changes `activity`. `handleStatus` supplies the previous state and
  notification delivery context to `SessionManager.finishIncomingAttention`. Ordinary idle and
  permission notifications require a live state change. Timed snooze suppresses notifications
  while active. The manager carries an explicit automatic-unsnooze cause through state application,
  so live expiry and verified new-work clears deliver the dedicated unsnooze notification once
  per visible conversation, including busy rows. See [expiry and attention](session-management.md#expiry-and-attention)
  for duplicate replay and silent restoration rules.

Terminal, tmux, git and SSH detection all happen inside hooklinesinker now; Juggler no longer
has a shell script reading `$ITERM_SESSION_ID` and friends for these agents.

### Live binding relocation and ordering

`SessionManager` tracks each row's current hook binding alongside historical binding IDs and
per-conversation turn observations. A live status for that same binding can change the terminal and
tmux address, for example when a remote tmux session is reattached from a different iTerm2 tab.
Re-keying preserves the row's scripting UUID, queue entry, conversation fields and timing. A phase
change still drives the usual state and disposition transitions. Terminal metadata is refreshed for
the new address. A moved remote binding uses its newly reported terminal ID for activation,
including when the row was removed during detachment and then recreated.
The focus-based host-pane fallback remains available until the local iTerm2 bridge confirms the
reported pane exists or the producer reports a changed terminal for that binding. Once confirmed
locally, the reported iTerm2 pane ID overrides any focus-based guess and is not clobbered by later
prompt-submit events. Hooklinesinker's protocol does not identify the source of the terminal address.
A binding has one reported activation address even when several tmux clients are attached.

`recordHookObservation` advances the latest observed time for each binding before address admission.
Observation and row application run together on MainActor. Older phase, metadata, move, end and detach
statuses are rejected even when the newer observation could not claim its destination. Accepted address
claims are recorded separately and compared when bindings compete for the same address on the same host.
A known binding can reclaim a new address after detaching, and a valid newer same-host move can displace
the previous occupant. Different terminal types have independent addresses. Conflicting known moves
between hosts leave the current rows in place until a later lifecycle event resolves ownership.
Ignored Codex permission events can update an existing binding's address while preserving its prior phase.
Missing SSH host metadata for a known binding is recovered from the tracked row or its last accepted claim.
Juggler remembers recently ended and detached bindings, pruning the oldest inactive observations when the
count exceeds 4,096. A terminal-close event or metadata refresh for the previous terminal leaves a
relocated row intact. Reset Sessions clears the observation history.

Protocol 1 timestamps have whole-second resolution and delivery can arrive out of order. Statuses
with the same timestamp are applied in arrival order, with live statuses taking precedence over
equal-time launch snapshots. Resolving ambiguities within a second requires a producer-side ordering field.

### Hydration at launch

`JugglerApp` starts the hook server, then calls `sessions --json` once and replays every
`running` record through the same `handleStatus` path HTTP uses. That is what makes sessions
which started before Juggler launched appear. With "Restore running sessions at launch" off in
Settings, the replay is skipped and those sessions appear on their next hook event. Records whose binding already arrived live in
that startup window are skipped, so nothing is doubled and a session that ended between the
snapshot and the replay is not resurrected.

Startup consumer registration and the ledger read each have a 15-second timeout. The
[scripting listener](scripting.md) accepts commands once launch hydration, initial reconciliation and the silent snooze expiry sweep have completed,
including when replay is disabled or the ledger read fails.

Replay restores conversation-scoped Hide, Prio, indefinite backburner and timed snooze after stable
identity is available. Hidden rows still hydrate and update; list filtering happens in Juggler.
Backburner wakes only with the newer evidence described in
[session management](session-management.md#backburner-handling); ambiguous snapshots remain shelved.
Snoozed rows retain their actual busy phases; only fresh attributable
work evidence can clear snooze early when the preference is enabled. Idless statuses may update actual
phase without erasing attributed phase history. Deadline reconciliation is silent until startup hydration
and initial reconciliation finish, including when restoration is disabled or fails. See
[snooze handling](session-management.md#snooze-handling).

Records the user removed are skipped too. **Remove** in a row's context menu
(`SessionManager.dismissSession`) hides every hooklinesinker binding the row carried, with the
removal time, in `HiddenBindingStore` (UserDefaults key `hiddenSessionBindings`). Hydration skips
such a binding unless its record's `observedAt` is later than the removal, which catches activity
Juggler missed while it was not running. `observedAt` has whole-second resolution, so activity
missed in the same second as the removal stays hidden until the next event. An accepted live `running`
status for the binding reveals it and brings the row back, even if its timestamp precedes the dismissal time.
Automatic removals (terminal closed, session ended, tmux detached) hide nothing.

`HookServer.hydrate(from:)` prunes hidden bindings the snapshot no longer lists, but only when
the snapshot read the whole ledger: no skipped records and no problems other than sink, ingest
or sweep entries from the health log. A ledger that could not be read comes back as an empty
list with a problem, and pruning on it would bring every dismissed row back at the next launch.

Stale-binding suppression lives in Juggler rather than in hooklinesinker because the ledger is shared: deleting a
binding's record there would hide the session from every consumer, and the next hook would
recreate it anyway.

Remove/`HiddenBindingStore` is independent of durable Hide/`SessionDispositionStore`. New activity clears a
binding's removal suppression but does not unhide its conversation. The durable disposition follows
`(agent, agentSessionID)`, including another binding or pane for that same conversation.

### Recovering a missed conversation start

When a live status for a different conversation conflicts with a tracked local binding, `HookServer` checks
`sessions --json` in the background. Recovery requires a complete response that lists the incoming binding as the
only live claimant for the same terminal and tmux pane. Repeated statuses for that binding share the pending check.

A newer update to the current row invalidates its check, and a later conflict starts a fresh read. Ending or
detaching the incoming binding, closing its terminal, or resetting sessions also invalidates recovery. An end for
the old conversation can leave the pane vacant while recovery finishes. The result joins the hook event queue
before it updates the row, so earlier queued live hooks are processed first. The recovered row follows the same
disposition and notification rules as launch hydration.

### Reset Sessions

Settings → General → Reset Sessions runs `sessions reset --json` through
`HooklinesinkerClient.resetSessions()`, then `SessionManager.completeSessionReset()` clears the rows,
focus, cycling state, hook observations, stale-binding suppression and all stored Hide, Prio,
indefinite backburner and snooze dispositions after committing in-progress busy time
(`SessionReset.run`). hooklinesinker sends a `swept` event only for dead sessions and nothing
for live ones, so clearing the rows is Juggler's job. If the command exits nonzero, Juggler clears nothing and shows its stderr: rows
cleared while the ledger kept their records would come back at the next launch. A reset that
removed some records before failing on others leaves the rows of the removed ones until their
next event. The reset wipes the local ledger shared with every hooklinesinker consumer; sessions
on SSH hosts keep their remote ledgers and reappear with their next event.

Conversation notes and accumulated busy totals survive. The local reset happens only after the CLI succeeds;
a failed reset leaves rows, notes and dispositions unchanged locally, even if the shared CLI partly changed its ledger.

`sessions reset` first ships in a hooklinesinker release after 1.1.0. A Juggler build pinned to
1.1.0 shows the CLI's usage error instead, so the pin has to be bumped
(`just release` does this when a newer release is published) before a Juggler release that includes Reset Sessions.

### HookServer constraints

- Port: `7483` (overridable via `$JUGGLER_PORT`). The sink Juggler registers uses the same
  source `HookServer` binds to, so a test instance on another port points at itself.
- Max request size: **1 MB**.

## Hook Events

Claude Code fires these events; hooklinesinker registers all of them except `SubagentStop`.

| Event | When | Resulting phase |
|-------|------|-----------------|
| `SessionStart` | Session begins | `idle` |
| `UserPromptSubmit` | User sends prompt | `working` |
| `PreToolUse` | Before tool execution | `working` |
| `PostToolUse` | After tool execution | `working` |
| `PostToolUseFailure` | Tool failed | `working` |
| `SubagentStart` | Task agent spawned | `working` |
| `PermissionRequest` | Needs permission | `permission` |
| `PreCompact` | Context compaction | `compacting` |
| `Stop` | Agent finished normally | `idle` |
| `StopFailure` | Turn ended with an API error | `idle` |
| `SessionEnd` | Session terminated | *(removes the session)* |

## Known Quirks

### SubagentStop Fires After Stop

When Claude Code uses subagents (Task tool), the event sequence is:

**Expected:**
```
SubagentStart → [work] → SubagentStop → Stop
```

**Actual:**
```
SubagentStart → [work] → Stop → SubagentStop (5-10 seconds later)
```

The `SubagentStop` event fires **asynchronously after** the main `Stop` event, because subagent
cleanup happens in a background process.

**Impact:** If `SubagentStop` mapped to working state, it would overwrite the idle state from
`Stop`, making sessions appear stuck.

**Solution:** `SubagentStop` is not registered at all. The `Stop` event correctly indicates when
the session becomes idle.

### Stop Does Not Fire on API Errors

Claude Code fires `Stop` only on normal turn completion. On API errors (overloaded, rate limit,
authentication, billing, server, invalid request) it fires a separate `StopFailure` event
instead. User interrupts (ESC) and CLI crashes fire neither.

**Impact:** Without hooking `StopFailure`, sessions hit by API errors would stay stuck in
`working` forever.

**Solution:** Both `Stop` and `StopFailure` are registered and map to `idle`. ESC interrupts and
crashes are still unrecoverable from the hook layer.

### A stale SessionEnd must not remove the live session

Sessions are keyed by terminal pane, so `HookServer` compares the record's `session.id` against
the row's before removing it; a mismatch is ignored. This is what keeps an abandoned thread's
late `SessionEnd` from killing the session that replaced it in the same pane.

### Backburner State Persistence

Backburner intent persists by conversation identity. Hooks keep metadata current while preserving the shelved state;
live prompts or explicit Reactivate wake it (with an awaiting-user working-event exception for Antigravity).
Launch snapshots require strictly newer activity proof. See [backburner handling](session-management.md#backburner-handling)
for the evidence rules and invalid-count cases. Timed snooze has separate work-evidence and
deadline rules described in [snooze handling](session-management.md#snooze-handling).

## Configuration

The entries hooklinesinker writes into `~/.claude/settings.json` look like this:

```json
{
  "hooks": {
    "SessionStart": [{"hooks": [{"type": "command", "command": "~/.local/share/hooklinesinker/bin/hooklinesinker ingest --agent claude --event SessionStart", "timeout": 5}]}],
    "PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "… ingest --agent claude --event PreToolUse", "timeout": 5}]}]
  }
}
```

The installer reconciles **its own** generated group and preserves unrelated settings and hooks;
a structurally unfamiliar `settings.json` is reported as `unsupported` and left alone rather than
rewritten. Read the current state with `hooklinesinker hooks status --agent claude --json`.

## Debugging

```bash
hls=~/.local/share/hooklinesinker/bin/hooklinesinker

$hls doctor                                  # version, hook drift, ledger faults
$hls sessions --json                         # what Juggler hydrates from
$hls sessions reset                         # what Reset Sessions runs (clears the ledger)
$hls hooks status --agent claude --json      # registration + the exact commands
$hls consumers --json                        # who else shares these hooks

# Test the sink directly (the legacy shape Antigravity still uses)
curl http://localhost:7483/hook -X POST -d '{"agent":"test","event":"ping"}'
```

The in-app log viewer (Settings → Logs) shows what the hook server received.

## Uninstall / Reset

Settings → Reset integrations, `just reset-integration`, `just reset-all`, and Homebrew zap
all run `Resources/hooks/uninstall.sh`, which delegates to `integration_cleanup.py`:

1. `hooks status --agent codex --json`, to capture the trust keys **before** anything removes
   hooks (the keys are built from the group indexes hooks.json currently holds).
2. `hooklinesinker uninstall --consumer juggler` removes Juggler's registration, and
   removes the shared hooks and the promoted binary only if Juggler was the **last** consumer.
   Another tool (e.g. ringleader) still using them keeps them installed.
3. A fresh status read confirms whether the Codex hooks were removed. Only then does
   `codex_config_cleanup.py` remove matching canonical trust entries from `config.toml`.
   Remaining consumers keep their trust; a failed or ambiguous status read preserves it.
4. The cleanup script clears everything else Juggler owns: the
   Kitty watcher, Antigravity hooks, the Automation (Apple Events) permission via `tccutil`,
   and — through `codex_config_cleanup.py` — pre-migration trust entries written over the old
   `notify.sh` command.

Shared configuration writes preserve symlinks and file permissions. Invalid JSON reports a failure and preserves that integration's files and recovery backup; cleanup continues for the other integrations and exits nonzero. Successful cleanup deletes stale Juggler recovery backups. Shared tmux settings remain.

See [Homebrew distribution](homebrew.md) for install, upgrade, and zap behavior. `just test-packaging` exercises cleanup against temporary directories without launching Juggler or resetting system permissions.

---

[← Back to Tech Overview](overview.md)
