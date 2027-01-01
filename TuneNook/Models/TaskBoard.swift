import Foundation

/// Where an open task shows in the list.
enum TaskBucket {
    case overdue, today, tomorrow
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
