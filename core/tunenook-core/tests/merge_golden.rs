//! The core's merge and first-sync choice against those of the Swift code, byte for byte.
//!
//! `golden/merge_cases.json` comes from the Swift implementation, `SyncMerge` and `FirstSync` in
//! `TuneNook/Sync`, at commit 179a81c, on macOS 27.3 (26C62) with Xcode 27.3 (27C47). A temporary
//! test in `TuneNookTests`, not part of the repository, drove it. Snapshots are kept as the text of
//! their files.
//!
//! - `merges`: 60 merges, 45 written for a rule each and 15 random. `inputs` are the snapshots in
//!   order, `identity` the one merged into, `merged` the result, and `resolved` what
//!   `SyncMerge.resolve` makes of it, written as a snapshot: its settings have the distant past as
//!   their stamp. `anyOrder` is whether every order of the inputs gives the same bytes, `again`
//!   whether merging the result again does, alone and with the inputs, and `oneByOne` whether
//!   merging the inputs one after the other does.
//! - `firstSyncs`: 22 pairs of snapshots, 16 of them written for a rule each, with the `settings` and
//!   `goals` that differ and the local snapshot after either choice.
//!
//! # Making them again
//!
//! Put the test below in `TuneNookTests`. It calls two private functions, so make them visible for as
//! long as it takes: `sed -i '' 's/private static func differing/static func differing/'
//! TuneNook/Sync/FirstSync.swift`. Run `xcodegen generate` and then only this test with `xcodebuild
//! test`. It writes the file to the path it prints, and also prints how often the three laws fail in
//! 2,000 random merges of each sort.
//!
//! ```swift
//! import Foundation
//! import Testing
//! @testable import TuneNook
//!
//! struct MergeGolden {
//!     static let now0 = 1_800_000_000_000
//!     static let day = 86_400_000
//!
//!     struct Random {
//!         var state: UInt64
//!         mutating func next() -> UInt64 {
//!             state &+= 0x9E37_79B9_7F4A_7C15
//!             var z = state
//!             z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
//!             z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
//!             return z ^ (z >> 31)
//!         }
//!         mutating func below(_ end: Int) -> Int { Int(next() % UInt64(end)) }
//!         mutating func percent(_ chance: Int) -> Bool { below(100) < chance }
//!         mutating func pick<T>(_ choices: [T]) -> T { choices[below(choices.count)] }
//!     }
//!
//!     // MARK: - Records. `ms` counts from `now0`, and IDs are made of the kind and a number.
//!
//!     func date(_ ms: Int) -> Date { Date(timeIntervalSince1970: Double(Self.now0 + ms) / 1000) }
//!     func id(_ kind: Int, _ n: Int) -> UUID {
//!         UUID(uuidString: String(format: "%08d-0000-4000-8000-%012d", kind, n))!
//!     }
//!     func meta(_ ms: Int, _ by: String = "MAC-A", gone: Bool = false) -> SyncMeta {
//!         SyncMeta(modifiedAt: date(ms), modifiedBy: by, deleted: gone)
//!     }
//!     func past(_ by: String) -> SyncMeta { SyncMeta(modifiedAt: .distantPast, modifiedBy: by, deleted: false) }
//!     func topic(_ n: Int, _ meta: SyncMeta, _ name: String = "Topic", into: Int? = nil) -> SyncTopic {
//!         SyncTopic(id: id(1, n), meta: meta, name: name, colorHex: "#4D8FD6", createdAt: date(-1_000_000),
//!                   mergedInto: into.map { id(1, $0) })
//!     }
//!     func task(_ n: Int, _ meta: SyncMeta, _ title: String = "Task", in topic: Int?) -> SyncTask {
//!         SyncTask(id: id(2, n), meta: meta, title: title, estimatedSessions: 2, isDone: false,
//!                  createdAt: date(-900_000), completedAt: nil, deadline: nil, topicID: topic.map { id(1, $0) })
//!     }
//!     func session(_ n: Int, _ meta: SyncMeta, _ seconds: Double = 1500, of task: Int?) -> SyncSession {
//!         SyncSession(id: id(3, n), meta: meta, kind: "focus", startedAt: date(-800_000), endedAt: date(-700_000),
//!                     activeSeconds: seconds, completed: true, taskID: task.map { id(2, $0) })
//!     }
//!     func goal(_ ms: Int, _ meta: SyncMeta, _ kind: String = "minutes", _ target: Int = 60) -> SyncGoal {
//!         SyncGoal(day: date(ms), meta: meta, kind: kind, target: target)
//!     }
//!     func setting(_ value: SyncValue, _ meta: SyncMeta) -> SyncSetting { SyncSetting(value: value, meta: meta) }
//!     func snap(_ device: String, _ topics: [SyncTopic] = [], _ tasks: [SyncTask] = [], _ sessions: [SyncSession] = [],
//!               settings: [String: SyncSetting] = [:], goals: [SyncGoal] = [], icons: [String] = [],
//!               format: Int = 1) -> DeviceSnapshot {
//!         DeviceSnapshot(formatVersion: format, deviceID: device, deviceName: "Mac \(device)", appVersion: "0.9",
//!                        exportedAt: date(-5_000), topics: topics, tasks: tasks, sessions: sessions,
//!                        settings: settings, goals: goals, unlockedIcons: icons)
//!     }
//!     /// One record of each kind with the same stamp, and `v` as its content.
//!     func all(_ device: String, _ meta: SyncMeta, _ v: Int) -> DeviceSnapshot {
//!         snap(device, [topic(1, meta, "Topic \(v)")], [task(1, meta, "Task \(v)", in: 1)],
//!              [session(1, meta, Double(v), of: 1)], settings: ["timer.focusMinutes": setting(.int(v), meta)],
//!              goals: [goal(-5 * Self.day, meta, "minutes", v)])
//!     }
//!     /// A tombstone of each kind for each of the times.
//!     func tombstones(_ times: [Int]) -> DeviceSnapshot {
//!         var s = snap("MAC-A")
//!         for (n, ms) in times.enumerated() {
//!             let m = meta(ms, gone: true)
//!             s.topics.append(topic(n, m))
//!             s.tasks.append(task(n, m, in: n))
//!             s.sessions.append(session(n, m, of: n))
//!             s.goals.append(goal(-n * Self.day, m))
//!             s.settings["key \(n)"] = setting(.int(n), m)
//!         }
//!         return s
//!     }
//!     /// Topic 0 is live, each other one up to `hops` is merged into the one before; tasks are in the last.
//!     func chain(_ hops: Int) -> DeviceSnapshot {
//!         snap("MAC-A", (0...hops).map { topic($0, meta(-$0, gone: $0 > 0), into: $0 > 0 ? $0 - 1 : nil) },
//!              [task(1, meta(0), in: hops)], [session(1, meta(0), of: 1)])
//!     }
//!
//!     /// 2 to 4 snapshots of the same few records, each of which has 3 versions. With `one`, no two
//!     /// versions of a record have the same stamp, as if every change had its own time and device.
//!     func random(_ r: inout Random, one: Bool) -> [DeviceSnapshot] {
//!         let day = Self.day
//!         func stamp(_ version: Int) -> SyncMeta {
//!             let ago = r.pick([0, 1, 1000, day, 30 * day, 89 * day, 90 * day, 90 * day + 1, 91 * day, 200 * day])
//!             let devices = ["MAC-A", "MAC-B", "mac-a", ""]
//!             return meta(-ago, one ? devices[version] : r.pick(devices), gone: r.percent(35))
//!         }
//!         func versions<T>(_ count: Int, _ make: (Int, SyncMeta) -> T) -> [[T]] {
//!             (0..<count).map { n in (0..<3).map { make(n, stamp($0)) } }
//!         }
//!         let topics = versions(5) { n, m in
//!             let into = m.deleted && r.percent(60) ? r.below(6) : nil
//!             return topic(n, m, "Topic \(r.below(100))", into: into)
//!         }
//!         let tasks = versions(6) { n, m in
//!             task(n, m, "Task \(r.below(100))", in: r.percent(90) ? r.below(6) : nil)
//!         }
//!         let sessions = versions(6) { n, m in
//!             session(n, m, Double(r.below(3_000_000)) / 1000, of: r.percent(80) ? r.below(7) : nil)
//!         }
//!         let goals = versions(3) { n, m in goal(-n * day, m, r.pick(["minutes", "sessions"]), r.below(200)) }
//!         let keys = ["timer.focusMinutes", "music.breakStationID", "away.pauseOnLock", "future.key"]
//!         let settings = versions(4) { _, m in
//!             setting(r.pick([.int(r.below(60)), .bool(r.percent(50)), .string("s\(r.below(9))"), .null]), m)
//!         }
//!         return (0..<(2 + r.below(3))).map { n in
//!             func some<T>(_ records: [[T]]) -> [T] { records.compactMap { r.percent(75) ? r.pick($0) : nil } }
//!             var s = snap(["MAC-A", "MAC-B", "MAC-C", "MAC-D"][n], some(topics), some(tasks), some(sessions),
//!                          goals: some(goals), icons: ["note", "timer", "flame", "bolt"].filter { _ in r.percent(50) })
//!             for (key, choices) in zip(keys, settings) where r.percent(75) { s.settings[key] = r.pick(choices) }
//!             return s
//!         }
//!     }
//!
//!     // MARK: - Cases
//!
//!     func mergeCases() -> [(String, [DeviceSnapshot], Int, DeviceSnapshot?)] {
//!         let day = Self.day
//!         var cases: [(String, [DeviceSnapshot], Int, DeviceSnapshot?)] = []
//!         func add(_ name: String, _ snapshots: [DeviceSnapshot], now: Int = 0, into: DeviceSnapshot? = nil) {
//!             cases.append((name, snapshots, now, into))
//!         }
//!         let edges = [-89 * day, -90 * day + 1, -90 * day, -90 * day - 1, -91 * day]
//!         let composed = "\u{E9}", decomposed = "e\u{301}"
//!
//!         add("no snapshots", [])
//!         add("one snapshot", [snap("MAC-B", [topic(1, meta(-9)), topic(2, meta(-8, gone: true))],
//!                                   [task(1, meta(-7), in: 1)], [session(1, meta(-6), of: 1)],
//!                                   settings: ["timer.focusMinutes": setting(.int(30), meta(-5))],
//!                                   goals: [goal(0, meta(-4))], icons: ["timer", "note"])])
//!         add("the identity's own records are left out", [snap("MAC-A", [topic(1, meta(0))], format: 7)],
//!             into: snap("MAC-A", [topic(2, meta(0))], [task(2, meta(0), in: 2)], [session(2, meta(0), of: 2)],
//!                        settings: ["a": setting(.int(1), meta(0))], goals: [goal(0, meta(0))], icons: ["bolt"], format: 7))
//!         add("a newer edit", [all("MAC-A", meta(-20), 1), all("MAC-B", meta(-10, "MAC-B"), 2)])
//!         add("newer by a millisecond", [all("MAC-A", meta(-1), 1), all("MAC-B", meta(-2, "MAC-B"), 2)])
//!         add("a newer delete", [all("MAC-A", meta(-20), 1), all("MAC-B", meta(-10, "MAC-B", gone: true), 2)])
//!         add("a newer edit of what was deleted",
//!             [all("MAC-A", meta(-20, gone: true), 1), all("MAC-B", meta(-10, "MAC-B"), 2)])
//!         add("a topic deleted here and edited later there",
//!             [snap("MAC-A", [topic(1, meta(-20, gone: true), into: 2), topic(2, meta(-90))], [task(1, meta(-30), in: 1)],
//!                   [session(1, meta(-30), of: 1)]),
//!              snap("MAC-B", [topic(1, meta(-10, "MAC-B"), "Renamed")], [task(1, meta(-30), in: 1)])])
//!         add("a task edited after its topic was deleted",
//!             [snap("MAC-A", [topic(1, meta(-20, gone: true))], [task(1, meta(-20, gone: true), in: 1)]),
//!              snap("MAC-B", [topic(1, meta(-50))], [task(1, meta(-10, "MAC-B"), in: 1)], [session(1, meta(-5), of: 1)])])
//!         add("same time, the larger device wins", [all("MAC-B", meta(-10, "MAC-B"), 1), all("MAC-A", meta(-10), 2)])
//!         add("same time, devices differ in case", [all("MAC-B", meta(-10, "MAC-B"), 1), all("mac-a", meta(-10, "mac-a"), 2)])
//!         add("same time, one device's ID begins the other's", [all("MAC", meta(-10, "MAC"), 1), all("MAC-A", meta(-10), 2)])
//!         add("same time, device IDs equal to Swift",
//!             [all("1", meta(-10, decomposed), 1), all("2", meta(-10, composed), 2)])
//!         add("same time, an accented device ID", [all("1", meta(-10, "z"), 1), all("2", meta(-10, decomposed), 2)])
//!         add("same time, one without a device", [all("1", meta(-10, ""), 1), all("2", meta(-10), 2)])
//!         add("same time, both without a device", [all("1", meta(-10, ""), 1), all("2", meta(-10, ""), 2)])
//!         add("same time and device, other content", [all("1", meta(-10), 1), all("2", meta(-10), 2), all("3", meta(-10), 3)])
//!         add("same time and device, live then deleted", [all("1", meta(-10), 1), all("2", meta(-10, gone: true), 2)])
//!         add("same time and device, deleted then live", [all("1", meta(-10, gone: true), 1), all("2", meta(-10), 2)])
//!         add("same time, deleted by the smaller device",
//!             [all("MAC-A", meta(-10, gone: true), 1), all("MAC-B", meta(-10, "MAC-B"), 2)])
//!         add("same time, deleted by the larger device",
//!             [all("MAC-A", meta(-10), 1), all("MAC-B", meta(-10, "MAC-B", gone: true), 2)])
//!         add("tombstones of 89, 90 and 91 days", [tombstones(edges)])
//!         add("tombstones of 90 days at 123 ms", [tombstones(edges.map { $0 + 123 })], now: 123)
//!         // From 2^31 s on, a `Date` holds the fraction of a second less exactly than 90 days before.
//!         for ms in [3, 4] {
//!             let now = 2_150_000_000_000 - Self.now0 + ms
//!             add("tombstones of 90 days in 2038 at \(ms) ms", [tombstones(edges.map { $0 + now })], now: now)
//!         }
//!         add("expired tombstones against other edits",
//!             [snap("MAC-A", [topic(1, meta(-91 * day, gone: true)), topic(2, meta(-91 * day, gone: true))]),
//!              snap("MAC-B", [topic(1, meta(-92 * day, "MAC-B"), "older"), topic(2, meta(-90 * day, "MAC-B"), "newer")])])
//!         add("old records and stamps to come",
//!             [snap("MAC-A", [topic(1, meta(-4000 * day)), topic(2, meta(4000 * day, gone: true))]),
//!              snap("MAC-B", [topic(1, meta(-5000 * day)), topic(2, meta(0, "MAC-B"))])])
//!         add("one ID twice in a snapshot",
//!             [snap("MAC-A", [topic(1, meta(-10), "first"), topic(1, meta(-10), "second"), topic(2, meta(-10), "older"),
//!                             topic(2, meta(-5), "newer")],
//!                   goals: [goal(0, meta(-10), "minutes", 1), goal(0, meta(-10), "minutes", 2)]),
//!              snap("MAC-B", [topic(1, meta(-20), "other")])])
//!         var mixed = (topic(7, meta(-10)), task(7, meta(-9), in: 7), session(7, meta(-8, gone: true), of: 7))
//!         (mixed.0.id, mixed.1.id, mixed.2.id) = (id(9, 9), id(9, 9), id(9, 9))
//!         (mixed.1.topicID, mixed.2.taskID) = (id(9, 9), id(9, 9))
//!         add("one ID as a topic, a task and a session",
//!             [snap("MAC-A", [mixed.0]), snap("MAC-B", [], [mixed.1]), snap("MAC-C", [], [], [mixed.2])])
//!         add("the distant past on both sides", [all("MAC-A", past("MAC-A"), 1), all("MAC-B", past("MAC-B"), 2)])
//!         add("the distant past against an old tombstone",
//!             [all("MAC-A", past("MAC-A"), 1), all("MAC-B", meta(-89 * day, "MAC-B", gone: true), 2)])
//!         add("settings by key",
//!             [snap("MAC-A", settings: ["timer.focusMinutes": setting(.int(30), meta(-5)), "a.b": setting(.bool(true), meta(-9)),
//!                                       "music.breakStationID": setting(.string("x"), meta(-9))]),
//!              snap("MAC-B", settings: ["timer.focusMinutes": setting(.int(20), meta(-6)), "a.b": setting(.string("1"), meta(-8)),
//!                                       "music.breakStationID": setting(.null, meta(-8))])])
//!         add("settings keys on one side",
//!             [snap("MAC-A", settings: ["timer.focusMinutes": setting(.int(30), meta(-5)), "": setting(.null, meta(-5))]),
//!              snap("MAC-B", settings: ["future.key": setting(.string("x/y"), meta(-6)),
//!                                       "future.gone": setting(.int(1), meta(-6, gone: true))])])
//!         add("settings keys equal to Swift",
//!             [snap("MAC-A", settings: ["caf\(decomposed)": setting(.int(1), meta(-9)), "\(composed)2": setting(.int(1), meta(-5))]),
//!              snap("MAC-B", settings: ["caf\(composed)": setting(.int(2), meta(-5)), "\(decomposed)2": setting(.int(2), meta(-9))])])
//!         add("goals by day",
//!             [snap("MAC-A", goals: [goal(0, meta(-9), "minutes", 1), goal(-day, meta(-9), "minutes", 2),
//!                                    goal(-2 * day, meta(-9), "minutes", 3)]),
//!              snap("MAC-B", goals: [goal(0, meta(-5), "sessions", 4), goal(-day + 1, meta(-5), "minutes", 5),
//!                                    goal(-2 * day, meta(-5, gone: true), "minutes", 6)])])
//!         add("icons overlap", [snap("MAC-A", icons: ["timer", "note", "note"]), snap("MAC-B", icons: ["Note", "flame", "note"])])
//!         add("icons equal to Swift",
//!             [snap("MAC-A", icons: [decomposed, "z"]), snap("MAC-B", icons: [composed, "e", "f"])])
//!         for hops in [1, 16, 17] { add("a chain of \(hops) merges", [chain(hops)]) }
//!         add("merges in a circle",
//!             [snap("MAC-A", [topic(1, meta(-5, gone: true), into: 2), topic(3, meta(-5, gone: true), into: 3)],
//!                   [task(1, meta(-9), in: 1), task(3, meta(-9), in: 3)], [session(1, meta(-9), of: 1)]),
//!              snap("MAC-B", [topic(2, meta(-5, gone: true), into: 1), topic(4, meta(-5, gone: true), into: 1)],
//!                   [task(2, meta(-9), in: 2), task(4, meta(-9), in: 4)])])
//!         add("merges that lead nowhere, and a live topic with one",
//!             [snap("MAC-A", [topic(1, meta(-5, gone: true), into: 99), topic(2, meta(-5, gone: true), into: 3),
//!                             topic(3, meta(-5, gone: true)), topic(4, meta(-5, gone: true), into: 5),
//!                             topic(5, meta(-91 * day, gone: true), into: 6), topic(6, meta(-5), into: 3)],
//!                   (1...7).map { task($0, meta(-9), in: $0) })])
//!         add("sessions of tasks that are gone",
//!             [snap("MAC-A", [topic(1, meta(-9)), topic(2, meta(-9, gone: true))],
//!                   [task(1, meta(-9), in: 1), task(2, meta(-9, gone: true), in: 1), task(3, meta(-9), in: 2),
//!                    task(4, meta(-9), in: nil)],
//!                   (1...5).map { session($0, meta(-9), of: $0) } + [session(6, meta(-9), of: nil),
//!                                                                   session(7, meta(-9, gone: true), of: 1)])])
//!         add("four snapshots make one chain",
//!             [snap("MAC-A", [topic(1, meta(-4, gone: true), into: 2)], [task(1, meta(-9), in: 1)]),
//!              snap("MAC-B", [topic(2, meta(-3, gone: true), into: 3)], [task(1, meta(-8), in: 1)]),
//!              snap("MAC-C", [topic(3, meta(-2, gone: true), into: 4)], [], [session(1, meta(-9), of: 1)]),
//!              snap("MAC-D", [topic(4, meta(-1)), topic(3, meta(-5))])])
//!         add("four edits of one record",
//!             [all("1", meta(-10, "MAC-B"), 1), all("2", meta(-10, "MAC-C", gone: true), 2), all("3", meta(-11, "MAC-D"), 3),
//!              all("4", meta(-10, "MAC-A"), 4)])
//!
//!         var r = Random(state: 20_270_801)
//!         for n in cases.count..<60 {
//!             let one = n % 2 == 0
//!             add("random \(n), \(one ? "one content for each stamp" : "any stamps")", random(&r, one: one))
//!         }
//!         return cases
//!     }
//!
//!     func firstSyncCases() -> [(String, DeviceSnapshot, DeviceSnapshot)] {
//!         let day = Self.day
//!         func prefs(_ device: String, _ values: [String: SyncValue] = [:], _ goals: [SyncGoal] = [],
//!                    at stamp: SyncMeta? = nil) -> DeviceSnapshot {
//!             snap(device, settings: values.mapValues { setting($0, stamp ?? past(device)) }, goals: goals)
//!         }
//!         let (a, b) = (past("MAC-A"), past("MAC-B"))
//!         let defaults = Dictionary(uniqueKeysWithValues: SyncedSetting.all.map { ($0.key, $0.defaultValue) })
//!         let others = Dictionary(uniqueKeysWithValues: SyncedSetting.all.map { ($0.key, SyncValue.string("other")) })
//!         var cases = [
//!             ("nothing on either side", prefs("MAC-A"), prefs("MAC-B")),
//!             ("no differences", prefs("MAC-A", defaults, [goal(0, a)]), prefs("MAC-B", defaults, [goal(0, b)])),
//!             ("equal values with other stamps", prefs("MAC-A", defaults, [goal(0, meta(-9))], at: meta(-9)),
//!              prefs("MAC-B", defaults, [goal(0, b)])),
//!             ("one setting", prefs("MAC-A", defaults), prefs("MAC-B", defaults.merging(["timer.focusMinutes": .int(50)]) { $1 })),
//!             ("every setting, in order", prefs("MAC-A", defaults), prefs("MAC-B", others)),
//!             ("only goals", prefs("MAC-A", defaults, [goal(0, a, "minutes", 90)]), prefs("MAC-B", defaults, [goal(0, b, "sessions", 6)])),
//!             ("settings and goals", prefs("MAC-A", ["timer.focusMinutes": .int(50), "timer.autoStartFocus": .bool(true)],
//!                                          [goal(0, a, "minutes", 90), goal(day, a, "sessions", 4)]),
//!              prefs("MAC-B", ["timer.focusMinutes": .int(25), "timer.autoStartFocus": .bool(false)],
//!                    [goal(0, b, "sessions", 6), goal(2 * day, b)])),
//!             ("settings on one side", prefs("MAC-A", ["timer.focusMinutes": .int(50), "mine": .int(1)]),
//!              prefs("MAC-B", ["away.idleMinutes": .int(5), "theirs": .int(1)])),
//!             ("keys this version does not know, in order",
//!              prefs("MAC-A", ["z": .int(1), "a": .int(1), "B": .int(1), "\u{E9}": .int(1), "e\u{301}2": .int(1), "timer.focusMinutes": .int(1)]),
//!              prefs("MAC-B", ["z": .int(2), "a": .int(2), "B": .int(2), "e\u{301}": .int(2), "\u{E9}2": .int(2), "timer.focusMinutes": .int(2)])),
//!             ("values of other types, and equal text",
//!              prefs("MAC-A", ["a": .int(1), "b": .null, "c": .string("\u{E9}"), "d": .string("")]),
//!              prefs("MAC-B", ["a": .bool(true), "b": .string("x"), "c": .string("e\u{301}"), "d": .null])),
//!             ("goal histories of different lengths",
//!              prefs("MAC-A", [:], (0..<6).map { goal($0 * day, a, "minutes", $0) }),
//!              prefs("MAC-B", [:], [goal(5 * day, b, "minutes", 9), goal(3 * day, b, "minutes", 3), goal(2 * day, b, "minutes", 8),
//!                                   goal(1 * day + 1, b, "minutes", 7)])),
//!             ("goals of other kinds and targets",
//!              prefs("MAC-A", [:], [goal(0, a, "minutes", 5), goal(day, a, "minutes", 5), goal(2 * day, a, "pages", -5)]),
//!              prefs("MAC-B", [:], [goal(0, b, "sessions", 5), goal(day, b, "pages", 5), goal(2 * day, b, "pages", 5_000_000_000)])),
//!             ("deleted goals", prefs("MAC-A", [:], [goal(0, meta(-9, gone: true), "minutes", 1), goal(day, a, "minutes", 1)]),
//!              prefs("MAC-B", [:], [goal(0, b, "minutes", 2), goal(day, meta(-9, gone: true), "minutes", 2)])),
//!             ("a day twice", prefs("MAC-A", [:], [goal(0, meta(-9, gone: true), "minutes", 1), goal(0, a, "minutes", 2), goal(0, a, "minutes", 3)]),
//!              prefs("MAC-B", [:], [goal(0, meta(-9, gone: true), "minutes", 4), goal(0, b, "minutes", 3), goal(0, b, "minutes", 6)])),
//!             ("the rest is no part of it",
//!              snap("MAC-A", [topic(1, a, "A")], [task(1, a, "A", in: 1)], [session(1, a, 1, of: 1)],
//!                   settings: ["x": setting(.int(1), a)], icons: ["note"]),
//!              snap("MAC-B", [topic(1, b, "B")], [task(1, b, "B", in: 1)], [session(1, b, 2, of: 1)],
//!                   settings: ["x": setting(.int(2), b)], icons: ["bolt"])),
//!         ]
//!         let gone = meta(-9, gone: true)
//!         var (local, remote) = (prefs("MAC-A", ["a": .int(1), "b": .int(1), "c": .int(1)]),
//!                                prefs("MAC-B", ["a": .int(2), "b": .int(2), "c": .int(2)]))
//!         local.settings["a"]!.meta = gone
//!         remote.settings["b"]!.meta = gone
//!         cases.append(("deleted settings", local, remote))
//!         var r = Random(state: 20_270_802)
//!         for n in cases.count..<22 {
//!             let pair = random(&r, one: false)
//!             cases.append(("random \(n)", pair[0], pair[1]))
//!         }
//!         return cases
//!     }
//!
//!     // MARK: - Writing
//!
//!     func text(_ snapshot: DeviceSnapshot) throws -> String { String(decoding: try snapshot.encoded(), as: UTF8.self) }
//!
//!     /// As the bytes of a snapshot, which have an order where a merge has none.
//!     func text(_ state: ResolvedState) throws -> String {
//!         var s = snap("", state.topics, state.tasks, state.sessions, goals: state.goals, icons: Array(state.unlockedIcons))
//!         s.settings = state.settings.mapValues { setting($0, past("")) }
//!         return try text(s)
//!     }
//!
//!     func orders<T>(_ items: [T]) -> [[T]] {
//!         guard items.count > 1 else { return [items] }
//!         return items.indices.flatMap { i -> [[T]] in
//!             var rest = items
//!             let first = rest.remove(at: i)
//!             return orders(rest).map { [first] + $0 }
//!         }
//!     }
//!
//!     /// Whether the order of the snapshots makes no difference, whether merging the result again gives
//!     /// it again, and whether merging them one after the other gives the same.
//!     func laws(_ snapshots: [DeviceSnapshot], _ me: DeviceSnapshot, _ now: Date) throws -> (Bool, Bool, Bool) {
//!         let merged = SyncMerge.merge(snapshots, into: me, now: now)
//!         let bytes = try merged.encoded()
//!         let anyOrder = try orders(snapshots).allSatisfy { try SyncMerge.merge($0, into: me, now: now).encoded() == bytes }
//!         let again = try SyncMerge.merge([merged], into: me, now: now).encoded() == bytes
//!             && SyncMerge.merge([merged] + snapshots, into: me, now: now).encoded() == bytes
//!         let oneByOne = snapshots.dropFirst().reduce(SyncMerge.merge(Array(snapshots.prefix(1)), into: me, now: now)) {
//!             SyncMerge.merge([$0, $1], into: me, now: now)
//!         }
//!         return (anyOrder, again, try oneByOne.encoded() == bytes)
//!     }
//!
//!     func json(_ value: SyncValue) -> Any {
//!         switch value {
//!         case .int(let n): n
//!         case .bool(let on): on
//!         case .string(let s): s
//!         case .null: NSNull()
//!         }
//!     }
//!
//!     @Test func write() throws {
//!         let me = snap("MAC-A")
//!         let merges = try mergeCases().map { name, snapshots, now, into -> [String: Any] in
//!             let into = into ?? me
//!             let inputs = try snapshots.map(text)
//!             // What was written is what is merged.
//!             let read = try inputs.map { try DeviceSnapshot.decode(Data($0.utf8)) }
//!             let merged = SyncMerge.merge(read, into: into, now: date(now))
//!             let laws = try laws(read, into, date(now))
//!             return ["name": name, "inputs": inputs, "identity": try text(into), "nowMs": Self.now0 + now,
//!                     "merged": try text(merged), "resolved": try text(SyncMerge.resolve(merged)),
//!                     "anyOrder": laws.0, "again": laws.1, "oneByOne": laws.2]
//!         }
//!         let firsts = try firstSyncCases().map { name, local, remote -> [String: Any] in
//!             let inputs = (try text(local), try text(remote))
//!             let local = try DeviceSnapshot.decode(Data(inputs.0.utf8)), remote = try DeviceSnapshot.decode(Data(inputs.1.utf8))
//!             let settings = FirstSync.differingSettings(local: local, remote: remote).map { key, here, there -> [String: Any] in
//!                 ["key": key, "here": json(here), "there": json(there)]
//!             }
//!             let goals = FirstSync.differingGoals(local: local, remote: remote).map { here, there -> [String: Any] in
//!                 ["dayMs": Int((here.day.timeIntervalSince1970 * 1000).rounded()),
//!                  "here": ["kind": here.kind, "target": here.target], "there": ["kind": there.kind, "target": there.target]]
//!             }
//!             #expect(FirstSync.differences(local: local, remote: remote).count == settings.count + goals.count)
//!             func choose(_ here: Bool) throws -> String {
//!                 try text(FirstSync.choose(useThisMac: here, local: local, remote: remote, now: date(0)))
//!             }
//!             return ["name": name, "local": inputs.0, "remote": inputs.1, "nowMs": Self.now0, "settings": settings,
//!                     "goals": goals, "chosenHere": try choose(true), "chosenThere": try choose(false)]
//!         }
//!         let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
//!         let data = try JSONSerialization.data(withJSONObject: ["merges": merges, "firstSyncs": firsts], options: options)
//!         let file = FileManager.default.temporaryDirectory.appendingPathComponent("merge_cases.json")
//!         try (data + Data("\n".utf8)).write(to: file)
//!         print("GOLDEN", file.path, ProcessInfo.processInfo.operatingSystemVersionString)
//!
//!         for one in [true, false] {
//!             var (r, failed) = (Random(state: 1), [0, 0, 0])
//!             for _ in 0..<2000 {
//!                 let result = try laws(random(&r, one: one), me, date(0))
//!                 for (n, holds) in [result.0, result.1, result.2].enumerated() where !holds { failed[n] += 1 }
//!             }
//!             print("LAWS one content for each stamp: \(one); of 2000, any order / again / one by one fail:", failed)
//!         }
//!     }
//! }
//! ```

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing
)]

use std::collections::BTreeMap;
use std::path::PathBuf;

use serde::Deserialize;
use serde_json::Value;
use tunenook_core::sync::first_sync::{self, Difference};
use tunenook_core::sync::{
    DeviceSnapshot, ResolvedState, SyncMeta, SyncSetting, SyncValue, merge, resolve,
};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Golden {
    merges: Vec<Merge>,
    first_syncs: Vec<FirstSync>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Merge {
    name: String,
    inputs: Vec<String>,
    identity: String,
    now_ms: i64,
    merged: String,
    resolved: String,
    any_order: bool,
    again: bool,
    one_by_one: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct FirstSync {
    name: String,
    local: String,
    remote: String,
    now_ms: i64,
    settings: Vec<Setting>,
    goals: Vec<GoalPair>,
    chosen_here: String,
    chosen_there: String,
}

#[derive(Deserialize)]
struct Setting {
    key: String,
    here: Value,
    there: Value,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct GoalPair {
    day_ms: i64,
    here: Goal,
    there: Goal,
}

#[derive(Deserialize)]
struct Goal {
    kind: String,
    target: i64,
}

fn golden() -> Golden {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/golden/merge_cases.json");
    serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap()
}

fn read(text: &str) -> DeviceSnapshot {
    DeviceSnapshot::decode(text.as_bytes()).unwrap()
}

fn text(snapshot: &DeviceSnapshot) -> String {
    String::from_utf8(snapshot.encode().unwrap()).unwrap()
}

/// As the generator writes it.
fn resolved_text(state: ResolvedState) -> String {
    let file = r#"{"appVersion":"0.9","deviceID":"","deviceName":"Mac ","exportedAt":
        "2027-01-15T07:59:55.000Z","formatVersion":1,"goals":[],"sessions":[],"settings":{},
        "tasks":[],"topics":[],"unlockedIcons":[]}"#;
    let settings: BTreeMap<String, SyncSetting> = (state.settings.into_iter())
        .map(|(key, value)| {
            let meta = SyncMeta {
                // Swift's `distantPast`.
                modified_at_ms: -62_135_769_600_000,
                modified_by: String::new(),
                deleted: false,
            };
            (key, SyncSetting { value, meta })
        })
        .collect();
    text(&DeviceSnapshot {
        topics: state.topics,
        tasks: state.tasks,
        sessions: state.sessions,
        settings,
        goals: state.goals,
        unlocked_icons: state.unlocked_icons,
        ..read(file)
    })
}

#[test]
fn merges_match_swift() {
    let merges = golden().merges;
    assert_eq!(merges.len(), 60);
    for case in merges {
        let inputs: Vec<DeviceSnapshot> = case.inputs.iter().map(|input| read(input)).collect();
        let inputs: Vec<&DeviceSnapshot> = inputs.iter().collect();
        let merged = merge(&inputs, &read(&case.identity), case.now_ms);
        assert_eq!(text(&merged), case.merged, "{}: merged", case.name);
        let resolved = resolved_text(resolve(&merged));
        assert_eq!(resolved, case.resolved, "{}: resolved", case.name);
    }
}

fn orders<'a>(items: &[&'a DeviceSnapshot]) -> Vec<Vec<&'a DeviceSnapshot>> {
    if items.len() < 2 {
        return vec![items.to_vec()];
    }
    (0..items.len())
        .flat_map(|first| {
            let mut rest = items.to_vec();
            let first = rest.remove(first);
            orders(&rest).into_iter().map(move |mut order| {
                order.insert(0, first);
                order
            })
        })
        .collect()
}

/// Where Swift's merge depends on the order, or on what was merged before, so does the core's.
#[test]
fn merges_keep_and_break_the_laws_as_in_swift() {
    for case in golden().merges {
        let inputs: Vec<DeviceSnapshot> = case.inputs.iter().map(|input| read(input)).collect();
        let inputs: Vec<&DeviceSnapshot> = inputs.iter().collect();
        let identity = read(&case.identity);
        let merge = |inputs: &[&DeviceSnapshot]| merge(inputs, &identity, case.now_ms);
        let same = |snapshot: &DeviceSnapshot| text(snapshot) == case.merged;

        let any_order = orders(&inputs).iter().all(|order| same(&merge(order)));
        let merged = merge(&inputs);
        let with_inputs = [&[&merged], inputs.as_slice()].concat();
        let again = same(&merge(&[&merged])) && same(&merge(&with_inputs));
        let first = merge(&inputs[..inputs.len().min(1)]);
        let one_by_one = (inputs.iter().skip(1)).fold(first, |all, next| merge(&[&all, next]));
        assert_eq!(
            (any_order, again, same(&one_by_one)),
            (case.any_order, case.again, case.one_by_one),
            "{}",
            case.name
        );
    }
}

fn value(json: Value) -> SyncValue {
    match json {
        Value::Null => SyncValue::Null,
        Value::Bool(on) => SyncValue::Bool(on),
        Value::Number(n) => SyncValue::Int(n.as_i64().unwrap()),
        Value::String(text) => SyncValue::Text(text),
        other => panic!("{other} is no setting"),
    }
}

fn goal(goal: Goal) -> first_sync::Goal {
    first_sync::Goal {
        kind: goal.kind,
        target: goal.target,
    }
}

#[test]
fn first_syncs_match_swift() {
    let cases = golden().first_syncs;
    assert_eq!(cases.len(), 22);
    for case in cases {
        let (local, remote) = (read(&case.local), read(&case.remote));
        let settings = case
            .settings
            .into_iter()
            .map(|setting| Difference::Setting {
                key: setting.key,
                here: value(setting.here),
                there: value(setting.there),
            });
        let goals = case.goals.into_iter().map(|pair| Difference::Goal {
            day_ms: pair.day_ms,
            here: goal(pair.here),
            there: goal(pair.there),
        });
        let expected: Vec<Difference> = settings.chain(goals).collect();
        let name = &case.name;
        assert_eq!(first_sync::differences(&local, &remote), expected, "{name}");
        let choose = |here| text(&first_sync::choose(here, &local, &remote, case.now_ms));
        assert_eq!(choose(true), case.chosen_here, "{name}: this Mac");
        assert_eq!(choose(false), case.chosen_there, "{name}: the others");
    }
}
