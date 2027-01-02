import Foundation

struct DayTotal: Equatable, Sendable {
    var seconds: TimeInterval = 0
    var sessions: Int = 0

    var minutes: Int { Int(seconds / 60) }

    static let zero = DayTotal()
}

struct DailyGoal: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case minutes
        case sessions
    }

    var kind: Kind
    var target: Int

    static let `default` = DailyGoal(kind: .minutes, target: 120)

    static func defaultTarget(for kind: Kind) -> Int {
        kind == .minutes ? 120 : 4
    }

    func achieved(_ total: DayTotal) -> Int {
        kind == .minutes ? total.minutes : total.sessions
    }

    func progress(_ total: DayTotal) -> Double {
        target > 0 ? Double(achieved(total)) / Double(target) : 0
    }

    var unit: String { kind == .minutes ? "min" : "sessions" }
}
