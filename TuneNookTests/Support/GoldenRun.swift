import Foundation
import Testing
@testable import TuneNook

/// One file of `Fixtures/mcp-golden`: calls made one after the other on the same data, each with what the
/// tools answered before they used the core.
///
/// IDs stand in it as `<topic:Work>` and `<task:Write report>`, after the name the row had when its ID was
/// first seen. `<unknown>` is an ID of the right form that nothing has.
struct GoldenRun {
    struct Step {
        /// When the call is made, if not at the time of the call before.
        var now: Date?
        var tool: String
        /// The arguments, if they are a JSON object; otherwise their text.
        var arguments: [String: Any]?
        var text: String?
        var result: Any?
        var error: String?
    }

    /// Where the days start and end in all of them.
    static let timeZone = TimeZone(identifier: "America/New_York")!

    var now: Date
    /// Whether the call has the fixture's data or an empty store.
    var hasData: Bool
    /// Put over the fixture's defaults.
    var defaults: [String: Any]
    /// The task a focus session is running on.
    var running: String?
    var steps: [Step]
}

extension GoldenRun {
    init(file: Data) throws {
        let json = try #require(try JSONSerialization.jsonObject(with: file) as? [String: Any])
        now = try Self.date(try #require(json["now"] as? String))
        hasData = try #require(json["has_data"] as? Bool)
        defaults = json["defaults"] as? [String: Any] ?? [:]
        running = json["running"] as? String
        steps = try #require(json["steps"] as? [[String: Any]]).map { step in
            Step(
                now: try (step["now"] as? String).map(Self.date), tool: try #require(step["tool"] as? String),
                arguments: step["arguments"] as? [String: Any], text: step["text"] as? String,
                result: step["result"], error: step["error"] as? String)
        }
    }

    static func date(_ string: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        return try #require(formatter.date(from: string))
    }

    /// Sorted, as the tools' own order of keys changes from run to run.
    static func text(_ json: Any) throws -> String {
        let data = try JSONSerialization.data(
            withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        return String(decoding: data, as: UTF8.self)
    }
}

/// Which ID stands behind each name in a golden file.
struct GoldenIDs {
    private var ids: [String: String] = [:]
    private var names: [String: String] = [:]

    init(unknown: String) { ids["<unknown>"] = unknown }

    mutating func add(_ name: String, _ id: String) {
        guard names[id] == nil else { return }
        names[id] = name
        ids[name] = id
    }

    /// With the IDs for the names.
    func resolved(_ json: Any) throws -> Any {
        try Self.map(json) { text in
            guard text.hasPrefix("<topic:") || text.hasPrefix("<task:") || text == "<unknown>" else { return text }
            return try #require(ids[text], "no ID for \(text)")
        }
    }

    /// With the names for the IDs. Learns those of new rows.
    mutating func named(_ json: Any) throws -> Any {
        learn(json)
        return Self.map(json) { names[$0] ?? $0 }
    }

    private mutating func learn(_ json: Any) {
        if let object = json as? [String: Any] {
            if let id = object["id"] as? String {
                // A station has a name too, but no color.
                if let name = object["name"] as? String, object["color"] != nil { add("<topic:\(name)>", id) }
                if let title = object["title"] as? String { add("<task:\(title)>", id) }
            }
            for value in object.values { learn(value) }
        } else if let array = json as? [Any] {
            for value in array { learn(value) }
        }
    }

    private static func map(_ json: Any, _ change: (String) throws -> String) rethrows -> Any {
        switch json {
        case let text as String: try change(text)
        case let object as [String: Any]: try object.mapValues { try map($0, change) }
        case let array as [Any]: try array.map { try map($0, change) }
        default: json
        }
    }
}
