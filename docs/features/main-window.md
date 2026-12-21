# Session Monitor Window

The Session Monitor is a standalone window providing an expanded view of tracked sessions with additional details and statistics. Hidden sessions are omitted until Show Hidden is enabled, except while you are working in one.

- [Opening the window](#opening-the-window)
- [Layout](#layout)
- [Empty state](#empty-state)
- [Control bar](#control-bar)
- [Sections](#sections)
- [Session cards](#session-cards)
- [Stats chart](#stats-chart)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Interactions](#interactions)
- [Window behavior](#window-behavior)

## Opening the Window

- **Global shortcut:** `⇧⌘;` (customizable)
- **From popover:** Click the window button (📋) in header
- **From menu bar:** Right-click menu bar icon > "Open Juggler"

## Layout

```
┌─────────────────────────────────────────────────────────────┐
│  [ Fair ][ Prio ][ Static ][ Grouped ] │ ⏩  ⟳  💡  👁       │  ← Control bar
├─────────────────────────────────────────────────────────────┤
│  Idle                                                        │
│  ┌─────────────────────────────────────────────────────────┐│
│  │ [icon] my-feature                       idle  [✎]      ││
│  │ [CC ]  📁 ~/Projects/my-feature      claude-opus-4 [💬]   ││
│  │        ⎇ feature/login               high                 ││
│  │        Finish the API error states                        ││
│  └─────────────────────────────────────────────────────────┘│
│  ┌─────────────────────────────────────────────────────────┐│
│  │ [icon] api-server                        idle  [✎]     ││
│  │ [CC ]  📁 ~/Projects/api-server      claude-opus-4 [💬]   ││
│  └─────────────────────────────────────────────────────────┘│
├─────────────────────────────────────────────────────────────┤
│  Working                                                     │
│  ┌─────────────────────────────────────────────────────────┐│
│  │ [icon] data-pipeline                   working [✎]     ││
│  │ [CC ]  📁 ~/Projects/data-pipeline   gpt-5          [💬]  ││
│  └─────────────────────────────────────────────────────────┘│
├─────────────────────────────────────────────────────────────┤
│ ▁▂▅▇ ▃ 2/4 busy, 1 backburnered, 1 hidden  busy time by day │  ← Stats chart
└─────────────────────────────────────────────────────────────┘
```

## Empty State

With no tracked sessions, the window shows a "No Sessions" placeholder: *"Start or continue a session and it will show up here. Codex and Antigravity sessions appear after your first message."*

With tracked rows that are all hidden and Show Hidden off, it shows **"All Sessions Hidden"** and
**"Turn on Show Hidden in Session Monitor to see these sessions."** The control bar remains available.

## Control Bar

A single bar at the top combines the queue mode picker with five toggle buttons:

- **Queue mode picker**: Fair / Prio / Static / Grouped.
- **Permission First** (`hand.raised.fill`) - In Fair and Prio modes, place permission sessions above idle
  sessions during normal queue updates. Static and Grouped disable this control. Scripts can set the order
  directly within each mode. [Scripted queue actions](cycle-sessions.md#scripted-queue-actions)
- **Auto-advance** (`forward.fill`) - Go to the next session when the current one goes busy.
- **Auto-restart** (`autostartstop`) - When the waiting queue was empty and a session becomes eligible, jump to it subject to focus checks, including on live snooze expiry.
- **Beacon** (`light.panel`) - Show the session-name beacon when cycling.
- **Show Hidden** (`eye.slash` when off, `eye` when on) - Reveal hidden rows in both the monitor and popover.

A dismissible hint ("Hover over buttons to show help.") appears below the bar until dismissed.
Using a control-bar toggle, queue-mode choice, or row action button shows a transient hint for its keyboard equivalent.
Directly selecting a queue mode suggests the shortest cycling direction (`Tab` or `Shift+Tab`).
Hints appear at the top center of the monitor window and remain above an open rename sheet.

## Sections

In Fair and Prio modes, sessions are grouped into three labelled sections - **Idle**, **Working**, and **Backburner**: each heading has a trailing divider, with an empty-state placeholder when it has no sessions. Static mode shows a flat list; Grouped mode groups sessions by terminal window.

### Idle Section

- Sessions in `idle` or `permission` state
- Highlighted when cycling

### Working Section

- Sessions in `working` or `compacting` state

### Backburner Section

- Sessions in `backburner` state, including snoozed waiting sessions

## Session Cards

Each session row shows:

| Field | Description |
|-------|-------------|
| **Agent column** | Terminal-type icon, agent initials, and an "SSH" badge for remote sessions (hover shows user@host) |
| **State icon + label** | Visual state indicator and its text label, centered in the area above the stats tabs |
| **Display name** | Name per the Session Title setting (default: parent / folder name) or a custom name |
| **Row actions** | Up to three compact, top-aligned buttons at the row's right edge, chosen in Settings (default rename, note, Hide/Unhide) |
| **Snooze deadline** | Clock and compact local date/time while snoozed, including during work; full deadline on hover and for accessibility |
| **Prio marker** | A thin orange bar on the row's leading edge for prio sessions, shown only in Fair mode |
| **Row details** | Up to four small labelled values in a 2x2 grid under the name; see below |
| **Note** | One tail-truncated line below the row details, shown only when a note exists |

The note button uses an outlined text bubble when empty and a filled bubble when a note exists. It opens a single-line editor; press `Return` to save or `Escape` to cancel. Rows without a note reserve no empty space.

Settings > General > Session Monitor has three action slots, each set to Rename, Note, Hide, Prio, Snooze or None. None
removes that button; with all three None the column disappears and the row gets its width back. Keyboard shortcuts
work whatever the slots show. The stack sizes its buttons to the available height without making the row taller;
the same section chooses the four row details and can shorten project paths under your home directory to `~/...`.

### Prio sessions

Press `Y` or use a Prio row action (`flag` / `flag.fill`) to mark a conversation as prio. In Fair mode a prio
session jumps the queue whenever it starts waiting: it lands below the other prio sessions at the top of its
waiting band, and above every plain session. With Permission First on, that happens separately in the permission
band and the idle band. Marking a waiting session moves it there at once; unmarking moves it just below the
remaining prio sessions. Send to Back still puts a prio session at the back of its band until it next goes idle.

Like Hide, prio follows the conversation across duplicate rows and relaunches. Other queue modes keep the flag
but ignore it: the marker is hidden, `Y` does nothing, and the Prio button is dimmed with a "Prio only applies in
Fair mode" tooltip.

### Hide and Show Hidden

Press `E` or use the right-edge `eye.slash` action to hide a row. Press `⌘E` or use the top-bar eye to reveal it;
the revealed row's action is `eye` (Unhide). Hidden rows keep their normal section and queue order, render at
55% opacity and carry a passive eye-slash marker labelled "Hidden session". Clicking one or pressing `Return`
activates it explicitly. Revealing it does not restore cycling, automatic activation, or notifications.

Hide follows the conversation across duplicate rows and relaunches. It is independent of idle, working,
permission, compacting and backburner state and snooze; updates and busy-time accounting continue. Show Hidden is shared
with the popover for this launch and defaults off at the next launch. It is not a saved preference.

When hiding removes the selection, selection moves to the next remaining row in rendered order, then the previous
one if there is no next row; an empty list clears selection. Turning Show Hidden off also repairs selection.
Focus synchronization prefers the actual focused row when it is listed, including a revealed hidden row.

Clicking into a hidden session's terminal pane lists that row temporarily, so it can be highlighted and
selected without turning on Show Hidden. It stays listed while focus stays in that pane, including while the
monitor or another app is frontmost, and drops out when focus moves to another pane. Hiding the row you are in
removes it until you focus another pane and come back. Only live focus from iTerm2 and kitty reveals a row
(WezTerm sends no focus events), and a terminal pane hosting several tracked tmux sessions reveals none of
them. A temporarily listed row is still hidden for cycling, automatic activation, notifications and global
commands.

### Row details

The grid has four slots: top left, top right, bottom left, bottom right. Each shows one value, chosen in Settings > General > Session Monitor > Row details. Defaults: Folder Path, Model, Git Branch, Effort. A value an agent does not report leaves its cell empty, so rows stay aligned. A grid row whose two slots are both None, or all four None, is not drawn.

Options: None, Folder Path, Folder Name, Parent / Folder Name, Tab Title, Window Title, Agent Session Title, Git Branch, Model, Effort, Permission Mode, Current Tool, Last Problem, Subagents, Context %, Turns, Run Time. Which agents report which values is in [Agent Session Metadata in Hooks](../reference/agent-session-metadata.md#row-slots-per-agent).

- **Permission Mode** shows labels such as Default, Plan, Accept Edits, Bypass, Auto, Don't Ask; unknown modes are split on `-` and `_` with each word capitalized.
- **Last Problem** shows the last failed turn, for example "Rate limited" or "Interrupted", until the next turn starts.
- **Subagents** and **Turns** are hidden at zero. Turns is the number of prompts the conversation has started, counted by hooklinesinker, so it is right even when Juggler starts mid-session and starts again at 0 after `/clear`. For Antigravity Juggler counts the turns it sees itself. OpenCode reports no turns.
- **Run Time** is how long the agent process has been running, refreshed every 30 seconds.
- **Current Tool** is the tool in use and clears when the turn ends. **Context %** shows "N% context".
- Cells truncate to one line (Folder Path at the beginning, preserving the final folders); hover shows the full text.
- The two columns are always equal width. `SessionSlotGrid` uses a custom `EqualColumnsLayout` rather than `Grid`, because a `Grid` sizes columns to their content and the left and right cells would drift between rows. Trailing reserves are padding inside the layout: both rendered grid rows leave room for the right-edge control rail, and the bottom row also uses the wider stats-tab reserve when needed. The stats reserve is `max(0, cornerWidth - rowHorizontalPadding) + 4` because the corner sits partly inside the row padding and 4 points keep text off the tab border (`SessionRowGeometry`). Whether a trailing cell is under 40 points is decided from measured widths, so a new row can draw one frame with that cell blank.
- The state badge is centered vertically in the space above the stats tabs, or in the full row when stats are off. The action stack is top-aligned in that area. When a right-hand cell would be narrower than about 40 points after its reserve, its text is hidden and appears on hover only.

When stats are enabled, each card shows up to two trapezoid tabs in its corner: a **"Turn"** tab with the live duration of the current working turn (only while the session is working or compacting), and an always-present **"Today"** tab with that session's total busy time for the day.

## Stats Chart

When enabled (Settings > General > Stats), the footer shows a bar chart of **busy time per day** (busy time summed across all sessions). Today is the rightmost bar and grows live; older days fall off the left edge. An overlay always reads **"X/Y busy, B backburnered, Z hidden"**, including when B or Z is zero, with a "busy time by day" caption. Y counts tracked rows that are neither hidden nor backburnered, X counts the working/compacting rows among them, B counts rows in the backburner state (including snoozed waiting rows) and Z counts hidden rows. Snoozed working/compacting rows count towards X and Y unless hidden; duplicate conversation rows count individually. Show Hidden does not change these counts or the chart's busy time. Bars use per-day palette colors when "Use cycling colors" is on, otherwise the custom bar color; the chart has no stop/pause controls.

## Keyboard Shortcuts

When window is focused (defaults shown; all configurable in Settings > Shortcuts):

| Shortcut | Action |
|----------|--------|
| `↑`/`↓` or `J`/`K` | Navigate sessions |
| `Tab`/`Shift+Tab` | Cycle queue mode forward/backward |
| `Return` | Activate selected session |
| `L` | Backburner selected (replace any snooze deadline) |
| `R` | Rename selected |
| `M` | Edit note for selected |
| `S` | Snooze or edit snooze for selected |
| `E` | Hide/Unhide selected |
| `⌘E` | Toggle Show Hidden |
| `Y` | Toggle prio for selected (Fair mode) |
| `Shift+L` | Reactivate selected or clear snooze |
| `H` | Reactivate all manually backburnered sessions |
| `B` | Toggle beacon |
| `P` | Toggle permission-first ordering |
| `A` | Toggle auto-advance |
| `Q` | Toggle auto-restart |

Hide/Unhide, Show Hidden and Prio use a monitor-only shortcut context with key repeat disabled. They are not consumed
in the popover; the other Session List bindings are shared. The monitor's shortcut helper lists both sets in one
"Shortcuts" section. Buttons show the corresponding transient shortcut hints.

## Interactions

### Click Session

- Activates session in the terminal (iTerm2, Kitty, or WezTerm)
- Focuses corresponding tab/pane
- Optionally highlights tab/pane

### Rename

- Click the trailing pencil button on a row, or use the Rename shortcut.
- Custom names persist when the same coding-agent conversation is resumed and apply to every row of that conversation, like notes.

### Notes

- Click the trailing bubble button on a row, or use the Edit Note shortcut.
- Notes persist when the same coding-agent conversation is resumed. A new conversation in the same terminal pane starts without the previous note.

### Snooze

- Press `S` on the selected row or use its configured Snooze clock button (filled when snoozed).
  The editor opens for that conversation. Return commits the selected suggestion; reopening
  selects **Clear snooze** so Return clears or typing reschedules.
- See [Snooze](cycle-sessions.md#snooze) for date entry, clearing and expiry behavior.

### Context Menu

Row context menus live in the popover (right-click a session row); the monitor window uses trailing action buttons
and keyboard shortcuts for rename, notes, Hide/Unhide, prio and snooze, plus keyboard shortcuts for backburner / reactivate.
The popover's **Remove** is separate stale-binding suppression: it removes a row until new activity, including
across restart. It does not set the conversation's durable Hide choice. See [hydration](../tech/hooks.md#hydration-at-launch).

### Scrolling

Juggler's scrollbars use square-ended thumbs and tracks and follow the macOS scroll bar visibility
preference throughout the app.

Keyboard navigation reveals the selected row. Global cycle shortcuts, including Cycle Back undo, reveal the row
after the terminal switch succeeds, even when the monitor isn't the active window. Focusing a tracked pane in
iTerm2 or Kitty also reveals its row if listed. WezTerm doesn't report manual pane focus.

These reveals scroll only as far as needed, leave an already visible row alone, and respect Reduce Motion.
If the target is moving between sections, the reveal waits for it to arrive. Grouped headings scroll with their
rows so a heading doesn't cover the revealed row.

In Fair and Prio, if you're at the top and not scrolling, a new head stays in view. If you've scrolled down,
a queue change won't pull you back to the top. An explicit row reveal takes priority over keeping the head visible.

## Window Behavior

- Remembers position and size across launches.
- Hidden title bar; content-sized window with standard close/minimize controls.
- Optionally quits the app when closed (Settings > General > "Quit when Session Monitor is closed").

### Dock icon

With "Show Juggler in Dock" on, the Dock icon shows while any Juggler window is open (the monitor, Settings,
About or onboarding), including a minimized one. It hides about 0.1 s after the last of them closes; reopening a
window within that delay keeps it. With the setting off, no window shows the Dock icon. The popover, beacon and
session menu are panels and never affect it.

---

[← Back to Overview](overview.md)
