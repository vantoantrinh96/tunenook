import Foundation

struct SessionDTO: Encodable {
    let kind: String
    let startedAt: Date
    let endedAt: Date
    let activeMinutes: Double
    let completed: Bool
    let taskId: String?
    let taskTitle: String?
    let topicId: String?
    let topicName: String?

    enum CodingKeys: String, CodingKey {
        case kind, startedAt, endedAt, activeMinutes, completed, taskId, taskTitle, topicId, topicName
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(endedAt, forKey: .endedAt)
        try c.encode(activeMinutes, forKey: .activeMinutes)
        try c.encode(completed, forKey: .completed)
        try c.encode(taskId, forKey: .taskId)
        try c.encode(taskTitle, forKey: .taskTitle)
        try c.encode(topicId, forKey: .topicId)
        try c.encode(topicName, forKey: .topicName)
    }
}

struct SessionList: Encodable {
    let sessions: [SessionDTO]
    let hasMore: Bool
}

struct ListSessionsArgs: Decodable {
    var from: String?
    var to: String?
    var topicId: String?
    var taskId: String?
    var kind: String?
    var completedOnly: Bool?
    var limit: Int?
}

struct GetProgressArgs: Decodable {
    var days: Int?
}

struct TodayDTO: Encodable {
    let date: String
    let minutes: Int
    let sessions: Int
    let goal: GoalDTO
    let goalMet: Bool
}

struct StreakDTO: Encodable {
    let current: Int
    let longest: Int
    let freezesAvailable: Int
}

struct ProgressDayDTO: Encodable {
    let date: String
    let minutes: Int
    let sessions: Int
    let goalMet: Bool
}

struct ProgressDTO: Encodable {
    let today: TodayDTO
    let streak: StreakDTO
    let days: [ProgressDayDTO]
}

extension TuneNookTools {
    func listSessions(_ args: ListSessionsArgs) throws -> SessionList {
        let limit = args.limit ?? 100
        guard (1...500).contains(limit) else { throw ToolError("limit must be between 1 and 500.") }
        let kind: SessionKind? = try args.kind.map {
            guard let kind = SessionKind(rawValue: $0) else {
                throw ToolError("kind must be focus, shortBreak or longBreak.")
            }
            return kind
        }
        let to = try args.to.map { try parseDate($0, field: "to", endOfDay: true) } ?? now()
        let from = try args.from.map { try parseDate($0, field: "from") }
            ?? to.addingTimeInterval(-7 * 86_400)
        let topicFilter = try args.topicId.map { try topic(id: $0).id }
        let taskFilter = try args.taskId.map { try task(id: $0).id }

        let page = try store.sessions(
            SessionQuery(
                from: from, to: to, kind: kind, taskID: taskFilter, topicID: topicFilter,
                completed: args.completedOnly == true ? true : nil),
            limit: limit)
        return SessionList(sessions: page.sessions.map(sessionDTO), hasMore: page.hasMore)
    }

    private func sessionDTO(_ session: SessionItem) -> SessionDTO {
        SessionDTO(
            kind: session.kind.rawValue, startedAt: session.startedAt, endedAt: session.endedAt,
            activeMinutes: (session.focusedDuration / 60 * 10).rounded() / 10, completed: session.completed,
            taskId: session.taskID.map(EntityID.encode), taskTitle: session.taskTitle,
            topicId: session.topicID.map(EntityID.encode), topicName: session.topicName)
    }

    func getProgress(_ args: GetProgressArgs) throws -> ProgressDTO {
        let count = args.days ?? 7
        guard (1...366).contains(count) else { throw ToolError("days must be between 1 and 366.") }
        let now = self.now()
        let progress = try store.progress(now: now)
        let calendar = self.calendar
        let first = calendar.date(byAdding: .day, value: 1 - count, to: progress.today) ?? progress.today
        let days = try store.heatmap(from: first, to: progress.today, now: now)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"

        return ProgressDTO(
            today: TodayDTO(date: formatter.string(from: progress.today), minutes: progress.todayTotal.minutes,
                            sessions: progress.todayTotal.sessions,
                            goal: GoalDTO(kind: progress.goal.kind.rawValue, target: progress.goal.target),
                            goalMet: progress.todayMet),
            streak: StreakDTO(current: progress.currentStreak, longest: progress.longestStreak,
                              freezesAvailable: progress.freezesAvailable),
            days: days.map {
                ProgressDayDTO(date: formatter.string(from: $0.day), minutes: $0.total.minutes,
                               sessions: $0.total.sessions, goalMet: $0.isMet)
            })
    }
}

private extension SessionItem {
    /// From start to end if the app did not record the time it ran yet, as the stats count it.
    var focusedDuration: TimeInterval {
        activeDuration > 0 ? activeDuration : endedAt.timeIntervalSince(startedAt)
    }
}
