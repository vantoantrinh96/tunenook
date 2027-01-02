import Foundation
import SwiftData

extension LegacyStore {
    /// A topic as the versions before the core stored it. The names of the class and its properties are
    /// those in the file: with others the old stores no longer open.
    @Model
    final class Topic {
        var syncID: UUID = UUID()
        var name: String
        var colorHex: String
        var createdAt: Date

        @Relationship(deleteRule: .cascade, inverse: \TodoTask.topic)
        var tasks: [TodoTask] = []

        init(name: String, colorHex: String, createdAt: Date) {
            self.name = name
            self.colorHex = colorHex
            self.createdAt = createdAt
        }
    }
}
