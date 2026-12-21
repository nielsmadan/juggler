import AppKit
import Carbon.HIToolbox
import ShortcutKit
import SwiftUI

@Observable
final class SnoozeEditorPresentation: Identifiable {
    let id = UUID()
    let target: Session
    let resetGeneration: Int
    let currentTime: @MainActor () -> Date
    private(set) var isActive = true
    var draft: SnoozeEditorDraft
    @ObservationIgnored weak var ownWindow: NSWindow?
    @ObservationIgnored private weak var compositionWindow: NSWindow?
    @ObservationIgnored private var keyboardOwnership: ShortcutKeyboardOwnership?

    init(
        target: Session,
        resetGeneration: Int,
        currentTime: @escaping @MainActor () -> Date,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) {
        self.target = target
        self.resetGeneration = resetGeneration
        self.currentTime = currentTime
        draft = SnoozeEditorDraft(isSnoozed: target.isSnoozed, now: currentTime(), calendar: calendar, locale: locale)
    }

    func setCompositionWindow(_ window: NSWindow?) {
        let window = isActive ? window : nil
        if let window, compositionWindow === window { return }
        keyboardOwnership?.release()
        keyboardOwnership = window.map { ShortcutEventDispatcher.shared.acquireKeyboardOwnership(for: $0) }
        compositionWindow = window
    }

    func dismiss() {
        isActive = false
        setCompositionWindow(nil)
    }

    func currentDeadline(sessionManager: SessionManager) -> Date? {
        sessionManager.snoozeDeadline(for: target, expectedResetGeneration: resetGeneration)
    }

    func save(_ choice: SnoozeChoice, now: Date, sessionManager: SessionManager) -> SnoozeSaveResult {
        guard isActive else { return .unavailable }
        guard choice.isValid(at: now), choice != .clear || target.isSnoozed else { return .invalidDate }
        let accepted = sessionManager.setSessionSnooze(for: target, until: choice.deadline, now: now,
                                                       expectedResetGeneration: resetGeneration)
        return accepted ? .saved : .unavailable
    }
}

enum SnoozeSaveResult: Equatable {
    case saved
    case invalidDate
    case unavailable
}

enum SnoozeEditorCommand: Equatable {
    case move(Int)
    case submit
    case cancel
    case consume

    static func interpreted(
        _ command: Selector, modifiers: NSEvent.ModifierFlags, isRepeat: Bool, hasMarkedText: Bool
    ) -> Self? {
        guard !hasMarkedText, modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return nil }
        switch command {
        case #selector(NSResponder.moveUp(_:)): return .move(-1)
        case #selector(NSResponder.moveDown(_:)): return .move(1)
        case #selector(NSResponder.insertNewline(_:)): return isRepeat ? .consume : .submit
        case #selector(NSResponder.cancelOperation(_:)): return isRepeat ? .consume : .cancel
        default: return nil
        }
    }
}

struct SnoozeEditorView: View {
    let presentation: SnoozeEditorPresentation
    let currentDeadline: Date?
    var sessionName: String?
    let onSave: (SnoozeChoice, Date) -> SnoozeSaveResult
    let onCancel: () -> Void

    private static let minimumSuggestionsHeight: CGFloat = 72
    private static let preferredSuggestionsHeight: CGFloat = 156
    @State private var invalidSubmission = false
    @State private var isKeyWindow = false

    private var draft: SnoozeEditorDraft { presentation.draft }

    var body: some View {
        HeightLimitedStack(spacing: 8) {
            if let sessionName {
                Text("Snooze session")
                    .font(.headline)
                Text(sessionName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let deadline = currentDeadline {
                Label("Currently snoozed until \(preview(deadline))", systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            SnoozeTextField(presentation: presentation, onChange: updateText, onMove: moveSelection,
                            onSubmit: { submit() }, onCancel: onCancel)
                .frame(height: 24)
                .frame(maxWidth: .infinity)
            suggestions
                .layoutValue(key: HeightLimitedStack.FlexibleSubview.self, value: true)
            Text(feedback)
                .font(.caption)
                .foregroundStyle(hasInvalidInput ? Color.red : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)
            HStack {
                Button(sessionName == nil ? "Back" : "Cancel", action: onCancel)
                Spacer()
                Button(draft.selected?.choice == .clear ? "Clear snooze" : "Snooze") { submit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.selected == nil)
            }
            Divider()
            SnoozeShortcutLegend()
        }
        .background(WindowAccessor { window, isKey in
            presentation.ownWindow = window
            isKeyWindow = isKey
        })
        .keyWindowShortcutContext(ShortcutCenter.shared.snoozeEditorContext,
                                  isActive: isKeyWindow && presentation.isActive) { duration, _ in
            guard presentation.isActive, let window = presentation.ownWindow, window.isKeyWindow,
                  (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
            submit(quickDuration: duration)
        }
        .onKeyPress(.escape) {
            if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
            onCancel()
            return .handled
        }
    }

    private var hasInvalidInput: Bool { invalidSubmission || draft.selected == nil }

    private var feedback: String {
        if invalidSubmission { return "Choose a time that is still in the future." }
        if draft.selected == nil { return "Enter a future date or duration, or select a suggestion." }
        return "Use ↑ and ↓ to choose, Return to confirm."
    }

    private func preview(_ date: Date) -> String {
        SnoozeDeadlineText.preview(date, calendar: draft.calendar, locale: draft.locale)
    }

    private var suggestions: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(draft.suggestions.enumerated()), id: \.offset) { index, suggestion in
                        suggestionRow(suggestion, index: index)
                            .id(index)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(minHeight: Self.minimumSuggestionsHeight,
                   idealHeight: Self.preferredSuggestionsHeight,
                   maxHeight: Self.preferredSuggestionsHeight)
            .onChange(of: draft.selectedIndex, initial: true) { _, selected in
                if let selected { proxy.scrollTo(selected) }
            }
            .onChange(of: draft.text) {
                if let selected = draft.selectedIndex { proxy.scrollTo(selected) }
            }
        }
    }

    private func suggestionRow(_ suggestion: SnoozeSuggestion, index: Int) -> some View {
        let selected = index == draft.selectedIndex
        return Button {
            guard presentation.draft.suggestions.indices.contains(index),
                  presentation.draft.suggestions[index] == suggestion else { return }
            presentation.draft.select(index)
            submit()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(suggestion.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if let date = suggestion.choice.deadline {
                    Text(preview(date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    Text("Resume normal tracking now")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func updateText(_ text: String) {
        invalidSubmission = false
        presentation.draft.updateText(text, now: presentation.currentTime())
    }

    private func moveSelection(_ delta: Int) {
        invalidSubmission = false
        let previousIndex = draft.selectedIndex
        presentation.draft.moveSelection(by: delta)
        guard draft.selectedIndex != previousIndex, let suggestion = draft.selected else { return }
        let announcement = suggestion.choice.deadline.map { "\(suggestion.title), \(preview($0))" } ?? suggestion.title
        AccessibilityNotification.Announcement(announcement).post()
    }

    private func submit(quickDuration: SnoozeEditorAction? = nil) {
        let now = presentation.currentTime()
        guard let choice = draft.choiceForSubmission(now: now, quickDuration: quickDuration) else {
            invalidSubmission = true
            return
        }
        invalidSubmission = onSave(choice, now) == .invalidDate
    }
}

struct HeightLimitedStack: Layout {
    struct FlexibleSubview: LayoutValueKey {
        static let defaultValue = false
    }

    let spacing: CGFloat
    var maximumHeight: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let sizes = measuredSizes(proposal: proposal, subviews: subviews)
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: totalHeight(sizes))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let sizes = measuredSizes(proposal: ProposedViewSize(bounds.size), subviews: subviews)
        var top = bounds.minY
        for (subview, size) in zip(subviews, sizes) {
            subview.place(at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: size.height))
            top += size.height + spacing
        }
    }

    private func measuredSizes(proposal: ProposedViewSize, subviews: Subviews) -> [CGSize] {
        let flexible = subviews.firstIndex { $0[FlexibleSubview.self] }
        let fixedProposal = ProposedViewSize(width: proposal.width, height: nil)
        var sizes = subviews.indices.map { index in
            index == flexible ? .zero : subviews[index].sizeThatFits(fixedProposal)
        }
        if let flexible {
            let limit = [proposal.height, maximumHeight].compactMap { $0 }.min()
            let remaining = limit.map { max(0, $0 - totalHeight(sizes)) }
            sizes[flexible] = subviews[flexible].sizeThatFits(
                ProposedViewSize(width: proposal.width, height: remaining)
            )
        }
        return sizes
    }

    private func totalHeight(_ sizes: [CGSize]) -> CGFloat {
        sizes.reduce(0) { $0 + $1.height } + CGFloat(max(0, sizes.count - 1)) * spacing
    }
}

struct SnoozeDeadlineLabel: View {
    let deadline: Date
    var full = false

    var body: some View {
        let accessibleText = "Snoozed until \(SnoozeDeadlineText.preview(deadline))"
        Group {
            if full {
                Label(accessibleText, systemImage: "clock")
                    .font(.caption)
                    .lineLimit(1)
            } else {
                ViewThatFits(in: .horizontal) {
                    Label(SnoozeDeadlineText.compact(deadline), systemImage: "clock")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "clock")
                }
                .font(.caption2)
            }
        }
        .foregroundStyle(.secondary)
        .help(accessibleText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibleText)
    }
}

struct SessionListSnoozeSheet: View {
    let controller: SessionListController
    let presentation: SnoozeEditorPresentation
    let titleMode: SessionTitleMode
    @Environment(SessionManager.self) private var sessionManager

    var body: some View {
        SnoozeEditorView(
            presentation: presentation,
            currentDeadline: presentation.currentDeadline(sessionManager: sessionManager),
            sessionName: sessionManager.disambiguatedDisplayName(for: presentation.target, titleMode: titleMode),
            onSave: save,
            onCancel: { controller.cancelSnooze(presentation) }
        )
        .squareWindowScrollbars()
        .padding()
        .frame(width: 380)
        .onDisappear { controller.cancelSnooze(presentation) }
    }

    private func save(_ choice: SnoozeChoice, now: Date) -> SnoozeSaveResult {
        let result = controller.saveSnooze(choice, for: presentation, now: now, sessionManager: sessionManager)
        if result == .unavailable {
            BeaconManager.shared.show(sessionName: "Session No Longer Available", force: true)
        }
        return result
    }
}

private struct SnoozeTextField: NSViewRepresentable {
    let presentation: SnoozeEditorPresentation
    let onChange: (String) -> Void
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeNSView(context: Context) -> SnoozeNativeField {
        let field = SnoozeNativeField()
        let cell = SnoozeTextFieldCell(textCell: "")
        cell.editor.presentation = presentation
        field.cell = cell
        field.isEditable = true
        field.isSelectable = true
        field.cell?.usesSingleLineMode = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.drawsBackground = true
        field.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        field.placeholderString = "Date or duration, e.g. 2 hours"
        field.setAccessibilityLabel("Snooze until")
        field.stringValue = presentation.draft.text
        field.delegate = context.coordinator
        field.attachmentChanged = { [weak coordinator = context.coordinator] field in coordinator?.attach(field) }
        return field
    }

    func updateNSView(_ field: SnoozeNativeField, context: Context) {
        context.coordinator.owner = self
        context.coordinator.attach(field)
    }

    static func dismantleNSView(_ field: SnoozeNativeField, coordinator: Coordinator) {
        field.attachmentChanged = nil
        field.delegate = nil
        coordinator.tearDown()
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: SnoozeTextField
        private weak var field: SnoozeNativeField?
        private weak var window: NSWindow?
        private var didFocus = false
        private var focusScheduled = false
        private var isTornDown = false

        init(owner: SnoozeTextField) { self.owner = owner }

        func attach(_ field: SnoozeNativeField) {
            guard !isTornDown, owner.presentation.isActive else { return }
            self.field = field
            if window !== field.window {
                releaseWindow()
                if let attached = field.window {
                    window = attached
                    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey),
                                                           name: NSWindow.didBecomeKeyNotification, object: attached)
                }
            }
            scheduleFocus()
        }

        func tearDown() {
            isTornDown = true
            releaseWindow()
            owner.presentation.setCompositionWindow(nil)
            field = nil
        }

        private func releaseWindow() {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
            window = nil
        }

        @objc private func windowBecameKey(_: Notification) {
            scheduleFocus()
        }

        private func scheduleFocus() {
            guard !didFocus, !focusScheduled, window != nil else { return }
            focusScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                focusScheduled = false
                focusIfReady()
            }
        }

        private func focusIfReady() {
            guard !didFocus, !isTornDown, owner.presentation.isActive,
                  let field, let window, window.isKeyWindow, field.window === window else { return }
            if field.currentEditor() == nil || window.firstResponder !== field.currentEditor() {
                field.selectText(nil)
            }
            guard let editor = field.currentEditor() as? NSTextView, window.firstResponder === editor else { return }
            if owner.presentation.target.isSnoozed {
                let entireText = NSRange(location: 0, length: (editor.string as NSString).length)
                if editor.selectedRange() != entireText { editor.setSelectedRange(entireText) }
            }
            didFocus = true
        }

        func controlTextDidBeginEditing(_: Notification) {
            scheduleFocus()
        }

        func controlTextDidChange(_ notification: Notification) {
            guard owner.presentation.isActive, let field = notification.object as? NSTextField else { return }
            let text = field.currentEditor()?.string ?? field.stringValue
            guard text != owner.presentation.draft.text else { return }
            didFocus = true
            owner.onChange(text)
        }

        func control(_: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard owner.presentation.isActive, let editor = textView as? SnoozeFieldEditor,
                  let event = editor.interpretingEvent,
                  let input = SnoozeEditorCommand.interpreted(
                      command, modifiers: event.modifierFlags, isRepeat: event.isARepeat,
                      hasMarkedText: editor.startedWithMarkedText || editor.hasMarkedText()
                  ) else { return false }
            switch input {
            case let .move(delta): owner.onMove(delta)
            case .submit: owner.onSubmit()
            case .cancel: owner.onCancel()
            case .consume: break
            }
            return true
        }
    }
}

private final class SnoozeNativeField: NSTextField {
    var attachmentChanged: ((SnoozeNativeField) -> Void)?

    override var needsPanelToBecomeKey: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachmentChanged?(self)
    }
}

private final class SnoozeTextFieldCell: NSTextFieldCell {
    let editor = SnoozeFieldEditor()

    override func fieldEditor(for _: NSView) -> NSTextView? {
        editor.isFieldEditor = true
        editor.allowsUndo = true
        return editor
    }
}

final class SnoozeFieldEditor: NSTextView {
    weak var presentation: SnoozeEditorPresentation?
    private var receivedKeyDown = false
    private(set) var interpretingEvent: NSEvent?
    private(set) var startedWithMarkedText = false

    override func keyDown(with event: NSEvent) {
        // A held opening shortcut must not replace the field's initial selection.
        guard receivedKeyDown || !event.isARepeat else { return }
        receivedKeyDown = true
        interpretingEvent = event
        startedWithMarkedText = hasMarkedText()
        defer {
            interpretingEvent = nil
            updateCompositionOwnership()
        }
        super.keyDown(with: event)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        updateCompositionOwnership()
    }

    override func unmarkText() {
        super.unmarkText()
        updateCompositionOwnership()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        updateCompositionOwnership()
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { presentation?.setCompositionWindow(nil) }
        return resigned
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateCompositionOwnership()
    }

    private func updateCompositionOwnership() {
        presentation?.setCompositionWindow(hasMarkedText() && window?.firstResponder === self ? window : nil)
    }

    func handleCommandNavigation(_ event: NSEvent) -> Bool {
        switch Int(event.keyCode) {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End,
             kVK_Delete, kVK_ForwardDelete:
            keyDown(with: event)
            return true
        default: return false
        }
    }
}
