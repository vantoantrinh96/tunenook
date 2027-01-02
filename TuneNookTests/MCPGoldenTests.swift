import Foundation
import Testing
@testable import TuneNook

/// The tools answer as they did before they used the core. See `Fixtures/mcp-golden/README.md`.
@MainActor
struct MCPGoldenTests {
    @Test(arguments: [
        "arguments", "create-task", "delete-task", "empty", "get-progress", "goals", "list-sessions", "list-tasks",
        "list-topics", "running", "settings", "settings-from-elsewhere", "topics", "update-task",
    ])
    func answersAsBefore(file: String) throws {
        #expect(try differences(in: file) == [])
    }

    /// What a release note has to say: a task that is done already keeps the time it was done, where the old
    /// tools took the time of the call. So one whose day has passed stays locked, and can't be reopened by
    /// marking it done first.
    @Test func aTaskDoneAgainKeepsItsTime() throws {
        // The fifth call lists the tasks in the order of those times, so its rows are compared by ID.
        let differences = try differences(in: "done-again", sortingTasks: true)
        let call = #""2026-11-25T15:00:00-05:00""#
        let reopened = try GoldenRun.text([
            "actual_sessions": 0, "completed_at": NSNull(), "created_at": "2026-11-23T10:00:00-05:00",
            "deadline": "2026-11-24T00:00:00-05:00", "done": false, "estimated_sessions": 1, "group": "overdue",
            "id": "<task:Done yesterday>", "locked": false, "title": "Done yesterday", "topic_id": "<topic:Work>",
            "topic_name": "Work",
        ])
        #expect(differences == [
            #"1 update_task: completed_at \#(call) is now "2026-11-25T09:30:15-05:00""#,
            #"2 update_task: completed_at \#(call) is now "2026-11-24T12:00:00-05:00""#,
            #"3 update_task: completed_at \#(call) is now "2026-11-24T18:00:00-05:00""#,
            "3 update_task: locked false is now true",
            "4 update_task: completed_at \(call) is now null",
            "4 update_task: locked false is now true",
            #"5 list_tasks: tasks[0] completed_at \#(call) is now "2026-11-24T12:00:00-05:00""#,
            #"5 list_tasks: tasks[2] completed_at \#(call) is now "2026-11-25T09:30:15-05:00""#,
            "5 list_tasks: tasks[3] completed_at \(call) is now null",
            "5 list_tasks: tasks[3] locked false is now true",
            #"5 list_tasks: tasks[5] completed_at \#(call) is now "2026-11-24T18:00:00-05:00""#,
            "5 list_tasks: tasks[5] locked false is now true",
            #"6 update_task: {"result":\#(reopened)} is now "#
                + #"{"error":"This task is done and its day has passed; it cannot be reopened."}"#,
        ])
    }

    /// Nothing in the folder is left out above.
    @Test func everyFileIsReplayed() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: OldMac.fixture("mcp-golden").path)
        #expect(names.filter { $0.hasSuffix(".json") }.count == 15)
    }

    /// Makes the calls of a file, and tells every value that is another one now.
    /// - Parameter sortingTasks: leaves out the order of the tasks in a list.
    private func differences(in file: String, sortingTasks: Bool = false) throws -> [String] {
        let run = try GoldenRun(file: Data(contentsOf: OldMac.fixture("mcp-golden").appending(path: "\(file).json")))
        let clock = ToolClock(run.now)
        let (store, keeper) = try store(for: run)
        defer { withExtendedLifetime(keeper) {} }
        var ids = GoldenIDs(unknown: UUID().uuidString)
        for topic in try store.topics() { ids.add("<topic:\(topic.name)>", topic.id.uuidString) }
        for task in try store.allTasks() { ids.add("<task:\(task.title)>", task.id.uuidString) }
        if let running = run.running {
            let id = try #require(try ids.resolved(running) as? String)
            _ = try store.timerStartFocus(on: #require(UUID(uuidString: id)), now: run.now)
        }
        let tools = TuneNookTools(store: store, stations: Self.stations, now: { clock.now })

        var differences: [String] = []
        for (index, step) in run.steps.enumerated() {
            if let now = step.now { clock.now = now }
            let arguments = if let object = step.arguments {
                try JSONSerialization.data(withJSONObject: ids.resolved(object))
            } else {
                Data(try #require(step.text).utf8)
            }
            var answer: [String: Any]
            do {
                let data = try tools.call(step.tool, arguments: arguments)
                answer = ["result": try ids.named(JSONSerialization.jsonObject(with: data))]
            } catch let error as ToolError {
                answer = ["error": error.message]
            }
            var expected: [String: Any] = if let error = step.error {
                ["error": error]
            } else {
                ["result": try #require(step.result)]
            }
            if sortingTasks { (expected, answer) = (sorted(expected), sorted(answer)) }
            try compare(expected, answer, at: "\(index) \(step.tool):", into: &differences)
        }
        return differences
    }

    /// The store to replay in, and what has to live as long.
    private func store(for run: GoldenRun) throws -> (CoreStore, AnyObject) {
        let locale = CoreLocale(timeZone: GoldenRun.timeZone, firstWeekday: 1)
        guard run.hasData else {
            let temporary = try TemporaryStore(now: run.now, locale: locale)
            return (temporary.store, temporary)
        }
        let mac = try OldMac("mcp-golden")
        for (key, value) in run.defaults { mac.defaults.set(value, forKey: key) }
        let store = try ImportGate.openStore(
            path: mac.newStoreURL, defaults: LegacyDefaults(mac.defaults), locale: locale, now: run.now)
        #expect(mac.run(store, now: run.now) == .ready)
        return (store, mac)
    }

    private func sorted(_ answer: [String: Any]) -> [String: Any] {
        guard let tasks = (answer["result"] as? [String: Any])?["tasks"] as? [[String: Any]] else { return answer }
        return ["result": ["tasks": tasks.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }]]
    }

    private func compare(_ old: Any, _ new: Any, at path: String, into differences: inout [String]) throws {
        switch (old, new) {
        case let (old as [String: Any], new as [String: Any]) where old.keys == new.keys:
            for key in old.keys.sorted() {
                let isTop = key == "result" || key == "error"
                try compare(old[key]!, new[key]!, at: isTop ? path : "\(path) \(key)", into: &differences)
            }
        case let (old as [Any], new as [Any]) where old.count == new.count:
            for index in old.indices {
                try compare(old[index], new[index], at: "\(path)[\(index)]", into: &differences)
            }
        default:
            let (old, new) = try (GoldenRun.text(old), GoldenRun.text(new))
            if old != new { differences.append("\(path) \(old) is now \(new)") }
        }
    }

    private static let stations = [
        RadioStation(
            id: "alpha", name: "Alpha", subtitle: "", symbol: "radio", url: URL(string: "https://example.com/a")!,
            source: ""),
        RadioStation(
            id: "beta", name: "Beta / \"two\"", subtitle: "", symbol: "radio",
            url: URL(string: "https://example.com/b")!, source: ""),
    ]
}
