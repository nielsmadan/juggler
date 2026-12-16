# Local scripting API

[Examples](#examples) · [Routes and snapshots](#routes-and-snapshots) ·
[Ordering](#ordering) · [Batch state changes](#batch-state-changes) ·
[Errors and retries](#errors-and-retries) · [Socket access](#socket-access)

While Juggler is running, its versioned JSON API is available at
`~/Library/Application Support/Juggler/Scripting/api.sock`.

## Examples

Set up the helper in Bash or Zsh. The examples use `jq` and curl. The URL supplies the HTTP
host and path, and curl connects through the Unix socket. `-q` skips your curl configuration
and `--noproxy '*'` disables proxy routing.

```bash
socket="${JUGGLER_SOCKET:-$HOME/Library/Application Support/Juggler/Scripting/api.sock}"
sessions_url=http://localhost/v1/sessions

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
    jq -ce '{ids: [.sessions[] | select(.agent == "claude-code") | .id]}')
  juggler_api -X POST -H 'Content-Type: application/json' --data-binary "$body" \
    "$sessions_url/backburner" | jq .
)
```

Reactivate all backburnered sessions, fetch a fresh snapshot, then submit the reversed list
of row IDs. Juggler applies the list according to the current mode. Run just the GET and
`jq` steps to preview the IDs for a reorder without changing the queue.

```bash
(
  set -e
  set -o pipefail
  juggler_api -X POST -H 'Content-Type: application/json' --data-binary '{"all":true}' \
    "$sessions_url/reactivate" >/dev/null
  body=$(juggler_api "$sessions_url" | jq -ce '{ids: (.sessions | map(.id) | reverse)}')
  juggler_api -X PUT -H 'Content-Type: application/json' --data-binary "$body" \
    "$sessions_url/order" | jq .
)
```

## Routes and snapshots

| Method and path | Request |
|---|---|
| `GET /v1/sessions` | No body. |
| `PUT /v1/sessions/order` | `{"ids":[...]}` with every current row ID exactly once, including hidden, working and backburnered rows. An empty array requires an empty queue. |
| `POST /v1/sessions/backburner` | `{"ids":[...]}` for selected rows or `{"all":true}` for all current rows. |
| `POST /v1/sessions/reactivate` | `{"ids":[...]}` for selected rows or `{"all":true}` for current rows and any saved backburner choices. |

Send exactly one of the specified fields in each write body. For either POST, `{"ids":[]}`
is a no-op. Each successful request returns HTTP 200 with a snapshot. The top-level `mode`
is `fair`, `prio`, `static`, or `grouped`. The `sessions` array contains all tracked rows,
including hidden rows, in the underlying queue order. Optional fields are omitted when unavailable.

| Row field | Meaning |
|---|---|
| `id` | Opaque UUID for the live row. Use this field in write requests. |
| `agent` | Agent integration identifier, such as `claude-code`. |
| `state` | `idle`, `permission`, `working`, `compacting`, or `backburner`. |
| `isHidden`, `isPrioritized` | Conversation flags for visibility and priority. |
| `terminalType` | Terminal identifier. The wire values are `iterm2`, `kitty`, `wezterm`, and `ghostty`. |
| `terminalSessionID` | Tracked terminal session identifier. Several tmux panes can share it. |
| `layoutPaneID` | Optional bare iTerm2 outer pane ID for matching against the host terminal layout. For remote tmux, it appears once Juggler has learned the local pane binding. Several rows can share it. |
| `tmuxPane` | Optional tmux pane identifier. |
| `displayName` | Custom name, then tmux session name for tmux rows or tab name for other rows, then project folder. |
| `projectPath` | Project path reported for the session, which can refer to a remote host. |
| `terminalWindowName`, `terminalTabName` | Optional terminal window and tab names. |

Juggler issues a fresh UUID on row creation and when a pane's agent conversation changes
or first becomes known. Discard saved IDs across app restarts and session resets.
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
the usual placement rules. Changing modes, clearing the queue, or using Reset Sessions
clears the scripted group order. An app restart starts with ordinary placement.

## Batch state changes

Backburner parks selected rows in any other state, including busy rows, and accounts for
elapsed busy time. Reactivate moves selected backburnered rows to idle. The `all` form of
reactivate also clears saved backburner choices for conversations with no current row.
Reset Sessions clears tracked rows and saved dispositions.

Juggler applies batches in current queue order. Backburner choices for a known conversation
are shared across its tracked rows, so selecting one can also change the others. Rows whose
conversation identity is still provisional are handled individually. A batch uses one transition
timestamp and groups writes to the disposition and busy-time stores.

Scripted changes skip transition animations and automatic activation. They preserve terminal
focus and reconcile the cycling position to its previous row when it is still eligible. Later
live activity continues to drive the usual updates and can wake a backburnered conversation.
The scripting routes only change Juggler's tracking state.
[Command implementation](../../juggler/Managers/SessionManager.swift)

## Errors and retries

| HTTP status | JSON `error` | Meaning |
|---|---|---|
| 400 | `invalid_request` | Malformed request or JSON, wrong shape, invalid UUID, or repeated ID. |
| 404 | `not_found` | Unknown path. |
| 405 | `method_not_allowed` | Wrong method for a known path. The response includes `Allow`. |
| 409 | `stale_sessions` | A supplied ID is no longer current, or an order omits a current row. |
| 413 | `request_too_large` | Request head exceeds 16 KiB, including its delimiter, or the declared body exceeds 1 MiB. |
| 417 | `expectation_failed` | Request uses the unsupported `Expect` header. |
| 500 | `internal_error` | The server could not complete its response. |
| 503 | `not_ready` | Startup restoration has yet to finish. Retry after a short delay. |

Errors use the shape `{"error":"stale_sessions"}`. Use a fresh GET and recalculate after
a 409. Juggler validates the entire request against the live rows before applying it as one
operation. The IDs check membership only. A hook or UI action can change state, mode, or
order between requests while all IDs remain valid. Juggler uses the state and mode at the
time it applies the command. An `all` selection likewise uses the rows present at execution.

The reactivate-then-order example makes two independent writes. If the order conflicts,
fetch and recompute that order without reactivating again. If a response is lost, check
the current snapshot before retrying because the write may already have taken effect.

## Socket access

The listener is independent of the hook server and accepts one HTTP/1.1 request per connection.
Send a valid `Host` header. Writes require UTF-8 JSON with `Content-Type: application/json`
and an exact `Content-Length`. Send fixed-length bodies and omit `Transfer-Encoding` and
`Expect`. The listener admits at most 16 clients and gives each five seconds to complete.
An excess or timed-out connection can close without a JSON response.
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
