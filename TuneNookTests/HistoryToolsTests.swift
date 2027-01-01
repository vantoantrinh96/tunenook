import Foundation
import Testing
@testable import TuneNook

@MainActor
struct HistoryToolsTests {
    let fixture: ToolFixture
    let calendar: Calendar
    let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    init(now: Date? = nil) {
        fixture = ToolFixture(now: now ?? fixedNow)
        calendar = CoreLocale(timeZone: TimeZone(identifier: "Asia/Ho_Chi_Minh")!, firstWeekday: 2).calendar
    }

    @discardableResult
    func call(_ name: String, _ json: String = "{}") throws -> [String: Any] { try fixture.call(name, json) }

    func expectToolError(_ fragment: String? = nil, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("expected ToolError")
        } catch let error as ToolError {
            if let fragment { #expect(error.message.contains(fragment)) }
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    func daysAgo(_ n: Double, from now: Date? = nil) -> Date {
        (now ?? fixedNow).addingTimeInterval(-n * 86_400)
    }

    func sessions(_ result: [String: Any]) throws -> [[String: Any]] {
        try #require(result["sessions"] as? [[String: Any]])
    }

    @Test func defaultRangeIsLastSevenDays() throws {
        fixture.addSession(start: daysAgo(2))
        fixture.addSession(start: daysAgo(10))
        let result = try sessions(call("list_sessions"))
        #expect(result.count == 1)
        #expect(result[0]["kind"] as? String == "focus")
        #expect(result[0]["active_minutes"] as? Double == 25)
        #expect(result[0]["completed"] as? Bool == true)
    }

    @Test func newestFirstWithLimitAndHasMore() throws {
        for i in 0..<5 { fixture.addSession(start: daysAgo(Double(i) + 0.5)) }
        let result = try call("list_sessions", #"{"limit":2}"#)
        let rows = try sessions(result)
        #expect(rows.count == 2)
        #expect(result["has_more"] as? Bool == true)
        let first = try #require(rows[0]["started_at"] as? String)
        let second = try #require(rows[1]["started_at"] as? String)
        #expect(first > second)
        #expect(try call("list_sessions")["has_more"] as? Bool == false)
        expectToolError("limit") { try call("list_sessions", #"{"limit":0}"#) }
        expectToolError("limit") { try call("list_sessions", #"{"limit":501}"#) }
    }

    @Test func filtersByTopicTaskKindAndCompleted() throws {
        let topicA = fixture.addTopic("A")
        let topicB = fixture.addTopic("B")
        let taskA = fixture.addTask("Task A", in: topicA)
        let taskB = fixture.addTask("Task B", in: topicB)
        fixture.addSession(start: daysAgo(1), task: taskA)
        fixture.addSession(start: daysAgo(2), completed: false, task: taskA)
        fixture.addSession(kind: .shortBreak, start: daysAgo(3), task: taskB)
        fixture.addSession(start: daysAgo(4), task: taskB)

        let topicId = topicA.uuidString
        let taskId = taskB.uuidString
        #expect(try sessions(call("list_sessions", #"{"topic_id":"\#(topicId)"}"#)).count == 2)
        #expect(try sessions(call("list_sessions", #"{"task_id":"\#(taskId)"}"#)).count == 2)
        #expect(try sessions(call("list_sessions", #"{"kind":"shortBreak"}"#)).count == 1)
        #expect(try sessions(call("list_sessions", #"{"completed_only":true}"#)).count == 3)
        let both = try sessions(call("list_sessions", #"{"topic_id":"\#(topicId)","completed_only":true}"#))
        #expect(both.count == 1)
        #expect(both[0]["task_title"] as? String == "Task A")
        #expect(both[0]["topic_name"] as? String == "A")
        #expect(both[0]["topic_id"] as? String == topicId)
        expectToolError("kind") { try call("list_sessions", #"{"kind":"nap"}"#) }
        expectToolError("topic") { try call("list_sessions", #"{"topic_id":"bogus"}"#) }
    }

    @Test func sessionOfDeletedTaskHasNullTask() throws {
        let task = fixture.addTask("Gone", in: fixture.addTopic("T"))
        fixture.addSession(start: daysAgo(1), task: task)
        try fixture.store.deleteTask(task, now: fixedNow)
        let row = try #require(try sessions(call("list_sessions")).first)
        #expect(row["task_id"] is NSNull)
        #expect(row["task_title"] is NSNull)
        #expect(row["topic_id"] is NSNull)
        #expect(row["topic_name"] is NSNull)
    }

    @Test func dateOnlyRange() throws {
        let day = calendar.date(from: DateComponents(year: 2026, month: 11, day: 10))!
        fixture.addSession(start: day.addingTimeInterval(23.5 * 3600))
        fixture.addSession(start: day.addingTimeInterval(24.5 * 3600))
        let result = try sessions(call("list_sessions", #"{"from":"2026-11-10","to":"2026-11-10"}"#))
        #expect(result.count == 1)
        expectToolError("from") { try call("list_sessions", #"{"from":"yesterday"}"#) }
    }

    // MARK: Progress

    /// Noon today where the tools count the days.
    func localNoon() -> Date { calendar.date(bySettingHour: 12, minute: 0, second: 0, of: fixedNow)! }

    @Test func progressCountsTodayAgainstItsGoal() throws {
        let now = localNoon()
        let suite = HistoryToolsTests(now: now)
        suite.fixture.addSession(start: now.addingTimeInterval(-3 * 3600))
        suite.fixture.addSession(start: now.addingTimeInterval(-2 * 3600))
        try suite.fixture.store.setGoal(DailyGoal(kind: .minutes, target: 50), now: now)
        let result = try suite.call("get_progress")
        let today = try #require(result["today"] as? [String: Any])
        #expect(today["minutes"] as? Int == 50)
        #expect(today["sessions"] as? Int == 2)
        #expect(today["goal_met"] as? Bool == true)
        let goal = try #require(today["goal"] as? [String: Any])
        #expect(goal["kind"] as? String == "minutes")
        #expect(goal["target"] as? Int == 50)
        let streak = try #require(result["streak"] as? [String: Any])
        #expect(streak["current"] as? Int == 1)
        let days = try #require(result["days"] as? [[String: Any]])
        #expect(days.count == 7)
        #expect(days.last?["date"] as? String == today["date"] as? String)
        #expect(days.last?["minutes"] as? Int == 50)
        #expect(days.first?["minutes"] as? Int == 0)
        let longer = try #require(try suite.call("get_progress", #"{"days":30}"#)["days"] as? [[String: Any]])
        #expect(longer.count == 30)
        suite.expectToolError("days") { try suite.call("get_progress", #"{"days":0}"#) }
        suite.expectToolError("days") { try suite.call("get_progress", #"{"days":367}"#) }
    }

    @Test func progressRespectsDayStartHour() throws {
        let now = localNoon()
        let suite = HistoryToolsTests(now: now)
        let twoAM = calendar.date(bySettingHour: 1, minute: 35, second: 0, of: now)!
        suite.fixture.addSession(start: twoAM)  // ends 02:00
        try suite.fixture.store.setSetting(.dayStartHour, to: .int(4), now: now)
        let result = try suite.call("get_progress")
        let today = try #require(result["today"] as? [String: Any])
        #expect(today["minutes"] as? Int == 0)
        let days = try #require(result["days"] as? [[String: Any]])
        #expect(days[5]["minutes"] as? Int == 25)
    }

    @Test func historyToolsDoNotWrite() throws {
        fixture.addSession(start: daysAgo(1))
        let store = fixture.store
        let areas: Set<Area> = [.topics, .tasks, .sessions, .goals, .settings, .rewards]
        let before = store.changeCount(of: areas)
        try call("list_sessions")
        try call("get_progress")
        #expect(store.changeCount(of: areas) == before)
    }

    // MARK: Agreement with the app

    /// Sessions from before the app recorded the active time count from start to end, in the list as in the
    /// stats.
    @Test func anOldSessionCountsTheSameInTheListAndTheStats() throws {
        let now = localNoon()
        let suite = HistoryToolsTests(now: now)
        suite.fixture.addOldSession(start: now.addingTimeInterval(-7200), minutes: 40)
        suite.fixture.addSession(start: now.addingTimeInterval(-3600))
        let listed = try sessions(suite.call("list_sessions")).compactMap { $0["active_minutes"] as? Double }
        #expect(listed == [25, 40])
        let today = try #require(try suite.call("get_progress")["today"] as? [String: Any])
        #expect(today["minutes"] as? Int == 65)
        let shown = ProgressStore(store: suite.fixture.store, clock: { now })
        #expect(shown.progress.todayTotal.minutes == 65)
    }
}
