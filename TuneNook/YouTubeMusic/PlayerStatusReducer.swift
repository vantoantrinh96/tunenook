import Foundation

/// One `YouTubeMusicPlayer.play(_:)` call. `id` tells a replayed item apart from the earlier request.
struct PlaybackRequest: Equatable, Sendable {
    let id: Int
    let item: YTMItem
    /// The song the page was on when the request started. Its state can still arrive while the
    /// new item loads.
    let previousVideoID: String?
}

/// Decides which page states the player takes and when its status changes.
enum PlayerStatusReducer {
    struct Result: Equatable {
        var accept: Bool
        var status: YouTubeMusicPlayer.Status
    }

    static func receive(_ incoming: PlayerState, request: PlaybackRequest?, status: YouTubeMusicPlayer.Status) -> Result {
        guard let request else { return Result(accept: false, status: status) }
        guard status == .loading else { return Result(accept: true, status: status) }
        if isStale(incoming, for: request) { return Result(accept: false, status: status) }
        return Result(accept: true, status: incoming.duration > 0 ? .ready : .loading)
    }

    /// The load watchdog fired for `requestID`: a request that is still loading has failed.
    static func loadTimedOut(
        requestID: Int, current: PlaybackRequest?, status: YouTubeMusicPlayer.Status
    ) -> YouTubeMusicPlayer.Status {
        guard current?.id == requestID, status == .loading else { return status }
        return .failed(YouTubeMusicPlayer.loadFailedMessage)
    }

    /// Whether playback that reports playing hasn't moved past `startTime`.
    static func isStalled(startTime: Double, now: PlayerState) -> Bool {
        now.isPlaying && now.currentTime - startTime < 1
    }

    /// While loading, a state from another song than the one asked for, or for a playlist,
    /// from the song that was on before it.
    private static func isStale(_ incoming: PlayerState, for request: PlaybackRequest) -> Bool {
        guard let reported = incoming.videoID else { return false }
        if let wanted = request.item.videoID { return reported != wanted }
        return reported == request.previousVideoID
    }
}
