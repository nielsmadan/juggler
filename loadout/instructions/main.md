# Repository Guidelines

Juggler is a SwiftUI menu bar app (macOS 15+) that tracks coding-agent sessions (Claude Code,
OpenCode, Codex, Pi, Antigravity and others) via hooks and provides global hotkeys to navigate
between them.

`Juggler/` holds all Swift source and builds into the `JugglerCore` static library (module
`Juggler`, `libJuggler.a`; `.swift` files only, enforced by `BundleResourcesTests`).
`JugglerLauncher/` is the app target (`main.swift`, `Info.plist`, entitlements, `Assets.xcassets/`,
`Resources/`). Unit tests are in `JugglerTests/`, build output in `build/` (never committed). The
Xcode project uses `PBXFileSystemSynchronizedRootGroup`: files added under `Juggler/` or
`JugglerLauncher/` are auto-discovered, so adding a file needs no `project.pbxproj` edit.

## Build, Test, and Development Commands

```bash
just build        # Build the Juggler Debug scheme into build/
just resolve-deps # Resolve/fetch Swift package dependencies without building
just run          # Build and run (usually the user does this, not the agent)
just test         # Run unit tests only (fast, no UI)
just clean        # Remove the build directory
just lint         # Run SwiftLint (--strict)
just format       # Run SwiftFormat
just check-unused # Check for unused code (Periphery)
just coverage     # Run unit tests and print the coverage summary
just reset-all    # Clear all app preferences/permissions/integrations (fresh-state testing)
just setup        # Resolve dependencies, install Git hooks, and verify tools
just doctor       # Verify tools and hook installation
just check        # Format check, lint, strict build, tests, and unused-code check
just release      # Propose, check, confirm or override, and publish a version
just update-hooklinesinker  # Pin a published HLS release (curtains pins; just release does it too)
just check-hooklinesinker   # Warn about a newer published HLS release
```

**Testing workflow:** Don't run `just run` - the user runs and tests the app themselves. Run
`just build` and tell the user when it's ready for testing.

hooklinesinker (HLS) is bundled in `Contents/MacOS`. Debug build recipes compile its pinned
source with Cargo; direct Xcode Debug builds need `just stage-hooklinesinker` first. Release
commands, pins, development builds and release rehearsals:
[docs/tech/release.md](docs/tech/release.md).

## Architecture

**Data flow:**
1. Agent hooks → HTTP POST to `HookServer` (port 7483)
2. `HookServer` → updates `SessionManager` (in-memory `@Observable`)
3. Global hotkeys → `ShortcutCenter` (ShortcutKitGlobal) → `HotkeyManager` → `SessionManager`
4. Activation → `TerminalBridge` (iTerm2Bridge/KittyBridge/WezTermBridge) → terminal

**Bridges & session identity:**
- `TerminalBridgeRegistry` is an `actor` singleton (`.shared`) mapping `TerminalType → any TerminalBridge`; `JugglerApp` registers the bridges and starts each one based on its `@AppStorage` key.
- `Session.id` is a terminal-qualified row address with optional `tmuxPane`. iTerm2 normally retains its
  composite terminal ID, while other terminals prefix the address with `terminalType`. The scripting
  UUID (`scriptID`) persists when a hooklinesinker binding relocates.

Folder roles and entry points: [docs/tech/overview.md](docs/tech/overview.md#components).

For every new feature, consider whether it should also be exposed through Juggler's local scripting API.
Update the API, tests and [scripting documentation](docs/tech/scripting.md) when appropriate.

**Menu bar app quirks:**
- Status item and popover are `NSStatusItem` + `NSPopover` (`StatusBarManager`), not SwiftUI `MenuBarExtra`.
- Only `WindowManager` changes the activation policy (`.regular` shows the Dock icon,
  `.accessory` hides it). Close the monitor with `WindowManager.closeMainWindow()`: a plain
  `close()` counts as the user closing it and can quit the app.

**Recurring trap (full post-mortems in `docs/log/`):** iTerm2 session IDs are prefixed
`w1t0p0:UUID`, but iTerm2's FocusMonitor sends the bare `UUID`. Match with `hasSuffix`, never
`==` - exact matching has broken focus-sync and terminal-info more than once.

## Hooks

All supported agent hooks, including Antigravity, belong to **hooklinesinker**. `HooklinesinkerClient`
registers Juggler as a consumer with an HTTP sink and runs `hooks install|status --agent <agent>`;
Juggler never builds hook commands or parses the agents' hook config files. See
[docs/tech/hooks.md](docs/tech/hooks.md); scoped uninstall and reset are covered there too.

**Hooks are Juggler's only data source.** Never read agent transcripts, session files, databases
or logs, even though `transcriptPath` arrives on the wire. New session details (model, tokens,
context, …) come from hook inputs forwarded by hooklinesinker; see
[docs/reference/agent-session-metadata.md](docs/reference/agent-session-metadata.md).

The one thing Juggler still owns for Codex is **trust**: `[hooks.state]` in
`~/.codex/config.toml`. hooklinesinker must never touch `config.toml`. See
[docs/tech/codex-hooks.md](docs/tech/codex-hooks.md).

Juggler removes its legacy Antigravity hooks during migration. See
[docs/tech/antigravity-hooks.md](docs/tech/antigravity-hooks.md).

To post a test event with curl, see [docs/tech/hook-server.md](docs/tech/hook-server.md#testing-with-curl).

## Coding Style & Naming Conventions

Swift in `SWIFT_VERSION = 5.0` language mode, 4-space indentation, 120-character lines;
`.swiftformat` and `.swiftlint.yml` enforce formatting and lint. Test files are named after
their subject (`SessionManagerTests.swift`). Use `@Observable` (not `ObservableObject`) for app
state and `@AppStorage` for persistence where applicable.

- Tests use the Swift Testing framework (`@Test`, `#expect`), not XCTest.
- `Decodable` payload structs declare an explicit `nonisolated init(from:)` to avoid Swift 6 actor-isolation warnings.
- Don't add explanatory "why this case exists" comments next to new switch cases, hook entries, set members, or tests — even when a one-off example exists nearby. The codebase deliberately omits them; let symbol names speak and push rationale into `docs/tech/*.md` or the commit/PR body.
- Adding a `LogManager` category means adding the enum case, its debug flag, and handling it in `shouldPrint`.
- **Setup/integration UIs:** in onboarding/integration screens (e.g. `IntegrationHubView`), give each discrete action its own button and status indicator — don't bundle multiple side-effecting actions behind one button. If an action bypasses another tool's safeguard (e.g. "Enable in Codex" skips Codex's own hook-review), surface that in a caption and offer the manual alternative.

## Testing Guidelines

Add unit tests in `JugglerTests/` for business logic and service behavior, named for the
behavior under test. Run `just test` before pushing. `JugglerTests` must run with
`-parallel-testing-enabled NO` (the `test` and `coverage` recipes already do): tests share
process-global state (`UserDefaults.standard`, `SessionManager.shared`,
`TerminalBridgeRegistry.shared`), and Swift Testing's `.serialized` only serializes within one
process — it can't stop interference between xcodebuild's parallel runner processes.

`JugglerTests` is hostless: it links `libJuggler.a` and never launches Juggler, so `just test` is
safe while the user's Juggler runs. Inside the nono sandbox code signing is unavailable, so pass
`ci.xcconfig` to the build and test recipes (`just test ci.xcconfig`). In tests `Bundle.main` is
the xctest tool, not Juggler.app, and `JugglerApp.init` never runs: tests get none of its
registered defaults and set every `UserDefaults` key they rely on.

Always ask the user for explicit approval before running any test that launches Juggler,
including `just test-idle-cpu` ([docs/tests/idle-cpu/](docs/tests/idle-cpu/README.md)) and any
UI tests added in the future. App-launching tests can interfere with the user's running Juggler
instance and take over screen focus.

## Documentation

Project docs live in `docs/` (start at [docs/overview.md](docs/overview.md)): `features/` for
what each feature does, `tech/` for how it is built, `reference/` for how external agents,
terminals and the toolchain behave, `tests/` for manual test procedures and recorded runs.
README.md is the user-facing documentation. After completing a feature, run `doc --update` to
keep the docs current.

## Commit & Pull Request Guidelines

Use short Conventional Commit-style subjects such as `fix: show shortcuts in lowercase` and
`chore: improve docs`, imperative and concise. Git hooks format and lint on commit and run
`just check` before push. PRs should include a clear summary, a linked issue when relevant,
and screenshots or recordings for visible UI changes.
