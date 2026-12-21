import ShortcutKit
import ShortcutKitUI
import SwiftUI

struct SnoozeShortcutSettingsView: View {
    @ObservedObject private var registry = ShortcutCenter.shared.registry
    private let context = ShortcutCenter.shared.snoozeEditorContext

    var body: some View {
        Section {
            ForEach(registry.bindings(for: [context.id]).groups.flatMap(\.entries)) { entry in
                if let action = SnoozeEditorAction(rawValue: entry.actionID) {
                    SnoozeShortcutSettingsRow(action: action, entry: entry)
                }
            }
        } header: {
            Text(context.displayName)
        } footer: {
            Text("Quick Snooze shortcuts work while entering a date or duration.")
        }
    }
}

private struct SnoozeShortcutSettingsRow: View {
    let action: SnoozeEditorAction
    let entry: KeyBindings.Entry

    @State private var rejection: SnoozeShortcutIssue?

    private let center = ShortcutCenter.shared
    private var context: ShortcutContext<SnoozeEditorAction> { center.snoozeEditorContext }
    private var globalShortcuts: [Shortcut] {
        GlobalAction.allCases.flatMap { center.globalContext.shortcuts(for: $0) }
    }

    private var otherQuickShortcuts: [Shortcut] {
        SnoozeEditorAction.allCases.filter { $0 != action }.flatMap { context.shortcuts(for: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(entry.displayName)
                Spacer()
                ForEach(0 ..< max(1, entry.effectiveShortcuts.count), id: \.self) { index in
                    ShortcutRecorderView(binding(at: index))
                        .minimumWidth(110)
                        .frame(width: 110)
                        .accessibilityLabel(Text(entry.displayName))
                }
                Button {
                    rejection = nil
                    context.reset(action)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.plain)
                .disabled(!entry.isCustomized)
                .opacity(entry.isCustomized ? 1 : 0)
                .help("Reset to default")
                .accessibilityLabel("Reset \(String(localized: entry.displayName)) shortcut")
            }
            if let issue = rejection ?? existingIssue {
                Text(issue.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var existingIssue: SnoozeShortcutIssue? {
        entry.effectiveShortcuts.lazy.compactMap {
            SnoozeShortcutPolicy.issue(
                for: $0,
                globalShortcuts: globalShortcuts,
                otherQuickShortcuts: otherQuickShortcuts
            )
        }.first
    }

    private func binding(at index: Int) -> Binding<DiscreteShortcut?> {
        Binding {
            let shortcuts = context.shortcuts(for: action)
            guard shortcuts.indices.contains(index), case let .discrete(binding) = shortcuts[index] else { return nil }
            return binding
        } set: { replacement in
            let result = SnoozeShortcutPolicy.replacingBinding(
                at: index, in: context.shortcuts(for: action), with: replacement,
                globalShortcuts: globalShortcuts, otherQuickShortcuts: otherQuickShortcuts
            )
            switch result {
            case let .success(shortcuts):
                rejection = nil
                context.setShortcuts(shortcuts, for: action)
            case let .failure(issue):
                rejection = issue
            }
        }
    }
}

struct SnoozeShortcutLegend: View {
    @ObservedObject private var registry = ShortcutCenter.shared.registry
    private let center = ShortcutCenter.shared

    var body: some View {
        let context = center.snoozeEditorContext
        let global = GlobalAction.allCases.flatMap { center.globalContext.shortcuts(for: $0) }
        let entries: [KeyBindings.Entry] = registry.bindings(for: [context.id]).groups.flatMap(\.entries)
            .compactMap { entry in
                guard let action = SnoozeEditorAction(rawValue: entry.actionID) else { return nil }
                let other = SnoozeEditorAction.allCases.filter { $0 != action }.flatMap { context.shortcuts(for: $0) }
                let available = entry.effectiveShortcuts.filter {
                    SnoozeShortcutPolicy.issue(for: $0, globalShortcuts: global, otherQuickShortcuts: other) == nil
                }
                return KeyBindings.Entry(contextID: entry.contextID, actionID: entry.actionID,
                                         displayName: entry.displayName, description: entry.description,
                                         kind: entry.kind, effectiveShortcuts: available,
                                         isCustomized: entry.isCustomized,
                                         conflicts: entry.conflicts, includeInPalette: entry.includeInPalette,
                                         searchKeywords: entry.searchKeywords)
            }
        let unavailable = entries.filter(\.effectiveShortcuts.isEmpty)
        VStack(alignment: .leading, spacing: 4) {
            KeyBindingsLegendView(
                bindings: KeyBindings(groups: [
                    .init(contextID: context.id, displayName: context.displayName, entries: entries)
                ]),
                style: .embedded,
                options: LegendOptions(columns: .single, size: .medium, showsHeaderDivider: false,
                                       shortcutStyle: .text)
            )
            if !unavailable.isEmpty {
                let labels = unavailable.map { String(localized: $0.displayName) }.joined(separator: ", ")
                Text("No usable binding for \(labels). Change bindings in Settings → Shortcuts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
