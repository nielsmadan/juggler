# Idle CPU

Checks that Juggler uses next to no CPU while idle. This test covers regressions such as leaked
spinners and re-render loops. The iTerm2 stderr regression that motivated it burned 679% CPU
(see `JugglerTests/ITerm2StderrDrainTests.swift`).

CI's `idle-cpu` job runs the bridges-off variant on every push to `main` and every pull request
([`.github/workflows/ci.yml`](../../../.github/workflows/ci.yml)). Run it by hand when you:

- change the threshold;
- investigate an idle-CPU report;
- touch the iTerm2 daemon, stderr draining, or timers (use `--with-bridges` for these).

## Layers

- **Unit:** Swift Testing tests tagged `.performance` in
  [`ITerm2StderrDrainTests.swift`](../../../JugglerTests/ITerm2StderrDrainTests.swift).
  `just test` and CI's `just coverage` run them with the rest of `JugglerTests`.
  `just test-perf` runs only that suite.
- **End to end:** `just test-idle-cpu` builds Debug, launches the app, seeds five sessions, and
  measures the process's CPU time over a quiet window. The script is
  [`scripts/perf/idle-cpu.sh`](../../../scripts/perf/idle-cpu.sh).

## Prerequisites

- Xcode, `just`, and the Rust toolchain. `just build` uses Rust to stage hooklinesinker; see
  [release packaging](../../tech/release.md).
- **The user's approval.** The test launches a second Juggler, which can take focus.

The test instance registers the shared `juggler` hooklinesinker consumer with its own sink
(`http://127.0.0.1:7484/hook`). This replaces the sink of the Juggler you normally run. After a
local run, restart your normal Juggler so it registers its own port again. This comes from code
reading (`registerStatusConsumer` in `Juggler/JugglerApp.swift`) and has not been observed in a
run. See [test instances](../../tech/hook-server.md#port-override-and-test-instances).

## Steps

From the repository root:

```bash
just test-idle-cpu                 # bridges off, as in CI
just test-idle-cpu --with-bridges  # local only: also starts the real iTerm2 daemon
```

CI sets `PERF_XCCONFIG=ci.xcconfig` so it builds without code signing. You can override these
environment variables:

| Variable | Default | Meaning |
|---|---|---|
| `IDLE_CPU_THRESHOLD` | `0.10` | Fail when the process uses this many cores or more |
| `IDLE_CPU_PORT` | `7484` | Hook port passed to the instance as `-hookPort` |
| `IDLE_CPU_SETTLE` | `8` | Seconds to wait after seeding, before measuring |
| `IDLE_CPU_WINDOW` | `20` | Measurement window in seconds |

The script kills the instance on exit. It does not unregister the consumer.

## Evaluation

The script prints `Idle CPU over <window>s: <n> core(s) (threshold <t>)` followed by `PASS`. It
fails if the app exits early or the reading reaches the threshold. Cores = (`ps -o cputime`
after the window − before) ÷ window seconds, for the app's PID only.

A truly idle app reads about 0. The 0.10 threshold leaves a wide margin below one spinning
thread, which burns about one core. If CI becomes noisy, raise it here and record the change
as a new run.

On a Mac with iTerm2 installed, the bridges-off run can still start the iTerm2 daemon briefly
through hook-triggered recovery. The measurement stays valid because it counts only the app's
PID. The daemon socket is per port (`iterm2_daemon_7484.sock`), so it cannot collide with the
daemon of your normal Juggler.

## Recorded runs

- [2026-07-24 initial threshold](runs/2026-07-24-initial-threshold.md): 0.10 core chosen;
  reading not recorded.
- [2026-12-04 CI on main](runs/2026-12-04-ci-main.md): 0.0000 core. This is the current
  baseline.
