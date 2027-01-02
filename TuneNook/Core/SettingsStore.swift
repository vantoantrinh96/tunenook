import Foundation
import Observation
import SwiftUI

/// The settings all Macs share, the daily goal and the rewards, kept up to date with the store.
///
/// A change goes to the store first and shows here only if the store took it. Settings of this Mac
/// alone stay in `UserDefaults`, which this neither reads nor writes.
@MainActor
@Observable
final class SettingsStore {
    private(set) var focusMinutes = 25
    private(set) var shortBreakMinutes = 5
    private(set) var longBreakMinutes = 15
    /// Focus sessions per long break.
    private(set) var longBreakInterval = 4
    private(set) var autoStartBreaks = true
    private(set) var autoStartFocus = false
    private(set) var pauseOnLock = true
    /// 0 turns idle detection off.
    private(set) var idleMinutes = 0
    private(set) var breakAction = MusicRules.BreakAction.lowerVolume
    /// Nil until the user picks one.
    private(set) var breakStationID: String?
    /// Nil until the user picks one.
    private(set) var selectedStationID: String?
    private(set) var celebrationLevel = CelebrationLevel.milestones
    private(set) var dayStartHour = 0
    /// The icon as chosen, on this Mac or another. `rewardState.selectedIcon` is the one to show.
    private(set) var menuBarIcon = MenuBarIcon.classic.id

    private(set) var goal = DailyGoal.default
    private(set) var rewardState = RewardState()

    /// The last change from a control that could not be saved, for the settings and the main window to show.
    var failure: CommandFailure?

    /// Goes up when the store refuses a change from a control, which has to show the old value again.
    private var refusals = 0

    @ObservationIgnored private let store: CoreStore
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var observations: [CoreStore.Observation] = []

    init(store: CoreStore, clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.clock = clock
        // Before the first read, so a change that comes during it is not missed.
        observations = [
            store.observe([.settings]) { [weak self] in self?.refreshSettings() },
            store.observe([.goals]) { [weak self] in self?.refreshGoal() },
            store.observe([.rewards, .sessions, .goals, .settings]) { [weak self] in self?.refreshRewards() },
        ]
        refresh()
    }

    /// Reads everything again. What can't be read stays as it is.
    func refresh() {
        refreshSettings()
        refreshGoal()
        refreshRewards()
    }

    // MARK: Changes

    /// One synced setting: where it is kept and where it shows. See the list below.
    struct Setting<Value: Equatable> {
        fileprivate let key: SettingKey
        fileprivate let property: ReferenceWritableKeyPath<SettingsStore, Value>
        fileprivate let encode: (Value) -> SyncValue
    }

    func set<Value>(_ setting: Setting<Value>, to value: Value) throws(CoreStoreError) {
        try store.setSetting(setting.key, to: setting.encode(value), now: clock())
        show(value, in: setting.property)
    }

    /// For a control in the settings. If the store refuses a change, whoever read the binding is told to
    /// read it again, so the control goes back to what it was, and `failure` tells why.
    func binding<Value>(_ setting: Setting<Value>) -> Binding<Value> {
        Binding(
            get: {
                _ = self.refusals
                return self[keyPath: setting.property]
            },
            set: { value in
                self.attempt("Couldn't save the setting") { try self.set(setting, to: value) }
            })
    }

    /// For the controls of the goal, which go back to the old one as with `binding` if it is refused.
    var goalBinding: Binding<DailyGoal> {
        Binding(
            get: {
                _ = self.refusals
                return self.goal
            },
            set: { goal in
                self.attempt("Couldn't save the daily goal") { try self.setGoal(goal) }
            })
    }

    /// Sets the goal from today on. Whether past days met theirs never changes.
    func setGoal(_ goal: DailyGoal) throws(CoreStoreError) {
        try store.setGoal(goal, now: clock())
        show(goal, in: \.goal)
    }

    /// `invalid` unless the icon is unlocked.
    func selectIcon(_ icon: MenuBarIcon) throws(CoreStoreError) {
        try store.selectIcon(icon.id, now: clock())
        show(icon.id, in: \.menuBarIcon)
        refreshRewards()
    }

    /// Saves the station picked for the radio. If that fails, `failure` says so.
    /// - Returns: whether the store has it.
    func saveStation(_ id: String) -> Bool {
        // One from another Mac is there already, and nobody here picked it, so a store in use is no failure.
        if (try? store.settings())?.selectedStationID == id { return true }
        return attempt("Couldn't save the station") { try set(.selectedStationID, to: id) }
    }

    /// Runs a change a control asks for. If it fails, `failure` says so and the control shows the old value.
    /// - Returns: whether it succeeded.
    @discardableResult
    func attempt(_ title: String, _ change: () throws -> Void) -> Bool {
        let failure = Binding(get: { self.failure }, set: { self.failure = $0 })
        let isDone = failure.attempt(title, change)
        if !isDone { refusals += 1 }
        return isDone
    }

    // MARK: Private

    private func refreshSettings() {
        let settings = store.read("settings") { store throws(CoreStoreError) in try store.settings() }
        guard let settings else { return }
        show(settings.focusMinutes, in: \.focusMinutes)
        show(settings.shortBreakMinutes, in: \.shortBreakMinutes)
        show(settings.longBreakMinutes, in: \.longBreakMinutes)
        show(settings.longBreakInterval, in: \.longBreakInterval)
        show(settings.autoStartBreaks, in: \.autoStartBreaks)
        show(settings.autoStartFocus, in: \.autoStartFocus)
        show(settings.pauseOnLock, in: \.pauseOnLock)
        show(settings.idleMinutes, in: \.idleMinutes)
        show(settings.breakAction, in: \.breakAction)
        show(settings.breakStationID, in: \.breakStationID)
        show(settings.selectedStationID, in: \.selectedStationID)
        show(settings.celebrationLevel, in: \.celebrationLevel)
        show(settings.dayStartHour, in: \.dayStartHour)
        show(settings.menuBarIcon, in: \.menuBarIcon)
    }

    private func refreshGoal() {
        let goal = store.read("the goal") { store throws(CoreStoreError) in try store.goal() }
        if let goal { show(goal, in: \.goal) }
    }

    private func refreshRewards() {
        let state = store.read("rewards") { store throws(CoreStoreError) in try store.rewardState() }
        if let state { show(state, in: \.rewardState) }
    }

    /// Assigns only what changed, so views don't update for nothing.
    private func show<Value: Equatable>(_ value: Value, in property: ReferenceWritableKeyPath<SettingsStore, Value>) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }
}

// The settings as the parts of the app use them together.
extension SettingsStore {
    var timer: TimerSettings {
        TimerSettings(
            focusMinutes: focusMinutes, shortBreakMinutes: shortBreakMinutes, longBreakMinutes: longBreakMinutes,
            // An import may bring any number, and this one is divided by.
            longBreakInterval: max(1, longBreakInterval),
            autoStartBreaks: autoStartBreaks, autoStartFocus: autoStartFocus)
    }

    var musicRules: MusicRules { MusicRules(breakAction: breakAction, breakStationID: breakStationID) }

    var awayPolicy: AwayPolicy { AwayPolicy(pauseOnLock: pauseOnLock, idleMinutes: idleMinutes) }
}

// The menu bar icon is not in the list: `selectIcon` changes it.

@MainActor
extension SettingsStore.Setting where Value == Int {
    static var focusMinutes: Self { Self(key: .focusMinutes, property: \.focusMinutes) { .int($0) } }
    static var shortBreakMinutes: Self { Self(key: .shortBreakMinutes, property: \.shortBreakMinutes) { .int($0) } }
    static var longBreakMinutes: Self { Self(key: .longBreakMinutes, property: \.longBreakMinutes) { .int($0) } }
    static var longBreakInterval: Self { Self(key: .longBreakInterval, property: \.longBreakInterval) { .int($0) } }
    static var idleMinutes: Self { Self(key: .idleMinutes, property: \.idleMinutes) { .int($0) } }
    static var dayStartHour: Self { Self(key: .dayStartHour, property: \.dayStartHour) { .int($0) } }
}

@MainActor
extension SettingsStore.Setting where Value == Bool {
    static var autoStartBreaks: Self { Self(key: .autoStartBreaks, property: \.autoStartBreaks) { .bool($0) } }
    static var autoStartFocus: Self { Self(key: .autoStartFocus, property: \.autoStartFocus) { .bool($0) } }
    static var pauseOnLock: Self { Self(key: .pauseOnLock, property: \.pauseOnLock) { .bool($0) } }
}

@MainActor
extension SettingsStore.Setting where Value == String? {
    static var breakStationID: Self {
        Self(key: .breakStationId, property: \.breakStationID) { $0.map { .string($0) } ?? .null }
    }
    static var selectedStationID: Self {
        Self(key: .selectedStationId, property: \.selectedStationID) { $0.map { .string($0) } ?? .null }
    }
}

@MainActor
extension SettingsStore.Setting where Value == MusicRules.BreakAction {
    static var breakAction: Self { Self(key: .breakAction, property: \.breakAction) { .string($0.rawValue) } }
}

@MainActor
extension SettingsStore.Setting where Value == CelebrationLevel {
    static var celebrationLevel: Self {
        Self(key: .celebrationLevel, property: \.celebrationLevel) { .string($0.rawValue) }
    }
}
