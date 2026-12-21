import Foundation

nonisolated enum SnoozeChoice: Equatable {
    case clear
    case until(Date)

    var deadline: Date? {
        switch self {
        case .clear: nil
        case let .until(date): date
        }
    }

    func isValid(at now: Date) -> Bool {
        guard now.timeIntervalSinceReferenceDate.isFinite else { return false }
        guard let deadline else { return true }
        return deadline > now && ScriptTimestamp.isRepresentable(deadline)
    }
}

nonisolated struct SnoozeSuggestion: Equatable {
    let title: String
    let choice: SnoozeChoice
}

nonisolated enum SnoozeDateParser {
    static let clearTitle = "Clear snooze"
    private static let presets = ["15 minutes", "1 hour", "4 hours", "Tomorrow at 9am", "1 week"]
    private static let months = [
        "January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
        "November", "December"
    ]
    private static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let maximumDays = 366 * 10000

    private enum DurationUnit: String, CaseIterable {
        case minutes
        case hours
        case days
        case weeks

        var spellings: [String] {
            switch self {
            case .minutes: ["m", "min", "mins", "minute", "minutes"]
            case .hours: ["h", "hr", "hrs", "hour", "hours"]
            case .days: ["d", "day", "days"]
            case .weeks: ["w", "wk", "wks", "week", "weeks"]
            }
        }

        func title(for count: Int) -> String {
            "\(count) \(count == 1 ? String(rawValue.dropLast()) : rawValue)"
        }
    }

    static func parse(_ text: String, now: Date, calendar: Calendar, locale: Locale) -> Date? {
        guard ScriptTimestamp.isRepresentable(now) else { return nil }
        return parse(normalized(text), using: SnoozeCalendar(now: now, calendar: calendar, locale: locale))
    }

    static func suggestions(
        for text: String, isSnoozed: Bool, now: Date, calendar: Calendar, locale: Locale
    ) -> [SnoozeSuggestion] {
        guard ScriptTimestamp.isRepresentable(now) else { return [] }
        let query = normalized(text)
        let clears = isSnoozed && query == normalized(clearTitle)
        let clear = SnoozeSuggestion(title: clearTitle, choice: .clear)
        let inputs = query.isEmpty || clears ? presets : [query] + completions(for: query)
        let context = SnoozeCalendar(now: now, calendar: calendar, locale: locale)
        var result: [SnoozeSuggestion] = clears ? [clear] : []
        var seen: Set<Date> = []
        for input in inputs {
            guard let date = parse(normalized(input), using: context), seen.insert(date).inserted else { continue }
            result.append(SnoozeSuggestion(title: input, choice: .until(date)))
            if seen.count == 6 { break }
        }
        if isSnoozed, !clears { result.append(clear) }
        return result
    }

    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private static func parse(_ text: String, using context: SnoozeCalendar) -> Date? {
        let date = duration(text, context: context) ?? calendarDate(text, context: context)
        guard let date, SnoozeChoice.until(date).isValid(at: context.now) else { return nil }
        return date
    }

    private static func duration(_ text: String, context: SnoozeCalendar) -> Date? {
        var remainder = text.hasPrefix("in ") ? text.dropFirst(3) : text[...]
        var elapsed: TimeInterval = 0
        var days = 0
        while !remainder.isEmpty {
            guard let match = remainder.prefixMatch(of: #/(?:([0-9]+) *|(an?) )([a-z]+) */#),
                  let count = quantity(String(match.1 ?? match.2 ?? "")),
                  let unit = DurationUnit.allCases.first(where: { $0.spellings.contains(String(match.3)) }),
                  count <= maximumDays * 1440 else { return nil }
            switch unit {
            case .minutes: elapsed += Double(count) * 60
            case .hours: elapsed += Double(count) * 3600
            case .days: days += count
            case .weeks: days += count * 7
            }
            guard days <= maximumDays, elapsed <= Double(maximumDays) * 86400 else { return nil }
            remainder = remainder[match.range.upperBound...]
        }
        guard elapsed > 0 || days > 0 else { return nil }
        if days == 0 { return context.now + elapsed }
        guard let shifted = context.shiftedNow(byDays: days) else { return nil }
        return shifted + elapsed
    }

    private static func quantity(_ text: String) -> Int? {
        if text == "a" || text == "an" { return 1 }
        guard let count = Int(text), count > 0 else { return nil }
        return count
    }

    private static func calendarDate(_ text: String, context: SnoozeCalendar) -> Date? {
        guard let (phrase, clock) = dateAndClock(text) else { return nil }
        switch phrase {
        case "tomorrow": return context.relativeDate(days: 1, clock: clock)
        case "day after tomorrow": return context.relativeDate(days: 2, clock: clock)
        default: break
        }
        let isNext = phrase.hasPrefix("next ")
        let day = isNext ? String(phrase.dropFirst(5)) : phrase
        if let weekday = weekdayNumber(day) {
            return context.weekday(weekday, next: isNext, clock: clock)
        }
        if let date = gregorianDateComponents(phrase) {
            return context.resolveDate(date, clock: clock)
        }
        guard let date = numericDate(phrase, locale: context.locale) else { return nil }
        return context.localized.resolveDate(date, clock: clock)
    }

    private static func dateAndClock(_ text: String) -> (String, SnoozeClock)? {
        if let split = text.range(of: " at ") {
            guard let clock = SnoozeClock.parse(String(text[split.upperBound...]), allowsBareHour: true) else {
                return nil
            }
            return (String(text[..<split.lowerBound]), clock)
        }
        if let match = text
            .wholeMatch(of: #/(.+?) ((?:[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})? *(?:am|pm)?)|(?:[0-9]{1,2} *(?:am|pm)))/#) {
            guard let clock = SnoozeClock.parse(String(match.2)) else { return nil }
            return (String(match.1), clock)
        }
        if let match = text.wholeMatch(of: #/([0-9]{4}-[0-9]{2}-[0-9]{2})t(.+)/#) {
            guard let clock = SnoozeClock.parse(String(match.2)) else { return nil }
            return (String(match.1), clock)
        }
        return (text, .morning)
    }

    private static func weekdayNumber(_ name: String) -> Int? {
        let name = name.hasSuffix(".") ? String(name.dropLast()) : name
        switch name {
        case "tues": return 3
        case "weds": return 4
        case "thur", "thurs": return 5
        default:
            return weekdays.firstIndex { $0.lowercased() == name || $0.lowercased().prefix(3) == name }.map { $0 + 1 }
        }
    }

    private static func monthNumber(_ name: String) -> Int? {
        if name == "sept" { return 9 }
        return months.firstIndex { $0.lowercased() == name || $0.lowercased().prefix(3) == name }.map { $0 + 1 }
    }

    private static func gregorianDateComponents(_ text: String) -> DateComponents? {
        if let match = text.wholeMatch(of: #/([0-9]{4})-([0-9]{2})-([0-9]{2})/#) {
            return DateComponents(year: Int(match.1), month: Int(match.2), day: Int(match.3))
        }
        if let match = text.wholeMatch(of: #/([a-z]+)\.? ([0-9]{1,2})(?:,? ([0-9]{4}))?/#),
           let month = monthNumber(String(match.1)) {
            return DateComponents(year: match.3.flatMap { Int($0) }, month: month, day: Int(match.2))
        }
        if let match = text.wholeMatch(of: #/([0-9]{1,2}) ([a-z]+)\.?(?:,? ([0-9]{4}))?/#),
           let month = monthNumber(String(match.2)) {
            return DateComponents(year: match.3.flatMap { Int($0) }, month: month, day: Int(match.1))
        }
        return nil
    }

    private static func numericDate(_ text: String, locale: Locale) -> DateComponents? {
        guard let separator = text.first(where: { "/.-".contains($0) }) else { return nil }
        var parts = text.split(separator: separator, omittingEmptySubsequences: false)
        if separator == ".", parts.last == "" { parts.removeLast() }
        let digits = parts.map { $0.trimmingCharacters(in: .whitespaces) }
        guard (2 ... 3).contains(digits.count), digits.allSatisfy({ $0.wholeMatch(of: #/[0-9]{1,4}/#) != nil }),
              let format = DateFormatter.dateFormat(fromTemplate: digits.count == 2 ? "Md" : "yMd", options: 0,
                                                    locale: locale) else { return nil }
        var fields: [Character] = []
        var inLiteral = false
        for character in format {
            if character == "'" { inLiteral.toggle() }
            if inLiteral { continue }
            let field: Character = character == "L" ? "M" : character
            if "Mdy".contains(field), !fields.contains(field) { fields.append(field) }
        }
        guard fields.count == digits.count, fields.contains("M"), fields.contains("d") else { return nil }
        let values = Dictionary(uniqueKeysWithValues: zip(fields, digits))
        guard let month = values["M"], let day = values["d"], month.count <= 2, day.count <= 2,
              values["y"].map({ $0.count == 4 }) ?? true else { return nil }
        return DateComponents(year: values["y"].flatMap(Int.init), month: Int(month), day: Int(day))
    }

    private static func completions(for query: String) -> [String] {
        let calendarPhrases = ["Tomorrow", "Day after tomorrow"] + weekdays + weekdays.map { "Next \($0)" }
        let dates = calendarPhrases.flatMap { [$0, "\($0) at 9am", "\($0) at 2pm"] }
        let matchingMonths = months.filter { month in
            month.lowercased().hasPrefix(query) || query.hasPrefix(month.lowercased())
        }
        let monthDates = matchingMonths.flatMap { month in (1 ... 31).map { "\(month) \($0)" } }
        let calendarCompletions = (dates + monthDates).filter { normalized($0).hasPrefix(query) }
        return durationCompletions(for: query) + calendarCompletions
    }

    private static func durationCompletions(for query: String) -> [String] {
        guard let match = query.wholeMatch(of: #/(?:in )?(?:([0-9]+) *([a-z]*)|(an?)(?: ([a-z]*))?)/#),
              let count = quantity(String(match.1 ?? match.3 ?? "")) else { return [] }
        let prefix = String(match.2 ?? match.4 ?? "")
        return DurationUnit.allCases.compactMap { unit in
            guard unit.spellings.contains(where: { $0.hasPrefix(prefix) }) else { return nil }
            return unit.title(for: count)
        }
    }
}

private nonisolated struct SnoozeClock {
    let hour: Int
    let minute: Int
    let second: Int

    static let morning = SnoozeClock(hour: 9, minute: 0, second: 0)

    static func parse(_ text: String, allowsBareHour: Bool = false) -> SnoozeClock? {
        guard let match = text.wholeMatch(of: #/([0-9]{1,2})(?::([0-9]{2})(?::([0-9]{2}))?)? *(am|pm)?/#),
              var hour = Int(match.1) else { return nil }
        let minute = match.2.flatMap { Int($0) } ?? 0
        let second = match.3.flatMap { Int($0) } ?? 0
        guard minute < 60, second < 60 else { return nil }
        if let meridiem = match.4 {
            guard (1 ... 12).contains(hour) else { return nil }
            hour = hour % 12 + (meridiem == "pm" ? 12 : 0)
        } else {
            guard hour < 24, allowsBareHour || match.2 != nil else { return nil }
        }
        return SnoozeClock(hour: hour, minute: minute, second: second)
    }

    func applying(to date: DateComponents) -> DateComponents {
        DateComponents(year: date.year, month: date.month, day: date.day, hour: hour, minute: minute, second: second)
    }
}

private nonisolated struct SnoozeCalendar {
    let now: Date
    let locale: Locale
    private let suppliedCalendar: Calendar
    private let local: Calendar
    private let wall: Calendar
    private static let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]

    init(now: Date, calendar: Calendar, locale: Locale, usesLocalizedCalendar: Bool = false) {
        self.now = now
        self.locale = locale
        suppliedCalendar = calendar
        var resolutionCalendar = usesLocalizedCalendar ? calendar : Calendar(identifier: .gregorian)
        resolutionCalendar.timeZone = calendar.timeZone
        local = resolutionCalendar
        resolutionCalendar.timeZone = .gmt
        wall = resolutionCalendar
    }

    var localized: SnoozeCalendar {
        SnoozeCalendar(now: now, calendar: suppliedCalendar, locale: locale, usesLocalizedCalendar: true)
    }

    private var localNow: DateComponents { local.dateComponents(Self.fields, from: now) }

    private func wallDate(_ components: DateComponents) -> Date? {
        guard let date = wall.date(from: components),
              wall.dateComponents(Self.fields, from: date) == components else { return nil }
        return date
    }

    private func shiftedComponents(byDays days: Int) -> DateComponents? {
        guard let date = wallDate(localNow), let shifted = wall.date(byAdding: .day, value: days, to: date) else {
            return nil
        }
        return wall.dateComponents(Self.fields, from: shifted)
    }

    private func occurrences(of components: DateComponents) -> [Date] {
        guard let civilTime = wallDate(components), let anchor = local.date(from: components) else { return [] }
        let offsets = Set([anchor - 86400, anchor, anchor + 86400].map { local.timeZone.secondsFromGMT(for: $0) })
        return offsets.map { civilTime - Double($0) }
            .filter { local.dateComponents(Self.fields, from: $0) == components }.sorted()
    }

    private func futureOccurrence(of components: DateComponents) -> Date? {
        occurrences(of: components).first { $0 > now }
    }

    func shiftedNow(byDays days: Int) -> Date? {
        guard let shifted = shiftedComponents(byDays: days), let occurrence = futureOccurrence(of: shifted) else {
            return nil
        }
        let seconds = now.timeIntervalSinceReferenceDate
        return occurrence + (seconds - floor(seconds))
    }

    func relativeDate(days: Int, clock: SnoozeClock) -> Date? {
        guard let shifted = shiftedComponents(byDays: days) else { return nil }
        return futureOccurrence(of: clock.applying(to: shifted))
    }

    func weekday(_ weekday: Int, next: Bool, clock: SnoozeClock) -> Date? {
        let offset = (weekday - local.component(.weekday, from: now) + 7) % 7
        if offset > 0 || next { return relativeDate(days: offset > 0 ? offset : 7, clock: clock) }
        let today = clock.applying(to: localNow)
        if let occurrence = futureOccurrence(of: today) { return occurrence }
        guard let target = wallDate(today), let current = wallDate(localNow), target <= current else { return nil }
        return relativeDate(days: 7, clock: clock)
    }

    func resolveDate(_ date: DateComponents, clock: SnoozeClock) -> Date? {
        guard let month = date.month, let day = date.day, (local.maximumRange(of: .month) ?? 1 ..< 13).contains(month),
              (1 ... 31).contains(day),
              let currentYear = localNow.year, let currentWall = wallDate(localNow) else { return nil }
        let years = date.year.map { [$0] } ?? Array(currentYear ... currentYear + 8)
        for year in years where year > 0 {
            let components = clock.applying(to: DateComponents(year: year, month: month, day: day))
            guard let target = wallDate(components) else { continue }
            let candidates = occurrences(of: components)
            if let future = candidates.first(where: { $0 > now }) { return future }
            if date.year != nil || candidates.isEmpty && target >= currentWall { return nil }
        }
        return nil
    }
}
