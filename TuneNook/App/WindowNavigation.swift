import Foundation
import Observation

enum MainScreen: String, CaseIterable, Identifiable {
    case focus
    case tasks

    var id: Self { self }

    var title: String {
        switch self {
        case .focus: "Focus"
        case .tasks: "Tasks"
        }
    }

    var symbol: String {
        switch self {
        case .focus: "timer"
        case .tasks: "checklist"
        }
    }
}

/// Where the main window is. Lives outside the window, so closing and reopening it keeps the place.
@MainActor
@Observable
final class WindowNavigation {
    static let progressOpenKey = "tasks.progressOpen"

    var screen: MainScreen = .focus
    var filter: TopicFilter = .all
    /// Whether the Progress section on Tasks is unfolded. Remembered between launches.
    var progressOpen: Bool {
        didSet { defaults.set(progressOpen, forKey: Self.progressOpenKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.progressOpen = defaults.bool(forKey: Self.progressOpenKey)
    }

    /// Asks the Tasks screen to scroll to Progress, which sits below the tasks. It clears this.
    var scrollsToProgress = false

    func showProgress() {
        scrollsToProgress = true
        progressOpen = true
        screen = .tasks
    }
}
