# First-run onboarding in a Tart VM

Use this to walk through Juggler's [onboarding](../../features/onboarding.md) from a fresh install
without resetting the host app, its permissions, or installed hooks.

## Start the guest

On an Apple silicon Mac, have Python 3, `just`, Tart 2.42, the stopped local `base-macos-27`
image, and a prebuilt `Juggler.app`.
See the `macos-vm` Loadout kit (`loadout/kits/skills/macos-vm/` in the agentic-coding repository)
for the shared base and Tart setup. The base already has iTerm2's Python runtime and API configured.

From the Juggler checkout, run:

```sh
just onboarding-vm
```

The launcher uses the existing `build/Build/Products/Debug/Juggler.app`, or you can supply
another built bundle. Relative paths are resolved from the directory where you run `just`:

```sh
just onboarding-vm "/path/to/Juggler.app"
```

The [launcher](../../../scripts/tests/onboarding_vm.py) checks for a free VM slot and at least
20% free host memory before staging the bundle and again before starting the clone. The guest
gets a read-only share containing a tar archive, with host clipboard sharing disabled. The
launcher unpacks the archive into `/Applications/Juggler.app` on the guest disk, preserving
Sparkle’s framework symlinks. It checks the app, hooklinesinker, and Sparkle executables
before asking macOS to open the app. It does not build the app, pull an
image, prune Tart's cache, or clear quarantine. Resolve macOS prompts inside the guest. If
automatic opening fails after the copy, open `/Applications/Juggler.app` in the guest's Finder.

## Check and repeat

1. Confirm that **Welcome to Juggler** opens automatically. Walk through Integration Hub,
   Global Shortcuts, and Finish. First-time iTerm2 installation is outside this test.
2. Quit and reopen Juggler in the same guest. The monitor should open without the Welcome screen.
3. Shut down the guest or press Ctrl-C in the host terminal running the launcher. It removes that
   clone. The launcher also discards it if the terminal hangs up or the three-hour walkthrough
   limit expires. Run the command again to see Welcome from scratch.

### Codex: Done checks edits made outside the sheet

In a disposable guest, open Codex setup, disable the shared server, install and enable hooks,
then trust them. Once **Done** is enabled, leave the sheet open. In a guest terminal, edit
`~/.codex/config.toml`, changing the existing `hooks = true` line under `[features]` to
`hooks = false`. Save, then click **Done** directly, without clicking either Recheck button.
The sheet must stay open, step 3 must become incomplete, and Done must become disabled.
Click **Enable Hooks** to restore the flag; **Done** should now close the sheet.

If the launcher reports a cleanup problem, check `tart list`. Verify the printed
`juggler-onboarding-…` VM belongs to your run before stopping it or running `tart delete <clone-name>`.
A failed clone command does not establish ownership. Leave the base and other VMs alone.

Use the [clean-install integration test](../juggler-hooklinesinker-clean-install/README.md) to
verify a signed release or to test real agent hook delivery after onboarding.
