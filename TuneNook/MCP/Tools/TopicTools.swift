import Foundation

struct TopicDTO: Encodable {
    let id: String
    let name: String
    let color: String
    let openTasks: Int
    let doneTasks: Int

    enum CodingKeys: String, CodingKey { case id, name, color, openTasks, doneTasks }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(color, forKey: .color)
        try c.encode(openTasks, forKey: .openTasks)
        try c.encode(doneTasks, forKey: .doneTasks)
    }
}

struct TopicList: Encodable { let topics: [TopicDTO] }

struct CreateTopicArgs: Decodable {
    var name: String?
    var color: String?
}

struct UpdateTopicArgs: Decodable {
    var id: String?
    var name: String?
    var color: String?
}

struct IDArgs: Decodable { var id: String? }

extension TuneNookTools {
    func topicDTO(_ topic: TopicItem) -> TopicDTO {
        TopicDTO(id: EntityID.encode(topic.id), name: topic.name, color: topic.colorHex,
                 openTasks: topic.openTasks, doneTasks: topic.doneTasks)
    }

    func requireID(_ id: String?) throws -> String {
        guard let id else { throw ToolError("id is required.") }
        return id
    }

    func validColor(_ color: String) throws -> String {
        guard TopicPalette.colors.contains(color) else {
            throw ToolError("color must be one of: \(TopicPalette.colors.joined(separator: ", ")).")
        }
        return color
    }

    func listTopics() throws -> TopicList {
        TopicList(topics: try store.topics().map(topicDTO))
    }

    func createTopic(_ args: CreateTopicArgs) throws -> TopicDTO {
        guard let name = args.name else { throw ToolError("name is required.") }
        let clean = try cleanName(name, field: "name")
        let color = try args.color.map(validColor) ?? TopicPalette.colors[0]
        let now = self.now()
        return topicDTO(try write { store throws(CoreStoreError) in
            try store.addTopic(name: clean, colorHex: color, now: now)
        })
    }

    func updateTopic(_ args: UpdateTopicArgs) throws -> TopicDTO {
        let topic = try topic(id: requireID(args.id))
        let name = try args.name.map { try cleanName($0, field: "name") }
        let color = try args.color.map(validColor)
        let now = self.now()
        return topicDTO(try write(orMissing: Self.noTopic) { store throws(CoreStoreError) in
            try store.updateTopic(topic.id, name: name, colorHex: color, now: now)
        })
    }

    func deleteTopic(_ args: IDArgs) throws -> Deleted {
        let topic = try topic(id: requireID(args.id))
        let now = self.now()
        try delete(orMissing: Self.noTopic) { store throws(CoreStoreError) in
            try store.deleteTopic(topic.id, now: now)
        }
        return Deleted()
    }

    /// Runs a command that deletes. The store refuses it while a focus session is on one of the tasks, and
    /// otherwise takes them off the timer itself. Waits like `write`.
    func delete(
        orMissing missing: ToolError, _ command: (CoreStore) throws(CoreStoreError) -> Void
    ) throws(ToolError) {
        do {
            try store.waiting(command)
        } catch {
            throw switch error {
            case .taskInUse: Self.busyError
            case .notFound: missing
            default: Self.notSaved(error)
            }
        }
    }

    static let busyError = ToolError("A focus session is running on this task. Stop it in TuneNook first.")
}
