//
//  ShortcutCenter.swift
//  Juggler
//
//  The settings UI, legends, and hint HUD share one ShortcutKit registry.
//

import ShortcutKit
import ShortcutKitGlobal
import ShortcutKitUI
import SwiftUI

@MainActor
final class ShortcutCenter {
    static let shared = ShortcutCenter()

    /// Dispatch synchronously so cycle actions capture whether a terminal is frontmost at key-down.
    let globalContext = ShortcutContext<GlobalAction>(
        global: "global",
        displayName: "Global Shortcuts"
    ) { action, _ in
        HotkeyManager.shared.dispatch(action)
    }

    let sessionListContext = ShortcutContext<SessionListAction>(
        "sessionList",
        displayName: "Shortcuts"
    )

    let sessionMonitorContext = ShortcutContext<SessionMonitorAction>(
        "sessionMonitor",
        displayName: "Session Monitor"
    )

    let snoozeEditorContext = ShortcutContext<SnoozeEditorAction>(
        "snoozeEditor",
        displayName: "Quick Snooze",
        includeInSettings: false
    )

    static func makeRegistry(
        contexts: [AnyShortcutContext], defaults: UserDefaults = .standard
    ) -> ShortcutRegistry {
        let contextIDs = Set(contexts.map(\.id))
        let exclusiveContexts: [Set<String>] = [["sessionList", "snoozeEditor"], ["sessionMonitor", "snoozeEditor"]]
        let registry = ShortcutRegistry(
            contexts: contexts,
            mutuallyExclusiveContexts: exclusiveContexts.filter { $0.isSubset(of: contextIDs) },
            migrations: [
                .renameAction(context: "global", from: "editNote", to: "sessionMenu"),
                .custom { state in
                    if !defaults.bool(forKey: AppStorageKeys.migratedSnoozeShortcut) {
                        preserveExistingSnoozeConflicts(in: &state)
                    }
                    if contextIDs.contains("snoozeEditor"),
                       !defaults.bool(forKey: AppStorageKeys.migratedQuickSnoozeShortcuts) {
                        preserveExistingQuickSnoozeConflicts(in: &state)
                    }
                }
            ],
            store: UserDefaultsStore(defaults: defaults)
        )
        let needsSnoozeMigration = !defaults.bool(forKey: AppStorageKeys.migratedSnoozeShortcut)
        let needsQuickMigration = contextIDs.contains("snoozeEditor")
            && !defaults.bool(forKey: AppStorageKeys.migratedQuickSnoozeShortcuts)
        if !needsSnoozeMigration, !needsQuickMigration {
            registry.flushPendingSave()
        } else if registry.reload() {
            defaults.set(true, forKey: AppStorageKeys.migratedSnoozeShortcut)
            if needsQuickMigration { defaults.set(true, forKey: AppStorageKeys.migratedQuickSnoozeShortcuts) }
        }
        return registry
    }

    private static func preserveExistingQuickSnoozeConflicts(in state: inout RawState) {
        let globalShortcuts = GlobalAction.allCases.flatMap { action in
            state.overrides["global"]?[action.rawValue] ?? action.definition.defaultShortcuts
        }
        for action in SnoozeEditorAction.allCases {
            if let overrides = state.overrides["snoozeEditor"]?[action.rawValue] {
                let accepted = overrides.filter { SnoozeShortcutPolicy.editorIssue(for: $0) != .editorCommand }
                if accepted != overrides { state.overrides["snoozeEditor", default: [:]][action.rawValue] = accepted }
            } else if action.definition.defaultShortcuts.contains(where: {
                SnoozeShortcutPolicy.isShadowed($0, by: globalShortcuts)
            }) {
                state.overrides["snoozeEditor", default: [:]][action.rawValue] = []
            }
        }
    }

    private static func preserveExistingSnoozeConflicts(in state: inout RawState) {
        let snooze = SessionListAction.snooze.rawValue
        guard state.overrides["sessionList"]?[snooze] == nil,
              case let .discrete(binding)? = SessionListAction.snooze.definition.defaultShortcuts.first,
              let step = binding.steps.first else { return }
        let existing = [
            ("global", GlobalAction.allCases.map(\.rawValue)),
            ("sessionList", SessionListAction.allCases.filter { $0 != .snooze }.map(\.rawValue)),
            ("sessionMonitor", SessionMonitorAction.allCases.map(\.rawValue))
        ].flatMap { context, actions in
            actions.flatMap { state.overrides[context]?[$0] ?? [] }
        }
        if existing.contains(where: { shortcut in
            if case let .discrete(shortcut) = shortcut { return shortcut.steps.first == step }
            return false
        }) {
            state.overrides["sessionList", default: [:]][snooze] = []
        }
    }

    let registry: ShortcutRegistry
    let hintPresenter: ShortcutHintPresenter
    let hintOptions = HintHUDOptions(placement: .top, presentation: .window)

    private let globalActivator = CarbonGlobalActivator()
    private var didStart = false

    private init() {
        let registry = Self.makeRegistry(contexts: [
            globalContext, sessionListContext, sessionMonitorContext, snoozeEditorContext
        ])
        self.registry = registry
        hintPresenter = ShortcutHintPresenter(registry: registry)
    }

    /// Start system-wide hotkey registration. Idempotent.
    func start() {
        guard !didStart else { return }
        didStart = true
        do {
            try globalActivator.start(registry)
        } catch {
            logError(.hotkey, "Global hotkey activator failed to start: \(error)")
        }
    }
}

extension View {
    // Key-window gating scopes ShortcutKit's per-activation handler to the receiving window.
    func keyWindowShortcutContext<A: ShortcutAction>(
        _ context: ShortcutContext<A>,
        isActive: Bool,
        dispatch handler: @escaping @MainActor (A, ShortcutDispatch) -> Void
    ) -> some View {
        background(
            Group {
                if isActive {
                    Color.clear
                        .frame(width: 0, height: 0)
                        .activeShortcutContext(context, dispatch: handler)
                }
            }
        )
    }
}
