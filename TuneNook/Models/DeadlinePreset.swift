import Foundation

/// The only deadlines a task can have: today or tomorrow. Every date is the start of the target day.
enum DeadlinePreset: CaseIterable, Identifiable {
    case today, tomorrow

    var id: Self { self }

    var title: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        }
    }

    /// The deadline this pick means at `now`.
    func date(from now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .today:
            return today
        case .tomorrow:
            return calendar.date(byAdding: .day, value: 1, to: today) ?? today
        }
    }

    /// The pick whose day is the deadline's day at `now`, or nil (no deadline, past, or further out).
    static func matching(_ deadline: Date?, now: Date = .now, calendar: Calendar = .current) -> DeadlinePreset? {
        guard let deadline else { return nil }
        return allCases.first { calendar.isDate(deadline, inSameDayAs: $0.date(from: now, calendar: calendar)) }
    }
}
