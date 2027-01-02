import Foundation
import SwiftData

extension LegacyStore {
    /// A task as the versions before the core stored it. See `Topic` about the names.
    @Model
    final class TodoTask {
        var syncID: UUID = UUID()
        var title: String
        var estimatedSessions: Int
        var isDone: Bool
        var createdAt: Date
        var completedAt: Date?
        var deadline: Date?
        var topic: Topic?

        @Relationship(deleteRule: .nullify, inverse: \FocusSession.task)
        var sessions: [FocusSession] = []

        init(title: String, estimatedSessions: Int, topic: Topic?, createdAt: Date) {
            self.title = title
            self.estimatedSessions = estimatedSessions
            self.isDone = false
            self.topic = topic
            self.createdAt = createdAt
        }
    }
}
