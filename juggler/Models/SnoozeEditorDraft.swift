import Foundation

nonisolated struct SnoozeEditorDraft {
    private(set) var text: String
    private(set) var suggestions: [SnoozeSuggestion] = []
    private(set) var selectedIndex: Int?
    let calendar: Calendar
    let locale: Locale
    private let isSnoozed: Bool

    init(isSnoozed: Bool, now: Date, calendar: Calendar, locale: Locale) {
        self.isSnoozed = isSnoozed
        self.calendar = calendar
        self.locale = locale
        text = isSnoozed ? SnoozeDateParser.clearTitle : ""
        resolve(now: now)
    }

    var selected: SnoozeSuggestion? {
        selectedIndex.flatMap { suggestions.indices.contains($0) ? suggestions[$0] : nil }
    }

    func choiceForSubmission(now: Date, quickDuration: SnoozeEditorAction? = nil) -> SnoozeChoice? {
        if let quickDuration {
            return SnoozeDateParser.parse(quickDuration.durationInput, now: now, calendar: calendar, locale: locale)
                .map(SnoozeChoice.until)
        }
        guard let choice = selected?.choice, choice.isValid(at: now) else { return nil }
        return choice
    }

    mutating func updateText(_ text: String, now: Date) {
        guard self.text != text else { return }
        self.text = text
        resolve(now: now)
    }

    mutating func select(_ index: Int) {
        guard suggestions.indices.contains(index) else { return }
        selectedIndex = index
    }

    mutating func moveSelection(by delta: Int) {
        guard !suggestions.isEmpty else { return }
        let next = selectedIndex.map { ($0 + delta + suggestions.count) % suggestions.count }
            ?? (delta > 0 ? 0 : suggestions.count - 1)
        select(next)
    }

    private mutating func resolve(now: Date) {
        suggestions = SnoozeDateParser.suggestions(for: text, isSnoozed: isSnoozed, now: now,
                                                   calendar: calendar, locale: locale)
        let clears = SnoozeDateParser.normalized(text) == SnoozeDateParser.normalized(SnoozeDateParser.clearTitle)
        selectedIndex = suggestions.firstIndex { $0.choice != .clear || clears }
    }
}

nonisolated enum SnoozeDeadlineText {
    static func preview(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let style = Date.FormatStyle(
            date: .abbreviated, time: .standard, locale: locale, calendar: calendar, timeZone: calendar.timeZone
        )
        let offset = calendar.timeZone.secondsFromGMT(for: date)
        let seconds = abs(offset)
        var zone = String(format: "UTC%@%02d:%02d", offset < 0 ? "-" : "+", seconds / 3600, seconds / 60 % 60)
        if seconds % 60 != 0 { zone += String(format: ":%02d", seconds % 60) }
        return "\(date.formatted(style)) \(zone)"
    }

    static func compact(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
