import Foundation

/// Time shown under the YouTube Music scrubber.
enum PlaybackClock {
    /// How far the shown time may run past the last report. The hidden page's timers are
    /// throttled, so reports come about every 2 s; a page that stops reporting stops the clock.
    static let maxGap: TimeInterval = 3

    /// Where playback is `now`, from a state the page reported at `reportedAt`: while playing,
    /// time moves on between reports, never past the end.
    static func time(of state: PlayerState, reportedAt: Date, now: Date) -> Double {
        guard state.isPlaying else { return state.currentTime }
        let elapsed = min(max(0, now.timeIntervalSince(reportedAt)), maxGap)
        let time = state.currentTime + elapsed
        return state.duration > 0 ? min(time, state.duration) : time
    }

    /// "m:ss", or "h:mm:ss" from an hour up.
    static func text(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600, minutes = total / 60 % 60, secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", total / 60, secs)
    }
}
