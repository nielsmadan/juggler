import Foundation
@testable import Juggler
import Testing

struct SnoozeDateParserTests {
    private let now = TestFixtures.date("2026-12-21T07:30:15Z")
    private let us = Locale(identifier: "en_US")

    private func calendar(_ zone: String = "Europe/Berlin") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func parse(_ text: String, now: Date? = nil, zone: String = "Europe/Berlin",
                       locale: Locale? = nil) -> Date? {
        SnoozeDateParser.parse(text, now: now ?? self.now, calendar: calendar(zone), locale: locale ?? us)
    }

    @Test(arguments: [
        ("15m", 900.0), ("  15   MINs  ", 900), ("1 minute", 60), ("3 minutes", 180), ("2 min", 120),
        ("2 hours", 7200), ("2hr", 7200), ("2 hrs", 7200), ("1h 30m", 5400), ("1h30m", 5400),
        ("2 H   10 min", 7800), ("IN an hour", 3600), ("a minute", 60), ("in 1h 15mins", 4500),
        ("1d", 86400), ("2 days", 172_800), ("a day", 86400), ("1w", 604_800), ("a wk", 604_800),
        ("2 weeks", 1_209_600), ("1 week 2d 3h 4m", 788_640)
    ])
    func relativeDurationGrammar(text: String, seconds: TimeInterval) {
        #expect(parse(text) == now + seconds)
    }

    @Test(arguments: [
        ("tomorrow", "2026-12-22T08:00:00Z"), (" TOMORROW   At  2 PM ", "2026-12-22T13:00:00Z"),
        ("tomorrow at 14", "2026-12-22T13:00:00Z"), ("tomorrow 14:30", "2026-12-22T13:30:00Z"),
        ("day after tomorrow at 9am", "2026-12-23T08:00:00Z"),
        ("day after tomorrow 12am", "2026-12-22T23:00:00Z"),
        ("day after tomorrow 12pm", "2026-12-23T11:00:00Z"),
        ("mon", "2026-12-21T08:00:00Z"), ("Monday at 8am", "2026-12-28T07:00:00Z"),
        ("next Mon", "2026-12-28T08:00:00Z"), ("next Tuesday", "2026-12-22T08:00:00Z"),
        ("Tues.", "2026-12-22T08:00:00Z"), ("wed at 10:15am", "2026-12-23T09:15:00Z"),
        ("Thurs 9am", "2026-12-24T08:00:00Z"), ("Friday", "2026-12-25T08:00:00Z"),
        ("Saturday", "2026-12-26T08:00:00Z"), ("sun", "2026-12-27T08:00:00Z"),
        ("2027-01-03", "2027-01-03T08:00:00Z"), ("2027-01-03T20:30", "2027-01-03T19:30:00Z"),
        ("Dec 21", "2026-12-21T08:00:00Z"), ("Dec. 21, 2027 at 3:15 pm", "2027-12-21T14:15:00Z"),
        ("21 December 2027", "2027-12-21T08:00:00Z"), ("December 20", "2027-12-20T08:00:00Z"),
        ("Sept 2", "2027-09-02T07:00:00Z"), ("February 29", "2028-02-29T08:00:00Z"),
        ("1/3/2027 18:30", "2027-01-03T17:30:00Z"), ("1/3", "2027-01-03T08:00:00Z")
    ])
    func calendarGrammar(text: String, expected: String) {
        #expect(parse(text) == TestFixtures.date(expected))
    }

    @Test func numericDatesRespectLocaleOrderAndExplicitISOOverridesIt() {
        #expect(parse("1/3/2027", locale: us) == TestFixtures.date("2027-01-03T08:00:00Z"))
        #expect(parse("1/3/2027", locale: Locale(identifier: "en_GB")) == TestFixtures.date("2027-03-01T08:00:00Z"))
        #expect(parse("25.12.", locale: Locale(identifier: "de_DE")) == TestFixtures.date("2026-12-25T08:00:00Z"))
        #expect(parse("2027/1/3 08:00", locale: Locale(identifier: "ja_JP")) == TestFixtures
            .date("2027-01-03T07:00:00Z"))
        #expect(parse("2027-01-03", locale: Locale(identifier: "en_GB")) == TestFixtures.date("2027-01-03T08:00:00Z"))
        #expect(parse("24/12/2026", locale: us) == nil)
        #expect(parse("12/24/2026", locale: Locale(identifier: "en_GB")) == nil)
    }

    @Test func localizedNumericDatesUseTheSuppliedCalendar() {
        let locale = Locale(identifier: "th_TH")
        var calendar = Calendar(identifier: .buddhist)
        calendar.timeZone = TimeZone(identifier: "Asia/Bangkok")!
        let expected = TestFixtures.date("2026-12-25T02:00:00Z")
        for text in ["25/12/2569", "25/12", "2026-12-25", "December 25, 2026"] {
            #expect(SnoozeDateParser.parse(text, now: now, calendar: calendar, locale: locale) == expected)
        }
    }

    @Test(arguments: [
        "", "today", "0m", "-1h", "+2d", "1.5h", "1h -2m", "1h 0m", "15", "2h extra", "1h and 2m", "and", "ad",
        "9999999999999999999999999h", "99999999w", "9999999999h", "tomorrow at 25:00", "tomorrow at 2:60",
        "tomorrow at 13pm", "tomorrow at 0am", "tomorrow at 9am and", "next yesterday", "...mon..", "Monday garbage",
        "2026-12-20", "2026-12-21 at 8:00", "2027-02-29", "2027-04-31", "2026-13-01", "2027-01-00", "0000-01-03",
        "10000-01-01", "February 30", "4/31", "12/25/26", "2/-3", "2/3-2027", "2027-01-03 08:00Z", "clear snooze"
    ])
    func invalidOrPastInputIsRejected(text: String) {
        #expect(parse(text) == nil)
    }

    @Test func noYearLeapDaySkipsNonLeapCenturyAndSameDayTimeMustBeFuture() {
        #expect(parse("Feb 29", now: TestFixtures.date("2097-01-01T12:00:00Z"), zone: "UTC")
            == TestFixtures.date("2104-02-29T09:00:00Z"))
        #expect(parse("Dec 21 8:30am") == TestFixtures.date("2027-12-21T07:30:00Z"))
        #expect(parse("December 21 at 9am") == TestFixtures.date("2026-12-21T08:00:00Z"))
    }

    @Test func calendarDayAndWeekOffsetsPreserveLocalClockThroughSpringForward() {
        let now = TestFixtures.date("2026-03-07T17:00:00Z") + 0.25
        let zone = "America/New_York"
        #expect(parse("1 day", now: now, zone: zone) == now + 23 * 3600)
        #expect(parse("24h", now: now, zone: zone) == now + 24 * 3600)
        #expect(parse("1 week", now: now, zone: zone) == now + 7 * 86400 - 3600)
        #expect(parse("2h 1d", now: now, zone: zone) == now + 25 * 3600)
        #expect(parse("1d 2h", now: now, zone: zone) == now + 25 * 3600)
    }

    @Test func nonexistentClockTimeAndSkippedCivilDateAreRejected() {
        let now = TestFixtures.date("2026-03-07T07:30:00Z")
        let zone = "America/New_York"
        for input in ["1d", "1d 2h", "tomorrow at 2:30am", "2026-03-08 02:30", "March 8 2:30am", "Sunday 2:30am"] {
            #expect(parse(input, now: now, zone: zone) == nil)
        }
        #expect(parse("24h", now: now, zone: zone) == TestFixtures.date("2026-03-08T07:30:00Z"))
        #expect(parse("1d", now: TestFixtures.date("2011-12-29T22:00:00Z"), zone: "Pacific/Apia") == nil)
    }

    @Test func repeatedLocalClockTimeChoosesEarlierFutureOccurrence() throws {
        let zone = "America/New_York"
        let earlier = try #require(parse(
            "2026-11-01 01:30",
            now: TestFixtures.date("2026-11-01T04:00:00Z"),
            zone: zone
        ))
        let later = try #require(parse("2026-11-01 01:30", now: TestFixtures.date("2026-11-01T05:45:00Z"), zone: zone))
        #expect(earlier == TestFixtures.date("2026-11-01T05:30:00Z"))
        #expect(later == TestFixtures.date("2026-11-01T06:30:00Z"))
        #expect(SnoozeDeadlineText.preview(earlier, calendar: calendar(zone), locale: us).hasSuffix("UTC-04:00"))
        #expect(SnoozeDeadlineText.preview(later, calendar: calendar(zone), locale: us).hasSuffix("UTC-05:00"))
        let lordHowe = "Australia/Lord_Howe"
        #expect(parse("2026-04-05 01:45", now: TestFixtures.date("2026-04-04T15:00:00Z"), zone: lordHowe)
            == TestFixtures.date("2026-04-04T15:15:00Z"))
    }

    @Test func supportedRangeUsesAbsoluteScriptTimestampBounds() {
        let nearLimit = TestFixtures.date("9999-12-31T23:59:30Z")
        #expect(parse("1m", now: nearLimit, zone: "UTC") == nil)
        #expect(parse("9999-12-31 at 23:59", zone: "America/New_York") == nil)
        #expect(parse("9999-12-31 at 23:59", zone: "Europe/Berlin") == TestFixtures.date("9999-12-31T22:59:00Z"))
        #expect(parse("Jan 1", now: TestFixtures.date("9999-12-31T12:00:00Z"), zone: "Pacific/Kiritimati")
            == TestFixtures.date("9999-12-31T19:00:00Z"))
        #expect(parse("10000000m", zone: "UTC") == now + 600_000_000)
    }

    @Test func suggestionsPrioritizeParsedInputAndDeduplicate() {
        func suggestions(_ query: String, snoozed: Bool = false) -> [SnoozeSuggestion] {
            SnoozeDateParser.suggestions(for: query, isSnoozed: snoozed, now: now, calendar: calendar(), locale: us)
        }
        #expect(suggestions("").map(\.title) == ["15 minutes", "1 hour", "4 hours", "Tomorrow at 9am", "1 week"])
        #expect(suggestions("tom").first?.choice == .until(TestFixtures.date("2026-12-22T08:00:00Z")))
        #expect(suggestions("next m").first?.choice == .until(TestFixtures.date("2026-12-28T08:00:00Z")))
        #expect(suggestions("2 h").map(\.choice) == [.until(now + 7200)])
        #expect(suggestions("2").map(\.title) == ["2 minutes", "2 hours", "2 days", "2 weeks"])
        #expect(suggestions("Jan").first?.choice == .until(TestFixtures.date("2027-01-01T08:00:00Z")))
        #expect(suggestions("tomorrow").map(\.choice) == [
            .until(TestFixtures.date("2026-12-22T08:00:00Z")), .until(TestFixtures.date("2026-12-22T13:00:00Z"))
        ])
        #expect(suggestions("not a date").isEmpty)
        #expect(suggestions("and").isEmpty)
        #expect(suggestions("in an h").first?.choice == .until(now + 3600))
        #expect(suggestions("Clear snooze").isEmpty)
        #expect(suggestions("Clear snooze", snoozed: true).first?.choice == .clear)
        #expect(suggestions("not a date", snoozed: true).map(\.choice) == [.clear])
    }

    @Test func snoozedDraftBeginsWithLiteralClearAndInvalidTypingCannotSubmitIt() {
        var draft = SnoozeEditorDraft(isSnoozed: true, now: now, calendar: calendar(), locale: us)
        #expect(draft.text == "Clear snooze")
        #expect(draft.choiceForSubmission(now: now) == .clear)
        draft.updateText("2h", now: now)
        #expect(draft.choiceForSubmission(now: now) == .until(now + 7200))
        draft.moveSelection(by: 1)
        #expect(draft.choiceForSubmission(now: now) == .clear)
        draft.updateText("2h extra", now: now)
        #expect(draft.selected == nil)
        #expect(draft.choiceForSubmission(now: now) == nil)
        draft.moveSelection(by: 1)
        #expect(draft.choiceForSubmission(now: now) == .clear)
        draft.updateText("", now: now)
        #expect(draft.choiceForSubmission(now: now) == .until(now + 900))
    }

    @Test func previewStaysFixedAndExpiredSelectionCannotCommit() {
        var draft = SnoozeEditorDraft(isSnoozed: false, now: now, calendar: calendar(), locale: us)
        #expect(draft.text.isEmpty)
        #expect(draft.selected?.choice == .until(now + 900))
        draft.moveSelection(by: 1)
        #expect(draft.selected?.choice == .until(now + 3600))
        draft.updateText("1m", now: now + 10)
        #expect(draft.selectedIndex == 0)
        #expect(draft.choiceForSubmission(now: now + 60) == .until(now + 70))
        draft.updateText("1m", now: now + 80)
        #expect(draft.selected?.choice == .until(now + 70))
        #expect(draft.choiceForSubmission(now: now + 80) == nil)
    }

    @Test(arguments: [
        (SnoozeEditorAction.minute, 60.0), (.hour, 3600), (.day, 23 * 3600)
    ])
    func quickDurationUsesSubmissionTimeAcrossSpringForward(duration: SnoozeEditorAction, seconds: TimeInterval) {
        let submissionTime = TestFixtures.date("2026-03-07T17:00:00Z") + 0.25
        var draft = SnoozeEditorDraft(isSnoozed: true, now: submissionTime - 300,
                                      calendar: calendar("America/New_York"), locale: us)

        #expect(draft.choiceForSubmission(now: submissionTime) == .clear)
        #expect(draft.choiceForSubmission(now: submissionTime, quickDuration: duration)
            == .until(submissionTime + seconds))

        draft.updateText("invalid", now: submissionTime)
        #expect(draft.choiceForSubmission(now: submissionTime) == nil)
        #expect(draft.choiceForSubmission(now: submissionTime, quickDuration: duration)
            == .until(submissionTime + seconds))
    }

    @Test func quickDayAtNonexistentLocalTimeCannotFallBackToClear() {
        let now = TestFixtures.date("2026-03-07T07:30:00Z")
        let draft = SnoozeEditorDraft(isSnoozed: true, now: now, calendar: calendar("America/New_York"), locale: us)
        #expect(draft.choiceForSubmission(now: now, quickDuration: .day) == nil)
        #expect(draft.choiceForSubmission(now: now) == .clear)
    }
}
