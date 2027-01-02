import Foundation

struct TimerSettings: Equatable, Sendable {
    var focusMinutes: Int = 25
    var shortBreakMinutes: Int = 5
    var longBreakMinutes: Int = 15
    var longBreakInterval: Int = 4
    var autoStartBreaks: Bool = true
    var autoStartFocus: Bool = false

    func duration(of kind: SessionKind) -> TimeInterval {
        let minutes = switch kind {
        case .focus: focusMinutes
        case .shortBreak: shortBreakMinutes
        case .longBreak: longBreakMinutes
        }
        return TimeInterval(max(minutes, 1) * 60)
    }
}
