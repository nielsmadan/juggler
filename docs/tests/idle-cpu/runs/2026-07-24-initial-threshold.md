# 2026-07-24: initial threshold

- **Purpose:** Add the end-to-end idle-CPU guard and choose its threshold.
- **Revision:** `8bca5a6` (chore: add idle-CPU regression harness and CI guard).
- **Setup:** GitHub Actions `idle-cpu` job on `macos-26`. It ran `just test-idle-cpu` with
  `PERF_XCCONFIG=ci.xcconfig`, bridges off, and the script defaults: port 7484, 8 s settle,
  20 s window. The runner image and Xcode version were not recorded.
- **Threshold:** 0.10 core. This was a design choice: a real idle app reads about 0, and a
  spinning handler burns at least one core.

## Results

The job succeeded in [CI run 30095497123](https://github.com/nielsmadan/juggler/actions/runs/30095497123)
on 2026-07-24 (push to `main`). The core reading was **not recorded**. The original note said
to confirm the threshold against the first green CI run, but by 2026-12-05 GitHub no longer
served that job's log (HTTP 410).

## Conclusion

The threshold held on the first CI run, but there is no measured reading for this date. See the
[2026-12-04 run](2026-12-04-ci-main.md) for the first recorded reading.
