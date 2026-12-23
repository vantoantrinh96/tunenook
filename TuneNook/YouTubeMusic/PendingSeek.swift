import Foundation

/// A seek the page hasn't confirmed yet. Reports come about every 1–2 s and one from before the
/// seek may still arrive after it, so until the page catches up the shown time stays at the target.
struct PendingSeek: Equatable {
    /// How long to wait for the page before believing it again, e.g. when it refused the seek.
    static let patience: TimeInterval = 3
    /// How far from the expected time a report still counts as confirming the seek.
    static let tolerance: TimeInterval = 2

    let target: Double
    let videoID: String?
    let askedAt: Date

    /// The state to show for a report, and whether the seek is over.
    func resolve(_ report: PlayerState, now: Date) -> (state: PlayerState, isOver: Bool) {
        let elapsed = max(0, now.timeIntervalSince(askedAt))
        let moved = target + (report.isPlaying ? elapsed : 0)
        let expected = report.duration > 0 ? min(moved, report.duration) : moved
        if report.videoID != videoID || elapsed >= Self.patience
            || abs(report.currentTime - expected) <= Self.tolerance {
            return (report, true)
        }
        var shown = report
        shown.currentTime = expected
        return (shown, false)
    }
}
