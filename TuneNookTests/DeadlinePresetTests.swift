import Foundation
import Testing
@testable import TuneNook

@Suite struct DeadlinePresetTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.locale = Locale(identifier: "en_US")
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    @Test func todayIsStartOfToday() {
        #expect(DeadlinePreset.today.date(from: date(2026, 11, 25, 15, 30), calendar: calendar) == date(2026, 11, 25))
    }

    @Test func tomorrowIsStartOfNextDay() {
        #expect(DeadlinePreset.tomorrow.date(from: date(2026, 11, 25, 15, 30), calendar: calendar) == date(2026, 11, 26))
    }

    @Test func matchingFindsTodayAndTomorrowOnly() {
        let now = date(2026, 11, 25, 15, 30)
        #expect(DeadlinePreset.matching(date(2026, 11, 25), now: now, calendar: calendar) == .today)
        #expect(DeadlinePreset.matching(date(2026, 11, 26, 18), now: now, calendar: calendar) == .tomorrow)
        #expect(DeadlinePreset.matching(date(2026, 11, 24), now: now, calendar: calendar) == nil)
        #expect(DeadlinePreset.matching(date(2026, 11, 27), now: now, calendar: calendar) == nil)
        #expect(DeadlinePreset.matching(nil, now: now, calendar: calendar) == nil)
    }

    @Test func titles() {
        #expect(DeadlinePreset.allCases.map(\.title) == ["Today", "Tomorrow"])
    }
}
