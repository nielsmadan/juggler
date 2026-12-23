# Changelog

## 1.17.0 - 2026-12-23

### Features

- Add session snooze
- Improve snooze controls and scrollbars
- Add opt-in file logging and raw hook payload diagnostics
- Switch Antigravity hooks to hooklinesinker

### Fixes

- Trust verified live iTerm2 panes for remote tmux sessions

## 1.16.0 - 2026-12-19

### Features

- Let scripts reorder and backburner sessions
- Extend scripting API with session actions and controls

### Fixes

- Give Settings its own window size
- Follow sessions across tmux reattachments
- Update hooklinesinker to 1.8.0

## 1.15.0 - 2026-12-15

### Features

- Keep session monitor targets in view

### Fixes

- Place returning idle sessions at the end of the queue
- Defer iTerm2 session details at startup
- Recover missed session handoffs
- Complete swiftpm lockfiles in dependabot prs

## 1.14.0 - 2026-12-14

### Features

- List a hidden session while its terminal pane is focused
- Require separate Codex sessions during setup

### Fixes

- Update hooklinesinker to 1.6.0
