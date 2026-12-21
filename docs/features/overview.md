# Juggler - Product Overview

macOS menu bar app for navigating multiple Claude Code, OpenCode, Codex, Pi, and Antigravity sessions in iTerm2, Kitty, and WezTerm via global hotkeys.

**Target platform:** macOS 15.0+ (Sequoia), iTerm2, Kitty, WezTerm. **License:** MIT.

## What is Juggler?

Juggler monitors Claude Code, OpenCode, Codex, Pi, and Antigravity sessions running in iTerm2, Kitty, or WezTerm and provides global hotkeys to cycle through sessions needing attention. Users keep their existing terminal setup; Juggler adds keyboard-first navigation.

## Unique Selling Points

- Use your full-featured, existing terminal - keep your existing workflow.
- Full flexibility: any repo arrangement, any number of worktrees, any split-pane layout.
- Full keyboard controls for every UI element - never take your hands off the keyboard.

## Core Workflow

1. **Agent hooks** (Claude Code, OpenCode, Codex, Pi, Antigravity) notify Juggler when sessions change state
2. **Menu bar popover** shows listed sessions with their current state
3. **Global hotkeys** cycle through sessions needing attention (idle/permission)
4. **Backburner queue** allows deprioritizing sessions manually or [snoozing](cycle-sessions.md#snooze) until a chosen time
5. **[Hide](main-window.md#hide-and-show-hidden)** keeps conversations tracked without listing (except while you are in one), cycling or notifications

## Session States

| State | SF Symbol | In Cycle | Description |
|-------|-----------|----------|-------------|
| `idle` | `figure.wave` | Yes | Waiting for user input |
| `permission` | `figure.wave` | Yes | Waiting for user permission |
| `working` | `figure.run` | No | The agent is actively working |
| `compacting` | `arrow.3.trianglepath` | No | Context compaction in progress |
| `backburner` | `moon.zzz` | No | Manually deprioritized or snoozed while waiting |

Non-hidden, unsnoozed sessions in `idle` and `permission` states are included in the cycling queue. Hidden is independent
of these states; revealing hidden rows does not make them cycle-eligible. Snoozed working and compacting
sessions keep their actual state and show a deadline.

## Feature Documentation

- [Cycle Sessions](cycle-sessions.md) - Session cycling, queue modes, manual backburner and [snooze](cycle-sessions.md#snooze)
- [Scripted Queue Actions](cycle-sessions.md#scripted-queue-actions) - Read and organize the live queue from scripts
- [Session Interaction Specification](session-interaction-rules.md) - Agreed test requirements; includes behavior still to implement
- [Highlight Color](highlight-color.md) - Rules for the active-session highlight color
- [Notifications](notification.md) - Notification system and settings
- [Menu Bar Popover](popover.md) - Popover UI and interactions
- [Main Window](main-window.md) - Session monitor window
- [Beacon](beacon.md) - HUD overlay for cycle feedback
- [Onboarding](onboarding.md) - First-launch setup flow
- [Settings](settings.md) - Settings window reference

## Future Plans

- Stretch goal: Windows support

## Related Documentation

- [Tech Architecture](../tech/overview.md) - Technical implementation details
