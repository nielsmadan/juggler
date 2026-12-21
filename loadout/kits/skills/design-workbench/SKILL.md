---
name: design-workbench
description: Set up and maintain a Storybook UI catalog, explore design changes in runnable stories, and connect published previews to Git history. Use for onboarding a visual design workspace, adding screen or component states, prototyping UI changes, or finding historical designs. Use design-review for critique alone.
---

# Design Workbench

Make the application's real UI easy for people and agents to browse, compare, and change.
Use Storybook for supported web frontends and React Native. Keep stories, fixtures, tokens,
and design decisions with the code; keep generated builds, screenshots, and recordings out of
Git. Establish history from onboarding onward, without backfilling earlier commits.

## Choose the work

Infer the operation from the request; these are invocation examples, not CLI subcommands:

- `design-workbench setup`: onboard the repository and establish its baseline catalog.
- `design-workbench explore <change>`: create a reviewable proposal using the catalog.
- `design-workbench refresh <scope>`: update coverage after implementation or detect drift.
- `design-workbench history <commit or surface>`: locate a design revision or its changes.

A proposal request authorizes prototype work, not adopting the proposal in the shipping UI.
Reuse approval already given for implementation. Creating this skill or discussing a catalog
does not itself authorize onboarding a repository or publishing its contents.

## Establish the project contract

Read existing project instructions, UI architecture, preview commands, design guidance, and
hosting configuration. Extend a working catalog rather than creating a parallel one. Check
the installed framework and Storybook versions against the relevant official documentation
before choosing packages or configuration; do not upgrade the application to fit a template.

Choose the renderer by the UI technology:

- **Web, Tauri, Electron:** render the real frontend components with the matching Storybook
  framework. Replace Tauri IPC or Electron preload dependencies at their boundary with fixture
  adapters. Native windows, menus, tray behavior, and OS integration still need the real app.
- **React Native:** choose on-device Storybook for native fidelity; use React Native Web for
  an online catalog when the components support it. Both can coexist. Label browser previews
  as web renders and list unsupported native behavior.
- **SwiftUI, AppKit, Flutter, or another unsupported renderer:** stop before any Storybook
  work. Report the mismatch and propose that platform's own preview or catalog approach (for
  example Xcode previews for SwiftUI and AppKit, Widgetbook for Flutter), then end with that
  proposal for the user to decide. The catalog, publication and exploration steps below are for
  Storybook catalogs. Do not silently rewrite the UI in React or claim a browser imitation
  represents native rendering.

Record a compact project contract in the existing design docs, defaulting to
`docs/design/workbench.md`. It should let another agent find the catalog and run the workflow:

- Users, main tasks, visual direction, density, typography, spacing, color, and interaction
  conventions. Derive these from existing evidence; mark proposed conventions as proposals.
  A restrained desktop utility and an expressive consumer app need different choices.
- Source locations, local commands, fixtures/adapters, supported viewports and themes, and
  the boundary between preview behavior and behavior tested in the application.
- Baseline revision, current catalog URL, publication/history lookup, coverage scope and gaps.

Prefer existing tokens and shared styles. Extract useful repeated values when needed; do not
invent a comprehensive design system or restyle the app as part of baseline setup.

## Set up or refresh the catalog

1. Inventory the actual screens, dialogs, reusable components, and meaningful states from routes,
   navigation, source, and available captures. Reuse an existing inventory; otherwise keep a small
   machine-readable inventory such as `design/catalog.json`. Give each surface a stable ID, its
   source paths, story IDs, and coverage status. Keep uncovered items visible with a reason.
   Preserve IDs across renames and retire removed entries so history stays traceable.
2. Wire Storybook to the application's real styles, providers, fonts, and components. Reuse the
   repository's package manager and scripts. Isolate side effects with the smallest practical
   boundary; avoid broad architecture changes merely to make a component render alone.
3. Add full-screen and task-state stories as well as useful component stories. Include ordinary
   populated states and relevant empty, loading, failure, selection, and long-content states.
   Use deterministic synthetic fixtures, including fixed time and IDs where they affect output.
   Pin locale and timezone for repeatable captures and record them alongside the clock settings.
   Stories must not read personal app data or invoke real destructive actions.
   Keep fixture state consistent with the mounted app: a theme or viewport change must not
   replace an API underneath consumers that still hold the previous one. Scope or reset the
   preview's persisted state between stories without clearing unrelated browser storage.
   Dispose of timers and subscriptions when leaving a story; model held loading states with
   controlled pending operations rather than very long delays.
4. Make the inventory queryable by people and agents: list current surfaces and states, resolve
   stable IDs to story links and source paths, and identify missing coverage. Reuse Storybook's
   generated index for story discovery; the inventory records intent and gaps, not another copy
   of every generated field. Validate that covered entries resolve to real stories and files.
5. Build and open the catalog. Inspect representative full screens, meaningful state changes,
   and representative sizes. Compare against the running application or revision-matched
   captures where available; record fidelity as unverified when only source is available.
   Verify each state with a positive assertion for what distinguishes it: the expected empty
   message, loaded content, error with recovery action, or named dialog. Finishing a play function,
   waiting a fixed delay, or finding no loading text does not prove the intended state was reached.
   Provide and run a repeatable story-state check using the project's supported runner. Keep its
   result separate from build/index validation; report unexercised states as verification gaps.
   Exercise switching stories, revisiting a changed story, and changing theme and viewport on a
   stateful screen. Check that fixture and stored state remain isolated and that the expected
   state still renders. Compare against the app as above; passing assertions alone does not
   establish visual fidelity.
6. Set up online access and commit-linked publication only when the user asked for online
   previews or the repository already publishes its catalog; otherwise finish with the local
   catalog and name publication as an optional next step. When it applies, use
   [publication and history](references/publication.md) and reuse an authorized host and access
   policy. If no destination is established, prepare the build and publishing configuration,
   then resolve that concrete hosting/access decision. Local preview readiness is partial
   completion when online access was requested.

For refresh, inspect changes to components, shared styles, providers, fixtures, and dependencies,
not just story files. Add newly reachable states and retire removed surfaces. Verify affected
stories and rebuild the catalog. Report coverage honestly rather than calling a sample complete.

## Explore a design change

Start from the current screen stories and the user's task. Inspect the rendered interface before
deciding where information or actions belong. State the hierarchy or interaction problem and
preserve the app's established visual direction unless the user asks to change it.

If the target has no runnable story, create a minimal local baseline or isolated prototype for
that surface. Full catalog onboarding and online publication remain separate scope decisions.

Create the smallest useful proposal in an explicitly labeled story or prototype component.
Keep the baseline view available for comparison. Prototype shared-style changes in a scoped
wrapper so they do not silently alter the shipping UI or the baseline. Reuse real components;
check portaled dialogs and menus as well as in-tree content. Mark any substituted behavior.
Offer multiple directions only when they answer a real design
choice, and explain what each changes for the user.

Show working preview links, inspect the render, and exercise the interactions that make the
proposal meaningful. When critique is requested or needed to resolve a design choice, use
`design-review`. Pass the user's task, the baseline and proposal story links, and the preview's
platform limits. Use the findings to refine the proposal and carry any real-app verification gaps
into the handoff.

When implementation is authorized, apply the accepted direction to production components,
refresh their canonical stories and fixtures, and remove superseded prototype duplication.
Update the design contract when a reusable convention changed. Verify both the catalog and
the affected real-app flow; record any platform checks that could not be exercised.

## Find a historical design

Use the lookup rules in [publication and history](references/publication.md). Distinguish the
design at a commit, commits that edited a source file, and commits that visibly changed a
surface. Never substitute the latest preview for a missing historical build.

## Finish

Give the entry URL or local command, relevant screen/story links, source locations, coverage
and fidelity gaps, and publication status. For a proposal, name the decision awaiting review;
for implementation, report what changed and what was exercised. Do not claim online availability
or historical recovery until the corresponding lookup has been tested.

## Official references

- [Storybook frameworks](https://storybook.js.org/docs/get-started/frameworks)
- [Building pages](https://storybook.js.org/docs/writing-stories/build-pages-with-storybook)
- [Publishing Storybook](https://storybook.js.org/docs/sharing/publish-storybook)
- [React Native: on-device and web](https://storybook.js.org/docs/get-started/frameworks/react-native-web-vite)
- [Tauri mocks](https://v2.tauri.app/develop/tests/mocking/)
- [Electron process boundaries](https://www.electronjs.org/docs/latest/tutorial/process-model)
