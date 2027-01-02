import Foundation

extension Date {
    /// Milliseconds since 1970 for the core. Dates out of range become the nearest limit, and one that
    /// isn't a number becomes the latest, so that `pause(asOf:)` takes it as now.
    var milliseconds: Int64 {
        let value = (timeIntervalSince1970 * 1000).rounded()
        return Int64(exactly: value) ?? (value < 0 ? .min : .max)
    }

    init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }

    /// This date floored to whole milliseconds since 1970: the precision a
    /// snapshot keeps. Idempotent, and survives an encode/decode round trip
    /// exactly, so records built from the store compare equal to decoded ones.
    var syncMillis: Date {
        // The small nudge keeps dates already on a millisecond from dropping
        // one when `* 1000` lands a hair below the integer.
        Date(timeIntervalSince1970: (timeIntervalSince1970 * 1000 + 0.001).rounded(.down) / 1000)
    }
}
