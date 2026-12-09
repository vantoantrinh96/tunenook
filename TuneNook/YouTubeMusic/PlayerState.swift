import Foundation

/// What the hidden YouTube Music page reports about playback.
struct PlayerState: Equatable, Sendable {
    var isPlaying = false
    var currentTime: Double = 0
    var duration: Double = 0
    var title = ""
    var artist = ""
    var artworkURL: URL?
    var videoID: String?
    /// Whether the page's video is playing on an AirPlay device.
    var isAirPlaying = false
    /// Whether there is an AirPlay device to play on.
    var isAirPlayAvailable = false

    init() {}

    /// Decodes a `state` message posted by `PlayerBridgeScript.observer`.
    init?(message body: Any) {
        guard let dict = body as? [String: Any],
              dict["type"] as? String == "state",
              let isPlaying = dict["isPlaying"] as? Bool
        else { return nil }
        self.isPlaying = isPlaying
        currentTime = Self.finite(dict["currentTime"])
        duration = Self.finite(dict["duration"])
        title = dict["title"] as? String ?? ""
        artist = dict["artist"] as? String ?? ""
        artworkURL = (dict["artworkURL"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        videoID = (dict["videoId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        isAirPlaying = dict["airPlay"] as? Bool ?? false
        isAirPlayAvailable = dict["airPlayAvailable"] as? Bool ?? false
    }

    private static func finite(_ value: Any?) -> Double {
        guard let number = value as? Double, number.isFinite else { return 0 }
        return number
    }
}

/// A button pressed on WebKit's Now Playing card for the hidden page, posted by
/// `PlayerBridgeScript.mediaSessionOverride`.
enum PageRemoteAction: Equatable, Sendable {
    case play, pause, next, previous

    init?(message body: Any) {
        guard let dict = body as? [String: Any], dict["type"] as? String == "remote" else { return nil }
        switch dict["action"] as? String {
        case "play": self = .play
        case "pause": self = .pause
        case "nexttrack": self = .next
        case "previoustrack": self = .previous
        default: return nil
        }
    }
}

/// A diagnostic event from the hidden page, posted as `{type: "log"}` by
/// `PlayerBridgeScript.observer`. Only written to the log.
struct PageLogEvent: Equatable, Sendable {
    let event: String
    /// The other fields, as `key=value`, sorted by key.
    let details: String

    init?(message body: Any) {
        guard let dict = body as? [String: Any], dict["type"] as? String == "log",
              let event = dict["event"] as? String
        else { return nil }
        self.event = event
        details = dict
            .filter { $0.key != "type" && $0.key != "event" }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(Self.text($0.value))" }
            .joined(separator: " ")
    }

    var logDescription: String {
        details.isEmpty ? "page: \(event)" : "page: \(event) \(details)"
    }

    private static func text(_ value: Any) -> String {
        // JSON booleans arrive as NSNumber; show them as true/false, not 1/0.
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue ? "true" : "false"
        }
        return "\(value)"
    }
}
