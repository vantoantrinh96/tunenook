import Foundation
import SwiftData

extension LegacyStore {
    /// A finished or abandoned timer phase as the versions before the core stored it. See `Topic` about the
    /// names.
    @Model
    final class FocusSession {
        var syncID: UUID = UUID()
        var startedAt: Date
        var endedAt: Date
        var kindRaw: String
        var completed: Bool
        /// Time the timer actually ran, excluding pauses. 0 for rows saved before v0.2.
        var activeSeconds: Double = 0
        var task: TodoTask?

        init(
            kindRaw: String, startedAt: Date, endedAt: Date, activeSeconds: Double, completed: Bool, task: TodoTask?
        ) {
            self.kindRaw = kindRaw
            self.startedAt = startedAt
            self.endedAt = endedAt
            self.activeSeconds = activeSeconds
            self.completed = completed
            self.task = task
        }
    }
}
