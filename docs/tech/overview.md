# Technical Overview

Juggler is a SwiftUI menu bar app that tracks Claude Code, OpenCode, Codex, Pi, Factory Droid, Qwen Code, Kimi Code, Cursor CLI (experimental), Devin CLI (experimental), and Antigravity (experimental) sessions via HTTP hooks and provides global hotkeys for navigation. It communicates with iTerm2 through a persistent Python daemon, with Kitty via the `kitten @` CLI, and with WezTerm via the `wezterm cli` CLI.

## System Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                        Juggler.app                              │
├─────────────────────────────────────────────────────────────────┤
│  Swift/SwiftUI - macOS 15+ (Sequoia)                            │
│                                                                 │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────────────┐  │
│  │ HookServer  │  │ SessionMgr  │  │ ShortcutCenter          │  │
│  │ :7483       │→ │ @Observable │  │ ShortcutKit + Carbon    │  │
│  └─────────────┘  └─────────────┘  └─────────────────────────┘  │
│         ↑                │                      │               │
│         │                ↓                      ↓               │
│         │         ┌─────────────┐     ┌──────────────────────┐    │
│         │         │ Views       │     │ TerminalBridgeReg.  │    │
│         │         │ SwiftUI     │     │ ┌────────┐┌───────┐ │    │
│         │         └─────────────┘     │ │iTerm2  ││Kitty  │ │    │
│         │                             │ │Bridge  ││Bridge │ │    │
│         │                             │ └────────┘└───────┘ │    │
└─────────│─────────────────────────────│───────│────────│────────┘
          │                             │       │        │
   HTTP POST                      Unix Socket   │    kitten @
          │                             │       │        │
          ↓                             ↓       ↓        ↓
┌─────────────────┐           ┌──────────────┐    ┌─────────┐
│  Claude Code /  │           │ iterm2_      │    │  Kitty  │
│  OpenCode /     │           │ daemon.py    │    │         │
│  Codex / Pi     │           │ (subprocess) │    └─────────┘
│  Hooks          │           └──────────────┘
│  notify.sh      │
└─────────────────┘                  │
                                     ↓
                                ┌─────────┐
                                │ iTerm2  │
                                └─────────┘
```

Local scripts send commands over a private Unix socket to `ScriptingServer`, which applies them
through `SessionManager`.

## Components

Source is under `Juggler/`, grouped by role. `ls` a folder for the full list; this section is
orientation and entry points, not a per-file inventory (that would drift):

- **`Models/`**: data and pure logic. Entry points: `Session` + `SessionState` (state enum:
  working / idle / permission / backburner / compacting), `CyclingEngine` (cycle order),
  `HookEventMapper` (hook event to state). Also holds the beacon-geometry, stats, and
  config-validation value types.
- **`Application/`**: application workflows that coordinate state and I/O. `SessionActivator`
  is the single activation entry point for views, hotkeys, and notifications.
- **`Managers/`**: `@Observable` app-state controllers, one concern each. `SessionManager`
  is the hub (session list, cycling, actions); the rest own hotkeys, the status-bar popover,
  notifications, the beacon, logging, and Sparkle updates.
- **`Services/`**: I/O. `HookServer` (HTTP :7483, the ingress for every agent hook) plus the
  terminal layer: `TerminalBridge` / `TerminalBridgeRegistry` with `iTerm2Bridge` (Unix
  socket to the Python daemon), `KittyBridge` (`kitten @` CLI), and `WezTermBridge`
  (`wezterm cli`). Agent-integration installers also live here.
- **`Views/`**: SwiftUI: menu-bar popover, session-monitor window, settings, onboarding, and
  the stats/beacon UI.

Apply `.squareWindowScrollbars()` at the root of each window, sheet, or popover.
[SquareScroller](../../juggler/Views/SquareScroller.swift) coordinates one pending installation
per hosting window, including nested and recreated scroll views. The subclass draws the native knob
and track rectangles in overlay and legacy styles, retaining AppKit's scroll geometry, tracking,
visibility, and appearance preferences.

See Topic Documentation below for per-subsystem deep dives, and the code for the exhaustive
file list.

## Dependencies

**Swift Package Manager:**
- [ShortcutKit](https://github.com/nielsmadan/ShortcutKit) - Shortcut registry, global activation, and UI
- [Sparkle](https://github.com/sparkle-project/Sparkle) - Auto-updates

For Swift Dependabot PRs, a read-only macOS job resolves the PR head with Xcode. If
`Package.resolved` changes, a separate `workflow_run` job checks that the Dependabot PR still
points at that head and commits the resolved file there. The commit includes `[dependabot skip]`
so Dependabot can replace it during a rebase. The workflow dispatches CI for the updated branch.
Run `just resolve-deps` to regenerate the same lockfile locally.

**Built-in Frameworks:**
- SwiftUI, Network, UserNotifications, ServiceManagement

**iTerm2:**
- Uses a completed iTerm2-managed Python from `uv/venvs/`, `iterm2env/versions/`, or
  `iterm2env-*/versions/`

## Storage

| Data | Location | Persistence |
|------|----------|-------------|
| Live session rows | In-memory | Rebuilt from hooks and launch hydration |
| Diagnostic log files (opt-in) | `~/Library/Logs/Juggler/juggler.log` (and `.1` backup; `juggler_<port>.log` for `-hookPort` test instances, overridable via `JUGGLER_LOG_PATH`) | Rolling 5 MB cap when Log to File is enabled; removed by Homebrew `zap` |
| Settings | `~/Library/Preferences/com.nielsmadan.Juggler.plist` | @AppStorage |
| Conversation notes | Same preferences, key `sessionNotes` | `SessionNoteStore`, keyed by agent/conversation |
| Hide/Prio/backburner/snooze dispositions | Same preferences, key `sessionDispositions` | `SessionDispositionStore`, keyed by agent/conversation |
| Removed stale bindings | Same preferences, key `hiddenSessionBindings` | `HiddenBindingStore` (binding → removal time), separate from Hide |
| Busy time by day | Same preferences, key `dailyBusyStats` | `DailyStatsStore` |

Hide is independent of session state and busy-time accounting. It excludes rows from cycling, automation and
notifications; launch-scoped Show Hidden reveals them in monitor/popover for explicit activation only. Dispositions
synchronize duplicate conversation rows and survive relaunch; new conversations in a reused pane load their own
intent. Indefinite backburner hydration requires newer activity proof to wake. Timed snooze retains
actual busy phases and uses a one-shot deadline scheduler for live and offline conversations; overdue
startup deadlines are cleared quietly. Successful Reset Sessions clears dispositions
and stale-binding suppression while retaining notes. See [Session Management](session-management.md) for identity,
transient intent, generation-bound activation/notification checks and conservative wake rules.

## Technical Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| UI Framework | SwiftUI | Declarative, modern, less code |
| App Lifecycle | NSStatusItem + NSPopover | Managed by StatusBarManager; SwiftUI Window scenes for the monitor, onboarding and About; an AppKit window for Settings. WindowManager opens and closes the monitor and Settings and owns the Dock icon policy |
| macOS Target | 15+ | `@Observable` (14), `defaultLaunchBehavior` (15) |
| Build Layout | `JugglerCore` static library + launcher app target | Unit tests run hostless, so they never launch Juggler and run inside sandboxes; see [macOS Build Toolchain](../reference/macos-build-toolchain.md) |
| Shortcuts | ShortcutKit | Shared registry, per-activation local handlers, Carbon activation, recorder UI and conflicts |
| Auto-Updates | Sparkle | Industry standard for non-App Store apps |
| Hook Server | HTTP localhost:7483 | Debuggable with curl, future remote support |
| iTerm2 Integration | Persistent Python daemon | Fast (~50ms vs ~1000ms per-command) |
| Terminal Abstraction | Protocol-based | Clean path to support other terminals |

## Known Platform Limitations

### Notification Click Activation

macOS always brings the posting app to the foreground when a notification banner is clicked. This is system-level behavior with no opt-out API (confirmed via Apple documentation, open-source survey, and [FB13131879](https://github.com/feedback-assistant/reports/issues/418)). The activation is two-phase: once before `didReceive`, once after `completionHandler()`.

Juggler works with this by letting the activation complete, then yielding focus to the terminal via `yieldActivation` + `NSRunningApplication.activate()` after a short settling delay. This causes a brief flash of Juggler before the terminal takes focus. Custom `UNNotificationAction` buttons without `.foreground` can run in the background, but the default banner click cannot be intercepted.

### Beacon Active-Window Positioning

The `.activeWindow` beacon anchor converts the frontmost window's CoreGraphics (top-left origin) frame to AppKit (bottom-left origin) coordinates. The flip must use the **primary** screen height - `NSScreen.screens.first` (`screens[0]`), not `NSScreen.main` (which is the screen holding keyboard focus). Using `NSScreen.main` mispositions the beacon on multi-monitor setups. See `FrontmostWindow.frame()`.

## Recurring gotchas

Distilled from `docs/log/` post-mortems. The full write-ups stay there as the archive; these
are the reusable lessons for anyone working in the affected area.

- **The iTerm2 daemon must run on Python 3.7+.** `iTerm2Bridge` picks iTerm2's bundled Python
  by *lexicographic* sort, which selects `3.8.x` over `3.10`/`3.14`. Keep
  `from __future__ import annotations` at the top of `Resources/iterm2_daemon.py` so modern
  type-hint syntax (`dict[str, Any]`) isn't evaluated at import and crash on 3.8. Don't apply
  system-Python linting/modernization to that file. (`log/2026-02-07-daemon-crash-python-type-hints.md`)
- **Daemon socket reads must be newline-framed.** TCP is a stream, so one `recv()` is not a
  complete message. `iTerm2Bridge.sendRequest()` loops until a trailing `\n`; a `dataCorrupted`
  / "Unexpected end of file" decode error means a truncated read. (`log/2026-01-26-terminal-info-not-updating.md`)
- **No `withThrowingTaskGroup` inside an actor-isolated method when the child closure captures
  `self`**: it deadlocks (parent holds the actor, child needs it, call hangs silently). Use a
  socket-level timeout or cancellable `Task.sleep` instead, and log at method entry before any
  `await` to catch silent hangs. (`log/2026-01-27-actor-deadlock-withTimeout.md`)

## Logging

`LogManager` (`Managers/LogManager.swift`) maintains an in-app ring buffer (last 500 entries) surfaced in Settings > Logs and an optional rolling file sink (`Log to File`, off by default). Warnings and errors are always captured in memory; `debug`/`info` entries (including sanitized raw `/hook` and `/kitty-event` payloads up to 4 KiB UTF-8, plus session identity and `liveHostPaneID` transitions) are recorded in memory when Verbose Logging is on and written to disk when Log to File is on. File logs write to `~/Library/Logs/Juggler/juggler.log` (`0600` inside `0700` directory, 5 MB cap with one `.1` backup, flushed and closed on app termination) and can be overridden via `JUGGLER_LOG_PATH`. Per-category compile-time flags also gate `print` output to Xcode. `exportAll()` backs the copy/export control.

## Topic Documentation

- [Homebrew Distribution](homebrew.md) - Cask generation, tap migration, and uninstall behavior
- [Releasing Juggler](release.md) - Version confirmation, installer pins, and publication
- [Hook Server](hook-server.md) - HTTP API for hooks
- [Local Scripting](scripting.md) - Unix-socket API for live session commands
- [Claude Code Hooks](hooks.md) - Shell hook integration and payload contract
- [OpenCode Plugin](opencode-plugin.md) - TypeScript plugin integration
- [Codex Hooks](codex-hooks.md) - Codex hook integration and trust mechanism
- [Pi Extension](pi-extension.md) - Pi TypeScript extension integration
- [Antigravity Hooks](antigravity-hooks.md) - Antigravity (agy) hook integration
- [iTerm2 Daemon](iterm2-daemon.md) - Python daemon protocol
- [iTerm2 Bridge](iterm2-bridge.md) - Daemon supervisor lifecycle, auto-recovery, and self-healing monitors
- [Kitty Integration](kitty-integration.md) - Kitten CLI and watcher
- [WezTerm Bridge](wezterm-bridge.md) - `wezterm cli` activation and gone-cleanup (no highlight/focus-sync)
- [Terminal Bridges](terminal-bridges.md) - Bridge protocol and how to add a terminal
- [Session Management](session-management.md) - Cycling and state logic
- [Busy-Time Stats](stats.md) - Per-session accrual, DailyStatsStore persistence, chart + corner-tab layout
- [Session Highlight Color](highlight-color.md) - Where the highlight-color rules are implemented
- [macOS Permissions](permissions.md) - Which system permissions are required, and why the rest are not

For how the external agents, terminals, and build tools themselves behave — as opposed to how
Juggler handles them — see [External Reference](../reference/overview.md).

---

[← Back to Overview](../overview.md)
