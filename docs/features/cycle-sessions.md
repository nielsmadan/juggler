# Cycle Sessions

The core feature of Juggler: cycling through agent sessions (Claude Code, OpenCode, Codex, Pi, Antigravity) using global hotkeys.

- [Global shortcuts and Session Menu](#global-shortcuts)
- [Cycling behavior](#cycling-behavior)
- [Queue modes and scripted queue actions](#queue-modes)
- [Sectioned display and Cycle Back Undo](#sectioned-display)
- [Backburner](#backburner)
- [Snooze](#snooze)
- [Terminal highlighting](#terminal-highlighting)
- [Send to Back](#send-to-back)
- [Go to Next on Backburner](#go-to-next-on-backburner)
- [Permission First, Auto-Advance and Auto-Restart](#permission-first-auto-advance-and-auto-restart)

## Global Shortcuts

| Shortcut | Action |
|----------|--------|
| `⇧⌘K` | Cycle forward through sessions |
| `⇧⌘J` | Cycle backward through sessions |
| `⇧⌘L` | Backburner current session |
| `⇧⌘O` | Send current session to the back of its queue |
| `⇧⌘H` | Reactivate all manually backburnered sessions |
| `⇧⌘E` | Activate session from last notification |
| `⇧⌘M` | Session menu for the focused tracked session |
| `⇧⌘;` | Show session monitor window |

All shortcuts are customizable in **Settings > Shortcuts**.

## Session Menu

Press `⇧⌘M` from any app to open the session menu for the uniquely focused tracked session in an active terminal.
Juggler does not guess or fall back to another session: if no active terminal has exactly one focused tracked
session, it shows **"No Active Session"**.

The menu appears over the centre of the frontmost window, styled like the beacon. It shows the session's name, agent,
state, snooze deadline, prio and hidden markers, note, and the details the monitor's row slots can show (folder, branch, titles, model,
effort, permission mode, current tool, last problem, subagents, context, turns, run time). Juggler stays in the
background, so the terminal keeps focus once the menu closes.

| Action | Default key | Effect |
|--------|-------------|--------|
| Prio | `Y` | Toggles prio and closes. Fair mode only; disabled in the other modes. |
| Hide | `E` | Toggles hidden and closes. Hiding activates the next waiting session (or shows "All At Work" when none remain); unhiding never activates. |
| Rename | `R` | Opens a name field; `Return` saves, **Clear** removes the custom name. |
| Note | `M` | Opens a note field; `Return` saves. |
| Snooze… / Edit snooze… | `S` | Opens the [snooze editor](#snooze). |

The keys are the Session List and Session Monitor shortcuts, so rebinding them in **Settings > Shortcuts** changes
the menu too. Other monitor shortcuts do nothing while the menu is open. One change closes the menu. `Escape` steps
back from a name, note or snooze editor to the menu and closes the menu itself; `Control-C` or clicking elsewhere closes it
from anywhere. Command shortcuts such as `⌘Q` are ignored while it is open, apart from cut, copy, paste, select all,
undo and redo in a field.

Notes and custom names are stored with the coding-agent conversation, so resuming the same conversation restores
them. Starting a new conversation in the same terminal pane does not inherit the old note or name. If a new conversation takes over the pane
while the menu is open, a note or snooze can still save to the original conversation when its identity is known; other actions report
**"Session No Longer Available"**.

Pressing the shortcut again for the same conversation closes the menu; pressing it from a different focused session
retargets the menu to that session.

## Cycling Behavior

### What Gets Cycled

Only non-hidden sessions in **cyclable states** are included:
- `idle` - Waiting for user input
- `permission` - Waiting for user permission

Sessions in these states are **excluded** from cycling:
- `working` - Claude is actively working
- `compacting` - Context compaction in progress
- `backburner` - Manually backburnered or snoozed while waiting

Snoozed rows are excluded even while working or compacting. Hidden rows are excluded in every queue mode, even when Show Hidden reveals them. Auto-advance, Auto-restart,
Send to Back and cycle-derived activation use the same exclusion. A focused hidden terminal remains tracked so
cycling can move away from it; global Backburner and Send to Back do nothing while that row is focused.
Revealed hidden rows can still be activated explicitly by click or `Return`; see [Hide and Show Hidden](main-window.md#hide-and-show-hidden).

### Cycle Order

The order of sessions depends on the **Queue Mode** setting.

In Fair and Prio modes, cycling forward from a working or compacting session starts at the first eligible session in the waiting queue.

When focus isn't on a tracked session, for example after you quit the session you were in, cycling forward starts at the first cyclable session and cycling backward starts at the last.

### Stale Sessions

If activation lands on a session whose terminal tab/pane no longer exists, Juggler removes that session and silently advances to the next live one. Only the successful landing (or "All At Work" when none remain) is surfaced.

## Queue Modes

Juggler offers four queue ordering modes, selectable via the segmented control in the popover or main window:

### Fair

- Return-to-idle session goes to the **bottom**
- Prio sessions (`Y` in the Session Monitor) instead go to the bottom of a prio group at the **top**, oldest first; see [Prio sessions](main-window.md#prio-sessions)
- Cycling starts from the top
- Best for: Fair rotation across sessions

### Prio

- Return-to-idle session goes to the **top**
- Cycling starts from the top
- Best for: Prioritizing fresh sessions

### Static

- Defaults to start-time order
- No automatic reordering on state changes
- Best for: Manual organization

### Grouped

- Defaults to terminal windows in name order, with sessions in start-time order within each window
- Sessions from the same window appear together
- Best for: Organizing by workspace

### Scripted Queue Actions

A script can set the live queue order once in any mode. Fair and Prio keep the Idle, Working and Backburner
sections and follow the requested order within each section, overriding Prio and Permission First placement
for that reorder. Static uses the requested order directly. Grouped keeps sessions from the same window
together and orders windows by their first appearance in the request. Later arrivals and state changes
follow the current mode's placement rules.

Scripts can also patch session flags and metadata (backburner, snooze, hide, prioritize, rename, note),
dismiss rows, send a row to the back of the queue, or switch queue mode and monitor controls without
triggering automatic terminal activation.
See the [local scripting guide](../tech/scripting.md) for commands and selection rules.

## Sectioned Display

Sessions are grouped into sections based on state:

```
┌─────────────────────────────┐
│ Idle                        │  ← Cyclable sessions
│   ● my-feature              │
│   ● api-server              │
├─────────────────────────────┤
│ Working                     │  ← Working / compacting sessions
│   ○ data-pipeline           │
├─────────────────────────────┤
│ Backburner                  │  ← Deprioritized
│   ◐ old-project             │
└─────────────────────────────┘
```

Sectioned display applies in Fair and Prio modes; Static mode is a flat list and Grouped mode groups by terminal window.

### Cycle Back Undo

Within 5 seconds of a forward cycle, cycling back returns to the session you came from — even if it started working in the meantime — unless focus moved elsewhere, or the origin was hidden, backburnered or snoozed. Snoozing either the origin or target invalidates an outstanding undo.

## Backburner

Backburner allows temporarily removing a session from the cycling queue without closing it.

### Actions

- **Backburner** (`⇧⌘L`): Move current session to indefinite backburner, replacing any snooze deadline
- **Reactivate All** (`⇧⌘H`): Move all manually backburnered sessions back to idle (timed snoozes stay scheduled), then activate the first eligible session in the resulting queue order. Hidden sessions stay hidden and are skipped. It also clears the stored backburner of conversations that are not currently running, so they resume idle later. If no live rows were manually backburnered, show "No Backburnered Sessions"; if none are eligible after restoration, show "No Sessions to Cycle". The session-list `H` action restores states and leaves activation to the Auto-restart setting.

The global Backburner acts on the session focused in the frontmost terminal and shows **"No Active Session"** when there is none — another app or the Session Monitor is frontmost, or the focused pane is untracked or hidden.

### Behavior

- Backburnered sessions:
  - Show with `◐` icon
  - Excluded from cycling
  - Don't trigger notifications
  - Can still be clicked to activate
- When backburnering a working session:
  - Session moves to backburner section
  - Stays backburnered even when Claude finishes (hooks don't override)
  - A prompt submission or explicit reactivation exits backburner; Antigravity can also wake on a working event when it was awaiting the user when shelved
- Backburner follows the conversation across relaunches and duplicate rows. Launch hydration wakes it only with
  newer evidence of user activity; ambiguous snapshots stay shelved. See [backburner handling](../tech/session-management.md#backburner-handling).
- Hide and backburner are independent: reactivating a hidden conversation does not unhide it.

### Use Cases

- Deprioritize sessions you'll return to later
- Focus on a subset of active sessions
- Shelve sessions that are waiting but not urgent

## Snooze

Snooze is timed shelving. Press `S` in the [Session Menu](#session-menu) (`⇧⌘M`), monitor or
popover. The popover row context menu and configurable monitor row button also offer **Snooze…**
or **Edit snooze…**. The editor targets the selected or clicked conversation and shows its
current deadline when one exists.

- An unsnoozed session opens with an empty field and presets (15 minutes, 1 hour, 4 hours,
  tomorrow at 9am, 1 week). Type to filter or enter a new deadline. Prefixes such as
  `tom`, `next m` and `2 h` offer completions.
- A snoozed session opens with the literal **Clear snooze** fully selected. Return clears it
  immediately, or type over the text to reschedule. Use Up/Down to select a suggestion,
  Return or click to commit it, and Escape to cancel or return to the Session Menu.
  Each deadline suggestion previews its concrete local date, time and UTC offset.
- In any snooze editor, the default `⌃M` snoozes for 1 minute, `⌃H` for 1 hour, and `⌃D` for
  1 local calendar day. These shortcuts immediately set or replace the deadline, measured
  from the time of the key press. The Quick Snooze legend follows the bindings in Settings > Shortcuts.
- Invalid, past or zero-length deadlines cannot be saved (including a suggestion that expires
  before confirmation). Clear is an explicit choice; invalid input never clears a snooze.

Accepted input ignores case and extra whitespace.

| Input | Meaning |
|-------|---------|
| `15m`, `in an hour`, `1h 30m` | Elapsed minutes/hours, including combined units |
| `2 days`, `1 week` | Local calendar days/weeks, preserving time of day |
| `tomorrow`, `day after tomorrow at 2pm` | Relative calendar date |
| `Mon`, `next Monday 14:30` | Upcoming occurrence, with "next" skipping the current day |
| `2027-12-25`, `25 Dec`, `Dec 25 2027 at 9am` | Explicit dates (English month names accepted) |
| `12/25` (US locale), `25.12` (German locale) | Numeric calendar dates in local date order |

Calendar dates without a time use 9am local time; dates without a year choose the next valid
future occurrence. Nonexistent local times (such as a skipped hour during daylight saving)
are rejected. An ambiguous repeated clock time selects the earlier future occurrence.

### Behavior

- Snooze follows the agent conversation across duplicate rows, terminal relocation and
  relaunches. A new conversation in the same pane starts without the old snooze. Hide and
  prio are independent and survive snoozing and reactivation.
- While snoozed, waiting states appear in Backburner, while working and compacting retain
  their state and busy-time accounting. All snoozed rows show a clock and deadline and
  remain outside cycling, automatic activation, Send to Back and notifications. Explicit
  click or Return activation remains possible.
- **Clear snooze when session starts working** (Settings > General > Backburner, on by
  default) clears snooze on new work, including fresh work after an already-busy session
  was snoozed. Repeated reports of existing work and permission requests leave it scheduled.
  With the setting off, subsequent work retains the deadline and the next waiting state
  returns to Backburner.
- Setting or rescheduling from the focused Session Menu honors **Go to next session on
  backburner** if the edited conversation is still focused. List and scripted snooze edits
  leave terminal focus unchanged.
- At expiry Juggler restores the latest actual state and normal queue placement. Both live
  expiry and automatic clearing on live new work can send a dedicated
  [Session Unsnoozed notification](notification.md#session-unsnoozed), including for busy rows.
  Auto-restart can select the first eligible returning row on expiry if the waiting queue was
  empty, subject to normal focus checks. Startup removes overdue snoozes quietly, including
  ones whose deadline passed while Juggler was closed. Live expiry also reconciles after
  wake or a clock change.
- Clearing snooze manually (including Reactivate Selected, `Shift+L`) quietly restores the
  actual state with no notification or automatic focus move. Backburner (`L` or `⇧⌘L`) converts
  timed shelving to indefinite shelving. Reactivate All (`H` or `⇧⌘H`) only clears manual
  backburner. Reset Sessions clears saved snoozes as well.

See [snooze handling](../tech/session-management.md#snooze-handling) for persistence and
scheduling and [local scripting](../tech/scripting.md) for API controls.

## Terminal Highlighting

When cycling to a session, Juggler can highlight the terminal tab/pane (iTerm2 and Kitty) to make it easy to find (WezTerm sessions activate normally but aren't highlighted — WezTerm exposes no external tab/pane coloring):

### Tab Bar Highlighting

- Flash the tab with a color
- Configurable duration (1, 2, 3, or 5 seconds)
- Optional: Use cycling colors - see [Highlight Color](highlight-color.md) for the full rule set.

### Pane Background Highlighting

- Flash the pane background with a color
- Useful for split pane layouts
- Independent enable and duration; shares the single "Use cycling colors" toggle with tab highlighting

A single "Use cycling colors" toggle governs both tab and pane; highlighting can also be enabled/disabled per trigger (hotkey cycling, session select, notification click). Settings in **Settings > Highlighting**.

## Send to Back

`⇧⌘O` (or `o` in the session window) moves the current session to the bottom of its queue and jumps to the top of the queue: the longest-waiting session in Fair, the freshest in Prio, and permission prompts first when Permission First is on (oldest first in Fair, newest first in Prio). Working from the top therefore steps through the queue in order, and sending off a session you picked from the middle takes you back to the top instead of further down. A prio session sent back stays at the back of its band until it next goes idle. Available in Fair and Prio only.

The global shortcut shows "Only 1 Session" when the sole eligible session is sent back to itself. Like Backburner, it acts on the session focused in the frontmost terminal and shows **"No Active Session"** when there is none.

## Go to Next on Backburner

When enabled (default), backburnering jumps to the next waiting session. The focused Session Menu also uses this option when setting a snooze. In Fair and Prio that is the top of the queue, as with Send to Back; in Static and Grouped it is the next session in list order. This allows rapid triage: backburner current, immediately see next.

The global Backburner shortcut shows "Backburnered" when jumping is disabled or no live eligible target remains.

Setting in **Settings > General > Backburner**.

## Permission First, Auto-Advance, and Auto-Restart

Three control-bar toggles (also bindable as Session List shortcuts) change cycling behavior:

- **Permission First**: in Fair and Prio modes, keep permission sessions ahead of idle sessions while preserving the selected queue order within each group.
- **Auto-advance**: when the current session goes busy, cycle to the next idle session.
- **Auto-restart**: when the waiting queue was empty and a session becomes eligible, jump to it subject to focus checks (including live snooze expiry).

---

[← Back to Overview](overview.md)
