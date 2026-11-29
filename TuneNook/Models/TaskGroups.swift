import Foundation

/// Where an open task shows in the list.
enum TaskBucket {
    case overdue, today, tomorrow
}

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

/// A topic's tasks split into the task list's sections.
struct TaskGroups {
    let overdue: [TodoTask]
    let today: [TodoTask]
    let tomorrow: [TodoTask]
    let done: [TodoTask]

    init(_ tasks: [TodoTask], now: Date = .now, calendar: Calendar = .current) {
        var overdue: [TodoTask] = [], today: [TodoTask] = [], tomorrow: [TodoTask] = [], done: [TodoTask] = []
        for task in tasks {
            switch task.bucket(now: now, calendar: calendar) {
            case .overdue: overdue.append(task)
            case .today: today.append(task)
            case .tomorrow: tomorrow.append(task)
            case nil: done.append(task)
            }
        }
        let byCreated: (TodoTask, TodoTask) -> Bool = { $0.createdAt < $1.createdAt }
        self.overdue = overdue.sorted { a, b in
            switch (a.deadline, b.deadline) {
            case let (x?, y?) where x != y: x < y
            case (nil, _?): false
            case (_?, nil): true
            default: byCreated(a, b)
            }
        }
        self.today = today.sorted(by: byCreated)
        self.tomorrow = tomorrow.sorted(by: byCreated)
        self.done = done.sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
    }
}
