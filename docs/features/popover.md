# Menu Bar Popover

The menu bar popover is Juggler's primary interface, accessible by clicking the menu bar icon.

## Layout

```
┌──────────────────────────────────────┐
│  Juggler                     ⚙️  📋  │  ← Header with settings & window buttons
├──────────────────────────────────────┤
│  [ Fair ][ Prio ][ Static ][ Grouped ]│  ← Queue mode picker
├──────────────────────────────────────┤
│  ◉ my-feature                   idle │  ← Highlighted (currently active) row
│  ◉ api-server                   idle │
│  ◉ data-pipeline             working │
│  ◉ juggler                backburner │
├──────────────────────────────────────┤
│  ↑/↓ navigate  L backburner  …       │  ← Shortcut hints
└──────────────────────────────────────┘
```

## Header

- **Title:** "Juggler"
- **Settings button** (⚙️): Opens Settings window
- **Window button** (📋): Opens Session Monitor window

## Queue Mode Picker

Segmented control to switch between queue modes:
- **Fair**: Return-to-idle goes to bottom
- **Prio**: Return-to-idle goes to top
- **Static**: Start-time order by default
- **Grouped**: Sessions grouped by window

See [Cycle Sessions](cycle-sessions.md#queue-modes) for details.

## Session List

Each row shows:
- **State icon**: an SF Symbol per state (idle/permission, working, backburner, compacting)
- **Display name**: Project folder name or custom name
- **SSH badge**: an "SSH" tag for remote sessions (hover shows user@host)
- **State label**: "idle", "working", "backburner", etc.
- **Snooze deadline**: Clock and compact local date/time while snoozed, including during work
- **Prio marker**: a thin orange bar on the leading edge for [prio sessions](main-window.md#prio-sessions), in Fair mode only

The currently active / keyboard-selected row is shown with a highlight background rather than a separate marker.

The list shares [Show Hidden](main-window.md#hide-and-show-hidden) with the monitor. It defaults off each launch;
when on, hidden rows retain their order, render dimmed with a passive eye-slash marker, and permit explicit click
or `Return` activation. A hidden session you are focused in is listed temporarily, as in the
[monitor](main-window.md#hide-and-show-hidden). Each time the popover opens it selects the actual focused listed row when there is one. Hide/Unhide
(`E`) and Show Hidden (`⌘E`) are monitor-only; the popover has no controls or bindings for them.

The popover grows with its rows up to `MenuBarLayout.sessionListMaxHeight`, then the list scrolls. Opening the popover, keyboard navigation and reordering scroll the selected row into view.

### Row Coloring

When enabled (Settings > Highlighting > Session List), the currently highlighted row is drawn in a color from a 5-color palette. Only one row is highlighted at a time, and the same color is applied to the terminal tab/pane. See [Highlight Color](highlight-color.md) for the rules that govern when the color changes.

## Menu Bar Icon

Left-clicking the icon opens the popover; right-clicking opens a menu with **Open Juggler**, **Settings…**, **Check for Updates…**, and **Quit**.

The icon also reflects iTerm2 daemon health:

- **Normal**: full opacity, no tooltip.
- **Connecting**: tooltip "Connecting to iTerm2…".
- **Waiting for iTerm2**: dimmed to 50% opacity, tooltip "Waiting for iTerm2 - make sure it's running and the Python API is enabled."
- **Failed**: tinted red, tooltip "iTerm2 integration unavailable." plus the failure reason.

## Interactions

### Click

Single click on a session row:
- Activates the session in the terminal (iTerm2, Kitty, or WezTerm)
- Focuses the corresponding tab and pane
- Optionally highlights the tab/pane (if enabled)
- Closes the popover

### Keyboard Navigation

When popover is focused:
- `↑`/`↓` or `J`/`K`: Navigate session list
- `Return`: Activate selected session
- `L`: Backburner selected session (replace any snooze deadline)
- `R`: Rename selected session
- `M`: Edit note for selected session
- `S`: Snooze or edit snooze for selected session
- `Shift+L`: Reactivate selected (if backburnered or snoozed)
- `H`: Reactivate all manually backburnered

### Context Menu (Right-Click)

- **Rename**: Set custom display name
- **Edit Note…**: Edit the session's note
- **Snooze…** / **Edit snooze…**: Open the [snooze editor](cycle-sessions.md#snooze) for the clicked row
- **Backburner** / **Reactivate**: Manually shelve/reactivate; snoozed rows offer both actions to convert to indefinite backburner or clear the deadline
- **Remove**: Suppress a stale row and its hooklinesinker bindings, including after restart, until new activity.
  This is separate from durable conversation Hide; see [hydration](../tech/hooks.md#hydration-at-launch)

Notes are intentionally not shown in popover rows; use **Edit Note…** or `M` to view or change one.

## Shortcut Hints

Bottom section shows commonly used shortcuts:
- Navigation shortcuts
- Backburner and Snooze shortcuts
- Mode cycling shortcuts

Can be hidden via Settings > Shortcuts > Show Shortcut Helper.

Using Rename, Edit Note, Snooze, Backburner, or Reactivate from a row's context menu shows its keyboard equivalent at the top
center of the popover.

## Empty State

When no sessions are tracked:
```
┌──────────────────────────────────────┐
│  Juggler                     ⚙️  📋  │
├──────────────────────────────────────┤
│                                      │
│          No Sessions                 │
│                                      │
└──────────────────────────────────────┘
```

When every tracked row is hidden, Show Hidden is off and no hidden session is focused, the popover instead shows **"All Sessions Hidden"**
with **"Turn on Show Hidden in Session Monitor to see these sessions."**

---

[← Back to Overview](overview.md)
