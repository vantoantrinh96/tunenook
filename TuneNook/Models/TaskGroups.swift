import Foundation

/// Where an open task shows in the list.
enum TaskBucket {
    case overdue, today, tomorrow
}

/// The MCP tools' own, until they move to the core too. For the views the core decides both.
extension TodoTask {
    /// Overdue when its day has passed or it has none (legacy tasks, kept for review);
    /// tomorrow covers anything later (only legacy data is further out). Nil when done.
    func bucket(now: Date = .now, calendar: Calendar = .current) -> TaskBucket? {
        guard !isDone else { return nil }
        guard let deadline else { return .overdue }
        let day = calendar.startOfDay(for: deadline)
        let today = calendar.startOfDay(for: now)
        if day < today { return .overdue }
        return day == today ? .today : .tomorrow
    }

    /// A done task can't be reopened once both its deadline's day and the day it was done have
    /// passed. Ticking an overdue task can still be undone the same day.
    func isLocked(now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard isDone else { return false }
        let lastDay = [deadline, completedAt].compactMap { $0 }.max()
        guard let lastDay else { return true }
        return calendar.startOfDay(for: lastDay) < calendar.startOfDay(for: now)
    }
}

extension TaskBoard {
    /// Every open task, the oldest first.
    var openTasks: [TaskItem] {
        (overdue + today + tomorrow).sorted { a, b in
            a.createdAt == b.createdAt ? a.id.uuidString < b.id.uuidString : a.createdAt < b.createdAt
        }
    }

    /// The focus sessions the open tasks are still estimated to take.
    var remainingSessions: Int {
        [overdue, today, tomorrow].joined().reduce(0) { $0 + max(0, $1.estimatedSessions - $1.actualSessions) }
    }

    /// What of the board of all tasks passes the filter, in the same order.
    func filtered(by filter: TopicFilter, topics: [TopicItem]) -> TaskBoard {
        guard let id = filter.topicID else { return self }
        return TaskBoard(
            overdue: overdue.filter { $0.topicID == id }, today: today.filter { $0.topicID == id },
            tomorrow: tomorrow.filter { $0.topicID == id },
            doneCount: topics.first { $0.id == id }?.doneTasks ?? 0)
    }
}
