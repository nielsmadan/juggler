//
//  ShortcutActions.swift
//  Juggler
//
//  Action raw values identify saved bindings. Migrate any changed ID with ShortcutMigration.
//  Default changes affect actions without stored overrides.
//

import Foundation
import ShortcutKit

/// System-wide hotkeys, registered via `ShortcutKitGlobal`'s
/// `CarbonGlobalActivator`. Fire whether or not Juggler is frontmost.
enum GlobalAction: String, ShortcutAction {
    case cycleForward
    case cycleBackward
    case backburner
    case sendToBack
    case reactivateAll
    case goToLastNotification
    case sessionMenu
    case showMonitor

    var definition: ShortcutActionDefinition {
        switch self {
        case .cycleForward:
            .init("Cycle Forward:", Shortcut("cmd+shift+k"))
        case .cycleBackward:
            .init("Cycle Backward:", Shortcut("cmd+shift+j"))
        case .backburner:
            .init("Backburner Current:", Shortcut("cmd+shift+l"))
        case .sendToBack:
            .init("Send to Back:", Shortcut("cmd+shift+o"))
        case .reactivateAll:
            .init("Reactivate All:", Shortcut("cmd+shift+h"))
        case .goToLastNotification:
            .init(
                "Last Notification:",
                Shortcut("cmd+shift+e"),
                description: "Activates the session from the most recent notification."
            )
        case .sessionMenu:
            .init(
                "Session Menu:",
                Shortcut("cmd+shift+m"),
                description: "Opens a menu to prioritize, hide, rename, note or snooze the focused tracked session."
            )
        case .showMonitor:
            .init(
                "Show Monitor:",
                Shortcut("cmd+shift+semicolon"),
                description: "Cycles: popover → monitor window → back to previous app."
            )
        }
    }
}

/// Session-list shortcuts active when the monitor, popover or session menu is key and has no open editor.
enum SessionListAction: String, ShortcutAction {
    case activate
    case moveDown
    case moveUp
    case backburner
    case sendToBack
    case reactivateSelected
    case reactivateAll
    case rename
    case editNote
    case cycleModeForward
    case cycleModeBackward
    case toggleBeacon
    case toggleAutoNext
    case toggleAutoRestart
    case togglePermissionFirst
    case snooze

    var definition: ShortcutActionDefinition {
        switch self {
        case .activate: .init("Activate", Shortcut("return"))
        case .moveDown: .init("Move Down", Shortcut("k"))
        case .moveUp: .init("Move Up", Shortcut("j"))
        case .backburner: .init("Backburner", Shortcut("l"))
        case .sendToBack: .init("Send to Back", Shortcut("o"))
        case .reactivateSelected: .init("Reactivate Selected", Shortcut("shift+l"), allowsKeyRepeat: false)
        case .reactivateAll: .init("Reactivate All", Shortcut("h"))
        case .rename: .init("Rename", Shortcut("r"))
        case .editNote: .init("Edit Note", Shortcut("m"))
        case .cycleModeForward: .init("Cycle Mode Forward", Shortcut("tab"))
        case .cycleModeBackward: .init("Cycle Mode Backward", Shortcut("shift+tab"))
        case .toggleBeacon: .init("Toggle Beacon", Shortcut("b"))
        case .toggleAutoNext: .init("Auto Next", Shortcut("a"))
        case .toggleAutoRestart: .init("Auto Restart", Shortcut("q"))
        case .togglePermissionFirst: .init("Permission First", Shortcut("p"))
        case .snooze: .init("Snooze", Shortcut("s"), allowsKeyRepeat: false)
        }
    }

    var legendLabel: String? {
        switch self {
        case .reactivateSelected: "Reactivate"
        case .cycleModeForward: "Mode →"
        case .cycleModeBackward: "Mode ←"
        default: nil
        }
    }

    var showsInMenuLegend: Bool {
        switch self {
        case .activate, .moveDown, .moveUp, .backburner, .sendToBack,
             .reactivateSelected, .reactivateAll, .rename,
             .editNote, .snooze,
             .cycleModeForward, .cycleModeBackward:
            true
        case .toggleBeacon, .toggleAutoNext, .toggleAutoRestart, .togglePermissionFirst:
            false
        }
    }
}

enum SessionMonitorAction: String, ShortcutAction {
    case toggleSelectedHidden
    case toggleHiddenVisibility
    case toggleSelectedPrioritized

    var definition: ShortcutActionDefinition {
        switch self {
        case .toggleSelectedHidden:
            .init("Hide / Unhide", Shortcut("e"), allowsKeyRepeat: false)
        case .toggleHiddenVisibility:
            .init("Show Hidden", Shortcut("cmd+e"), allowsKeyRepeat: false)
        case .toggleSelectedPrioritized:
            .init("Prio", Shortcut("y"), allowsKeyRepeat: false)
        }
    }
}

nonisolated enum SnoozeEditorAction: String, ShortcutAction {
    case minute
    case hour
    case day

    var durationInput: String {
        switch self {
        case .minute: "1m"
        case .hour: "1h"
        case .day: "1d"
        }
    }

    var definition: ShortcutActionDefinition {
        switch self {
        case .minute: .init("1 minute", Shortcut("ctrl+m"), allowsKeyRepeat: false)
        case .hour: .init("1 hour", Shortcut("ctrl+h"), allowsKeyRepeat: false)
        case .day: .init("1 day", Shortcut("ctrl+d"), allowsKeyRepeat: false)
        }
    }
}

enum SessionRowContextAction: CaseIterable {
    case rename
    case editNote
    case backburner
    case reactivate
    case snooze

    var shortcutAction: SessionListAction {
        switch self {
        case .rename: .rename
        case .editNote: .editNote
        case .backburner: .backburner
        case .reactivate: .reactivateSelected
        case .snooze: .snooze
        }
    }

    func isAvailable(for session: Session) -> Bool {
        switch self {
        case .backburner: !session.isManuallyBackburnered
        case .reactivate: session.isManuallyBackburnered || session.isSnoozed
        case .rename, .editNote, .snooze: true
        }
    }

    func label(for session: Session) -> String {
        switch self {
        case .rename: "Rename..."
        case .editNote: "Edit Note…"
        case .backburner: "Backburner"
        case .reactivate: "Reactivate"
        case .snooze: SessionRowAction.snooze.label(for: session)
        }
    }
}

enum MonitorControlAction: CaseIterable {
    case permissionFirst
    case autoNext
    case autoRestart
    case beacon

    var title: String {
        switch self {
        case .beacon: "Beacon"
        default: String(localized: shortcutAction.definition.displayName)
        }
    }

    var shortcutAction: SessionListAction {
        switch self {
        case .permissionFirst: .togglePermissionFirst
        case .autoNext: .toggleAutoNext
        case .autoRestart: .toggleAutoRestart
        case .beacon: .toggleBeacon
        }
    }
}

extension ShortcutContext where Action == SessionListAction {
    func notifyHint(for action: SessionListAction) {
        guard action != .activate else { return }
        notify(action)
    }
}

enum RowActionShortcut: Equatable {
    case list(SessionListAction)
    case monitor(SessionMonitorAction)
}

extension SessionRowAction {
    var shortcut: RowActionShortcut {
        switch self {
        case .rename: .list(.rename)
        case .note: .list(.editNote)
        case .hide: .monitor(.toggleSelectedHidden)
        case .prio: .monitor(.toggleSelectedPrioritized)
        case .snooze: .list(.snooze)
        }
    }

    init?(_ shortcut: RowActionShortcut) {
        guard let action = Self.allCases.first(where: { $0.shortcut == shortcut }) else { return nil }
        self = action
    }

    @MainActor
    func shortcutDisplayString(
        list: ShortcutContext<SessionListAction>,
        monitor: ShortcutContext<SessionMonitorAction>
    ) -> String? {
        switch shortcut {
        case let .list(action): list.displayStrings(for: action).first
        case let .monitor(action): monitor.displayStrings(for: action).first
        }
    }
}
