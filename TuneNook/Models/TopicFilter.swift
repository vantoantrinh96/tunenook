import Foundation

/// Which topic the Tasks screen lists.
enum TopicFilter: Hashable, Sendable {
    case all
    case topic(UUID)

    var topicID: UUID? {
        switch self {
        case .all: nil
        case .topic(let id): id
        }
    }

    /// What to show given the topics that still exist: a topic deleted elsewhere (by an agent or
    /// sync, say) falls back to All.
    func keeping(_ topics: [TopicItem]) -> TopicFilter {
        guard let topicID, !topics.contains(where: { $0.id == topicID }) else { return self }
        return .all
    }
}

/// One topic's share of a list of tasks. `topic` is nil for tasks whose topic is not in the list.
struct TopicTaskGroup: Identifiable {
    let topic: TopicItem?
    let tasks: [TaskItem]

    var id: UUID? { topic?.id }

    /// Groups follow the order of `topics`, with tasks that have no listed topic last.
    static func groups(_ tasks: [TaskItem], topics: [TopicItem], includeEmpty: Bool) -> [TopicTaskGroup] {
        let byTopic = Dictionary(grouping: tasks, by: \.topicID)
        var groups = topics.compactMap { topic -> TopicTaskGroup? in
            let own = byTopic[topic.id] ?? []
            return own.isEmpty && !includeEmpty ? nil : TopicTaskGroup(topic: topic, tasks: own)
        }
        let known = Set(topics.map(\.id))
        let rest = tasks.filter { !known.contains($0.topicID) }
        if !rest.isEmpty { groups.append(TopicTaskGroup(topic: nil, tasks: rest)) }
        return groups
    }

    /// The tasks that have a deadline, the soonest first. Those of one day go by topic.
    static func byDeadline(_ tasks: [TaskItem], topics: [TopicItem]) -> [TaskItem] {
        groups(tasks, topics: topics, includeEmpty: false)
            .flatMap(\.tasks)
            .compactMap { task in task.deadline.map { (task, $0) } }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }
}

/// Where a task added under All goes: the topic that last got one, else the first.
enum NewTaskTopic {
    static let lastKey = "tasks.lastTopicID"

    /// - Parameter lastID: as stored. Anything but the UUID of a topic is ignored.
    static func pick(from topics: [TopicItem], lastID: String) -> TopicItem? {
        let last = UUID(uuidString: lastID)
        return topics.first { $0.id == last } ?? topics.first
    }
}
