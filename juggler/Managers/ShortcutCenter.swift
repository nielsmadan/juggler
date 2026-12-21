//
//  ShortcutCenter.swift
//  Juggler
//
//  Owns the single shared ShortcutKit registry: the global hotkey context and
//  the local session-list and session-monitor contexts, plus the Carbon activator
//  that registers the global bindings system-wide. The registry is the one object the settings UI,
//  legends, and hint HUD observe.
//

import ShortcutKit
import ShortcutKitGlobal
import ShortcutKitUI
import SwiftUI

@MainActor
final class ShortcutCenter {
    static let shared = ShortcutCenter()

    /// Global hotkeys. The handler runs system-wide (via Carbon) and routes to
    /// `HotkeyManager`, which captures terminal-frontmost state synchronously
    /// before any async hop.
    let globalContext = ShortcutContext<GlobalAction>(
        global: "global",
        displayName: "Global Shortcuts"
    ) { action, _ in
        HotkeyManager.shared.dispatch(action)
    }

    /// Session-list shortcuts. Local: the dispatch handler is bound per-window
    /// at activation by `keyWindowShortcutContext`.
    let sessionListContext = ShortcutContext<SessionListAction>(
        "sessionList",
        displayName: "Shortcuts"
    )

    let sessionMonitorContext = ShortcutContext<SessionMonitorAction>(
        "sessionMonitor",
        displayName: "Session Monitor"
    )

    static func makeRegistry(
        contexts: [AnyShortcutContext], defaults: UserDefaults = .standard
    ) -> ShortcutRegistry {
        let registry = ShortcutRegistry(
            contexts: contexts,
            migrations: [
                .renameAction(context: "global", from: "editNote", to: "sessionMenu"),
                .custom { state in
                    guard !defaults.bool(forKey: AppStorageKeys.migratedSnoozeShortcut) else { return }
                    preserveExistingSnoozeConflicts(in: &state)
                }
            ],
            store: UserDefaultsStore(defaults: defaults)
        )
        if defaults.bool(forKey: AppStorageKeys.migratedSnoozeShortcut) {
            registry.flushPendingSave()
        } else if registry.reload() {
            defaults.set(true, forKey: AppStorageKeys.migratedSnoozeShortcut)
        }
        return registry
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
        let registry = Self.makeRegistry(contexts: [globalContext, sessionListContext, sessionMonitorContext])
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
