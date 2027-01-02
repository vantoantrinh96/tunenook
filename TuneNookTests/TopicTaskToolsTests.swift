import Foundation
import os
import Testing
@testable import TuneNook

@MainActor
struct TopicTaskToolsTests {
    let fixture = ToolFixture()
    var store: CoreStore { fixture.store }
    let calendar = CoreLocale(timeZone: TimeZone(identifier: "Asia/Ho_Chi_Minh")!, firstWeekday: 2).calendar
    let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    @discardableResult
    func call(_ name: String, _ json: String = "{}") throws -> [String: Any] { try fixture.call(name, json) }

    func day(_ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))!
    }

    /// Every task in the store.
    func allTasks() throws -> [TaskItem] {
        let board = try store.taskBoard(topicID: nil, now: fixedNow)
        return try board.openTasks + store.doneTasks(topicID: nil, limit: 100, now: fixedNow)
    }

    /// What no tool can do: a deadline that has passed, and a task done on another day.
    func change(_ id: String, deadline: Date, doneAt: Date? = nil) throws {
        let id = try #require(UUID(uuidString: id))
        _ = try store.updateTask(id, TaskChanges(deadline: .set(deadline)), now: fixedNow)
        if let doneAt { _ = try store.setTaskDone(id, true, now: doneAt) }
    }

    func createTopic(_ name: String = "T") throws -> String {
        try #require(try call("create_topic", #"{"name":"\#(name)"}"#)["id"] as? String)
    }

    func createTask(_ topic: String, _ json: String = #"{"title":"A"}"#) throws -> String {
        let withDeadline = json.contains(#""deadline""#) ? json : String(json.dropLast()) + #","deadline":"2027-01-15"}"#
        let merged = withDeadline.dropLast() + #","topic_id":"\#(topic)"}"#
        return try #require(try call("create_task", String(merged))["id"] as? String)
    }

    func expectToolError(_ message: String? = nil, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("expected ToolError")
        } catch let error as ToolError {
            if let message { #expect(error.message == message) }
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func createThenListTopic() throws {
        let created = try call("create_topic", ##"{"name":"  Thesis ","color":"#43AA8B"}"##)
        #expect(created["name"] as? String == "Thesis")
        #expect(created["color"] as? String == "#43AA8B")
        #expect(created["deadline"] == nil)
        let listed = try #require(try call("list_topics")["topics"] as? [[String: Any]])
        #expect(listed.count == 1)
        #expect(listed[0]["open_tasks"] as? Int == 0)
        #expect(listed[0]["id"] as? String == created["id"] as? String)
    }

    @Test func topicValidation() throws {
        expectToolError { try call("create_topic", #"{"name":"   "}"#) }
        expectToolError { try call("create_topic", ##"{"name":"x","color":"#000000"}"##) }
        expectToolError { try call("create_topic", #"{"name":5}"#) }
        expectToolError { try call("create_task", #"{"title":"x","topic_id":"y","estimated_sessions":"3","deadline":"2027-01-15"}"#) }
        do {
            try call("create_topic", #"{"name":5}"#)
            Issue.record("expected ToolError")
        } catch let error as ToolError {
            #expect(error.message.contains("name"))
        }
        do {
            try call("create_task", #"{"title":"x","topic_id":"y","estimated_sessions":"3","deadline":"2027-01-15"}"#)
            Issue.record("expected ToolError")
        } catch let error as ToolError {
            #expect(error.message.contains("estimated_sessions"))
        }
        #expect(try store.topics().isEmpty)
    }

    @Test func createTaskWithDeadline() throws {
        let topic = try createTopic()
        let id = try createTask(topic, #"{"title":"Draft","deadline":"2027-01-16"}"#)
        let expected = calendar.date(from: DateComponents(year: 2027, month: 1, day: 16))!
        let task = try #require(try allTasks().first)
        #expect(task.deadline == expected)
        let listed = try #require(try call("list_tasks")["tasks"] as? [[String: Any]])
        #expect(listed.first?["id"] as? String == id)
        #expect(listed.first?["deadline"] is String)
        expectToolError { try call("create_task", #"{"title":"x","topic_id":"\#(topic)","deadline":"soon"}"#) }
    }

    @Test func updateTaskDeadlineAbsentKeepsNullRejected() throws {
        let id = try createTask(try createTopic(), #"{"title":"A","deadline":"2027-01-15"}"#)
        let renamed = try call("update_task", #"{"id":"\#(id)","title":"B"}"#)
        #expect(renamed["title"] as? String == "B")
        #expect(renamed["deadline"] is String)
        let moved = try call("update_task", #"{"id":"\#(id)","deadline":"2027-01-16"}"#)
        #expect((moved["deadline"] as? String)?.hasPrefix("2027-01-16") == true)
        expectToolError("deadline cannot be null; a task must be due today or tomorrow.") {
            try call("update_task", #"{"id":"\#(id)","deadline":null}"#)
        }
        let task = try #require(try allTasks().first)
        #expect(task.deadline == calendar.date(from: DateComponents(year: 2027, month: 1, day: 16)))
        expectToolError { try call("update_task", #"{"id":"\#(id)","deadline":"soon"}"#) }
        expectToolError("deadline must be today (2027-01-15) or tomorrow (2027-01-16).") {
            try call("update_task", #"{"id":"\#(id)","deadline":"2027-01-20"}"#)
        }
    }

    @Test func createRequiresTodayOrTomorrow() throws {
        let topic = try createTopic()
        expectToolError("deadline is required: today or tomorrow (YYYY-MM-DD).") {
            try call("create_task", #"{"title":"x","topic_id":"\#(topic)"}"#)
        }
        for day in ["2027-01-14", "2027-01-17"] {
            expectToolError("deadline must be today (2027-01-15) or tomorrow (2027-01-16).") {
                try call("create_task", #"{"title":"x","topic_id":"\#(topic)","deadline":"\#(day)"}"#)
            }
        }
        #expect(try allTasks().isEmpty)
    }

    @Test func lateTimestampCountsAsThatDay() throws {
        let topic = try createTopic()
        try createTask(topic, #"{"title":"Late","deadline":"2027-01-16T23:30:00+07:00"}"#)
        let task = try #require(try allTasks().first)
        #expect(task.deadline == calendar.date(from: DateComponents(year: 2027, month: 1, day: 16)))
    }

    @Test func timestampUsesItsOwnDate() throws {
        let topic = try createTopic()
        // 23:30 UTC on the 16th is the 17th in Asia/Ho_Chi_Minh, but the agent meant the 16th.
        try createTask(topic, #"{"title":"Utc","deadline":"2027-01-16T23:30:00Z"}"#)
        // 20:00 at -05:00 on the 15th is the 16th here, but the agent meant the 15th.
        try createTask(topic, #"{"title":"West","deadline":"2027-01-15T20:00:00-05:00"}"#)
        let byTitle = Dictionary(uniqueKeysWithValues: try allTasks().map { ($0.title, $0.deadline) })
        #expect(byTitle["Utc"] == calendar.date(from: DateComponents(year: 2027, month: 1, day: 16)))
        #expect(byTitle["West"] == calendar.date(from: DateComponents(year: 2027, month: 1, day: 15)))
        expectToolError { try call("create_task", #"{"title":"x","topic_id":"\#(topic)","deadline":"2027-01-16Tnope"}"#) }
    }

    @Test func listTasksReportsGroupAndLock() throws {
        let topic = try createTopic()
        try createTask(topic, #"{"title":"today","deadline":"2027-01-15"}"#)
        try createTask(topic, #"{"title":"tomorrow","deadline":"2027-01-16"}"#)
        let lateID = try createTask(topic, #"{"title":"late","deadline":"2027-01-15"}"#)
        let oldID = try createTask(topic, #"{"title":"old","deadline":"2027-01-15"}"#)
        try change(lateID, deadline: day(10))
        try change(oldID, deadline: day(10), doneAt: day(10, hour: 9))
        let listed = try #require(try call("list_tasks", #"{"status":"all"}"#)["tasks"] as? [[String: Any]])
        let info = Dictionary(uniqueKeysWithValues: listed.map { ($0["title"] as! String, ($0["group"] as? String, $0["locked"] as? Bool)) })
        #expect(info["today"]?.0 == "today")
        #expect(info["tomorrow"]?.0 == "tomorrow")
        #expect(info["late"]?.0 == "overdue")
        #expect(info["old"]?.0 == "done")
        #expect(info["old"]?.1 == true)
        #expect(info["today"]?.1 == false)
    }

    @Test func cannotReopenLockedTask() throws {
        let topic = try createTopic()
        let id = try createTask(topic, #"{"title":"Old","deadline":"2027-01-15"}"#)
        try change(id, deadline: day(14), doneAt: day(14, hour: 20))
        expectToolError("This task is done and its day has passed; it cannot be reopened.") {
            try call("update_task", #"{"id":"\#(id)","done":false}"#)
        }
        #expect(try allTasks().first?.isDone == true)
        expectToolError("This task is done and its day has passed; its deadline cannot change.") {
            try call("update_task", #"{"id":"\#(id)","deadline":"2027-01-15"}"#)
        }
        #expect(try allTasks().first?.isLocked == true)
        #expect(try allTasks().first?.deadline == day(14))
    }

    @Test func overdueTaskDoneTodayCanBeReopened() throws {
        let id = try createTask(try createTopic(), #"{"title":"Late","deadline":"2027-01-15"}"#)
        try change(id, deadline: day(10))
        try call("update_task", #"{"id":"\#(id)","done":true}"#)
        let reopened = try call("update_task", #"{"id":"\#(id)","done":false}"#)
        #expect(reopened["done"] as? Bool == false)
    }

    @Test func topicsNoLongerTakeADeadline() throws {
        let id = try #require(try call("create_topic", #"{"name":"A","deadline":"2026-12-01"}"#)["id"] as? String)
        let updated = try call("update_topic", #"{"id":"\#(id)","deadline":"2026-12-01"}"#)
        #expect(updated["deadline"] == nil)
    }

    @Test func createTaskNeedsTopic() throws {
        expectToolError { try call("create_task", #"{"title":"x","deadline":"2027-01-15"}"#) }
        expectToolError("No topic with that id.") { try call("create_task", #"{"title":"x","topic_id":"bogus","deadline":"2027-01-15"}"#) }
    }

    @Test func taskEstimateRange() throws {
        let topic = try createTopic()
        expectToolError { try call("create_task", #"{"title":"x","topic_id":"\#(topic)","estimated_sessions":0,"deadline":"2027-01-15"}"#) }
        expectToolError { try call("create_task", #"{"title":"x","topic_id":"\#(topic)","estimated_sessions":13,"deadline":"2027-01-15"}"#) }
        expectToolError { try call("create_task", #"{"title":"  ","topic_id":"\#(topic)","deadline":"2027-01-15"}"#) }
        let twelve = try call("create_task", #"{"title":"x","topic_id":"\#(topic)","estimated_sessions":12,"deadline":"2027-01-15"}"#)
        #expect(twelve["estimated_sessions"] as? Int == 12)
        let dflt = try call("create_task", #"{"title":"y","topic_id":"\#(topic)","deadline":"2027-01-15"}"#)
        #expect(dflt["estimated_sessions"] as? Int == 1)
        #expect(dflt["topic_name"] as? String == "T")
        #expect(dflt["actual_sessions"] as? Int == 0)
    }

    @Test func updateTaskDoneSetsCompletedAt() throws {
        let topic = try createTopic()
        let id = try createTask(topic)
        let done = try call("update_task", #"{"id":"\#(id)","done":true}"#)
        #expect(done["done"] as? Bool == true)
        #expect(done["completed_at"] is String)
        let task = try #require(try allTasks().first)
        #expect(task.completedAt == fixedNow)
        let undone = try call("update_task", #"{"id":"\#(id)","done":false}"#)
        #expect(undone["completed_at"] is NSNull)
        expectToolError { try call("update_task", #"{"id":"\#(id)","topic_id":null}"#) }
        let other = try createTopic("Other")
        let moved = try call("update_task", #"{"id":"\#(id)","topic_id":"\#(other)","title":" Z "}"#)
        #expect(moved["topic_name"] as? String == "Other")
        #expect(moved["title"] as? String == "Z")
    }

    @Test func listTasksStatusFilter() throws {
        let topic = try createTopic()
        _ = try createTask(topic, #"{"title":"open"}"#)
        let done = try createTask(topic, #"{"title":"done"}"#)
        try call("update_task", #"{"id":"\#(done)","done":true}"#)
        func titles(_ json: String) throws -> [String] {
            let tasks = try #require(try call("list_tasks", json)["tasks"] as? [[String: Any]])
            return tasks.compactMap { $0["title"] as? String }
        }
        #expect(try titles("{}") == ["open"])
        #expect(try titles(#"{"status":"open"}"#) == ["open"])
        #expect(try titles(#"{"status":"done"}"#) == ["done"])
        #expect(try titles(#"{"status":"all"}"#).sorted() == ["done", "open"])
        expectToolError { try call("list_tasks", #"{"status":"weird"}"#) }
    }

    @Test func listTasksFiltersByTopic() throws {
        let a = try createTopic("A")
        let b = try createTopic("B")
        _ = try createTask(a, #"{"title":"a-open"}"#)
        let aDone = try createTask(a, #"{"title":"a-done"}"#)
        _ = try createTask(b, #"{"title":"b-open"}"#)
        try call("update_task", #"{"id":"\#(aDone)","done":true}"#)
        func titles(_ json: String) throws -> [String] {
            try #require(try call("list_tasks", json)["tasks"] as? [[String: Any]]).compactMap { $0["title"] as? String }
        }
        #expect(try titles(#"{"topic_id":"\#(a)"}"#) == ["a-open"])
        #expect(try titles(#"{"topic_id":"\#(a)","status":"all"}"#) == ["a-open", "a-done"])
        #expect(try titles(#"{"topic_id":"\#(b)","status":"done"}"#) == [])
        expectToolError("No topic with that id.") { try call("list_tasks", #"{"topic_id":"nope"}"#) }
    }

    @Test func listTasksSortsOpenByCreationAndDoneByCompletion() throws {
        let topic = try createTopic()
        let base = fixedNow
        // o2 is older, so it sorts first
        for (title, made) in [("d1", 0.0), ("d2", 1), ("o2", 10), ("o1", 20)] {
            fixture.clock.now = base.addingTimeInterval(made)
            let id = try createTask(topic, #"{"title":"\#(title)"}"#)
            guard title.hasPrefix("d") else { continue }
            fixture.clock.now = base.addingTimeInterval(title == "d1" ? 100 : 200)
            try call("update_task", #"{"id":"\#(id)","done":true}"#)
        }
        func titles(_ status: String) throws -> [String] {
            try #require(try call("list_tasks", #"{"status":"\#(status)"}"#)["tasks"] as? [[String: Any]]).compactMap { $0["title"] as? String }
        }
        #expect(try titles("open") == ["o2", "o1"])
        #expect(try titles("done") == ["d2", "d1"])
    }

    @Test func unknownArgumentKeysAreIgnored() throws {
        let created = try call("create_topic", #"{"name":"X","bogus":[1,2],"another":{"a":1}}"#)
        #expect(created["name"] as? String == "X")
    }

    @Test func outputDatesCarryTimeZone() throws {
        let topic = try createTopic()
        let created = try call("create_task", #"{"title":"A","topic_id":"\#(topic)","deadline":"2027-01-15"}"#)
        let deadline = try #require(created["deadline"] as? String)
        #expect(deadline == "2027-01-15T00:00:00+07:00")
        let task = try #require(created["id"] as? String)
        let done = try call("update_task", #"{"id":"\#(task)","done":true}"#)
        let completed = try #require(done["completed_at"] as? String)
        #expect(completed.hasSuffix("+07:00") || completed.hasSuffix("Z"))
        #expect((done["created_at"] as? String)?.hasSuffix("+07:00") == true)
    }

    @Test func deleteTaskKeepsSessions() throws {
        let topic = try createTopic()
        let id = try createTask(topic)
        let uuid = try #require(UUID(uuidString: id))
        _ = try store.timerStartFocus(on: uuid, now: fixedNow)
        _ = try store.timerTick(now: fixedNow.addingTimeInterval(25 * 60))
        let result = try call("delete_task", #"{"id":"\#(id)"}"#)
        #expect(result["deleted"] as? Bool == true)
        let sessions = try store.allSessions()
        #expect(sessions.count == 1)
        #expect(sessions[0].taskID == nil)
        #expect(try allTasks().isEmpty)
    }

    @Test func deleteTopicCascadesTasks() throws {
        let topic = try createTopic()
        _ = try createTask(topic)
        _ = try createTask(topic, #"{"title":"B"}"#)
        try call("delete_topic", #"{"id":"\#(topic)"}"#)
        #expect(try store.topics().isEmpty)
        #expect(try allTasks().isEmpty)
    }

    /// Running or paused, and the session goes on.
    @Test(arguments: [false, true])
    func busyTaskCannotBeDeleted(isPaused: Bool) throws {
        let topic = try createTopic()
        let id = try createTask(topic)
        let uuid = try #require(UUID(uuidString: id))
        _ = try store.timerStartFocus(on: uuid, now: fixedNow)
        if isPaused { _ = try store.timerPause(now: fixedNow) }
        let timer = try store.timerState()
        let message = "A focus session is running on this task. Stop it in TuneNook first."
        expectToolError(message) { try call("delete_task", #"{"id":"\#(id)"}"#) }
        expectToolError(message) { try call("delete_topic", #"{"id":"\#(topic)"}"#) }
        #expect(try allTasks().count == 1)
        #expect(try store.topics().count == 1)
        let updated = try call("update_task", #"{"id":"\#(id)","title":"New"}"#)
        #expect(updated["title"] as? String == "New")
        #expect(try store.timerState() == timer)
        #expect(timer.currentTaskID == uuid)
    }

    /// Another process keeps the store from being written. That is not a running session, and worth waiting for.
    @Test func aBusyStoreRefusesADeleteInTheEnd() async throws {
        let topic = try createTopic()
        let id = try createTask(topic)
        let other = try OtherConnection(to: fixture.temporary.url)
        try other.lock()
        let start = ContinuousClock.now
        for (tool, id) in [("delete_task", id), ("delete_topic", topic)] {
            let arguments = Data(#"{"id":"\#(id)"}"#.utf8)
            await #expect(throws: ToolError("Could not save: TuneNook's data is in use. Try again in a moment.")) {
                try await fixture.tools.run(tool, arguments: arguments)
            }
        }
        #expect(ContinuousClock.now - start > .seconds(9))
        try other.unlock()
        #expect(try allTasks().count == 1)
        try call("delete_task", #"{"id":"\#(id)"}"#)
    }

    /// The store can't be read any more once the change is saved.
    @Test func aSavedChangeIsNotReportedAsFailed() throws {
        let (saved, reader) = (FirstCall(), OSAllocatedUnfairLock<OtherConnection?>(uncheckedState: nil))
        let temporary = try TemporaryStore(now: fixedNow, hooks: CoreStore.Hooks(didChange: {
            guard let other = reader.withLockUnchecked({ $0 }) else { return }
            saved { #expect(throws: Never.self) { try other.refuseReads(of: "topics") } }
        }))
        let store = temporary.store
        let topic = try store.addTopic(name: "T", colorHex: "#E5533D", now: fixedNow)
        let task = try store.addTask(
            title: "A", estimatedSessions: 1, topicID: topic.id, deadline: nil, now: fixedNow)
        let other = try OtherConnection(to: temporary.url)
        reader.withLockUnchecked { $0 = other }
        let now = fixedNow
        let tools = TuneNookTools(store: store, stations: [], now: { now })
        let answer = try tools.call("update_task", arguments: Data(#"{"id":"\#(task.id)","title":"B"}"#.utf8))
        let json = try #require(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
        #expect(json["title"] as? String == "B")
        #expect(json["topic_name"] as? String == "T")
        #expect(throws: CoreStoreError.self) { try store.topics() }
    }

    /// The timer the app shows lets go of it too, and so it does of one in a deleted topic.
    @Test(arguments: [false, true])
    func selectedIdleTaskIsDeselectedThenDeleted(withItsTopic: Bool) async throws {
        let topic = try createTopic()
        let id = try createTask(topic)
        let uuid = try #require(UUID(uuidString: id))
        let (store, clock) = (fixture.store, fixture.clock)
        let engine = TimerEngine(store: store, settings: SettingsStore(store: store), clock: { clock.now })
        engine.setCurrentTask(TimerTask(id: uuid, title: "A"))
        #expect(engine.currentTaskID == uuid)
        try call(withItsTopic ? "delete_topic" : "delete_task", #"{"id":"\#(withItsTopic ? topic : id)"}"#)
        #expect(await eventually { engine.currentTaskID == nil })
        #expect(try store.timerState().currentTaskID == nil)
    }

    @Test func staleAndWrongKindIds() throws {
        let topic = try createTopic()
        let id = try createTask(topic)
        try call("delete_task", #"{"id":"\#(id)"}"#)
        expectToolError("No task with that id.") { try call("delete_task", #"{"id":"\#(id)"}"#) }
        expectToolError("No task with that id.") { try call("update_task", #"{"id":"\#(id)","title":"x"}"#) }
        expectToolError("No task with that id.") { try call("delete_task", #"{"id":"\#(topic)"}"#) }
        expectToolError("No task with that id.") { try call("delete_task", #"{"id":"not-an-id"}"#) }
        expectToolError("No topic with that id.") { try call("delete_topic", #"{"id":"not-an-id"}"#) }
        #expect(try store.topics().count == 1)
    }

    @Test func wrongKindIdsAreNotFound() throws {
        let topicA = try createTopic("A")
        let topicB = try createTopic("B")
        let task1 = try createTask(topicA, #"{"title":"One"}"#)
        let task2 = try createTask(topicB, #"{"title":"Two"}"#)

        expectToolError("No task with that id.") { try call("delete_task", #"{"id":"\#(topicA)"}"#) }
        expectToolError("No task with that id.") { try call("update_task", #"{"id":"\#(topicA)","title":"x"}"#) }
        expectToolError("No topic with that id.") { try call("delete_topic", #"{"id":"\#(task2)"}"#) }
        expectToolError("No topic with that id.") { try call("update_topic", #"{"id":"\#(task1)","name":"x"}"#) }
        expectToolError("No topic with that id.") {
            try call("create_task", #"{"title":"New","topic_id":"\#(task2)","deadline":"2027-01-15"}"#)
        }
        expectToolError("No topic with that id.") { try call("list_tasks", #"{"topic_id":"\#(task1)"}"#) }
        expectToolError("No topic with that id.") { try call("list_sessions", #"{"topic_id":"\#(task1)"}"#) }
        expectToolError("No task with that id.") { try call("list_sessions", #"{"task_id":"\#(topicB)"}"#) }

        let topics = try store.topics().map(\.name).sorted()
        let tasks = try allTasks().map(\.title).sorted()
        #expect(topics == ["A", "B"])
        #expect(tasks == ["One", "Two"])
    }

    @Test func failedSaveIsReportedForEveryWrite() throws {
        let topic = try createTopic("Keep")
        let task = try createTask(topic, #"{"title":"Stay"}"#)
        let other = try OtherConnection(to: fixture.temporary.url)
        try other.refuseWrites(to: "topics")
        try other.refuseWrites(to: "tasks")
        let refused = "Could not save: TuneNook couldn't read or save its data."

        expectToolError(refused) { try call("create_topic", #"{"name":"New"}"#) }
        expectToolError(refused) { try call("update_topic", #"{"id":"\#(topic)","name":"Renamed"}"#) }
        expectToolError(refused) { try call("create_task", #"{"title":"New","topic_id":"\#(topic)","deadline":"2027-01-15"}"#) }
        expectToolError(refused) { try call("update_task", #"{"id":"\#(task)","title":"Renamed"}"#) }
        expectToolError(refused) { try call("delete_task", #"{"id":"\#(task)"}"#) }
        #expect(try store.topics().map(\.name) == ["Keep"])
        #expect(try allTasks().map(\.title) == ["Stay"])
    }

    @Test func idsSurviveReopeningTheStore() throws {
        let id = try createTopic("Keep")
        let again = try CoreStore(
            path: fixture.temporary.url, deviceID: "this-mac", locale: fixture.store.locale, now: fixedNow)
        let data = try TuneNookTools(store: again, stations: []).call(
            "update_topic", arguments: Data(#"{"id":"\#(id)","name":"Renamed"}"#.utf8))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["name"] as? String == "Renamed")
    }

    // MARK: IDs

    /// What an agent may have kept from 0.17 or before: a `PersistentIdentifier` in base64url, here of the
    /// first topic and the first task, which are there.
    @Test func anIdFromBeforeTheUpdateIsNotFound() throws {
        let topic = try createTopic()
        let task = try createTask(topic)
        func old(_ entity: String) -> String {
            let store = "EBB5E57B-E489-487D-B817-ADACD8D97461"
            let json = #"{"implementation":{"entityName":"\#(entity)","isTemporary":false,"primaryKey":"p1","storeIdentifier":"\#(store)","uriRepresentation":"x-coredata:\/\/\#(store)\/\#(entity)\/p1"}}"#
            return Data(json.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let (oldTopic, oldTask) = (old("Topic"), old("TodoTask"))
        #expect(oldTopic.hasPrefix("eyJpbXBsZW1lbnRhdGlvbiI6"))
        for (tool, arguments) in [
            ("update_topic", #"{"id":"\#(oldTopic)","name":"X"}"#), ("delete_topic", #"{"id":"\#(oldTopic)"}"#),
            ("list_tasks", #"{"topic_id":"\#(oldTopic)"}"#), ("list_sessions", #"{"topic_id":"\#(oldTopic)"}"#),
            ("create_task", #"{"title":"X","topic_id":"\#(oldTopic)","deadline":"2027-01-15"}"#),
            ("update_task", #"{"id":"\#(task)","topic_id":"\#(oldTopic)"}"#),
        ] {
            expectToolError("No topic with that id.") { try call(tool, arguments) }
        }
        for (tool, arguments) in [
            ("update_task", #"{"id":"\#(oldTask)","title":"X"}"#), ("delete_task", #"{"id":"\#(oldTask)"}"#),
            ("list_sessions", #"{"task_id":"\#(oldTask)"}"#),
        ] {
            expectToolError("No task with that id.") { try call(tool, arguments) }
        }
        #expect(try store.topics().map(\.name) == ["T"])
        #expect(try allTasks().map(\.title) == ["A"])
    }

    /// Only a whole UUID is an ID, in either case; what comes back is in upper case.
    @Test func anIdIsAUUIDInEitherCase() throws {
        let id = try createTopic()
        #expect(UUID(uuidString: id)?.uuidString == id)
        #expect(try call("update_topic", #"{"id":"\#(id.lowercased())"}"#)["id"] as? String == id)
        for other in ["{\(id)}", " \(id)", "\(id)\\n", "\(id)\\u0000", "\(id)0", id.replacingOccurrences(of: "-", with: ""), "urn:uuid:\(id)"] {
            expectToolError("No topic with that id.") { try call("update_topic", #"{"id":"\#(other)"}"#) }
        }
    }

    // MARK: The app

    @Test func aChangeReachesTheTaskList() async throws {
        let now = fixedNow
        let shown = TaskStore(store: fixture.store, clock: { now })
        let topic = try createTopic("Work")
        let task = try createTask(topic, #"{"title":"Draft"}"#)
        #expect(await eventually { shown.openTasks.map(\.title) == ["Draft"] && shown.topics.map(\.name) == ["Work"] })
        try call("update_task", #"{"id":"\#(task)","title":"Final","done":true}"#)
        #expect(await eventually { shown.openTasks.isEmpty && shown.board.doneCount == 1 })
        try call("delete_topic", #"{"id":"\#(topic)"}"#)
        #expect(await eventually { shown.topics.isEmpty && shown.board.doneCount == 0 })
    }

    @Test func unknownToolThrows() throws {
        expectToolError { try call("nope") }
        #expect(TuneNookTools.toolNames.count == 12)
    }
}
