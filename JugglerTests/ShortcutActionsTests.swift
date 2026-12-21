import Combine
import Foundation
@testable import Juggler
import ShortcutKit
import ShortcutKitUI
import Testing

@Suite("Shortcut actions")
@MainActor
struct ShortcutActionsTests {
    @Test func monitorVisibilityActionsHaveStableIDsAndNonrepeatingDefaults() {
        #expect(SessionMonitorAction.allCases.map(\.rawValue)
            == ["toggleSelectedHidden", "toggleHiddenVisibility", "toggleSelectedPrioritized"])
        #expect(SessionMonitorAction.toggleSelectedHidden.definition.defaultShortcuts == [Shortcut("e")])
        #expect(SessionMonitorAction.toggleHiddenVisibility.definition.defaultShortcuts == [Shortcut("cmd+e")])
        #expect(SessionMonitorAction.toggleSelectedPrioritized.definition.defaultShortcuts == [Shortcut("y")])
        #expect(SessionMonitorAction.allCases.allSatisfy { !$0.definition.allowsKeyRepeat })
    }

    @Test func monitorContextHasItsOwnSettingsSection() throws {
        let center = ShortcutCenter.shared
        #expect(center.sessionMonitorContext.id == "sessionMonitor")
        let group = try #require(center.registry.keyBindings.groups.first { $0.contextID == "sessionMonitor" })
        #expect(String(localized: group.displayName) == "Session Monitor")
        #expect(group.entries.map(\.actionID) == SessionMonitorAction.allCases.map(\.rawValue))
        let shared = try #require(center.registry.keyBindings.groups.first { $0.contextID == "sessionList" })
        #expect(shared.entries.map(\.actionID) == SessionListAction.allCases.map(\.rawValue))
    }

    @Test func quickSnoozeLegendUsesTheRegisteredContext() throws {
        let center = ShortcutCenter.shared
        let context = center.snoozeEditorContext
        let group = try #require(center.registry.bindings(for: [context.id]).groups.first)
        #expect(String(localized: group.displayName) == "Quick Snooze")
        #expect(group.entries.map(\.actionID) == SnoozeEditorAction.allCases.map(\.rawValue))
        #expect(group.entries.map(\.effectiveShortcuts) == SnoozeEditorAction.allCases
            .map { context.shortcuts(for: $0) })
    }

    @Test func quickSnoozeOverridesCanReuseBindingsFromBothInactiveContexts() throws {
        let defaults = TestDefaults.fresh()
        let center = ShortcutCenter.shared
        let list = ShortcutContext<SessionListAction>(center.sessionListContext.id)
        let monitor = ShortcutContext<SessionMonitorAction>(center.sessionMonitorContext.id)
        let snooze = ShortcutContext<SnoozeEditorAction>(center.snoozeEditorContext.id)
        let registry = ShortcutCenter.makeRegistry(contexts: [list, monitor, snooze], defaults: defaults)

        #expect(snooze.shortcuts(for: .minute) == [Shortcut("ctrl+m")])
        #expect(snooze.shortcuts(for: .hour) == [Shortcut("ctrl+h")])
        #expect(snooze.shortcuts(for: .day) == [Shortcut("ctrl+d")])
        #expect(SnoozeEditorAction.allCases.allSatisfy { !$0.definition.allowsKeyRepeat })

        let listShortcut = Shortcut("ctrl+shift+1")
        let monitorShortcut = Shortcut("ctrl+shift+2")
        list.setShortcuts([listShortcut], for: .snooze)
        monitor.setShortcuts([monitorShortcut], for: .toggleSelectedHidden)
        snooze.setShortcuts([listShortcut], for: .minute)
        snooze.setShortcuts([monitorShortcut], for: .hour)
        let entries = try #require(registry.bindings(for: [snooze.id]).groups.first?.entries)
        let minute = try #require(entries.first { $0.actionID == SnoozeEditorAction.minute.rawValue })
        let hour = try #require(entries.first { $0.actionID == SnoozeEditorAction.hour.rawValue })
        #expect(minute.effectiveShortcuts == [listShortcut])
        #expect(hour.effectiveShortcuts == [monitorShortcut])
        #expect(minute.isCustomized)
        #expect(hour.isCustomized)
        #expect([minute, hour].allSatisfy { entry in
            !entry.conflicts.contains { conflict in
                if case .duplicate = conflict { return true }
                return false
            }
        })
        let competing = Shortcut("ctrl+shift+3")
        list.setShortcuts([competing], for: .rename)
        monitor.setShortcuts([competing], for: .toggleSelectedPrioritized)
        #expect(registry.conflicts.contains { conflict in
            if case let .duplicate(occurrences) = conflict {
                return Set(occurrences.map(\.contextID)) == [list.id, monitor.id]
            }
            return false
        })
        #expect(registry.flushPendingSave())
    }

    @Test(arguments: SnoozeEditorAction.allCases)
    func quickSnoozeUpgradeLeavesExistingGlobalBindingsIntact(action: SnoozeEditorAction) throws {
        let defaults = TestDefaults.fresh(action.rawValue)
        let store = UserDefaultsStore(defaults: defaults)
        defaults.set(true, forKey: AppStorageKeys.migratedSnoozeShortcut)
        let shortcut = try #require(action.definition.defaultShortcuts.first)
        try store.save(RawState(overrides: ["global": ["reactivateAll": [shortcut]]]))
        let global = ShortcutContext<GlobalAction>(global: "global") { _, _ in }
        let snooze = ShortcutContext<SnoozeEditorAction>("snoozeEditor")
        let registry = ShortcutCenter.makeRegistry(contexts: [global, snooze], defaults: defaults)
        #expect(global.shortcuts(for: .reactivateAll) == [shortcut])
        #expect(snooze.shortcuts(for: action).isEmpty)
        #expect(try store.load().overrides[snooze.id]?[action.rawValue] == [])
        #expect(defaults.bool(forKey: AppStorageKeys.migratedQuickSnoozeShortcuts))
        withExtendedLifetime(registry) {}
    }

    @Test func quickSnoozeMigrationPreservesExplicitOverrideAndDoesNotRerunAfterReset() throws {
        let defaults = TestDefaults.fresh()
        let store = UserDefaultsStore(defaults: defaults)
        let existing = Shortcut("ctrl+h")
        try store.save(RawState(overrides: [
            "global": ["reactivateAll": [existing]], "snoozeEditor": ["hour": [existing]]
        ]))
        let global = ShortcutContext<GlobalAction>(global: "global") { _, _ in }
        let snooze = ShortcutContext<SnoozeEditorAction>("snoozeEditor")
        let registry = ShortcutCenter.makeRegistry(contexts: [global, snooze], defaults: defaults)
        #expect(snooze.shortcuts(for: .hour) == [existing])
        snooze.reset(.hour)
        #expect(registry.flushPendingSave())
        let restoredGlobal = ShortcutContext<GlobalAction>(global: "global") { _, _ in }
        let restoredSnooze = ShortcutContext<SnoozeEditorAction>("snoozeEditor")
        let restored = ShortcutCenter.makeRegistry(contexts: [restoredGlobal, restoredSnooze], defaults: defaults)
        #expect(restoredSnooze.shortcuts(for: .hour) == [existing])
        #expect(SnoozeShortcutPolicy.isShadowed(existing, by: restoredGlobal.shortcuts(for: .reactivateAll)))
        withExtendedLifetime(restored) {}
    }

    @Test func quickSnoozeBindingCanBeClearedAndRecordedAgain() throws {
        let defaults = TestDefaults.fresh()
        let context = ShortcutContext<SnoozeEditorAction>("snoozeEditor")
        let registry = ShortcutCenter.makeRegistry(contexts: [context], defaults: defaults)
        let cleared = try SnoozeShortcutPolicy.replacingBinding(at: 0, in: context.shortcuts(for: .minute),
                                                                with: nil, globalShortcuts: [],
                                                                otherQuickShortcuts: []).get()
        context.setShortcuts(cleared, for: .minute)
        #expect(context.shortcuts(for: .minute).isEmpty)
        #expect(registry.flushPendingSave())
        let restored = ShortcutContext<SnoozeEditorAction>("snoozeEditor")
        let restoredRegistry = ShortcutCenter.makeRegistry(contexts: [restored], defaults: defaults)
        #expect(restored.shortcuts(for: .minute).isEmpty)
        let shortcut = Shortcut("ctrl+1")
        guard case let .discrete(binding) = shortcut else {
            Issue.record("Expected a discrete shortcut")
            return
        }
        let assigned = try SnoozeShortcutPolicy.replacingBinding(at: 0, in: restored.shortcuts(for: .minute),
                                                                 with: binding, globalShortcuts: [],
                                                                 otherQuickShortcuts: []).get()
        restored.setShortcuts(assigned, for: .minute)
        #expect(restored.shortcuts(for: .minute) == [shortcut])
        restored.reset(.minute)
        #expect(restored.shortcuts(for: .minute) == [Shortcut("ctrl+m")])
        #expect(restoredRegistry.flushPendingSave())
    }

    @Test(arguments: ["ctrl+m", "ctrl+h", "ctrl+d", "cmd+shift+1", "ctrl+1 ctrl+2"])
    func quickSnoozeAcceptsShortcutsThatWorkDuringEditing(shortcut: String) throws {
        #expect(try SnoozeShortcutPolicy.editorIssue(for: Shortcut(ascii: shortcut)) == nil)
    }

    @Test(arguments: ["s", "opt+s", "return", "tab"])
    func quickSnoozeRequiresBindingsThatWorkDuringEditing(shortcut: String) throws {
        #expect(try SnoozeShortcutPolicy.editorIssue(for: Shortcut(ascii: shortcut)) == .textFocus)
    }

    @Test(arguments: ["ctrl+c", "cmd+v", "cmd+a", "ctrl+a", "ctrl+1 ctrl+c", "cmd+left"])
    func quickSnoozeReservesNativeEditingAndCancellation(shortcut: String) throws {
        #expect(try SnoozeShortcutPolicy.editorIssue(for: Shortcut(ascii: shortcut)) == .editorCommand)
    }

    @Test func quickSnoozeRejectsGlobalAndOtherQuickBindingConflicts() {
        let global = Shortcut("ctrl+1")
        let chord = Shortcut("ctrl+1 ctrl+2")
        #expect(SnoozeShortcutPolicy.issue(for: chord, globalShortcuts: [global], otherQuickShortcuts: [])
            == .globalConflict)
        #expect(SnoozeShortcutPolicy.issue(for: global, globalShortcuts: [], otherQuickShortcuts: [chord])
            == .quickSnoozeConflict)
    }

    @Test func monitorPointerHintsUseTheMonitorContext() {
        let context = ShortcutContext<SessionMonitorAction>("sessionMonitor")
        let registry = ShortcutRegistry(contexts: [context])
        var events: [(String, String)] = []
        let cancellable = registry.actionFired.sink { events.append(($0.contextID, $0.actionID)) }
        context.notify(.toggleSelectedHidden)
        context.notify(.toggleHiddenVisibility)
        #expect(events.map(\.0) == ["sessionMonitor", "sessionMonitor"])
        #expect(events.map(\.1) == ["toggleSelectedHidden", "toggleHiddenVisibility"])
        withExtendedLifetime(cancellable) {}
    }

    @Test func sessionMenuAndNoteActionsUseMatchingDefaultShortcuts() {
        #expect(GlobalAction.sessionMenu.definition.defaultShortcuts == [Shortcut("cmd+shift+m")])
        #expect(SessionListAction.editNote.definition.defaultShortcuts == [Shortcut("m")])
    }

    @Test func savedEditNoteBindingMigratesToTheSessionMenu() throws {
        let defaults = TestDefaults.fresh()
        let store = UserDefaultsStore(defaults: defaults)
        try store.save(RawState(overrides: ["global": ["editNote": [Shortcut("cmd+shift+n")]]]))
        let context = ShortcutContext<GlobalAction>("global")
        let registry = ShortcutCenter.makeRegistry(contexts: [context], defaults: defaults)

        #expect(context.shortcuts(for: .sessionMenu) == [Shortcut("cmd+shift+n")])
        withExtendedLifetime(registry) {}
    }

    @Test func sessionListContext_usesShortcutsTitle() {
        #expect(String(localized: ShortcutCenter.shared.sessionListContext.displayName) == "Shortcuts")
    }

    @Test func sessionListActions_useCompactLegendLabels() {
        #expect(SessionListAction.reactivateSelected.legendLabel == "Reactivate")
        #expect(SessionListAction.cycleModeForward.legendLabel == "Mode →")
        #expect(SessionListAction.cycleModeBackward.legendLabel == "Mode ←")
    }

    @Test func sessionListActions_exposeMenuLegendEntries() {
        #expect(SessionListAction.allCases.filter(\.showsInMenuLegend) == [
            .activate,
            .moveDown,
            .moveUp,
            .backburner,
            .sendToBack,
            .reactivateSelected,
            .reactivateAll,
            .rename,
            .editNote,
            .cycleModeForward,
            .cycleModeBackward,
            .snooze
        ])
    }

    @Test func snoozeUsesAnAppendedNonrepeatingLocalBinding() {
        #expect(SessionListAction.allCases.last == .snooze)
        #expect(SessionListAction.snooze.definition.defaultShortcuts == [Shortcut("s")])
        #expect(!SessionListAction.snooze.definition.allowsKeyRepeat)
        #expect(SessionRowAction.snooze.shortcut == .list(.snooze))
        #expect(!SessionListAction.reactivateSelected.definition.allowsKeyRepeat)
    }

    @Test(arguments: [
        ("sessionList", "rename", Shortcut("s")),
        ("sessionList", "rename", Shortcut("s x")),
        ("sessionMonitor", "toggleSelectedHidden", Shortcut("s"))
    ])
    func snoozeDefaultDoesNotShadowExistingCustomBindings(context: String, action: String, shortcut: Shortcut) throws {
        let defaults = TestDefaults.fresh("\(context)-\(action)-\(shortcut.displayString)")
        let store = UserDefaultsStore(defaults: defaults)
        try store.save(RawState(overrides: [context: [action: [shortcut]]]))
        let list = ShortcutContext<SessionListAction>("sessionList")
        let monitor = ShortcutContext<SessionMonitorAction>("sessionMonitor")
        let registry = ShortcutCenter.makeRegistry(contexts: [list, monitor], defaults: defaults)

        #expect(try store.load().overrides[context]?[action] == [shortcut])
        #expect(list.shortcuts(for: .snooze).isEmpty)
        list.setShortcuts([Shortcut("n")], for: .snooze)
        #expect(list.shortcuts(for: .snooze) == [Shortcut("n")])
        #expect(registry.flushPendingSave())
    }

    @Test func snoozeMigrationKeepsAnExplicitSnoozeOverride() throws {
        let defaults = TestDefaults.fresh()
        let store = UserDefaultsStore(defaults: defaults)
        try store.save(RawState(overrides: [
            "sessionList": ["rename": [Shortcut("s")], "snooze": [Shortcut("n")]]
        ]))
        let list = ShortcutContext<SessionListAction>("sessionList")
        let registry = ShortcutCenter.makeRegistry(contexts: [list], defaults: defaults)
        #expect(list.shortcuts(for: .snooze) == [Shortcut("n")])
        #expect(list.shortcuts(for: .rename) == [Shortcut("s")])
        withExtendedLifetime(registry) {}
    }

    @Test func resettingSnoozeAfterUpgradeSurvivesRegistryReconstruction() throws {
        let defaults = TestDefaults.fresh()
        let store = UserDefaultsStore(defaults: defaults)
        try store.save(RawState(overrides: ["sessionMonitor": ["toggleSelectedHidden": [Shortcut("s")]]]))
        let list = ShortcutContext<SessionListAction>("sessionList")
        let monitor = ShortcutContext<SessionMonitorAction>("sessionMonitor")
        let registry = ShortcutCenter.makeRegistry(contexts: [list, monitor], defaults: defaults)
        #expect(list.shortcuts(for: .snooze).isEmpty)
        #expect(monitor.shortcuts(for: .toggleSelectedHidden) == [Shortcut("s")])
        list.reset(.snooze)
        #expect(list.shortcuts(for: .snooze) == [Shortcut("s")])
        #expect(registry.flushPendingSave())

        let restoredList = ShortcutContext<SessionListAction>("sessionList")
        let restoredMonitor = ShortcutContext<SessionMonitorAction>("sessionMonitor")
        let restored = ShortcutCenter.makeRegistry(contexts: [restoredList, restoredMonitor], defaults: defaults)
        #expect(restoredList.shortcuts(for: .snooze) == [Shortcut("s")])
        #expect(restoredMonitor.shortcuts(for: .toggleSelectedHidden) == [Shortcut("s")])
        withExtendedLifetime(restored) {}
    }

    @Test func unreadableShortcutStoreRetriesMigrationAfterRecovery() throws {
        let defaults = TestDefaults.fresh()
        let store = UserDefaultsStore(defaults: defaults)
        let corrupt = Data("invalid JSON".utf8)
        defaults.set(corrupt, forKey: UserDefaultsStore.defaultKey)
        let initialList = ShortcutContext<SessionListAction>("sessionList")
        let initial = ShortcutCenter.makeRegistry(contexts: [initialList], defaults: defaults)
        #expect(initialList.shortcuts(for: .snooze) == [Shortcut("s")])
        #expect(defaults.data(forKey: UserDefaultsStore.defaultKey) == corrupt)
        #expect(!defaults.bool(forKey: AppStorageKeys.migratedSnoozeShortcut))
        withExtendedLifetime(initial) {}

        let legacy = Shortcut("s x")
        try store.save(RawState(overrides: ["sessionList": ["rename": [legacy]]]))
        let list = ShortcutContext<SessionListAction>("sessionList")
        let recovered = ShortcutCenter.makeRegistry(contexts: [list], defaults: defaults)
        #expect(list.shortcuts(for: .rename) == [legacy])
        #expect(list.shortcuts(for: .snooze).isEmpty)
        #expect(try store.load().overrides["sessionList"] == ["rename": [legacy], "snooze": []])
        #expect(defaults.bool(forKey: AppStorageKeys.migratedSnoozeShortcut))

        list.reset(.snooze)
        #expect(list.shortcuts(for: .snooze) == [Shortcut("s")])
        #expect(recovered.flushPendingSave())
        let restoredList = ShortcutContext<SessionListAction>("sessionList")
        let restored = ShortcutCenter.makeRegistry(contexts: [restoredList], defaults: defaults)
        #expect(restoredList.shortcuts(for: .rename) == [legacy])
        #expect(restoredList.shortcuts(for: .snooze) == [Shortcut("s")])
        withExtendedLifetime(restored) {}
    }

    @Test func queueModePicker_usesShortestCycleShortcut() {
        #expect(QueueModePicker.shortcutAction(from: .fair, to: .prio) == .cycleModeForward)
        #expect(QueueModePicker.shortcutAction(from: .fair, to: .grouped) == .cycleModeBackward)
        #expect(QueueModePicker.shortcutAction(from: .grouped, to: .fair) == .cycleModeForward)
        #expect(QueueModePicker.shortcutAction(from: .fair, to: .static) == .cycleModeForward)
        #expect(QueueModePicker.shortcutAction(from: .fair, to: .fair) == nil)
    }

    @Test func shortcutHints_useTopWindowPresentation() {
        #expect(ShortcutCenter.shared.hintOptions.placement == .top)
        #expect(ShortcutCenter.shared.hintOptions.presentation == .window)
    }

    @Test func pointerHints_suppressActivationAndEmitVisibleActions() {
        let context = ShortcutContext<SessionListAction>("testSessionList")
        let registry = ShortcutRegistry(contexts: [context])
        var actionIDs: [String] = []
        let cancellable = registry.actionFired.sink { actionIDs.append($0.actionID) }

        context.notifyHint(for: .activate)
        context.notifyHint(for: .rename)
        context.notifyHint(for: .toggleBeacon)

        #expect(actionIDs == ["rename", "toggleBeacon"])
        withExtendedLifetime(cancellable) {}
    }

    @Test func rowContextActions_mapToMatchingShortcuts() {
        #expect(SessionRowContextAction.allCases.map(\.shortcutAction) == [
            .rename,
            .editNote,
            .backburner,
            .reactivateSelected,
            .snooze
        ])
    }

    @Test func monitorControls_haveDisplayTitles() {
        #expect(MonitorControlAction.allCases.map(\.title) == [
            "Permission First",
            "Auto Next",
            "Auto Restart",
            "Beacon"
        ])
    }

    @Test func monitorControls_mapToMatchingShortcuts() {
        #expect(MonitorControlAction.allCases.map(\.shortcutAction) == [
            .togglePermissionFirst,
            .toggleAutoNext,
            .toggleAutoRestart,
            .toggleBeacon
        ])
    }

    @Test func monitorLegendMergesEveryContextIntoOneShortcutsGroup() throws {
        let registry = ShortcutCenter.shared.registry
        let bindings = registry.bindings(for: ["sessionList", "sessionMonitor"])
        let merged = bindings.mergedIntoSingleGroup(displayName: "Shortcuts")

        let group = try #require(merged.groups.first)
        #expect(merged.groups.count == 1)
        #expect(String(localized: group.displayName) == "Shortcuts")
        #expect(group.entries.map(\.actionID)
            == SessionListAction.allCases.map(\.rawValue) + SessionMonitorAction.allCases.map(\.rawValue))
        #expect(KeyBindings().mergedIntoSingleGroup(displayName: "Shortcuts").groups == [])
    }
}

@MainActor
final class MemoryShortcutStore: ShortcutBindingsStore {
    private(set) var state: RawState

    init(_ state: RawState = RawState()) {
        self.state = state
    }

    func load() -> RawState {
        state
    }

    func save(_ state: RawState) {
        self.state = state
    }
}
