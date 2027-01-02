import Foundation
import Testing
@testable import TuneNook

struct FocusCalendarTests {
    @Test func dayStartHourShiftsLateNightWork() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let twoAM = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 2))!
        let previousDay = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        #expect(FocusCalendar(calendar: calendar, dayStartHour: 4).day(for: twoAM) == previousDay)
        #expect(FocusCalendar(calendar: calendar, dayStartHour: 0).day(for: twoAM) != previousDay)
    }
}
