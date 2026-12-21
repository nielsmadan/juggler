# Juggler Documentation

macOS menu bar app for navigating multiple Claude Code, OpenCode, Codex, Pi, Factory Droid, Qwen Code, Kimi Code, Cursor CLI, Devin CLI, and Antigravity sessions in iTerm2, Kitty, and WezTerm via global hotkeys.

## What is Juggler?

Juggler solves the "context switching" problem when running multiple Claude Code, OpenCode, Codex, Pi, Factory Droid, Qwen Code, Kimi Code, Cursor CLI, Devin CLI, and Antigravity sessions. Instead of manually hunting through terminal tabs, Juggler tracks all your sessions and lets you cycle through the ones that need attention with a single hotkey.

## Key Features

- **Global hotkeys** to cycle through idle sessions (`⇧⌘J`/`⇧⌘K`)
- **Menu bar popover** showing sessions, with a shared Show Hidden view control in the monitor
- **Backburner queue** to deprioritize sessions manually or [snooze them until a deadline](features/cycle-sessions.md#snooze)
- **Tab/pane highlighting** to quickly spot the active session
- **Notifications** when sessions become idle or need permission

## How It Works

1. Install hooks for your agents from the Integration Hub — one bundled binary (hooklinesinker) writes them into each agent's own config
2. Hooks notify Juggler when sessions change state
3. Use global hotkeys to jump between sessions
4. Juggler activates the correct terminal tab and pane

## Documentation

### Features (what each does)

- [**Features Overview**](features/overview.md) - What each feature does
  - [Cycle Sessions](features/cycle-sessions.md) - Session cycling, queue modes, backburner and snooze
  - [Highlight Color](features/highlight-color.md) - Active-session highlight color rules
  - [Notifications](features/notification.md) - Notification system
  - [Menu Bar Popover](features/popover.md) - Popover UI
  - [Main Window](features/main-window.md) - Session monitor window
  - [Beacon](features/beacon.md) - HUD overlay for cycle feedback
  - [Onboarding](features/onboarding.md) - First-launch setup
  - [Settings](features/settings.md) - Settings window reference

### Technical

- [**Tech Overview**](tech/overview.md) - Architecture and components
  - [Hook Server](tech/hook-server.md) - HTTP API for agent hooks
  - [Local Scripting](tech/scripting.md) - List, update, snooze, dismiss, reorder sessions and toggle controls from scripts
  - [iTerm2 Daemon](tech/iterm2-daemon.md) - Python daemon protocol
  - [iTerm2 Bridge](tech/iterm2-bridge.md) - Daemon supervisor lifecycle and auto-recovery
  - [Terminal Bridges](tech/terminal-bridges.md) - Bridge protocol abstracting terminal APIs
  - [Kitty Integration](tech/kitty-integration.md) - Kitty CLI and watcher integration
  - [WezTerm Bridge](tech/wezterm-bridge.md) - WezTerm `wezterm cli` integration
  - [Session Management](tech/session-management.md) - Cycling and state logic
  - [Busy-Time Stats](tech/stats.md) - Stats accrual, persistence, and chart/tab layout
  - [Highlight Color](tech/highlight-color.md) - Active-session highlight color implementation
  - [Claude Code Hooks](tech/hooks.md) - Claude Code hook integration and quirks
  - [OpenCode Plugin](tech/opencode-plugin.md) - OpenCode plugin integration
  - [Codex Hooks](tech/codex-hooks.md) - Codex hook integration and trust mechanism
  - [Pi Extension](tech/pi-extension.md) - Pi TypeScript extension integration
  - [Antigravity Hooks](tech/antigravity-hooks.md) - Antigravity CLI shell-hook integration
  - [macOS Permissions](tech/permissions.md) - Which system permissions Juggler requires and why
  - [Releasing](tech/release.md) - Cutting a release with `curtains`
  - [Homebrew Distribution](tech/homebrew.md) - The tap and cask

### External Reference (how the things we build against behave)

- [**Reference Overview**](reference/overview.md) - Externally anchored facts, verified and stamped
  - [Coding Agent Hook & Plugin APIs](reference/coding-agent-hooks.md) - Event coverage, contracts, and quirks across the five agents
  - [Terminal Control APIs](reference/terminal-control-apis.md) - What iTerm2, Kitty, WezTerm, and Ghostty expose
  - [macOS Build Toolchain](reference/macos-build-toolchain.md) - xcodebuild, Swift Testing, SwiftLint, Periphery, Sparkle, AppKit

### Occasional Manual Tests

- [First-run onboarding](tests/onboarding-vm/README.md) - Open the wizard in a disposable Tart clone
- [Clean Juggler and hooklinesinker integration](tests/juggler-hooklinesinker-clean-install/README.md) - Disposable macOS VM procedure and dated compatibility runs
- [Session row layout and hidden sessions](tests/session-row-layout/README.md) - Disposable VM layout, disposition and navigation matrix
- [Idle CPU](tests/idle-cpu/README.md) - End-to-end idle-CPU guard (also in CI) and its recorded readings

