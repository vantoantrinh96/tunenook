import Foundation

/// One setting or goal that has a different value here and on the other Macs, as the dialog of the first sync
/// shows it: whose settings and goals to keep when a Mac joins a folder that other Macs already use. Topics,
/// tasks and sessions always combine, so they are never part of it.
struct SettingDifference: Equatable, Sendable {
    var label: String
    var here: String
    var there: String
}

extension SettingDifference {
    init(_ difference: SyncDifference) {
        switch difference {
        case .setting(let key, let here, let there):
            self.init(
                label: FirstSync.label(for: key), here: FirstSync.describe(here, key: key),
                there: FirstSync.describe(there, key: key))
        case .goal(let day, let here, let there):
            self.init(
                label: "Daily goal from \(day.formatted(date: .abbreviated, time: .omitted))",
                here: FirstSync.describe(here), there: FirstSync.describe(there))
        }
    }
}

/// The names of the settings and their values.
private enum FirstSync {
    private static let labels: [String: String] = [
        "timer.focusMinutes": "Focus length",
        "timer.shortBreakMinutes": "Short break",
        "timer.longBreakMinutes": "Long break",
        "timer.longBreakInterval": "Long break every",
        "timer.autoStartBreaks": "Start breaks automatically",
        "timer.autoStartFocus": "Start focus automatically",
        "away.pauseOnLock": "Pause when the Mac locks",
        "away.idleMinutes": "Pause when idle",
        "music.breakAction": "Music on breaks",
        "music.breakStationID": "Break station",
        "radio.selectedStationID": "Radio station",
        "celebrations.level": "Celebrations",
        "goals.dayStartHour": "New day starts at",
        "rewards.menuBarIcon": "Menu bar icon",
    ]

    static func label(for key: String) -> String { labels[key] ?? key }

    static func describe(_ value: SyncValue, key: String) -> String {
        switch (key, value) {
        case ("timer.focusMinutes", .int(let n)), ("timer.shortBreakMinutes", .int(let n)),
             ("timer.longBreakMinutes", .int(let n)):
            return "\(n) min"
        case ("timer.longBreakInterval", .int(let n)):
            return n == 1 ? "1 session" : "\(n) sessions"
        case ("away.idleMinutes", .int(let n)):
            return n == 0 ? "Off" : "After \(n) min"
        case ("music.breakAction", .string(let raw)):
            return MusicRules.BreakAction(rawValue: raw)?.title ?? raw
        case ("music.breakStationID", .string(let id)), ("radio.selectedStationID", .string(let id)):
            return RadioStation.bundled().first { $0.id == id }?.name ?? id
        case ("celebrations.level", .string(let raw)):
            return CelebrationLevel(rawValue: raw)?.title ?? raw
        case ("goals.dayStartHour", .int(let hour)):
            return hour == 0 ? "Midnight" : String(format: "%d:00", hour)
        case ("rewards.menuBarIcon", .string(let id)):
            return MenuBarIcon.with(id: id)?.name ?? id
        default:
            switch value {
            case .int(let n): return "\(n)"
            case .bool(let b): return b ? "On" : "Off"
            case .string(let s): return s
            case .null: return "None"
            }
        }
    }

    static func describe(_ goal: SyncDifference.Goal) -> String {
        guard let kind = DailyGoal.Kind(rawValue: goal.kind) else { return "\(goal.target)" }
        return "\(goal.target) \(DailyGoal(kind: kind, target: goal.target).unit)"
    }
}
