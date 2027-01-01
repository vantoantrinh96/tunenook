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
}
