import Foundation
import Testing
@testable import TuneNook

/// Sync writes what the version before the core would, and shows the same. See `Fixtures/sync-golden/README.md`.
@MainActor
struct SyncGoldenTests {
    /// Each history twice: either Mac is the one on the core once, and gets the files the other one wrote
    /// before.
    @Test(arguments: [
        "every kind of change", "a first sync keeping this Mac's", "a first sync keeping the other Mac's",
        "both Macs change the same", "a station chosen while the radio plays", "files that are not ready",
        "sync off, and edits some time before the pass", "a Mac that was off for 95 days",
    ], ["A", "B"])
    func syncsAsBefore(history: String, mac: String) async throws {
        let golden = try SyncGolden.read()
        let recorded = try #require(golden.histories.first { $0.name == history })
        let replay = try SyncReplay(recorded, mac: mac, of: golden)
        defer { replay.end() }
        for n in recorded.steps.indices where recorded.steps[n].mac == mac { try await replay.run(n) }
    }

    /// Nothing recorded is left out above.
    @Test func everyHistoryIsReplayed() throws {
        #expect(try SyncGolden.read().histories.count == 8)
    }
}

private struct SyncGolden: Decodable {
    struct History: Decodable {
        var name: String
        var steps: [Step]
    }

    struct Device: Decodable, Equatable {
        var id: String
        var name: String
        var exportedAt: Int64
        var isStale: Bool
    }

    struct Step: Decodable {
        var mac: String
        var now: Int64
        var op: String
        // What was done.
        var id, into, name, title, color, topic, key, session, kind: String?
        var estimate, target: Int?
        var deadline: Int64?
        var value: SyncValue?
        // Of a pass.
        var given: [String: Int]?
        var radioIsStopped: Bool?
        var status: String?
        var syncedAt: Int64?
        var differences: [[String]]?
        var notices, notes: [String]?
        var devices: [Device]?
        var file: Int?
        var state: State?
    }

    /// What the user sees.
    struct State: Decodable, Equatable {
        struct Topic: Decodable, Equatable {
            var id, name, color: String
            var createdAt: Int64
        }
        struct Task: Decodable, Equatable {
            var id, title, topic: String
            var estimate: Int
            var done: Bool
            var createdAt: Int64
            var completedAt, deadline: Int64?
        }
        struct Session: Decodable, Equatable {
            var id, kind: String
            var startedAt, endedAt: Int64
            var activeSeconds: Double
            var completed: Bool
            var task: String?
        }
        var topics: [Topic]
        var tasks: [Task]
        var sessions: [Session]
        var goal: DailyGoal
        var settings: [String: SyncValue]
        var icons: [String]
    }

    var timeZone: String
    var appVersion: String
    var histories: [History]

    @MainActor static func read() throws -> SyncGolden {
        let data = try Data(contentsOf: OldMac.fixture("sync-golden").appending(path: "histories.json"))
        return try JSONDecoder().decode(SyncGolden.self, from: data)
    }

    @MainActor static func file(_ n: Int) throws -> Data {
        try Data(contentsOf: OldMac.fixture("sync-golden").appending(path: String(format: "files/%03d", n)))
    }
}

/// A Mac whose files are, from one step on, compared without the times of its own edits.
private struct StampedEarlier {
    var history: String
    var mac: String
    var fromStep: Int
}

/// All of them. The version before stamps an edit in the next pass, the core when it is made, so they differ
/// where time passes in between. Everything else in these files is compared, the stamps of deletes too, and
/// the time of an edit has to be that of a step since the Mac's last pass. As in the core's `sync_scenarios.rs`.
private let stampedEarlier = [
    // A task is edited and one added 20 minutes before, and a setting and the goal 10.
    StampedEarlier(history: "sync off, and edits some time before the pass", mac: "A", fromStep: 15),
]

/// The files with another `exportedAt`, as in `sync_scenarios.rs`. The file just read from the other Mac has this
/// one's edits with the later times of the version before. To the core these are news, so it gives its file a
/// new time where that version kept the old one. The other Mac would have sent them as the core stamped them,
/// and the file had kept its time.
private let exportedLater = [(history: "sync off, and edits some time before the pass", mac: "A", step: 17)]

/// Does on a Mac with the core what was done on one before it.
@MainActor
private final class SyncReplay {
    private struct Edit: Hashable {
        var record: String
        var ours: Date
        var expected: Date
    }

    private let history: SyncGolden.History
    private let name: String
    private let root: URL
    private let clock = SyncTestClock()
    private let mac: SyncTestMac
    private var station: SyncValue = .null
    /// The edits whose time a file had earlier than the recorded one.
    private var given: Set<Edit> = []

    private var devices: URL { root.appendingPathComponent("devices") }
    private var ownFile: URL { devices.appendingPathComponent("\(mac.deviceID).json") }

    init(_ history: SyncGolden.History, mac name: String, of golden: SyncGolden) throws {
        self.history = history
        self.name = name
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SyncGoldenTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        mac = try SyncTestMac(
            clock: clock, deviceID: String(repeating: name, count: 8) + "-0000-4000-8000-000000000000",
            locale: CoreLocale(timeZone: #require(TimeZone(identifier: golden.timeZone)), firstWeekday: 1),
            identity: SyncIdentity(deviceName: "Mac \(name)", appVersion: golden.appVersion))
    }

    func end() { try? FileManager.default.removeItem(at: root) }

    func run(_ n: Int) async throws {
        let step = history.steps[n]
        clock.now = Date(milliseconds: step.now)
        let (store, controller, now) = (mac.store, mac.controller, clock.now)
        func id() throws -> UUID { try #require(step.id.flatMap(UUID.init)) }
        switch step.op {
        case "addTopic":
            let topic = try store.addTopic(name: #require(step.name), colorHex: #require(step.color), now: now)
            try rename("topics", topic.id.uuidString, to: id())
        case "renameTopic": _ = try store.updateTopic(id(), name: step.name, now: now)
        case "deleteTopic": try store.deleteTopic(id(), now: now)
        case "mergeTopic": try store.mergeTopic(id(), into: #require(step.into.flatMap(UUID.init)), now: now)
        case "addTask":
            let task = try store.addTask(
                title: #require(step.title), estimatedSessions: #require(step.estimate),
                topicID: #require(step.topic.flatMap(UUID.init)), deadline: nil, now: now)
            try rename("tasks", task.id.uuidString, to: id())
        case "editTask":
            _ = try store.updateTask(
                id(),
                TaskChanges(
                    title: step.title, estimatedSessions: step.estimate,
                    deadline: step.deadline.map { .set(Date(milliseconds: $0)) } ?? .remove),
                now: now)
        case "finishTask": _ = try store.setTaskDone(id(), true, now: now)
        case "deleteTask": try store.deleteTask(id(), now: now)
        case "setGoal":
            let kind = try #require(step.kind.flatMap(DailyGoal.Kind.init))
            try store.setGoal(DailyGoal(kind: kind, target: #require(step.target)), now: now)
        case "setSetting":
            let value = try #require(step.value), name = try #require(step.key)
            try store.setSetting(#require(settingKeys[name]), to: value, now: now)
            if step.key == "radio.selectedStationID" { station = value }
        case "startFocus": _ = try store.timerStartFocus(on: id(), now: now)
        case "endFocus":
            _ = try store.timerTick(now: now)
            _ = try store.timerAbandon(now: now)
            // The break given up is a row too, which the recording has not.
            try sql("DELETE FROM sessions WHERE kind = 'shortBreak';")
            let new = try store.allSessions().filter { !$0.id.uuidString.hasPrefix("00000003-") }
            #expect(new.count == 1)
            try rename("sessions", #require(new.first).id.uuidString, to: #require(step.session.flatMap(UUID.init)))
        case "disable": controller.disable()
        case "enable": try await pass(n) { await controller.enable(folder: self.root) }
        case "sync": try await pass(n) { await controller.syncNow() }
        case "keepThisMac": try await pass(n) { await controller.resolveFirstSync(useThisMac: true) }
        case "keepOtherMac": try await pass(n) { await controller.resolveFirstSync(useThisMac: false) }
        default: Issue.record("step \(n): \(step.op)")
        }
    }

    /// Gives a new row the ID it has in the recording, in the store's file.
    private func rename(_ table: String, _ id: String, to new: UUID) throws {
        let tables = table == "sessions" ? [table] : [table, "published_\(table)"]
        try sql(tables.map { "UPDATE \($0) SET id = '\(new.uuidString)' WHERE id = '\(id)';" }.joined())
    }

    private func sql(_ statements: String) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/sqlite3")
        process.arguments = [mac.storeURL.path, statements]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func pass(_ n: Int, _ run: () async -> Void) async throws {
        let step = history.steps[n], place: Comment = "step \(n)"
        try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: devices.path) where name != ownFile.lastPathComponent {
            try FileManager.default.removeItem(at: devices.appendingPathComponent(name))
        }
        for (name, file) in step.given ?? [:] {
            try SyncGolden.file(file).write(to: devices.appendingPathComponent(name))
        }
        mac.app.radioStopped = try #require(step.radioIsStopped as Bool?)
        (mac.app.notices, mac.app.stations) = ([], [])

        await run()

        let (controller, app) = (mac.controller, mac.app)
        let status: String
        switch controller.status {
        case .synced(let date):
            status = "synced"
            #expect(date.milliseconds == step.syncedAt, place)
        case .waitingForDownload: status = "waitingForDownload"
        case .awaitingChoice(let differences):
            status = "awaitingChoice"
            let day = mac.store.locale.calendar.startOfDay(for: clock.now)
            let today = day.formatted(date: .abbreviated, time: .omitted)
            let shown = differences.map {
                [$0.label.replacingOccurrences(of: today, with: "<today>"), $0.here, $0.there]
            }
            #expect(shown == step.differences, place)
        default: status = "\(controller.status)"
        }
        #expect(status == step.status, place)
        #expect(app.notices.map(\.title) == step.notices, place)
        #expect(controller.notes == step.notes, place)
        let devices = controller.devices.map {
            SyncGolden.Device(
                id: $0.deviceID, name: $0.deviceName, exportedAt: $0.exportedAt.milliseconds, isStale: $0.isStale)
        }
        #expect(devices == step.devices, place)

        let expected = try #require(step.state)
        #expect(try state() == expected, place)
        let station = expected.settings["radio.selectedStationID"] ?? .null
        if station != self.station, case .string(let id) = station {
            #expect(app.stations == [id], place)
        } else {
            #expect(app.stations.isEmpty, place)
        }
        self.station = station

        guard let file = step.file else {
            #expect(!FileManager.default.fileExists(atPath: ownFile.path), place)
            return
        }
        try compare(n, Data(contentsOf: ownFile), SyncGolden.file(file))
    }

    // MARK: The file

    private func compare(_ n: Int, _ file: Data, _ expected: Data) throws {
        var file = file
        let isListed = stampedEarlier.contains { $0.history == history.name && $0.mac == name && n >= $0.fromStep }
        if isListed {
            var snapshot = try DeviceSnapshot.decode(file)
            let recorded = try DeviceSnapshot.decode(expected)
            takeTimes(n, &snapshot, of: recorded)
            if exportedLater.contains(where: { $0.history == history.name && $0.mac == name && $0.step == n }) {
                #expect(snapshot.exportedAt > recorded.exportedAt)
                snapshot.exportedAt = recorded.exportedAt
            }
            file = try snapshot.encoded()
        }
        if file == expected { return }
        func records(_ data: Data) -> Set<String> {
            let text = String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "},{", with: "},\n{").replacingOccurrences(of: "},\"", with: "},\n\"")
            return Set(text.components(separatedBy: "\n"))
        }
        let (ours, theirs) = (records(file), records(expected))
        Issue.record("step \(n): only now \(ours.subtracting(theirs)), only before \(theirs.subtracting(ours))")
    }

    /// Gives the edits made on this Mac the times they have in `expected`, if those are later. An edit must
    /// have been made in one of this Mac's own steps since its last pass, or have been given the same later
    /// time in a file before this one. A delete has no such excuse: the core too stamps it in the pass.
    private func takeTimes(_ n: Int, _ file: inout DeviceSnapshot, of expected: DeviceSnapshot) {
        let sinceLastPass = Set(history.steps[..<n].reversed().filter { $0.mac == name }
            .prefix { $0.status == nil }.map { Date(milliseconds: $0.now) })
        func take(_ record: String, _ meta: inout SyncMeta, _ expected: SyncMeta?) {
            guard let expected, meta.modifiedBy == mac.deviceID, expected.modifiedBy == mac.deviceID,
                  !meta.deleted, meta.modifiedAt < expected.modifiedAt else { return }
            let edit = Edit(record: record, ours: meta.modifiedAt, expected: expected.modifiedAt)
            #expect(sinceLastPass.contains(edit.ours) || given.contains(edit), "step \(n): \(edit)")
            given.insert(edit)
            meta.modifiedAt = expected.modifiedAt
        }
        for i in file.topics.indices {
            let id = file.topics[i].id
            take("topic \(id)", &file.topics[i].meta, expected.topics.first { $0.id == id }?.meta)
        }
        for i in file.tasks.indices {
            let id = file.tasks[i].id
            take("task \(id)", &file.tasks[i].meta, expected.tasks.first { $0.id == id }?.meta)
        }
        for i in file.sessions.indices {
            let id = file.sessions[i].id
            take("session \(id)", &file.sessions[i].meta, expected.sessions.first { $0.id == id }?.meta)
        }
        for i in file.goals.indices {
            let day = file.goals[i].day
            take("goal \(day)", &file.goals[i].meta, expected.goals.first { $0.day == day }?.meta)
        }
        for key in file.settings.keys {
            take("setting \(key)", &file.settings[key]!.meta, expected.settings[key]?.meta)
        }
    }

    // MARK: What the user sees

    private func state() throws -> SyncGolden.State {
        let store = mac.store, settings = try store.settings()
        return try SyncGolden.State(
            topics: store.topics().map {
                .init(id: $0.id.uuidString, name: $0.name, color: $0.colorHex, createdAt: $0.createdAt.milliseconds)
            }.sorted { $0.id < $1.id },
            tasks: mac.tasks().map {
                .init(
                    id: $0.id.uuidString, title: $0.title, topic: $0.topicID.uuidString, estimate: $0.estimatedSessions,
                    done: $0.isDone, createdAt: $0.createdAt.milliseconds, completedAt: $0.completedAt?.milliseconds,
                    deadline: $0.deadline?.milliseconds)
            }.sorted { $0.id < $1.id },
            sessions: store.allSessions().map {
                .init(
                    id: $0.id.uuidString, kind: $0.kind.rawValue, startedAt: $0.startedAt.milliseconds,
                    endedAt: $0.endedAt.milliseconds, activeSeconds: $0.activeDuration, completed: $0.completed,
                    task: $0.taskID?.uuidString)
            }.sorted { $0.id < $1.id },
            goal: store.goal(),
            settings: [
                "timer.focusMinutes": .int(settings.focusMinutes),
                "timer.shortBreakMinutes": .int(settings.shortBreakMinutes),
                "timer.longBreakMinutes": .int(settings.longBreakMinutes),
                "timer.longBreakInterval": .int(settings.longBreakInterval),
                "timer.autoStartBreaks": .bool(settings.autoStartBreaks),
                "timer.autoStartFocus": .bool(settings.autoStartFocus),
                "away.pauseOnLock": .bool(settings.pauseOnLock),
                "away.idleMinutes": .int(settings.idleMinutes),
                "music.breakAction": .string(settings.breakAction.rawValue),
                "music.breakStationID": settings.breakStationID.map { .string($0) } ?? .null,
                "radio.selectedStationID": settings.selectedStationID.map { .string($0) } ?? .null,
                "celebrations.level": .string(settings.celebrationLevel.rawValue),
                "goals.dayStartHour": .int(settings.dayStartHour),
                "rewards.menuBarIcon": .string(settings.menuBarIcon),
            ],
            icons: store.rewardState().unlockedIDs.sorted())
    }

    private let settingKeys: [String: SettingKey] = [
        "timer.focusMinutes": .focusMinutes, "timer.shortBreakMinutes": .shortBreakMinutes,
        "timer.longBreakMinutes": .longBreakMinutes, "timer.longBreakInterval": .longBreakInterval,
        "timer.autoStartBreaks": .autoStartBreaks, "timer.autoStartFocus": .autoStartFocus,
        "away.pauseOnLock": .pauseOnLock, "away.idleMinutes": .idleMinutes, "music.breakAction": .breakAction,
        "music.breakStationID": .breakStationId, "radio.selectedStationID": .selectedStationId,
        "celebrations.level": .celebrationLevel, "goals.dayStartHour": .dayStartHour,
        "rewards.menuBarIcon": .menuBarIcon,
    ]
}
