import Foundation

/// One `YouTubeMusicPlayer.play(_:)` call. `id` tells a replayed item apart from the earlier request.
struct PlaybackRequest: Equatable, Sendable {
    let id: Int
    let item: YTMItem
    /// The song the page was on when the request started. Its state can still arrive while the
    /// new item loads.
    let previousVideoID: String?
    /// Where the page was in that song. A state for it from before this point is the old
    /// playback carrying on; one near the top is the song starting again.
    var previousTime: Double = 0
}

/// Decides which page states the player takes and when its status changes.
enum PlayerStatusReducer {
    struct Result: Equatable {
        var accept: Bool
        var status: YouTubeMusicPlayer.Status
    }

    static func receive(_ incoming: PlayerState, request: PlaybackRequest?, status: YouTubeMusicPlayer.Status) -> Result {
        guard let request else { return Result(accept: false, status: status) }
        if case .failed = status {
            // The page can still load after the request was given up on. Only the requested item
            // playing clears the failure, but any state is taken: it is what the user hears.
            let recovered = incoming.isPlaying && incoming.duration > 0 && !isStale(incoming, for: request)
            return Result(accept: true, status: recovered ? .ready : status)
        }
        guard status == .loading else { return Result(accept: true, status: status) }
        if isStale(incoming, for: request) { return Result(accept: false, status: status) }
        return Result(accept: true, status: incoming.duration > 0 ? .ready : .loading)
    }

    /// The load watchdog fired for `requestID`: a request that is still loading has failed,
    /// unless the page stayed on the previous song and kept playing it. Then `lastRejected`, the
    /// last state `receive` turned down, is what is playing (`accept`).
    static func loadTimedOut(
        requestID: Int, current: PlaybackRequest?, status: YouTubeMusicPlayer.Status, lastRejected: PlayerState?
    ) -> Result {
        guard let current, current.id == requestID, status == .loading else { return Result(accept: false, status: status) }
        if let lastRejected, let reported = lastRejected.videoID,
           reported == current.previousVideoID,
           current.item.videoID == nil || current.item.videoID == reported,
           lastRejected.isPlaying, lastRejected.currentTime > current.previousTime {
            return Result(accept: true, status: lastRejected.duration > 0 ? .ready : .loading)
        }
        return Result(accept: false, status: .failed(YouTubeMusicPlayer.loadFailedMessage))
    }

    /// While the user wants YouTube paused, a state that reports playing (a page or route that
    /// autoplayed after `pause()`) is recorded as paused and the pause script runs again.
    static func holdPaused(_ incoming: PlayerState, wantsPaused: Bool) -> (state: PlayerState, repause: Bool) {
        guard wantsPaused, incoming.isPlaying else { return (incoming, false) }
        var held = incoming
        held.isPlaying = false
        return (held, true)
    }

    /// A moment after a request turns ready: a page still paused didn't autoplay (some do not,
    /// such as a video inside a mix), so play it, unless the user paused meanwhile.
    static func pressesPlayAfterLoad(_ state: PlayerState, wantsPaused: Bool) -> Bool {
        !wantsPaused && !state.isPlaying
    }

    /// After the page answered YouTube's "Are you still there?" prompt: YouTube paused on its
    /// own, so play again, unless the user paused or nothing was asked to play.
    static func resumesAfterStillTherePrompt(wantsPaused: Bool, hasRequest: Bool) -> Bool {
        hasRequest && !wantsPaused
    }

    /// Whether playback that reports playing hasn't moved past `startTime`. A jump back (a
    /// restart, a seek back, `previous()`) isn't a stall.
    static func isStalled(startTime: Double, now: PlayerState) -> Bool {
        let moved = now.currentTime - startTime
        return now.isPlaying && moved >= 0 && moved < 1
    }

    /// Until the request is ready: for a song, a state from any other song; for a playlist, the previous
    /// song carrying on from where it was.
    private static func isStale(_ incoming: PlayerState, for request: PlaybackRequest) -> Bool {
        guard let reported = incoming.videoID else { return false }
        if let wanted = request.item.videoID { return reported != wanted }
        return reported == request.previousVideoID && incoming.currentTime >= request.previousTime - 1
    }
}
