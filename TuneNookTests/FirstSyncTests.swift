import Foundation
import Testing
@testable import TuneNook

/// What the first sync asks and what its answer does, for two stores that were never in one folder.
@MainActor
struct FirstSyncTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let here: TemporaryStore
    let there: TemporaryStore

    init() throws {
        here = try TemporaryStore(now: now, deviceID: "mac-A")
        there = try TemporaryStore(now: now, deviceID: "mac-B")
    }

    private func pass(_ store: CoreStore, _ files: [Data] = [], keepsThisMac: Bool? = nil) async throws -> SyncOutcome {
        try await store.syncPass(
            SyncInput(
                remoteFiles: files, keepsThisMac: keepsThisMac, radioIsStopped: true, deviceName: "Mac", appVersion: "1"),
            now: now)
    }

    private func file(_ outcome: SyncOutcome) throws -> Data {
        guard case .done(let file, _, _) = outcome else { throw SyncFolderError.needsFolder }
        return file
    }

    private func set(_ store: CoreStore, focus: Int, goal: DailyGoal) throws {
        try store.setSetting(.focusMinutes, to: .int(focus), now: now)
        try store.setGoal(goal, now: now)
    }

    @Test func noDifferencesWhenEqual() async throws {
        for mac in [here, there] { try set(mac.store, focus: 50, goal: DailyGoal(kind: .minutes, target: 90)) }
        let sent = try await file(pass(there.store))
        _ = try await file(pass(here.store, [sent]))
    }

    @Test func differencesListSettingsAndSameDayGoals() async throws {
        try set(here.store, focus: 50, goal: DailyGoal(kind: .minutes, target: 90))
        try here.store.setSetting(.autoStartFocus, to: .bool(true), now: now)
        try set(there.store, focus: 25, goal: DailyGoal(kind: .sessions, target: 6))
        let sent = try await file(pass(there.store))
        guard case .awaitingChoice(let differences, _) = try await pass(here.store, [sent]) else {
            Issue.record("the pass did not ask")
            return
        }
        let day = CoreLocale.utc.calendar.startOfDay(for: now).formatted(date: .abbreviated, time: .omitted)
        #expect(differences.map(SettingDifference.init) == [
            SettingDifference(label: "Focus length", here: "50 min", there: "25 min"),
            SettingDifference(label: "Start focus automatically", here: "On", there: "Off"),
            SettingDifference(label: "Daily goal from \(day)", here: "90 min", there: "6 sessions"),
        ])
    }

    /// From a newer version, perhaps.
    @Test func whatThisVersionDoesNotKnowIsShownAsItIs() {
        #expect(SettingDifference(.setting(key: "future.key", here: .null, there: .string("x")))
            == SettingDifference(label: "future.key", here: "None", there: "x"))
        let goal = SettingDifference(.goal(
            day: now, here: .init(kind: "pages", target: 10), there: .init(kind: "minutes", target: 60)))
        #expect(goal.here == "10")
        #expect(goal.there == "60 min")
    }

    private func chosen(keepsThisMac: Bool) async throws -> DeviceSnapshot {
        try set(here.store, focus: 50, goal: DailyGoal(kind: .minutes, target: 90))
        try set(there.store, focus: 25, goal: DailyGoal(kind: .sessions, target: 6))
        let sent = try await file(pass(there.store))
        return try await DeviceSnapshot.decode(file(pass(here.store, [sent], keepsThisMac: keepsThisMac)))
    }

    @Test func chooseThisMacStampsLocalValues() async throws {
        let chosen = try await chosen(keepsThisMac: true)
        #expect(chosen.settings["timer.focusMinutes"]?.value == .int(50))
        #expect(chosen.settings["timer.focusMinutes"]?.meta == SyncMeta(modifiedAt: now, modifiedBy: "mac-A", deleted: false))
        #expect(chosen.goals.first?.target == 90)
        #expect(chosen.goals.first?.meta.modifiedAt == now)
        // Settings that did not differ keep their meta.
        #expect(chosen.settings["timer.shortBreakMinutes"]?.meta.modifiedAt == .distantPast)
        #expect(try here.store.settings().focusMinutes == 50)
    }

    @Test func chooseOtherMacTakesRemoteValues() async throws {
        let chosen = try await chosen(keepsThisMac: false)
        #expect(chosen.deviceID == "mac-A")
        #expect(chosen.settings["timer.focusMinutes"]?.value == .int(25))
        #expect(chosen.settings["timer.focusMinutes"]?.meta.modifiedBy == "mac-A")
        #expect(chosen.goals.first?.kind == "sessions")
        #expect(chosen.goals.first?.target == 6)
        #expect(try here.store.settings().focusMinutes == 25)
    }
}
