import Foundation
import SwiftData

@Model
final class Topic {
    var syncID: UUID = UUID()
    var name: String
    var colorHex: String
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \TodoTask.topic)
    var tasks: [TodoTask] = []

    init(name: String, colorHex: String = Topic.palette[0], createdAt: Date = .now) {
        self.name = name
        self.colorHex = colorHex
        self.createdAt = createdAt
    }

    static let palette = TopicPalette.colors
}
