---
name: design-review
description: Review the visual design and usability of a desktop, mobile, or web screen or task flow. Use for UI critique, UX audits, and reviewing screenshots, prototypes, or a running interface. Focus on how a person understands and uses the interface.
---

# Design Review

Run a standalone review of an interface as experienced by its users. Cover both visual design
and the task by default. `--ui` focuses on presentation and affordances. `--ux` focuses on the
steps, feedback, and recovery. Follow both lenses only as far as the requested focus needs.
Report findings and proposed changes. Apply fixes only when asked.

--8<-- "review-grading.md"

## Establish the review context

- Name the surface, intended user, task, starting point, and observable success condition. Reuse
  product use cases and design guidance when they apply. Ask only when an unknown would materially
  change the review. Label assumptions about how often a task or configuration occurs.
- Identify the shipping platform and the window sizes, screen sizes, and inputs people use for the
  task. Start with a representative configuration. Treat minimum sizes and rare states as additional
  coverage unless the user or product context establishes that they are routine.
- Start with supplied artifacts or applicable QA captures. Establish the build or design revision
  and state they represent. Recheck applicability when the reviewed surface has changed since the
  capture. Use the project's QA procedure to inspect a preview, fixture-backed app, or permitted
  device or VM when more evidence is needed. Follow project rules for launching or changing app
  state. See [platform checks](references/platforms.md) for what to exercise.
- For a catalog proposal, open the baseline and proposal stories and read the documented preview
  limits. Compare equivalent fixture data, viewport, theme, and task state where applicable.

## Inspect the screen and walk the task

1. **Look at the starting state.** Notice what draws attention first, which actions look available,
   and what the current context or selection appears to be. Relate visual hierarchy, grouping,
   type, spacing, contrast, density, and consistency to the task and the app's visual intent.
   Judge visual emphasis by the surface's purpose. A screen used for routine work needs a hierarchy
   people can scan quickly. A welcome screen or milestone can use a stronger focal point to orient
   people or mark progress.
   Compare relevant sibling screens and states. Check what headings, hints, badges, and panels
   contribute to understanding the task or finding the next action. Look for repeated copy,
   implementation terms users do not need, and visual details that compete for attention.
   Keep choices that serve the task or express the app's character.
2. **Follow the ordinary path from entry to result.** At each decision, check whether a person can
   find the next action, predict its effect, and tell what happened. Check the recovery paths that
   matter, such as cancelling, retrying, undoing, or resuming after interruption. Inspect applicable
   empty, loading, error, and selection states. Verify that labels, counts, and confirmations match
   the data and outcome. Check whether a failed load looks empty, a page count reads as a total,
   or a pending action appears complete. Treat the walkthrough as an expert assessment.
3. **Check the supported platform and input paths.** Use the platform reference for the conditions in
   scope. Accessibility is part of the task. Assess the actual result for the input or assistive
   technology in question and consider alternatives usable with that same input.

## Match the claim to the evidence

- **Screenshot or visual prototype.** Cite the screen and visible region. Assess what can be seen,
  including layout, visible states, labels, and visual emphasis. Describe unimplemented interactions
  as design assumptions with a way to validate them.
- **Recording, QA run, or observed interaction.** Cite the steps, state, and environment exercised.
  Use this for claims about feedback, focus, recovery, navigation, or timing. Claim screen reader
  behavior only with evidence for the specific app, platform, and assistive technology.
- **Source.** Use it to establish a reachable result when the code and relevant platform behavior
  settle the question. Use visual evidence for judgments about the rendered hierarchy or density.
  Treat a missing modifier, handler, or button label as a lead and check native defaults and other
  routes.

Try to disprove each finding. Check whether a sibling state, documented design choice, or usable
alternate route changes the consequence. Distinguish an observed problem from a promising design
idea. Use platform guidance to explain an applicable convention and label discretionary judgments.
Put claims that still require evidence in validation gaps.

## Report

State the task, platform, evidence, and scope. Lead with the change that would most help the task
and identify any strengths to preserve. Group repeated instances of the same issue. For each
finding, give the screen or step, evidence, user consequence and available recovery, a proposed
change, and a way to verify it. Use the shared priorities and keep uncertainty separate from impact.
Name the specific conditions still to check. Report in the conversation unless a file is requested.

Use `review-product` for which jobs the product should serve. This review uses any existing user and
job context to assess the interface for the task at hand. `review-swiftui` covers SwiftUI
implementation and native API usage. Reuse QA evidence where available and keep the design review
separate from code review.

## Examples

- `design-review --ui these desktop Settings screenshots`. Check whether the labels and placement
  make it clear which setting controls a row detail. If the setting works and rows with no value
  correctly stay blank, a short explanation of the blank state can be Nice to Have.
- `design-review --ux entering an ID on Android`. Follow the steps from picking the item to entering
  a valid ID and continuing with the software keyboard open. Check what system Back does to the
  entry. If the artifacts show only the starting screen, put Back and submission in validation gaps.

## Method references

- [gstack design review](https://github.com/garrytan/gstack/blob/9c10214a3d00f3e92458fc6ebd6c548e110765fe/design-review/SKILL.md#L360-L404)
  for observing the first impression before applying a checklist.
- [Cognitive Walkthrough](https://github.com/mastepanoski/claude-skills/blob/main/skills/cognitive-walkthrough/SKILL.md)
  for the task and feedback questions.
- [Improve UI](https://github.com/ibelick/skills/blob/1018bb9fe75e137c110331b1839bac86e767180b/skills/improve-ui/SKILL.md)
  for tracing what governs the visible interface and testing whether the evidence supports a finding.
- [Apple Design](https://github.com/dickwu/apple-design-skill/blob/main/SKILL.md)
  for routing to the relevant platform conventions.
- [unslop-anything](https://github.com/erkamyaman/unslop-anything/blob/88363dd597b7b875f9baa6192c06d2603a890d2b/skills/unslop-anything/reference/tells.md#L25-L37)
  for checking that visible labels, counts, and states reflect what happened.
- [LLM UI Smells](https://gist.github.com/birep/bb865b2799d3f86d55fde62d7911afbb)
  for spotting redundant copy and UI labels that surface implementation language.
- [Impeccable](https://github.com/pbakaus/impeccable/blob/main/.agents/skills/impeccable/SKILL.md#modes)
  for matching visual emphasis to the surface's purpose.
