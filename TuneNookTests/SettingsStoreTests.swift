import Foundation
import SwiftUI
import Testing
@testable import TuneNook

@MainActor
struct SettingsStoreTests {
    let clock = FakeClock()
    let temporary: TemporaryStore
    let settings: SettingsStore
    var store: CoreStore { temporary.store }

    init() throws {
        let clock = clock
        temporary = try TemporaryStore(now: clock.now)
        settings = SettingsStore(store: temporary.store, clock: { clock.now })
    }

    @Test func settingsBindingWritesThroughAndNotifies() async throws {
        let other = SettingsStore(store: store)
        let minutes = settings.binding(.focusMinutes)
        #expect(minutes.wrappedValue == 25)
        minutes.wrappedValue = 30
        #expect(minutes.wrappedValue == 30)
        #expect(settings.focusMinutes == 30)
        #expect(try store.settings().focusMinutes == 30)
        #expect(await eventually { other.focusMinutes == 30 })
    }

    @Test func aRefusedSettingStaysAsItWas() {
        #expect { try settings.set(.focusMinutes, to: 1000) } throws: {
            if case CoreStoreError.invalid = $0 { true } else { false }
        }
        settings.binding(.focusMinutes).wrappedValue = 1000
        #expect(settings.focusMinutes == 25)
        #expect(throws: CoreStoreError.self) { try settings.selectIcon(#require(MenuBarIcon.with(id: "crown"))) }
        #expect(settings.menuBarIcon == "note")
    }

    @Test func theDefaultsAreTheAppsOwn() throws {
        let stored = try store.settings()
        let timer = TimerSettings()
        #expect(stored.focusMinutes == timer.focusMinutes)
        #expect(stored.shortBreakMinutes == timer.shortBreakMinutes)
        #expect(stored.longBreakMinutes == timer.longBreakMinutes)
        #expect(stored.longBreakInterval == timer.longBreakInterval)
        #expect(stored.autoStartBreaks == timer.autoStartBreaks)
        #expect(stored.autoStartFocus == timer.autoStartFocus)
        #expect(stored.pauseOnLock == AwayPolicy().pauseOnLock)
        #expect(stored.idleMinutes == AwayPolicy().idleMinutes)
        #expect(stored.breakAction == MusicRules().breakAction)
        #expect(stored.breakStationID == MusicRules().breakStationID)
        #expect(stored.selectedStationID == nil)
        #expect(stored.celebrationLevel == .milestones)
        #expect(stored.dayStartHour == 0)
        #expect(stored.menuBarIcon == MenuBarIcon.classic.id)
        #expect(try store.goal() == .default)
        #expect(settings.rewardState == RewardState())
    }

    @Test func everySettingReachesItsOwnKey() throws {
        try settings.set(.shortBreakMinutes, to: 6)
        try settings.set(.longBreakMinutes, to: 20)
        try settings.set(.longBreakInterval, to: 3)
        try settings.set(.autoStartBreaks, to: false)
        try settings.set(.autoStartFocus, to: true)
        try settings.set(.pauseOnLock, to: false)
        try settings.set(.idleMinutes, to: 10)
        try settings.set(.breakAction, to: .switchStation)
        try settings.set(.breakStationID, to: "drone")
        try settings.set(.selectedStationID, to: "groove")
        try settings.set(.celebrationLevel, to: .everySession)
        try settings.set(.dayStartHour, to: 4)
        let expected = SyncedSettings(
            focusMinutes: 25, shortBreakMinutes: 6, longBreakMinutes: 20, longBreakInterval: 3,
            autoStartBreaks: false, autoStartFocus: true, pauseOnLock: false, idleMinutes: 10,
            breakAction: .switchStation, breakStationID: "drone", selectedStationID: "groove",
            celebrationLevel: .everySession, dayStartHour: 4, menuBarIcon: "note")
        #expect(try store.settings() == expected)
        settings.refresh()
        #expect(settings.breakStationID == "drone")
        try settings.set(.breakStationID, to: nil)
        #expect(try store.settings().breakStationID == nil)
    }

    @Test func theGoalAndAnEarnedIconFollowTheStore() async throws {
        try settings.setGoal(DailyGoal(kind: .sessions, target: 1))
        #expect(settings.goal == DailyGoal(kind: .sessions, target: 1))
        _ = try store.timerStart(now: clock.now)
        clock.advance(minutes: 25)
        _ = try store.timerTick(now: clock.now)
        #expect(await eventually { settings.rewardState.achievements.totalSessions == 1 })
        let icon = try #require(MenuBarIcon.all.first { $0.id != "note" && settings.rewardState.isUnlocked($0) })
        try settings.selectIcon(icon)
        #expect(settings.menuBarIcon == icon.id)
        #expect(settings.rewardState.selectedIcon == icon)
    }

    /// The value is the same, but a control that has moved on must read it again.
    @Test func aRefusedChangeIsReadAgain() {
        let minutes = settings.binding(.focusMinutes)
        var isTold = false
        withObservationTracking {
            _ = minutes.wrappedValue
        } onChange: {
            MainActor.assumeIsolated { isTold = true }
        }
        minutes.wrappedValue = 1000
        #expect(isTold)
        #expect(minutes.wrappedValue == 25)
    }

    @Test func aChangeDuringTheFirstReadIsNotMissed() async throws {
        let (once, now) = (FirstCall(), clock.now)
        let temporary = try TemporaryStore(now: now, hooks: CoreStore.Hooks(didRead: { store, what throws(CoreStoreError) in
            guard what == "rewards" else { return }
            try once { () throws(CoreStoreError) in
                try store.setSetting(.focusMinutes, to: .int(30), now: now)
            }
        }))
        let settings = SettingsStore(store: temporary.store, clock: { now })
        #expect(settings.focusMinutes == 25)
        #expect(await eventually { settings.focusMinutes == 30 })
    }
    // MARK: The parts of the app

    private func makeRadio() -> RadioPlayer {
        let stations = ["a", "b"].map {
            RadioStation(id: $0, name: $0, subtitle: "", symbol: "", url: URL(string: "http://127.0.0.1:9/none")!, source: "")
        }
        return RadioPlayer(
            stations: stations, selectedID: settings.selectedStationID,
            onSelect: { [settings] in settings.saveStation($0) })
    }

    @Test func noStationMeansTheFallbackAndIsNotWrittenBack() throws {
        let radio = makeRadio()
        #expect(radio.selectedStationID == "a")
        radio.play()
        radio.stop()
        #expect(try store.settings().selectedStationID == nil)

        radio.selectStation(offset: 1)
        #expect(try store.settings().selectedStationID == "b")
        #expect(makeRadio().selectedStationID == "b")

        // One this version doesn't have stays as it is too.
        try settings.set(.selectedStationID, to: "gone")
        #expect(makeRadio().selectedStationID == "a")
        #expect(try store.settings().selectedStationID == "gone")

        // The same for breaks: the rules get no station, and the director takes the first other one.
        #expect(settings.musicRules == MusicRules())
        #expect(try store.settings().breakStationID == nil)
    }

    @Test func aRefusedSettingLeavesTheControlUnchanged() throws {
        /// Whether the control is told to read its value again after a change.
        func isTold<Value: Equatable>(_ control: Binding<Value>, by value: Value) -> Bool {
            var isTold = false
            withObservationTracking { _ = control.wrappedValue } onChange: { MainActor.assumeIsolated { isTold = true } }
            control.wrappedValue = value
            return isTold
        }
        #expect(isTold(settings.binding(.longBreakInterval), by: 99))
        #expect(settings.longBreakInterval == 4)
        #expect(isTold(settings.binding(.idleMinutes), by: -1))
        #expect(settings.idleMinutes == 0)
        #expect(isTold(settings.binding(.dayStartHour), by: 30))
        #expect(settings.dayStartHour == 0)
        #expect(settings.timer == TimerSettings())
        #expect(settings.awayPolicy == AwayPolicy())
    }

    @Test func aRefusedChangeIsShown() {
        #expect(settings.failure == nil)
        settings.binding(.longBreakInterval).wrappedValue = 99
        #expect(settings.failure == CommandFailure("Couldn't save the setting", message: "This value can't be used."))
    }

    @Test func theControlsOfTheGoalSaveIt() throws {
        settings.goalBinding.wrappedValue = DailyGoal(kind: .sessions, target: 4)
        settings.goalBinding.target.wrappedValue = 5
        #expect(try store.goal() == DailyGoal(kind: .sessions, target: 5))
        #expect(settings.goalBinding.wrappedValue == settings.goal)
    }

    @Test func aStationThatIsRefusedIsNotSelected() throws {
        let radio = makeRadio()
        radio.selectStation(offset: 1)
        #expect(radio.selectedStationID == "b")
        let gone = RadioPlayer(
            stations: radio.stations, selectedID: settings.selectedStationID, onSelect: { _ in false })
        gone.selectedStationID = "a"
        #expect(gone.selectedStationID == "b")
        // Nor does it play, instead of the one that was asked for.
        gone.pick("a")
        #expect(gone.selectedStationID == "b" && !gone.isOn)
        #expect(!settings.saveStation(""))
        #expect(try store.settings().selectedStationID == "b")
    }

    /// Picked in the main window, so the picker must not jump back without a word.
    @Test func aStationThatCannotBeSavedIsShown() throws {
        let radio = makeRadio()
        let other = try OtherConnection(to: temporary.url)
        try other.lock()
        radio.selectStation(offset: 1)
        #expect(radio.selectedStationID == "a")
        #expect(settings.failure == CommandFailure(
            "Couldn't save the station", message: "TuneNook's data is in use. Try again in a moment."))
        try other.unlock()
        settings.failure = nil
        radio.selectStation(offset: 1)
        #expect(radio.selectedStationID == "b" && settings.failure == nil)

        // The store has this one, as after a sync pass, so there is nothing to save.
        try other.lock()
        #expect(settings.saveStation("b"))
        #expect(settings.failure == nil)
        try other.unlock()
    }

    @Test func anEmptyStationIsRefused() throws {
        for setting in [SettingsStore.Setting<String?>.breakStationID, .selectedStationID] {
            #expect { try settings.set(setting, to: "") } throws: {
                if case CoreStoreError.invalid = $0 { true } else { false }
            }
        }
        #expect(settings.breakStationID == nil && settings.selectedStationID == nil)
    }
}
