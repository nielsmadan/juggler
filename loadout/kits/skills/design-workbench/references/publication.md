# Publication and history

Read when configuring online previews or answering historical queries. Use existing hosting and
CI capabilities before building custom infrastructure. Storybook is the catalog; preserving and
finding old builds is a separate responsibility. Chromatic or static hosting can provide the
build location, but verify the chosen service's access and retention behavior.

## What belongs where

In code Git: stories, fixtures, component source, tokens/styles, the stable surface inventory,
design guidance, and build/publication configuration. These resolve naturally at a source commit.
Do not write a commit's own SHA into a tracked file as part of creating that same commit.

Outside Git: built Storybooks, screenshots, recordings, and generated publication records.
Use the host's immutable build identity or a repository/full-SHA/run-ID namespace. Keep reruns
distinct; a moving `latest` link is a convenience pointer, never the history record.
Store large source media through the project's existing asset/LFS arrangement when applicable.

Only label a build as the design at a commit when its inputs came from that revision. For an
uncommitted proposal, label it as a working-tree preview with its base SHA and a separate run
identity; do not publish it as the clean base commit. Rebuilding the same commit with changed
dependencies or external assets also requires a distinct provenance record.

## Minimal publication contract

Prefer a host's existing metadata/index when it meets these requirements. Otherwise produce a
small JSON publication record alongside each successful build, containing:

- Repository identity, full source SHA, run/build ID, build URL, and build time.
- Renderer/platform, toolchain and lockfile identity, viewport/theme information for captures.
- The catalog for that revision: stable surface IDs, actual story IDs, source paths, and gaps.
- Capture locations and comparison results when captures were produced; captures are optional
  unless the workflow promises visual-change history.

Upload assets before exposing a successful record. Failed builds stay failed and cannot replace
the last successful pointer. Confirm that two machines can access the same catalog and records
under the intended access policy. Use synthetic fixtures; check built output for unintended data.
Do not make a private application's previews public by default.

Configure discovery as well as storage: enumerate builds for the repository, resolve a full SHA
to its records, and find a surface within that revision. Document the concrete URLs or commands.
If the host cannot enumerate by SHA, add a small searchable index or deterministic lookup path;
do not build an asset-management service merely to wrap a static catalog.

## Coverage of Git history

Record the onboarding revision and which commits publication covers. If the requirement is
every commit from onboarding onward, a workflow that builds only the tip of a push or only
merged PRs is insufficient. Enumerate newly reachable commits for the supported refs and publish
each one, or provide an exact-revision rebuild path and explicitly distinguish retained builds
from revisions that can only be rebuilt. Local-only commits are unavailable to remote CI until
transferred. Do not claim they already have online previews.

Start with one build per covered commit. Reusing an earlier build requires proving that all
rendering inputs match, including shared styles, fixtures, dependencies, fonts, and config; a
story file being unchanged is not sufficient. Record any verified reuse explicitly.

Retain published history according to the agreed requirement. Short-lived CI artifacts alone
do not provide lasting history. Record missing, expired, failed, and pre-onboarding revisions
as such. Rebuild historical revisions with their own lockfile/toolchain in an isolated checkout
when authorized; a rebuild is new evidence, not the original historical render. Do not change
the user's active checkout to answer a history question.

## The queries this must support

| Request | Resolution |
| --- | --- |
| Show all current designs | Resolve the configured branch/revision, load its catalog, list screens/components/states and gaps. Show any lag between branch head and last successful build. |
| Show the design at commit X | Resolve X to its full SHA and exact build records. Select platform/run explicitly when more than one exists. Report missing evidence rather than falling back to latest. |
| Which commits edited this design file? | Follow the file's Git history, including renames, and link each relevant commit to its published catalog when available. |
| Which commits changed this screen's appearance? | Trace its stable ID through inventories and compare equivalent rendered states across revisions. Include shared components, styles, providers, assets, and dependencies; source diffs alone are candidates, not proof of a visible change. |

For visual-change queries without stored comparisons, render/capture the relevant revisions on
demand when possible. Keep viewport, theme, renderer, fonts, and fixtures comparable. Separate
changes in capture environment from changes in application design. If only file history is
available, return that narrower answer and name the missing visual evidence.

## Verify the wiring

Exercise the three core lookups: list current surfaces; retrieve an exact published revision;
and navigate from one surface to its source history. Check a known missing SHA returns a gap.
When claiming visual-change history, also verify a real visual difference and an unchanged
surface between two revisions. Do not create Git commits solely for this check without authority;
use available revisions or report what remains untested until the next publication.

Sources to consult for the selected provider:

- [Storybook publication](https://storybook.js.org/docs/sharing/publish-storybook)
- [Chromatic permalinks](https://www.chromatic.com/docs/permalinks/)
- [Chromatic CI integration](https://www.chromatic.com/docs/ci/)
