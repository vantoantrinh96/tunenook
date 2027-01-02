import Foundation

/// Something the agent got wrong. The message is shown to the agent verbatim.
struct ToolError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    init(message: String) { self.message = message }
}

/// The SDK-free tool layer: JSON in, JSON out.
///
/// Any thread may call it, and a call stays on the caller's thread. All it has is set once and `Sendable`, and
/// what the tools change is in the store, which serializes that itself. Nothing here is of the main actor: the
/// views and the timer hear of a change from the store.
///
/// A change waits up to five seconds while another process writes to the store, and `get_progress` may too, so
/// never call it on the main actor or in an `async` function. Those use `run`.
final class TuneNookTools: Sendable {
    let store: CoreStore
    let stations: [RadioStation]
    let now: @Sendable () -> Date

    init(store: CoreStore, stations: [RadioStation], now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.stations = stations
        self.now = now
    }

    /// The store's, so that a deadline is on the day the store takes it for, whatever zone the Mac is in by now.
    var calendar: Calendar { store.locale.calendar }

    static let toolNames = [
        "list_topics", "create_topic", "update_topic", "delete_topic",
        "list_tasks", "create_task", "update_task", "delete_task",
        "get_settings", "update_settings",
        "list_sessions", "get_progress",
    ]

    /// Runs one tool. `arguments` is a JSON object (empty data means `{}`). Returns a JSON object.
    /// Throws `ToolError` for anything the agent got wrong; nothing else escapes.
    func call(_ name: String, arguments: Data) throws -> Data {
        let args = arguments.isEmpty ? Data("{}".utf8) : arguments
        do {
            let isObject = (try? JSONSerialization.jsonObject(with: args)) is [String: Any]
            guard isObject else { throw ToolError("Arguments must be a JSON object.") }
            switch name {
            case "list_topics": return try encode(listTopics())
            case "create_topic": return try encode(createTopic(decode(args)))
            case "update_topic": return try encode(updateTopic(decode(args)))
            case "delete_topic": return try encode(deleteTopic(decode(args)))
            case "list_tasks": return try encode(listTasks(decode(args)))
            case "create_task": return try encode(createTask(decode(args)))
            case "update_task": return try encode(updateTask(decode(args)))
            case "delete_task": return try encode(deleteTask(decode(args)))
            case "get_settings": return try encode(getSettings())
            case "update_settings": return try encode(updateSettings(decode(args)))
            case "list_sessions": return try encode(listSessions(decode(args)))
            case "get_progress": return try encode(getProgress(decode(args)))
            default: throw ToolError("Unknown tool \(name).")
            }
        } catch let error as ToolError {
            throw error
        } catch {
            throw ToolError("The tool failed: \(error.localizedDescription)")
        }
    }

    /// `call` on a thread that may wait for the store, which is none of the few that run `async` code.
    func run(_ name: String, arguments: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try self.call(name, arguments: arguments) })
            }
        }
    }

    // MARK: JSON

    func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(T.self, from: data)
        } catch let error as DecodingError {
            throw ToolError("Invalid argument: \(Self.describe(error)).")
        }
    }

    private static func describe(_ error: DecodingError) -> String {
        func field(_ path: [CodingKey]) -> String {
            let key = path.last?.stringValue ?? "arguments"
            return key.unicodeScalars.reduce("") { $0 + (CharacterSet.uppercaseLetters.contains($1) ? "_" + String($1).lowercased() : String($1)) }
        }
        switch error {
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx), .dataCorrupted(let ctx):
            return "\(field(ctx.codingPath)) has the wrong type"
        case .keyNotFound(let key, _):
            return "\(field([key])) is required"
        @unknown default:
            return "malformed arguments"
        }
    }

    func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let timeZone = calendar.timeZone
        // Built once per encode; only used synchronously inside this call.
        nonisolated(unsafe) let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return try encoder.encode(value)
    }

    /// Full ISO 8601, or `YYYY-MM-DD` meaning the start of that day in `calendar`
    /// (or its last second, with `endOfDay`).
    func parseDate(_ string: String, field: String, endOfDay: Bool = false) throws -> Date {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
           let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) {
            let comps = DateComponents(year: y, month: m, day: d)
            if let date = calendar.date(from: comps),
               calendar.dateComponents([.year, .month, .day], from: date) == comps {
                if endOfDay, let end = calendar.date(byAdding: DateComponents(day: 1, second: -1), to: date) {
                    return end
                }
                return date
            }
        } else {
            let plain = ISO8601DateFormatter()
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = plain.date(from: string) ?? fractional.date(from: string) { return date }
        }
        throw ToolError("\(field) must be an ISO 8601 date or YYYY-MM-DD.")
    }

    // MARK: Store

    /// Runs a command that changes the store, waiting while another process writes. The command should do
    /// nothing else: other tools wait for it.
    /// - Parameter missing: what to say if the topic or task is gone by now.
    func write<T>(
        orMissing missing: ToolError? = nil, _ command: (CoreStore) throws(CoreStoreError) -> T
    ) throws(ToolError) -> T {
        do {
            return try store.waiting(command)
        } catch {
            if case .notFound = error, let missing { throw missing }
            throw Self.notSaved(error)
        }
    }

    static func notSaved(_ error: CoreStoreError) -> ToolError {
        ToolError("Could not save: \(error.localizedDescription)")
    }

    static let noTopic = ToolError("No topic with that id.")
    static let noTask = ToolError("No task with that id.")

    func topic(id string: String) throws -> TopicItem {
        guard let id = EntityID.decode(string), let topic = try store.topics().first(where: { $0.id == id }) else {
            throw Self.noTopic
        }
        return topic
    }

    func task(id string: String) throws -> TaskItem {
        guard let id = EntityID.decode(string), let task = try store.task(id, now: now()) else { throw Self.noTask }
        return task
    }

    func cleanName(_ value: String, field: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ToolError("\(field) must not be empty.") }
        return trimmed
    }
}

struct Deleted: Encodable { let deleted = true }
