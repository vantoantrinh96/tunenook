import Foundation

struct TaskDTO: Encodable {
    let id: String
    let title: String
    let topicId: String?
    let topicName: String?
    let estimatedSessions: Int
    let actualSessions: Int
    let done: Bool
    let createdAt: Date
    let completedAt: Date?
    let deadline: Date?
    /// The task list section: overdue, today, tomorrow or done.
    let group: String
    /// Done on a day that has passed: can't be reopened or moved.
    let locked: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, topicId, topicName, estimatedSessions, actualSessions, done, createdAt, completedAt, deadline
        case group, locked
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(topicId, forKey: .topicId)
        try c.encode(topicName, forKey: .topicName)
        try c.encode(estimatedSessions, forKey: .estimatedSessions)
        try c.encode(actualSessions, forKey: .actualSessions)
        try c.encode(done, forKey: .done)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(completedAt, forKey: .completedAt)
        try c.encode(deadline, forKey: .deadline)
        try c.encode(group, forKey: .group)
        try c.encode(locked, forKey: .locked)
    }
}

struct TaskList: Encodable { let tasks: [TaskDTO] }

struct ListTasksArgs: Decodable {
    var status: String?
    var topicId: String?
}

struct CreateTaskArgs: Decodable {
    var title: String?
    var topicId: String?
    var estimatedSessions: Int?
    var deadline: String?
}

struct UpdateTaskArgs: Decodable {
    enum DeadlineChange { case keep, clear, set(String) }

    var id: String?
    var title: String?
    var topicId: String?
    var estimatedSessions: Int?
    var done: Bool?
    var deadline: DeadlineChange = .keep
    var topicIdIsNull = false

    enum CodingKeys: String, CodingKey { case id, title, topicId, estimatedSessions, done, deadline }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        estimatedSessions = try c.decodeIfPresent(Int.self, forKey: .estimatedSessions)
        done = try c.decodeIfPresent(Bool.self, forKey: .done)
        if c.contains(.topicId) {
            if try c.decodeNil(forKey: .topicId) { topicIdIsNull = true } else { topicId = try c.decode(String.self, forKey: .topicId) }
        }
        if c.contains(.deadline) {
            deadline = try c.decodeNil(forKey: .deadline) ? .clear : .set(c.decode(String.self, forKey: .deadline))
        }
    }
}

extension TuneNookTools {
    func taskDTO(_ task: TaskItem, topicName: String?) -> TaskDTO {
        TaskDTO(id: EntityID.encode(task.id), title: task.title,
                topicId: EntityID.encode(task.topicID), topicName: topicName,
                estimatedSessions: task.estimatedSessions, actualSessions: task.actualSessions,
                done: task.isDone, createdAt: task.createdAt, completedAt: task.completedAt,
                deadline: task.deadline, group: Self.groupName(task.bucket), locked: task.isLocked)
    }

    private static func names(of topics: [TopicItem]) -> [UUID: String] {
        Dictionary(topics.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    static func groupName(_ bucket: TaskBucket?) -> String {
        switch bucket {
        case .overdue: "overdue"
        case .today: "today"
        case .tomorrow: "tomorrow"
        case nil: "done"
        }
    }

    func validEstimate(_ value: Int) throws -> Int {
        guard (1...12).contains(value) else { throw ToolError("estimated_sessions must be between 1 and 12.") }
        return value
    }

    /// A deadline from an agent, as the start of its day: only today or tomorrow. A timestamp counts
    /// as the date written in it (its own offset), not that instant's date here.
    func validDeadline(_ string: String) throws -> Date {
        _ = try parseDate(string, field: "deadline")
        let dateOnly = string.count > 10 ? String(string.prefix(10)) : string
        let day = calendar.startOfDay(for: try parseDate(dateOnly, field: "deadline"))
        guard DeadlinePreset.matching(day, now: now(), calendar: calendar) != nil else {
            let today = dayString(DeadlinePreset.today.date(from: now(), calendar: calendar))
            let tomorrow = dayString(DeadlinePreset.tomorrow.date(from: now(), calendar: calendar))
            throw ToolError("deadline must be today (\(today)) or tomorrow (\(tomorrow)).")
        }
        return day
    }

    /// `YYYY-MM-DD` in the tools' calendar.
    private func dayString(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    func listTasks(_ args: ListTasksArgs) throws -> TaskList {
        let status = args.status ?? "open"
        guard ["open", "done", "all"].contains(status) else {
            throw ToolError("status must be open, done or all.")
        }
        let topicID = try args.topicId.map { try topic(id: $0).id }
        let overview = try store.taskOverview(topicID: topicID, withDone: status != "open", now: now())
        // The oldest first, and the last done first.
        let tasks = (status == "done" ? [] : overview.board.openTasks) + overview.done
        let names = Self.names(of: overview.topics)
        return TaskList(tasks: tasks.map { taskDTO($0, topicName: names[$0.topicID]) })
    }

    func createTask(_ args: CreateTaskArgs) throws -> TaskDTO {
        guard let title = args.title else { throw ToolError("title is required.") }
        let clean = try cleanName(title, field: "title")
        guard let topicID = args.topicId else { throw ToolError("topic_id is required.") }
        let estimate = try args.estimatedSessions.map(validEstimate) ?? 1
        guard let deadlineString = args.deadline else {
            throw ToolError("deadline is required: today or tomorrow (YYYY-MM-DD).")
        }
        let deadline = try validDeadline(deadlineString)
        let topic = try topic(id: topicID)
        let now = self.now()
        let task = try write(orMissing: Self.noTopic) { store throws(CoreStoreError) in
            try store.addTask(
                title: clean, estimatedSessions: estimate, topicID: topic.id, deadline: deadline, now: now)
        }
        return taskDTO(task, topicName: topic.name)
    }

    func updateTask(_ args: UpdateTaskArgs) throws -> TaskDTO {
        let task = try task(id: requireID(args.id))
        if args.topicIdIsNull { throw ToolError("topic_id cannot be null; a task must belong to a topic.") }
        let title = try args.title.map { try cleanName($0, field: "title") }
        let estimate = try args.estimatedSessions.map(validEstimate)
        let topic = try args.topicId.map { try self.topic(id: $0) }
        var deadline: Date?
        switch args.deadline {
        case .keep: deadline = nil
        case .clear: throw ToolError("deadline cannot be null; a task must be due today or tomorrow.")
        case .set(let string): deadline = try validDeadline(string)
        }
        if task.isLocked {
            if args.done == false { throw ToolError("This task is done and its day has passed; it cannot be reopened.") }
            if deadline != nil { throw ToolError("This task is done and its day has passed; its deadline cannot change.") }
        }
        let changes = TaskChanges(
            title: title, estimatedSessions: estimate, topicID: topic?.id, deadline: deadline.map { .set($0) },
            isDone: args.done)
        // Read before the change: once that is saved, nothing may fail any more.
        let names = Self.names(of: try store.topics())
        let now = self.now()
        let changed = try write(orMissing: Self.noTask) { store throws(CoreStoreError) in
            try store.updateTask(task.id, changes, now: now)
        }
        return taskDTO(changed, topicName: names[changed.topicID])
    }

    func deleteTask(_ args: IDArgs) throws -> Deleted {
        let task = try task(id: requireID(args.id))
        let now = self.now()
        try delete(orMissing: Self.noTask) { store throws(CoreStoreError) in
            try store.deleteTask(task.id, now: now)
        }
        return Deleted()
    }
}
