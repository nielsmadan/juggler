import Foundation

nonisolated enum AppStorageKeys {
    // General
    static let launchAtLogin = "launchAtLogin"
    static let showInDock = "showInDock"
    static let quitOnMonitorClose = "quitOnMonitorClose"
    static let hasCompletedOnboarding = "hasCompletedOnboarding"
    static let sessionTitleMode = "sessionTitleMode"
    static let sessionNotes = "sessionNotes"
    static let sessionCustomNames = "sessionCustomNames"
    static let sessionDispositions = "sessionDispositions"
    static let restoreRunningSessionsAtLaunch = "restoreRunningSessionsAtLaunch"
    static let controlBarHintDismissed = "controlBarHintDismissed"

    static let queueOrderMode = "queueOrderMode"
    // Notifications
    static let notifyOnIdle = "notifyOnIdle"
    static let notifyOnPermission = "notifyOnPermission"
    static let notifyOnUnsnooze = "notifyOnUnsnooze"
    static let playSound = "playSound"

    static let enableStats = "enableStats"
    static let dailyBusyStats = "dailyBusyStats"
    static let hiddenSessionBindings = "hiddenSessionBindings"
    static let statsUseCyclingColors = "statsUseCyclingColors"
    static let statsBarColorRed = "statsBarColorRed"
    static let statsBarColorGreen = "statsBarColorGreen"
    static let statsBarColorBlue = "statsBarColorBlue"

    // Session list presentation and shortcut migration
    static let useCyclingColors = "useCyclingColors"
    static let showShortcutHelper = "showShortcutHelper"
    static let migratedSnoozeShortcut = "migratedSnoozeShortcut"
    static let migratedQuickSnoozeShortcuts = "migratedQuickSnoozeShortcuts"

    // Session Monitor rows
    static let monitorShowFolderPath = "monitorShowFolderPath"
    static let monitorShowBranch = "monitorShowBranch"
    static let monitorReplaceHomeWithTilde = "monitorReplaceHomeWithTilde"
    static let monitorShowRenameButton = "monitorShowRenameButton"
    static let monitorShowNoteButton = "monitorShowNoteButton"
    static let monitorShowHideButton = "monitorShowHideButton"
    static let monitorRowActionFirst = "monitorRowActionFirst"
    static let monitorRowActionSecond = "monitorRowActionSecond"
    static let monitorRowActionThird = "monitorRowActionThird"
    static let monitorSlotTopLeading = "monitorSlotTopLeading"
    static let monitorSlotTopTrailing = "monitorSlotTopTrailing"
    static let monitorSlotBottomLeading = "monitorSlotBottomLeading"
    static let monitorSlotBottomTrailing = "monitorSlotBottomTrailing"

    // Terminal highlighting
    static let useTerminalCyclingColors = "useTerminalCyclingColors"

    // Highlight triggers
    static let highlightOnHotkey = "highlightOnHotkey"
    static let highlightOnGuiSelect = "highlightOnGuiSelect"
    static let highlightOnNotification = "highlightOnNotification"

    static let tabHighlightEnabled = "tabHighlightEnabled"
    static let tabHighlightDuration = "tabHighlightDuration"
    static let tabHighlightColorRed = "tabHighlightColorRed"
    static let tabHighlightColorGreen = "tabHighlightColorGreen"
    static let tabHighlightColorBlue = "tabHighlightColorBlue"

    static let paneHighlightEnabled = "paneHighlightEnabled"
    static let paneHighlightDuration = "paneHighlightDuration"
    static let paneHighlightColorRed = "paneHighlightColorRed"
    static let paneHighlightColorGreen = "paneHighlightColorGreen"
    static let paneHighlightColorBlue = "paneHighlightColorBlue"

    static let goToNextOnBackburner = "goToNextOnBackburner"
    static let clearSnoozeOnBusy = "clearSnoozeOnBusy"

    static let autoAdvanceOnBusy = "autoAdvanceOnBusy"
    static let autoRestartOnIdle = "autoRestartOnIdle"
    static let prioritizePermissionSessions = "prioritizePermissionSessions"

    static let iterm2Enabled = "iterm2Enabled"
    static let kittyEnabled = "kittyEnabled"
    static let wezTermEnabled = "wezTermEnabled"

    static let codexEnabled = "codexEnabled"
    nonisolated static let codexIgnorePermissionEvents = "codexIgnorePermissionEvents"
    static let antigravityEnabled = "antigravityEnabled"

    static let beaconEnabled = "beaconEnabled"
    static let beaconPosition = "beaconPosition"
    static let beaconSize = "beaconSize"
    static let beaconDuration = "beaconDuration"
    static let beaconAnchor = "beaconAnchor"

    static let verboseLogging = "verboseLogging"
    static let fileLoggingEnabled = "fileLoggingEnabled"

    static let mainWindowFrame = "mainWindowFrame"
}
