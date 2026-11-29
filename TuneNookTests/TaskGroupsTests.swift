import Foundation
import Testing
@testable import TuneNook

@Suite struct TaskGroupsTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private var now: Date { date(2026, 11, 25, 15) }
    private var afterMidnight: Date { date(2026, 11, 26, 0, 1) }

    private func task(_ title: String = "T", due: Date?, done: Bool = false, created: Date? = nil, completed: Date? = nil) -> TodoTask {
        let t = TodoTask(title: title, deadline: due, createdAt: created ?? date(2026, 11, 1))
        if done { t.setDone(true, at: completed ?? now) }
        return t
    }

    @Test func bucketsByDeadlineDay() {
        #expect(task(due: date(2026, 11, 24)).bucket(now: now, calendar: calendar) == .overdue)
        #expect(task(due: nil).bucket(now: now, calendar: calendar) == .overdue)
        #expect(task(due: date(2026, 11, 25)).bucket(now: now, calendar: calendar) == .today)
        #expect(task(due: date(2026, 11, 26)).bucket(now: now, calendar: calendar) == .tomorrow)
        #expect(task(due: date(2026, 11, 30)).bucket(now: now, calendar: calendar) == .tomorrow)
        #expect(task(due: date(2026, 11, 25), done: true).bucket(now: now, calendar: calendar) == nil)
    }

    @Test func rollsOverAtMidnight() {
        let tomorrowTask = task(due: date(2026, 11, 26))
        #expect(tomorrowTask.bucket(now: now, calendar: calendar) == .tomorrow)
        #expect(tomorrowTask.bucket(now: afterMidnight, calendar: calendar) == .today)
        let todayTask = task(due: date(2026, 11, 25))
        #expect(todayTask.bucket(now: now, calendar: calendar) == .today)
        #expect(todayTask.bucket(now: afterMidnight, calendar: calendar) == .overdue)
    }

    @Test func lockOnlyDoneOnAPastDay() {
        let yesterday = date(2026, 11, 24, 18)
        // Done yesterday and due yesterday (or no deadline): locked.
        #expect(task(due: date(2026, 11, 24), done: true, completed: yesterday).isLocked(now: now, calendar: calendar))
        #expect(task(due: nil, done: true, completed: yesterday).isLocked(now: now, calendar: calendar))
        // Done today, even if overdue or without a deadline: can still be undone today.
        #expect(!task(due: date(2026, 11, 24), done: true, completed: now).isLocked(now: now, calendar: calendar))
        #expect(!task(due: nil, done: true, completed: now).isLocked(now: now, calendar: calendar))
        // ...and locks once that day has passed.
        #expect(task(due: date(2026, 11, 24), done: true, completed: now).isLocked(now: afterMidnight, calendar: calendar))
        // Due today, done today: open until the day ends.
        #expect(!task(due: date(2026, 11, 25), done: true, completed: now).isLocked(now: now, calendar: calendar))
        #expect(task(due: date(2026, 11, 25), done: true, completed: now).isLocked(now: afterMidnight, calendar: calendar))
        // Done yesterday but due tomorrow: not locked until tomorrow has passed.
        #expect(!task(due: date(2026, 11, 26), done: true, completed: yesterday).isLocked(now: afterMidnight, calendar: calendar))
        // Open tasks never lock.
        #expect(!task(due: date(2026, 11, 24)).isLocked(now: now, calendar: calendar))
    }

    @Test func groupsAndOrders() {
        let noDeadline = task("none", due: nil, created: date(2026, 11, 1))
        let due23 = task("due23", due: date(2026, 11, 23))
        let due20 = task("due20", due: date(2026, 11, 20))
        let todayLate = task("todayLate", due: date(2026, 11, 25), created: date(2026, 11, 25, 9))
        let todayEarly = task("todayEarly", due: date(2026, 11, 25), created: date(2026, 11, 25, 8))
        let tomorrowB = task("tomorrowB", due: date(2026, 11, 26), created: date(2026, 11, 25, 10))
        let tomorrowA = task("tomorrowA", due: date(2026, 11, 26), created: date(2026, 11, 25, 7))
        let doneOld = task("doneOld", due: date(2026, 11, 25), done: true, completed: date(2026, 11, 25, 9))
        let doneNew = task("doneNew", due: date(2026, 11, 25), done: true, completed: date(2026, 11, 25, 11))

        let groups = TaskGroups([noDeadline, due23, due20, todayLate, todayEarly, tomorrowB, tomorrowA, doneOld, doneNew],
                                now: now, calendar: calendar)
        #expect(groups.overdue.map(\.title) == ["due20", "due23", "none"])
        #expect(groups.today.map(\.title) == ["todayEarly", "todayLate"])
        #expect(groups.tomorrow.map(\.title) == ["tomorrowA", "tomorrowB"])
        #expect(groups.done.map(\.title) == ["doneNew", "doneOld"])
    }
}
