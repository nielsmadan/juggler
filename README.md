# Juggler

**Get into the agentic coding flow.**

A native macOS app that tracks your running coding agent sessions and cycles you to the next one that needs attention. No workflow changes. No new terminal. Just less time wasted.

Currently works with iTerm2 / Kitty / WezTerm (tmux optional) and Claude Code, OpenCode, Codex, Pi, Factory Droid, Qwen Code, Kimi Code, Cursor CLI (experimental), and Devin CLI (experimental). More integrations coming soon.

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue) ![MIT License](https://img.shields.io/badge/license-MIT-green) ![Claude Code](https://img.shields.io/badge/Claude_Code-supported-brightgreen) ![OpenCode](https://img.shields.io/badge/OpenCode-supported-brightgreen) ![Codex](https://img.shields.io/badge/Codex-supported-brightgreen) ![Pi](https://img.shields.io/badge/Pi-supported-brightgreen) ![Factory Droid](https://img.shields.io/badge/Factory_Droid-supported-brightgreen) ![Qwen Code](https://img.shields.io/badge/Qwen_Code-supported-brightgreen) ![Kimi Code](https://img.shields.io/badge/Kimi_Code-supported-brightgreen) ![Cursor CLI](https://img.shields.io/badge/Cursor_CLI-experimental-yellow) ![Devin CLI](https://img.shields.io/badge/Devin_CLI-experimental-yellow) ![iTerm2](https://img.shields.io/badge/iTerm2-supported-brightgreen) ![Kitty](https://img.shields.io/badge/Kitty-supported-brightgreen) ![WezTerm](https://img.shields.io/badge/WezTerm-supported-brightgreen)

<p align="center">
  <img src="site/video.gif" alt="Juggler demo" width="720">
</p>

Yes, you can configure it to always use the same color or disable the tab/pane highlighting completely, but where's the fun in that?

## Why Juggler

I usually have 3-6 terminals open, each of which will have 2-6 tabs focused on various repos. I was constantly either alt tabbing around or taking my hands off the keyboard to find the next session. Then after a while I would realize that there was some session that just needed me to press enter that I completely forgot about. All the solutions I found for this force you to use their workflow, requiring worktrees or tmux, limiting to one repo, and making you use some embedded SwiftTerminal or bloated Electron app. I didn't want that. I wanted to keep my workflow and the terminal I already set up just the way I like. So I built Juggler.

### What sets it apart:

- **Instant switching** - Press one global hotkey from anywhere and Juggler takes you straight to the next session waiting for input
- **Never lose a window** - Color-coded tab and pane highlighting lets you spot the active session immediately, even across monitors
- **Zero workflow changes** - No new terminal to learn and set up, no forced worktrees, no single-repo limit. Your existing setup stays exactly as it was

I like software that does one thing and does it well. Juggler has a few bells and whistles where it makes sense, but it's first and foremost about cycling through your sessions. It never reads your code or your conversations, it never looks at your agent's logs, and it never will. I'm adding support for more agents and terminals, and making some improvements here and there, but at its core Juggler is feature complete.

## Installation

### Homebrew (recommended)

```bash
brew install --cask nielsmadan/tap/juggler
```

Use Homebrew 6 or newer. The fully qualified command trusts the Juggler cask automatically.

If you installed from the old `nielsmadan/juggler` tap, refresh the installation and its cleanup rules:

```bash
brew update
brew reinstall --cask nielsmadan/tap/juggler
```

If `brew tap` still lists `nielsmadan/juggler`, remove it afterward with `brew untap nielsmadan/juggler`.

### Manual download

[Download the latest DMG](https://github.com/nielsmadan/juggler/releases/latest/download/Juggler.dmg), open it, and drag Juggler to Applications.

### Uninstall

`brew uninstall --cask juggler` removes the app and keeps your settings and integrations for a later reinstall.
To also remove Juggler's agent hooks, plugins, terminal watcher, settings, and statistics:

```bash
brew uninstall --cask --zap juggler
```

Upgrades and ordinary reinstalls preserve integrations. Other tools' hooks and shared terminal settings are preserved during cleanup.

## Getting Started

1. **Download and open** - Launch Juggler from Applications
2. **Walk through onboarding** - Set up terminal integration(s), install hooks, and configure global shortcuts
3. **Open your sessions** - Start Claude Code, OpenCode, Codex, Pi, Factory Droid, Qwen Code, Kimi Code, Cursor CLI, Devin CLI, or Antigravity as you normally would. Juggler detects them automatically
4. **Hit the hotkey** - Press `⇧⌘K` and you're at the next idle session

## Features

- **Global hotkeys** - Cycle forward, backward, backburner, reactivate, toggle UI - all from any app, all customizable
- **Tab & pane highlighting** - One highlight color is active at a time; it advances each cycle and always matches between the monitor and the terminal tab/pane
- **Quick orientation** - Briefly flash the name of the session in the middle of the screen, immediately see where you are.
- **Notifications** - Native macOS alerts when a session goes idle, needs permission or is automatically unsnoozed. Click to jump there
- **Menu bar & monitor** - Popover for a quick glance. Full session monitor window with jugglery animations and stats
- **Queue modes** - Fair (round-robin), Priority (most recent first), Static (creation order), or Grouped (by window)
- **Permission-first queue** - Optionally keep quick permission decisions ahead of ordinary idle sessions
- **Backburner** - Park sessions you don't need right now. They stay tracked but won't appear in your cycle
- **Snooze** - Park a conversation until a chosen time, then return it to your waiting queue when it needs attention
- **Hide sessions** - Keep a conversation tracked without showing it in the list, cycling to it, or notifying you. Hide and backburner choices survive restarts
- **Session notes** - Add a short note to a conversation, from the monitor or the `⇧⌘M` session menu, and see it in the monitor and beacon when you return
- **Idle time stats** - Per-session and global idle vs. working time
- **Guided setup** - Onboarding walks you through permissions, terminal integration, and hook installation

## Keyboard Shortcuts

| Shortcut | Action |
|----------|--------|
| `⇧⌘K` | Cycle to next idle session |
| `⇧⌘J` | Cycle backward |
| `⇧⌘L` | Backburner current session |
| `⇧⌘O` | Send current session to back of queue |
| `⇧⌘H` | Reactivate all manually backburnered sessions |
| `⇧⌘E` | Activate session from last notification |
| `⇧⌘M` | Session menu for the focused tracked session: prio, hide, rename, note, snooze |
| `⇧⌘;` | Toggle popover / open monitor |

All shortcuts are customizable in Settings.

In the Session Monitor, `E` hides or unhides the selected conversation and `⌘E` toggles **Show Hidden**.
The top-bar eye also toggles Show Hidden; each row has a Hide/Unhide action at its right edge.
Revealed hidden rows are dimmed with an eye-slash marker and can still be opened by click or `Return`.
A hidden session you click into is listed temporarily while you work in it.
Show Hidden also affects the popover, and starts off each time Juggler launches. These two shortcuts apply only
in the monitor. `Y` marks the selected conversation as prio: in Fair mode it then jumps the queue whenever it starts
waiting. Settings lets you pick up to three row action buttons (Rename, Note, Hide, Prio, Snooze) or none.

With a tracked terminal focused, `⇧⌘M` opens a session menu over the terminal with the session's details and the same five
actions, using the same keys. One change closes it; `Escape` or `Control-C` closes it without changes.

Hiding keeps state updates and busy time running. The stats footer reads `X/Y busy, B backburnered, Z hidden`,
where X/Y leave out hidden rows and rows in the backburner state. Snoozed waiting rows count as
backburnered and snoozed working or compacting rows count as busy unless hidden. Hide follows the agent conversation, so a new conversation in the
same pane starts clean.
Settings → General → **Reset Sessions…** clears tracked rows and saved hide/prio/backburner/snooze choices while preserving
conversation notes. The popover's **Remove** action is a separate cleanup for stale rows; new activity can bring
a removed row back.

### Snooze sessions

Press `S` on a selected row in the monitor or menu bar popover, or open `⇧⌘M` for the focused
session and press `S`. You can also use **Snooze…** in the popover's row context menu or configure
a Snooze row button in Settings. The editor starts empty with suggestions, including 15 minutes
and tomorrow at 9am. Type a deadline such as `1h 30m`, `tomorrow at 2pm`, or `next Monday`,
check the preview, and press Return. Dates without a time default to 9am local time.
In the editor, `⌃M`, `⌃H`, and `⌃D` immediately set or replace a snooze for 1 minute,
1 hour, and 1 day respectively. The Quick Snooze legend shows the current bindings, which
can be customized in Settings → Shortcuts.

A clock and deadline mark snoozed rows. To clear a snooze, press `S` again and Return (the
literal **Clear snooze** is selected), or use `Shift+L` in the session list. Typing over the
selected text reschedules the snooze. `L` or `⇧⌘L` converts it to manual backburner, while
Reactivate All leaves timed snoozes scheduled.

Snoozes follow conversations across restarts. By default they clear when the agent starts new
work. Turn off **Clear snooze when session starts working** in Settings → General → Backburner
to retain the deadline through work. Waiting sessions rejoin the cycle when their snooze
expires. By default, Juggler sends a **Session Unsnoozed** notification when a visible, live
session's deadline expires or new work automatically clears its snooze, including while busy. Turn off
**Notify when session is automatically unsnoozed** in Settings → General → Notifications to
silence these alerts. See [Snooze](docs/features/cycle-sessions.md#snooze) for date syntax,
notifications and expiry behavior.

## Compatibility

**Terminals:** iTerm2, Kitty, WezTerm, tmux (optional multiplexer), Zellij (planned)

**Coding agents:** Claude Code, OpenCode, Codex *(requires Codex CLI ≥ v0.114, or ≥ v0.145 for session-end tracking)*, Pi, Factory Droid *(restart a running `droid` after installing hooks)*, Qwen Code, Kimi Code *(requires Kimi Code CLI ≥ 0.32.0)*, Cursor CLI *(experimental: no permission state)*, Devin CLI *(experimental)*

**Requires:** macOS 15.0+ (Sequoia)

## How It Works

Juggler runs a lightweight HTTP server on port 7483 that receives state-change events from your coding agent. When a session goes idle, starts working, or needs permission, Juggler updates its tracking and can notify you or cycle you to sessions that need attention.

**Terminal integration:** For iTerm2, a Python daemon communicates via iTerm2's Python API over a Unix socket, providing session switching, tab highlighting, and focus tracking. For Kitty, Juggler uses `kitten @` remote control commands. For WezTerm, Juggler uses the `wezterm cli` for session switching (WezTerm exposes no external API for tab highlighting or focus tracking).

**Session states:** idle, permission, working, compacting, backburner

## Agent Integration

Juggler's onboarding flow sets up agent integration automatically, and Settings → Integrations
has a button per agent.

Status hooks come from **hooklinesinker**, a small shared binary Juggler ships inside the app.
There is **nothing extra to install** — no Brew formula, no npm package. Other tools can register
as consumers of the same binary and the same hooks; uninstalling Juggler's integration removes
only Juggler's registration, and leaves the hooks in place if anything else is still using them.
Juggler installs its bundled copy locally and reuses the same or a newer compatible shared version
when one is already installed. Local agent setup works offline.

- **Claude Code** - hook entries in `~/.claude/settings.json`
- **OpenCode** - plugin at `~/.config/opencode/plugins/hooklinesinker-opencode.ts`
- **Codex** *(requires Codex CLI ≥ v0.114, or ≥ v0.145 for session-end tracking)* - Start with **Track each terminal pane separately**. Codex 0.157+ defaults to a shared app server, which makes sessions in different panes show up as one row. Juggler requires the shared server to be off. If you need `codex queue` or messaging between sessions, skip Codex setup. Then install the hooks, enable the hook feature flag, and approve the hooks with `/hooks` or **Trust Hooks**. The latter bypasses Codex's own hook review. See [Codex setup](docs/tech/codex-hooks.md#installation).
- **Pi** - extension at `~/.pi/agent/extensions/hooklinesinker-pi.ts`. Restart Pi or run `/reload` for it to take effect
- **Factory Droid** - hook entries in `~/.factory/hooks.json`. Restart a running `droid` for it to take effect
- **Qwen Code** - hook entries in `~/.qwen/settings.json`
- **Kimi Code** *(requires Kimi Code CLI ≥ 0.32.0)* - hook entries in `~/.kimi-code/config.toml`
- **Cursor CLI** *(experimental)* - hook entries in `~/.cursor/hooks.json`. Cursor CLI has no hook that fires when it asks for approval, so a session waiting on a permission prompt shows as working until the tool call finishes. Install these hooks even if Cursor CLI sessions used to appear as Claude Code rows: Cursor's imported Claude hooks are now ignored
- **Devin CLI** *(experimental)* - hook entries in `~/.config/devin/config.json`. Devin imports Claude Code's hooks, but those are ignored for Devin sessions, so install these hooks for Devin CLI sessions to appear. Devin reports no compaction start, so its sessions never show as compacting, and once a session asks for permission it keeps showing permission, even after approval, until the next prompt, stop or session start

### Running over SSH

Juggler can track agent sessions running on remote hosts. Open the **SSH** tab in Settings for a
step-by-step setup guide. `scripts/install-remote.sh` does the remote side: it detects the host's
architecture, downloads and checksum-verifies a hooklinesinker release, registers Juggler's sink,
and installs hooks for whichever agents live there.

## Scripting

Local scripts can list all tracked sessions, update session state and metadata (backburner, snooze, hide,
prioritize, rename, note), dismiss rows, send a session to the back of the queue, reorder the queue,
and read or toggle queue and monitor controls. Later session activity follows the usual queue rules.

```bash
curl -q --unix-socket "$HOME/Library/Application Support/Juggler/Scripting/api.sock" \
  --noproxy '*' --fail-with-body --silent --show-error http://localhost/v1/sessions
```

The [scripting API guide](docs/tech/scripting.md) documents every route, payload field, and `curl`
example.

## Future

### Terminals

Juggler requires terminals with a scriptable API to switch sessions and highlight tabs/panes. Support for additional terminals depends on whether they expose one.

**Planned:**

- [Wave](https://github.com/wavetermdev/waveterm) - `wsh` CLI for workspace control (macOS, Linux, Windows)
- [Tabby](https://github.com/Eugeny/tabby) - TypeScript plugin system for tab control (macOS, Linux, Windows)
- [Zellij](https://github.com/zellij-org/zellij) - multiplexer with CLI session/tab control, as an alternative to tmux

**Waiting on API support:**

- [Ghostty](https://github.com/ghostty-org/ghostty) - no scripting API yet ([discussion](https://github.com/ghostty-org/ghostty/discussions/2353))
- [Warp](https://www.warp.dev/) - no plugin system yet ([discussion](https://github.com/warpdotdev/Warp/discussions/435))
- [Alacritty](https://alacritty.org/) - minimal by design, no session control API
- Terminal.app - AppleScript support too limited for tab/pane management

### Coding Agents

Juggler tracks agent sessions through lifecycle hooks that fire on events like session start, tool use, and idle. Support for additional agents depends on their hook systems.

**Planned:**

- [Gemini CLI](https://github.com/google-gemini/gemini-cli) - has comprehensive hooks (SessionStart/End, BeforeTool/AfterTool)
- [GitHub Copilot CLI](https://github.com/github/copilot-cli) - has hooks (sessionStart/End, preToolUse)

**Waiting on hook support:**

- [Aider](https://github.com/Aider-AI/aider) - no lifecycle hooks

### Linux & Windows

Juggler is currently macOS-only. [WezTerm](https://wezterm.org/), [Wave](https://github.com/wavetermdev/waveterm), and [Tabby](https://github.com/Eugeny/tabby) run on macOS, Linux, and Windows. [Kitty](https://sw.kovidgoyal.net/kitty/) and [Konsole](https://konsole.kde.org/) (D-Bus API) already run on Linux. If there's popular demand, I'm happy to port it.

## License

MIT License - see [LICENSE](LICENSE) for details.
