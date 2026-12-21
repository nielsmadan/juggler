import AppKit
import Carbon.HIToolbox
import ShortcutKit

nonisolated enum SnoozeShortcutIssue: Error, Equatable {
    case keyboardRequired
    case textFocus
    case editorCommand
    case globalConflict
    case quickSnoozeConflict

    var message: LocalizedStringResource {
        switch self {
        case .keyboardRequired: "Record a keyboard shortcut."
        case .textFocus: "Use Command, Control, or a function key so the shortcut works while typing."
        case .editorCommand: "This shortcut is reserved for editing or cancelling."
        case .globalConflict: "This shortcut is already used by a global action."
        case .quickSnoozeConflict: "This shortcut conflicts with another Quick Snooze binding."
        }
    }
}

nonisolated enum SnoozeShortcutPolicy {
    private static let functionKeys = Set([
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ].map(UInt16.init))
    private static let navigationKeys = Set([
        kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End,
        kVK_PageUp, kVK_PageDown, kVK_Delete, kVK_ForwardDelete, kVK_Tab, kVK_Space,
        kVK_Return, kVK_ANSI_KeypadEnter
    ].map(UInt16.init))
    private static let commandEditingKeys = navigationKeys.union([
        kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_Q, kVK_ANSI_V, kVK_ANSI_W,
        kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_Period
    ].map(UInt16.init))
    private static let controlEditingKeys = navigationKeys.union([
        kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_H, kVK_ANSI_J,
        kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_T,
        kVK_ANSI_V, kVK_ANSI_Y, kVK_ANSI_Quote, kVK_ANSI_Slash
    ].map(UInt16.init))
    private static let quickControlKeys = Set([kVK_ANSI_M, kVK_ANSI_H, kVK_ANSI_D].map(UInt16.init))

    static func editorIssue(for shortcut: Shortcut) -> SnoozeShortcutIssue? {
        guard case let .discrete(binding) = shortcut, let first = binding.steps.first,
              case let .key(keyCode) = first.kind,
              binding.steps.allSatisfy({ step in
                  if case .key = step.kind { return true }
                  return false
              }) else {
            return .keyboardRequired
        }
        if binding.steps.contains(where: isCancelStep) { return .editorCommand }
        let modifiers = first.modifiers
        if modifiers.isDisjoint(with: [.command, .control]), !functionKeys.contains(keyCode) { return .textFocus }
        if modifiers.contains(.command), !modifiers.contains(.control), commandEditingKeys.contains(keyCode) {
            return .editorCommand
        }
        if modifiers == .control, quickControlKeys.contains(keyCode) { return nil }
        if modifiers.contains(.control), modifiers.isDisjoint(with: [.command, .option]),
           controlEditingKeys.contains(keyCode) { return .editorCommand }
        return nil
    }

    private static func isCancelStep(_ step: DiscreteShortcut.Step) -> Bool {
        guard case let .key(keyCode) = step.kind else { return false }
        return keyCode == UInt16(kVK_Escape) || (keyCode == UInt16(kVK_ANSI_C) && step.modifiers == .control)
    }

    static func isShadowed(_ shortcut: Shortcut, by globalShortcuts: [Shortcut]) -> Bool {
        guard case let .discrete(binding) = shortcut else { return false }
        return globalShortcuts.contains { global in
            guard case let .discrete(globalBinding) = global, globalBinding.steps.count == 1 else { return false }
            return binding.steps.first == globalBinding.steps.first
        }
    }

    static func issue(
        for shortcut: Shortcut, globalShortcuts: [Shortcut], otherQuickShortcuts: [Shortcut]
    ) -> SnoozeShortcutIssue? {
        if let issue = editorIssue(for: shortcut) { return issue }
        if isShadowed(shortcut, by: globalShortcuts) { return .globalConflict }
        guard case let .discrete(binding) = shortcut else { return .keyboardRequired }
        let conflicts = otherQuickShortcuts.contains { other in
            guard case let .discrete(otherBinding) = other else { return false }
            return binding.steps.starts(with: otherBinding.steps) || otherBinding.steps.starts(with: binding.steps)
        }
        return conflicts ? .quickSnoozeConflict : nil
    }

    static func replacingBinding(
        at index: Int, in current: [Shortcut], with replacement: DiscreteShortcut?,
        globalShortcuts: [Shortcut], otherQuickShortcuts: [Shortcut]
    ) -> Result<[Shortcut], SnoozeShortcutIssue> {
        guard index >= 0, index <= current.count else { return .success(current) }
        var updated = current
        if index < updated.count { updated.remove(at: index) }
        if let replacement {
            let shortcut = Shortcut.discrete(replacement)
            if let issue = issue(for: shortcut, globalShortcuts: globalShortcuts,
                                 otherQuickShortcuts: otherQuickShortcuts + updated) {
                return .failure(issue)
            }
            updated.insert(shortcut, at: index)
        }
        return .success(updated)
    }
}
