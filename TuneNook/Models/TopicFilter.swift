import Foundation
import SwiftData

/// Which topic the Tasks screen lists.
enum TopicFilter: Hashable {
    case all
    case topic(Topic)

    /// What to show given the topics that still exist: a topic deleted elsewhere (by an agent or
    /// sync, say) falls back to All instead of leaving its deleted model on screen.
    func keeping(_ topics: [Topic]) -> TopicFilter {
        guard case .topic(let topic) = self,
              !topics.contains(where: { $0.persistentModelID == topic.persistentModelID })
        else { return self }
        return .all
    }
}

/// One topic's share of a list of tasks. `topic` is nil for tasks that have none.
struct TopicTaskGroup: Identifiable {
    let topic: Topic?
    let tasks: [TodoTask]

    var id: PersistentIdentifier? { topic?.persistentModelID }

    /// Groups follow the order of `topics`, with tasks that have no listed topic last.
    static func groups(_ tasks: [TodoTask], topics: [Topic], includeEmpty: Bool) -> [TopicTaskGroup] {
        let byTopic = Dictionary(grouping: tasks) { $0.topic?.persistentModelID }
        var groups = topics.compactMap { topic -> TopicTaskGroup? in
            let own = byTopic[topic.persistentModelID] ?? []
            return own.isEmpty && !includeEmpty ? nil : TopicTaskGroup(topic: topic, tasks: own)
        }
        let known = Set(topics.map(\.persistentModelID))
        let rest = tasks.filter { task in task.topic.map { !known.contains($0.persistentModelID) } ?? true }
        if !rest.isEmpty { groups.append(TopicTaskGroup(topic: nil, tasks: rest)) }
        return groups
    }
}

/// Where a task added under All goes: the topic that last got one, else the first.
enum NewTaskTopic {
    static let lastKey = "tasks.lastTopicID"

    static func pick(from topics: [Topic], lastID: String) -> Topic? {
        topics.first { $0.syncID.uuidString == lastID } ?? topics.first
    }
}
