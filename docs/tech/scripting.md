# Local scripting API

[Examples](#examples) · [Routes and snapshots](#routes-and-snapshots) ·
[Ordering](#ordering) · [Session updates and lifecycle](#session-updates-and-lifecycle) ·
[Controls](#controls) · [Errors and retries](#errors-and-retries) ·
[Socket access](#socket-access)

While Juggler is running, its versioned JSON API is available at
`~/Library/Application Support/Juggler/Scripting/api.sock`.

## Examples

Set up the helper in Bash or Zsh. The examples use `jq` and curl. The URL supplies the HTTP
host and path, and curl connects through the Unix socket. `-q` skips your curl configuration
and `--noproxy '*'` disables proxy routing.

```bash
socket="${JUGGLER_SOCKET:-$HOME/Library/Application Support/Juggler/Scripting/api.sock}"
api_url=http://localhost/v1
sessions_url="$api_url/sessions"

juggler_api() {
  curl -q --unix-socket "$socket" --noproxy '*' --http1.1 \
    --silent --show-error --fail-with-body "$@"
}
```

List all tracked sessions and their current state.

```bash
(
  set -o pipefail
  juggler_api "$sessions_url" | jq .
)
```

Backburner every Claude Code row from a fresh snapshot, including hidden rows.

```bash
(
  set -e
  set -o pipefail
  body=$(juggler_api "$sessions_url" |
    jq -ce '{ids: [.sessions[] | select(.agent == "claude-code") | .id], backburnered: true}')
  juggler_api -X PATCH -H 'Content-Type: application/json' --data-binary "$body" \
    "$sessions_url" | jq .
)
```

Rename, annotate, and prioritize a single session, then clear its note.

```bash
(
  set -e
  set -o pipefail
  id=$(juggler_api "$sessions_url" | jq -re '.sessions[0].id')
  juggler_api -X PATCH -H 'Content-Type: application/json' \
    --data-binary '{"customName":"Release PR","note":"waiting on CI","isPrioritized":true}' \
    "$sessions_url/$id" | jq .
  juggler_api -X PATCH -H 'Content-Type: application/json' \
    --data-binary '{"note":null}' \
    "$sessions_url/$id" | jq .
)
```

Set a timed snooze for a row from a fresh snapshot, then explicitly clear it.
Replace the illustrative timestamp with a future absolute deadline.

```bash
(
  set -e
  set -o pipefail
  id=$(juggler_api "$sessions_url" | jq -re '.sessions[0].id')
  juggler_api -X PATCH -H 'Content-Type: application/json' \
    --data-binary '{"snoozedUntil":"2030-01-01T12:00:00.123Z"}' \
    "$sessions_url/$id" | jq .
  juggler_api -X PATCH -H 'Content-Type: application/json' \
    --data-binary '{"snoozedUntil":null}' \
    "$sessions_url/$id" | jq .
)
```

Reactivate all indefinitely backburnered sessions while preserving timed snoozes, then fetch a
fresh snapshot and submit the reversed list of row IDs. Juggler applies the list according to the current mode. Run just the GET and
`jq` steps to preview the IDs for a reorder without changing the queue.

```bash
(
  set -e
  set -o pipefail
  juggler_api -X PATCH -H 'Content-Type: application/json' \
    --data-binary '{"all":true,"backburnered":false}' \
    "$sessions_url" >/dev/null
  body=$(juggler_api "$sessions_url" | jq -ce '{ids: (.sessions | map(.id) | reverse)}')
  juggler_api -X PUT -H 'Content-Type: application/json' --data-binary "$body" \
    "$sessions_url/order" | jq .
)
```

Read or update queue mode and monitor control-bar toggles.

```bash
(
  set -e
  set -o pipefail
  juggler_api "$api_url/controls" | jq .
  juggler_api -X PATCH -H 'Content-Type: application/json' \
    --data-binary '{"mode":"fair","permissionFirst":true,"showsHidden":true}' \
    "$api_url/controls" | jq .
)
```

## Routes and snapshots

| Method and path | Request | Response (`200`) |
|---|---|---|
| `GET /v1/sessions` | No body. | `ScriptSnapshot` |
| `PATCH /v1/sessions` | `{"ids":[...]}` or `{"all":true}` plus at least one of `backburnered`, `isHidden`, `isPrioritized`, `customName`, `note`, `snoozedUntil`. | `ScriptSnapshot` |
| `PATCH /v1/sessions/{id}` | At least one of `backburnered`, `isHidden`, `isPrioritized`, `customName`, `note`, `snoozedUntil`. | `ScriptSnapshot` |
| `DELETE /v1/sessions/{id}` | No body. Dismisses one row and hides its bindings from hydration. | `ScriptSnapshot` |
| `POST /v1/sessions/dismiss` | `{"ids":[...]}` or `{"all":true}`. Dismisses selected rows and hides their bindings from hydration. | `ScriptSnapshot` |
| `PUT /v1/sessions/order` | `{"ids":[...]}` with every current row ID exactly once, including hidden, working and backburnered rows. An empty array requires an empty queue. | `ScriptSnapshot` |
| `POST /v1/sessions/{id}/send-to-back` | No body. Moves an eligible row to the back of its waiting band in Fair or Prio mode. | `ScriptSnapshot` |
| `GET /v1/controls` | No body. | `ScriptControls` |
| `PATCH /v1/controls` | At least one of `mode`, `permissionFirst`, `autoNext`, `autoRestart`, `beacon`, `showsHidden`. | `ScriptControls` |

For batch `PATCH /v1/sessions` and `POST /v1/sessions/dismiss`, send exactly one selector
(`ids` or `all: true`), and `{"ids":[]}` is a no-op. In patch bodies, omitting a field leaves
it unchanged; `null` or whitespace-only text clears `customName` or `note`, while `null` is
rejected for non-nullable boolean, selector, and mode fields.

Set `snoozedUntil` to a future absolute timestamp, such as `2028-01-01T12:00:00.123Z`,
using the form `YYYY-MM-DDTHH:mm:ss[.SSS]Z` or an explicit numeric offset
(`+01:00`). Fractional seconds, when supplied, must contain one to three decimal digits.
The calendar date must exist, hours are 00–23, and minutes and seconds are 00–59 (including
the offset's minutes, with offset hours also 00–23). Leap seconds, timezone-less dates,
numeric JSON dates, higher fractional precision, year 0000 and malformed strings are rejected.
The normalized UTC timestamp must be between 0001-01-01T00:00:00.000Z and
9999-12-31T23:59:59.999Z inclusive and strictly later than the batch execution time.
Snapshots emit UTC timestamps with millisecond precision.
Set `snoozedUntil` to `null` to clear the deadline. A patch cannot contain both
`snoozedUntil` and `backburnered`.

A `ScriptSnapshot` returns the top-level `mode` (`fair`, `prio`, `static`, or `grouped`) and
`sessions` containing all tracked rows, including hidden rows, in the underlying queue order.
Optional fields are omitted when unavailable.

| Row field | Meaning |
|---|---|
| `id` | Opaque UUID for the live row. Use this field in write requests and `{id}` paths. |
| `agent` | Agent integration identifier, such as `claude-code`. |
| `state` | Effective state: `idle`, `permission`, `working`, `compacting`, or `backburner`. A waiting snoozed conversation reports `backburner`; a busy one reports `working` or `compacting` with its deadline. |
| `isHidden`, `isPrioritized` | Conversation flags for visibility and priority. |
| `isFocused` | `true` for the single currently resolved focused row, if any. |
| `terminalType` | Terminal identifier. The wire values are `iterm2`, `kitty`, `wezterm`, and `ghostty`. |
| `terminalSessionID` | Raw terminal session identifier, scoped to `terminalType` and updated on a binding move. Several tmux panes can share it. |
| `layoutPaneID` | Optional bare iTerm2 outer pane ID for matching against the host terminal layout. For remote tmux, it appears once Juggler has learned the local pane from focus, live iTerm2 verification, or a binding move. Several rows can share it. |
| `tmuxPane` | Optional tmux pane identifier. |
| `displayName` | Custom name, then tmux session name for tmux rows or tab name for other rows, then project folder. |
| `customName` | Optional user-set custom name. |
| `note` | Optional user-set note. |
| `snoozedUntil` | Optional snooze deadline in UTC with millisecond precision, omitted when no timed snooze is active. |
| `projectPath` | Project path reported for the session, which can refer to a remote host. |
| `terminalWindowName`, `terminalTabName` | Optional terminal window and tab names. |

Juggler issues a fresh UUID on row creation and when a pane's agent conversation changes
or first becomes known. A move of the same running hooklinesinker binding retains its UUID.
Discard saved IDs across app restarts and session resets.
Use terminal identifiers for layout matching and include every matching row's own `id`
in a permutation. [Snapshot fields](../../juggler/Models/ScriptSession.swift)

## Ordering

- **Fair and Prio** keep Idle (including permission), Working (including compacting),
  and Backburner in that sequence. Within each section, the submitted order takes precedence
  over both priority flags and permission-first placement.
- **Static** applies the submitted order as a flat list.
- **Grouped** collects rows by terminal window name, with `Unknown` for missing names.
  The first appearance of each group in the submitted list determines its position,
  and rows within a group follow the submitted order. Hidden rows count toward group
  placement before the view filters them. Later arrivals can interleave groups in a
  snapshot, while the monitor still groups rows by window and appends newly seen groups.

An order request arranges the current queue once. It preserves the mode, priority flags,
and state timestamps, and settles running section animations. Later hooks and UI changes use
the usual placement rules. Changing modes, clearing the queue, dismissing all rows, or using
Reset Sessions clears the scripted group order. An app restart starts with ordinary placement.

`POST /v1/sessions/{id}/send-to-back` moves an eligible waiting row to the bottom of its
waiting band in Fair or Prio mode without animation or focus changes. In Static or Grouped
mode, or for busy, backburnered, or hidden rows, it is an idempotent no-op returning `200`.

## Session updates and lifecycle

- **`backburnered: true`** parks selected rows in any other state, including busy rows, and
  accounts for elapsed busy time. It replaces a timed snooze with indefinite backburner.
  Re-sending `backburnered: true` on an indefinitely backburnered row keeps its original
  timestamp.
- **`backburnered: false`** moves selected indefinitely backburnered rows to `idle`.
  With an explicit `ids` selector (or a single-row PATCH), it also clears timed snoozes,
  restoring each row's latest hook state, including permission or an ongoing busy phase.
  With `{"all":true,"backburnered":false}`, Juggler clears indefinite backburner choices,
  including conversations with no current row, and preserves timed snoozes.
- **`snoozedUntil`** sets or replaces a timed snooze and removes any indefinite backburner.
  A timestamp with `all:true` applies to currently tracked conversations. Passing `null`
  clears timed snoozes and restores each row's latest hook state. With `all:true`, this
  also clears saved snoozes for conversations with no current row.
- **`isHidden`** and **`isPrioritized`** update conversation visibility and Fair-mode priority
  flags. Changing `isPrioritized` in Fair mode reconciles queue placement without animation.
- **`customName`** and **`note`** normalize whitespace and newlines (matching the UI editors).
  Passing `null` or whitespace-only text clears the value.
- **Dismiss (`DELETE /v1/sessions/{id}` and `POST /v1/sessions/dismiss`)** removes the
  selected rows, credits in-progress busy time, refreshes scripted window groups, and hides
  each row's hooklinesinker bindings from hydration until they report newer activity.
  Reset Sessions clears tracked rows and saved dispositions, including offline snoozes.

Juggler applies batches in current queue order. Dispositions, custom names, and notes for a
known conversation are shared across its tracked rows, so selecting one updates the others.
Rows whose conversation identity is still provisional are handled individually and retain
their scripted overrides if their real conversation identity arrives later. A batch uses one
transition timestamp and groups writes to the disposition, name, note, hidden-binding, and
busy-time stores.

Scripted changes skip transition animations and automatic activation. They preserve terminal
focus and reconcile the cycling position to its previous row when it is still eligible. Explicit
timed snooze set/clear is quiet. Later live activity continues to drive the usual updates and can wake a backburnered conversation.
Live timed expiry and verified new-work clears can produce the Session Unsnoozed notification.
Expiry can also trigger Auto Restart for the resulting eligible queue, independently of notification
settings. See [Snooze handling](session-management.md#snooze-handling).
The scripting routes only change Juggler's tracking state.
[Command implementation](../../juggler/Managers/SessionManager.swift)

## Controls

`GET /v1/controls` and `PATCH /v1/controls` read and update queue ordering and the monitor
control-bar toggles:

| Field | Type | Meaning |
|---|---|---|
| `mode` | string | Queue order mode: `fair`, `prio`, `static`, or `grouped`. |
| `permissionFirst` | boolean | Keep permission-waiting rows ahead of ordinary idle rows (Fair and Prio). |
| `autoNext` | boolean | Auto-advance to the next idle session when the current session becomes busy. |
| `autoRestart` | boolean | Auto-activate a newly idle session when no session is waiting. |
| `beacon` | boolean | Show the floating beacon overlay on activation. |
| `showsHidden` | boolean | Show hidden rows in the session list. |

Updating `mode` or `permissionFirst` to a new value cancels running section animations and
reorders the queue synchronously while preserving cycling navigation. Updating only
non-ordering toggles leaves the current order and any running animations intact.

Notification preferences, including automatic unsnooze and the shared sound setting, are configured
in Settings.

## Errors and retries

| HTTP status | JSON `error` | Meaning |
|---|---|---|
| 400 | `invalid_request` | Malformed request or JSON, wrong shape, empty patch, unknown or duplicate key, invalid value, or repeated ID. |
| 404 | `not_found` | Unknown path or non-UUID session path segment. |
| 405 | `method_not_allowed` | Wrong method for a known path. The response includes `Allow`. |
| 409 | `stale_sessions` | A supplied ID is no longer current, or an order omits a current row. |
| 413 | `request_too_large` | Request head exceeds 16 KiB, including its delimiter, or the declared body exceeds 1 MiB. |
| 417 | `expectation_failed` | Request uses the unsupported `Expect` header. |
| 500 | `internal_error` | The server could not complete its response. |
| 503 | `not_ready` | Startup restoration has yet to finish. Retry after a short delay. |

Errors use the shape `{"error":"stale_sessions"}`. Use a fresh GET and recalculate after
a 409. Juggler validates the entire request against the live rows before applying it as one
operation. A future snooze timestamp is validated with the same execution timestamp for the entire
patch, even when the selection is empty. The IDs check membership only. A hook or UI action can
change state, mode, or order between requests while all IDs remain valid. Juggler uses the state and mode at the
time it applies the command. An `all` selection likewise uses the rows present at execution.

The reactivate-then-order example makes two independent writes. If the order conflicts,
fetch and recompute that order without reactivating again. If a response is lost, check
the current snapshot before retrying because the write may already have taken effect.

## Socket access

The listener is independent of the hook server and accepts one HTTP/1.1 request per connection.
Send a valid `Host` header. Writes require UTF-8 JSON with `Content-Type: application/json`
and an exact `Content-Length`. Send fixed-length bodies and omit `Transfer-Encoding` and
`Expect`. Payloads must be flat JSON objects without duplicate keys, unknown keys, trailing
commas, or NUL bytes. The listener admits at most 16 clients and gives each five seconds to
complete. An excess or timed-out connection can close without a JSON response.
[HTTP parser](../../juggler/Services/ScriptingAPI.swift)

Access relies on filesystem permissions. The `Scripting` directory must belong to Juggler's
user, have mode `0700` and have no extended ACL. Processes with that user's filesystem
access can read session metadata and issue writes through the socket without credentials.
Keep access local and give it only to trusted programs.

Juggler takes a per-socket lock and records the socket inode through an `.owner` hard link.
Shutdown removes only the socket entries it owns. Startup reclaims a stale socket only
when the owner marker matches and a connection attempt is refused. An unmarked existing
socket, unsafe path, or live listener prevents startup of the scripting listener.
The socket path must fit the macOS Unix socket byte limit. A test instance with a valid
`hookPort` override uses `api_<port>.sock` in the same directory.
[Listener and filesystem checks](../../juggler/Services/ScriptingServer.swift)
