import Foundation

enum EstimateOutcome: CaseIterable, Sendable {
    case under, onTarget, over

    var title: String {
        switch self {
        case .under: "Under"
        case .onTarget: "On estimate"
        case .over: "Over"
        }
    }
}

struct EstimateSummary: Equatable, Sendable {
    var tasks = 0
    var estimated = 0
    var actual = 0
    var under = 0
    var onTarget = 0
    var over = 0
    /// Actual sessions per estimated session. 1.25 means tasks take 25% longer than planned. Nil without tasks.
    var ratio: Double?

    static let empty = EstimateSummary()

    func count(_ outcome: EstimateOutcome) -> Int {
        switch outcome {
        case .under: under
        case .onTarget: onTarget
        case .over: over
        }
    }
}

/// How much focus fell in one week.
struct WeekTotal: Equatable, Sendable, Identifiable {
    let weekStart: Date
    var seconds: TimeInterval
    var sessions: Int

    var id: Date { weekStart }
}

enum EstimateStats {
    /// Within this much of 1×, estimates count as accurate overall.
    static let accurateBand = 0.05

    /// Plain-language read of a ratio, e.g. "Tasks take 40% more sessions than you estimate".
    static func verdict(for ratio: Double) -> String {
        let percent = Int((abs(ratio - 1) * 100).rounded())
        if abs(ratio - 1) <= accurateBand { return "Your estimates are close to spot on" }
        return ratio > 1
            ? "Tasks take \(percent)% more sessions than you estimate"
            : "Tasks take \(percent)% fewer sessions than you estimate"
    }
}
