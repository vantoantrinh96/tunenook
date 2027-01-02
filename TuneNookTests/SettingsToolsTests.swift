import Foundation
import os
import Testing
@testable import TuneNook

@MainActor
struct SettingsToolsTests {
    let fixture = ToolFixture(stations: [
        RadioStation(id: "a", name: "Alpha", subtitle: "", symbol: "music.note", url: URL(string: "https://example.com/a")!, source: "test"),
        RadioStation(id: "b", name: "Beta", subtitle: "", symbol: "music.note", url: URL(string: "https://example.com/b")!, source: "test"),
    ])
    var store: CoreStore { fixture.store }
    /// What the settings window shows.
    let settings: SettingsStore

    init() { settings = SettingsStore(store: fixture.store) }

    @discardableResult
    func call(_ name: String, _ json: String = "{}") throws -> [String: Any] { try fixture.call(name, json) }

    func expectToolError(_ message: String? = nil, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("expected ToolError")
        } catch let error as ToolError {
            if let message { #expect(error.message == message) }
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func defaultsAreReported() throws {
        let s = try call("get_settings")
        #expect(s["focus_minutes"] as? Int == 25)
        #expect(s["short_break_minutes"] as? Int == 5)
        #expect(s["long_break_minutes"] as? Int == 15)
        #expect(s["long_break_interval"] as? Int == 4)
        #expect(s["auto_start_breaks"] as? Bool == true)
        #expect(s["auto_start_focus"] as? Bool == false)
        let goal = try #require(s["daily_goal"] as? [String: Any])
        #expect(goal["kind"] as? String == "minutes")
        #expect(goal["target"] as? Int == 120)
        #expect(s["day_start_hour"] as? Int == 0)
        #expect(s["break_music"] as? String == "lowerVolume")
        #expect(s.keys.contains("break_station_id"))
        #expect(s["break_station_id"] is NSNull)
        #expect(s["celebrations"] as? String == "milestones")
        #expect(s["pause_on_lock"] as? Bool == true)
        #expect(s["idle_pause_minutes"] as? Int == 0)
        let allowed = try #require(s["allowed"] as? [String: Any])
        #expect(allowed["daily_goal_kind"] as? [String] == ["minutes", "sessions"])
        #expect(allowed["break_music"] as? [String] == ["keepPlaying", "lowerVolume", "stop", "switchStation"])
        #expect(allowed["celebrations"] as? [String] == ["off", "milestones", "everySession"])
        #expect(allowed["idle_pause_minutes"] as? [Int] == [0, 2, 5, 10, 15])
        let listed = try #require(allowed["stations"] as? [[String: String]])
        #expect(listed == [["id": "a", "name": "Alpha"], ["id": "b", "name": "Beta"]])
    }

    @Test func updateReachesTheSettingsWindow() async throws {
        let result = try call("update_settings", #"{"focus_minutes":50,"celebrations":"off","break_music":"stop","break_station_id":"b","pause_on_lock":false,"idle_pause_minutes":5,"auto_start_focus":true}"#)
        #expect(result["focus_minutes"] as? Int == 50)
        #expect(await eventually { settings.focusMinutes == 50 })
        #expect(settings.timer.autoStartFocus)
        #expect(settings.celebrationLevel == .off)
        #expect(settings.musicRules == MusicRules(breakAction: .stop, breakStationID: "b"))
        #expect(settings.awayPolicy == AwayPolicy(pauseOnLock: false, idleMinutes: 5))
    }

    @Test func rangeLimits() {
        for json in [
            #"{"focus_minutes":4}"#, #"{"focus_minutes":91}"#, #"{"long_break_interval":1}"#,
            #"{"idle_pause_minutes":3}"#, #"{"break_music":"loud"}"#, #"{"break_station_id":"nope"}"#,
            #"{"focus_minutes":"x"}"#, #"{"celebrations":"loud"}"#,
        ] {
            expectToolError { try call("update_settings", json) }
        }
    }

    /// Whichever it is, and wherever it stands among good ones.
    @Test(arguments: [
        #""short_break_minutes":99"#, #""daily_goal":{"kind":"minutes","target":20}"#, #""break_music":"loud""#,
        #""break_station_id":"nope""#, #""celebrations":"loud""#, #""idle_pause_minutes":3"#, #""pause_on_lock":1"#,
        #""day_start_hour":4"#,
    ])
    func oneBadFieldChangesNothing(bad: String) throws {
        let before = try (store.settings(), store.goal())
        let notices = store.changeCount(of: [.settings, .goals, .rewards])
        expectToolError {
            try call("update_settings", #"{"focus_minutes":50,"auto_start_focus":true,\#(bad),"long_break_minutes":30}"#)
        }
        #expect(try (store.settings(), store.goal()) == before)
        #expect(store.changeCount(of: [.settings, .goals, .rewards]) == notices)
    }

    /// Also where the tool finds nothing wrong but the store can't save all of it.
    @Test func aGoalThatCantBeSavedKeepsTheSettingsOut() throws {
        try OtherConnection(to: fixture.temporary.url).refuseWrites(to: "goals")
        let notices = store.changeCount(of: [.settings, .goals])
        expectToolError("Could not save: TuneNook couldn't read or save its data.") {
            try call("update_settings", #"{"focus_minutes":50,"daily_goal":{"kind":"sessions","target":6}}"#)
        }
        #expect(try store.settings().focusMinutes == 25)
        #expect(store.changeCount(of: [.settings, .goals]) == notices)
    }

    @Test func manySettingsAreOneChange() throws {
        let (settings, goals) = (store.changeCount(of: [.settings]), store.changeCount(of: [.goals]))
        try call("update_settings", #"{"focus_minutes":50,"short_break_minutes":9,"pause_on_lock":false,"daily_goal":{"kind":"sessions","target":6}}"#)
        #expect(store.changeCount(of: [.settings]) == settings + 1)
        #expect(store.changeCount(of: [.goals]) == goals + 1)
    }

    /// The store can't be read any more once the change is saved.
    @Test func aSavedChangeIsNotReportedAsFailed() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let other = OSAllocatedUnfairLock<OtherConnection?>(uncheckedState: nil)
        let temporary = try TemporaryStore(now: now, hooks: CoreStore.Hooks(didChange: {
            #expect(throws: Never.self) { try other.withLockUnchecked { $0 }?.refuseReads(of: "settings") }
        }))
        let connection = try OtherConnection(to: temporary.url)
        other.withLockUnchecked { $0 = connection }
        let tools = TuneNookTools(store: temporary.store, stations: [], now: { now })
        let arguments = #"{"focus_minutes":30,"daily_goal":{"kind":"sessions","target":3}}"#
        let answer = try tools.call("update_settings", arguments: Data(arguments.utf8))
        let json = try #require(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
        #expect(json["focus_minutes"] as? Int == 30)
        #expect((json["daily_goal"] as? [String: Any])?["target"] as? Int == 3)
        #expect(throws: CoreStoreError.self) { try temporary.store.settings() }
    }

    @Test func emptyArgumentsThrow() {
        expectToolError("Nothing to change.") { try call("update_settings") }
    }

    @Test func goalReachesTheSettingsWindow() async throws {
        try call("update_settings", #"{"daily_goal":{"kind":"sessions","target":6}}"#)
        #expect(await eventually { settings.goal == DailyGoal(kind: .sessions, target: 6) })
        expectToolError { try call("update_settings", #"{"daily_goal":{"kind":"sessions","target":17}}"#) }
        expectToolError { try call("update_settings", #"{"daily_goal":{"kind":"minutes","target":100}}"#) }
        expectToolError { try call("update_settings", #"{"daily_goal":{"kind":"minutes","target":615}}"#) }
        expectToolError { try call("update_settings", #"{"daily_goal":{"kind":"hours","target":2}}"#) }
        #expect(try store.goal() == DailyGoal(kind: .sessions, target: 6))
    }

    @Test func goalChangeDoesNotRewritePastDays() throws {
        let day: TimeInterval = 86_400
        let start = fixture.clock.now
        try call("update_settings", #"{"daily_goal":{"kind":"minutes","target":60},"focus_minutes":60}"#)
        _ = try store.timerStart(now: start)
        _ = try store.timerTick(now: start.addingTimeInterval(60 * 60))
        fixture.clock.now = start.addingTimeInterval(5 * day)
        try call("update_settings", #"{"daily_goal":{"kind":"sessions","target":8}}"#)
        let days = try #require(try call("get_progress")["days"] as? [[String: Any]])
        // The day with the session met its own goal, which the new one would not let it.
        #expect(days.map { $0["goal_met"] as? Bool } == [false, true, false, false, false, false, false])
        #expect(try store.goal() == DailyGoal(kind: .sessions, target: 8))
    }

    @Test func dayStartHourIsReadOnly() throws {
        expectToolError("day_start_hour can only be changed in TuneNook's Settings.") {
            try call("update_settings", #"{"day_start_hour":4,"focus_minutes":50}"#)
        }
        #expect(try store.settings().dayStartHour == 0)
        #expect(try store.settings().focusMinutes == 25)
    }

    @Test func clearBreakStationWithNull() throws {
        try call("update_settings", #"{"break_station_id":"a"}"#)
        #expect(try store.settings().breakStationID == "a")
        let result = try call("update_settings", #"{"break_station_id":null}"#)
        #expect(result["break_station_id"] is NSNull)
        #expect(try store.settings().breakStationID == nil)
    }
}
