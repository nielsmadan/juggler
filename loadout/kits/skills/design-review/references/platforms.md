# Platform checks

Select checks that affect the task and the app's supported conditions. Use the project's tooling and
established QA evidence. A captured configuration establishes what happened in that configuration.

## Desktop

- Start with the window arrangement people use for the task, including full screen if that is the
  normal setup. Check resizing, split panes, selection and focus, and whether actions stay accessible
  as the window changes. Check multi-window behavior when commands depend on the active window.
- Walk the relevant keyboard and pointer paths. Check command availability, menu and shortcut
  consistency, focus after dismissing a dialog, and access to actions exposed by hover.
- Use a native capture or QA run for window chrome, menu commands, and OS-level input. For Tauri or
  Electron, treat a browser preview as evidence about rendered content in that preview. Verify
  differences that depend on the app shell or system integration in the desktop app.

Consult the appropriate platform guidance when it affects a finding.
[Designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) ·
[Windows keyboard interactions](https://learn.microsoft.com/en-us/windows/apps/develop/input/keyboard-interactions)

## Mobile and tablet

- Use the target OS and a representative device class. Walk the primary touch path, including
  system Back or the applicable navigation gesture. Look at controls near system bars, touch target
  spacing, and access to the primary action with the software keyboard open.
- Check the relevant adaptive cases, such as large text, appearance, rotation, or split view. For
  workflows that can be interrupted, check that returning preserves the expected state and that
  permission or connectivity failures have a usable route forward.
- Evaluate each claimed behavior on the OS it concerns. Shared React Native, Flutter, or other
  cross-platform code can produce different affordances, semantics, or navigation on each target.

[Designing for iOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-ios) ·
[Android app quality guidelines](https://developer.android.com/docs/quality-guidelines/core-app-quality)

## Web

- Check the user's typical viewport and input, then applicable reflow, zoom, keyboard navigation,
  focus, and browser history. Test touch for web interfaces people use on phones or tablets.
- Compare equivalent states with the same data and viewport when reviewing a change. Use the
  governing accessibility criteria for the web surface and verify the actual failure condition.

[Web Content Accessibility Guidelines](https://www.w3.org/TR/WCAG22/)
