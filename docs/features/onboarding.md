# Onboarding

First-launch flow that walks new users through the setup required for Juggler to work.

## Steps

1. **Welcome**: Brief intro to what Juggler does.
2. **Integration Hub**: Terminal setup (iTerm2, Kitty, and/or WezTerm), optional tmux env forwarding, and agent hook
   installation (Claude Code, OpenCode, Codex, Pi, Antigravity). Codex setup includes an option to ignore permission
   events so Auto Review does not briefly put sessions in the permission queue. It is preselected when Auto Review is
   detected in the global Codex config.
3. **Global Shortcuts**: ShortcutKit recorders for the eight global hotkeys (Cycle Forward/Backward, Backburner Current,
   Send to Back, Reactivate All, Last Notification, Session Menu, Show Monitor). Session Menu defaults to ⇧⌘M;
   users can accept the defaults or customize every binding.
4. **Finish**: Options to enable "Launch at Login" and "Automatically download and install updates".

## Behavior

- Triggered automatically on first launch.
- Can be re-opened later from Window > Welcome to Juggler while Juggler is shown in the Dock (for reconfiguration or testing).
- All shortcuts chosen here are also customizable in Settings > Shortcuts.

For first-run testing without resetting your Mac, use the [disposable onboarding VM](../tests/onboarding-vm/README.md).

---

[← Back to Overview](overview.md)
