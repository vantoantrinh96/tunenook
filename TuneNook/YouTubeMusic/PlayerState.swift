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
    }

    private static func finite(_ value: Any?) -> Double {
        guard let number = value as? Double, number.isFinite else { return 0 }
        return number
    }
}
