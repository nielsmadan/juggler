# Notifications

Juggler uses macOS system notifications to alert users when sessions need attention.

## Notification Types

### Session Idle

Triggered when a session transitions to idle state (waiting for user input).

- **Title:** "Session Idle"
- **Body:** Session display name (project folder or custom name)
- **When:** Claude finishes a response and waits for next prompt

### Permission Required

Triggered when a session requests user permission to proceed.

- **Title:** "Permission Required"
- **Body:** Session display name
- **When:** Claude needs approval for a tool use or action

### Session Unsnoozed

Triggered when a visible conversation's timed snooze ends automatically.

- **Title:** "Session Unsnoozed"
- **Body:** Session display name
- **When:** A live snooze deadline expires, including while the session is busy, or a live hook clears snooze on verified new work

Each automatic unsnooze sends at most one notification per conversation. Live expiry
processes eligible waiting rows in queue order before busy rows. The automatic-unsnooze
preference controls this alert independently of idle and permission preferences. Disabling it
keeps the unsnooze transition quiet even when idle and permission alerts are on. Later actual
idle or permission transitions follow their own preferences. All notification types share the
sound setting. Automatic clears of hidden conversations, offline expiry, startup and explicit
clears (including via scripts) are quiet. New-work clears inferred from snapshots, an arriving
row's already-overdue snooze, and expiry of the incoming reconciled row are quiet. An expiry
batch triggered by reconciliation can still notify for other due live rows, including a
duplicate of the reconciled conversation. Eligible waiting expiry can independently trigger
Auto-restart if the waiting queue was empty, subject to normal focus checks.

## Settings

All notification settings are in **Settings > General > Notifications**:

| Setting | Default | Description |
|---------|---------|-------------|
| Notify when session becomes idle | On | Send notification on idle state |
| Notify when session needs permission | On | Send notification on permission state |
| Notify when session is automatically unsnoozed | On | Send notification on automatic unsnooze |
| Play sound | Off | Play system sound with notifications |

## Behavior

- Notifications are sent once per state transition, not repeatedly: a session that is already idle
  or waiting for permission does not notify again when its agent reports the same state (for example
  while a subagent keeps working during a permission prompt)
- Backburnered, snoozed and hidden sessions do not trigger notifications, even with Show Hidden on
- Clicking a notification activates the corresponding session in the terminal (iTerm2, Kitty, or WezTerm)
- A global hotkey (Shift+Cmd+E by default) jumps to the session from the most recent notification, even after the banner is dismissed
- Notifications respect macOS Do Not Disturb settings
- Hiding or snoozing invalidates banners already created for that row and its Last Notification target. Clicking an old banner
  cannot activate it, even after Unhide or clearing/expiring the snooze. Removing or replacing the conversation also invalidates its target.

## Implementation Notes

- Uses `UNUserNotificationCenter` for macOS notifications
- Sound uses system notification sound when enabled
- Notification permission requested on first launch if needed
- Delivery callbacks and activation recheck the same generation-bound conversation target; stale completions cannot
  become Last Notification. See [activation and notifications](../tech/session-management.md#activation-and-notifications).

---

[← Back to Overview](overview.md)
