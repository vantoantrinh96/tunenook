//! The core's sync pass against that of the version before it, over whole histories of two Macs.
//!
//! `golden/sync_scenarios.json` comes from the Swift implementation, `SyncController` with all it
//! uses, at commit 1817343, on macOS 27.3 (26C62) with Xcode 27.3 (27C47). A temporary test in
//! `TuneNookTests`, not part of the repository, drove two of them over one folder, with a clock of
//! its own. It is run again here with either Mac on the core: what is done on that Mac goes through
//! the core's commands, and the files it finds are those the other one wrote.
//!
//! Each of the 36 scenarios has the `texts` of all files and its `steps`. A step has the `mac` it
//! happens on, the time and what is done. A pass has what went in (`files` are places in `texts`,
//! in the order of the folder), what came out, the `file` the Mac then had in the folder, and the
//! `state`: what the user sees. Macs are told apart by the first letter of their device ID. `C` is
//! a third one, of which there is only a file.
//!
//! # Making it again
//!
//! Put the test below in `TuneNookTests`, run `xcodegen generate` and then only this test with
//! `xcodebuild test`. It writes the file to the path it prints. It leaves out the name of the
//! computer it runs on, which Swift puts into every file.
//!
//! ```swift
//! import Foundation
//! import SwiftData
//! import Testing
//! @testable import TuneNook
//!
//! @MainActor final class ScenarioClock { var ms = 1_800_000_000_000; var date: Date { Date(timeIntervalSince1970: Double(ms) / 1000) } }
//! @MainActor final class ScenarioRadio { var stopped = true }
//!
//! /// One Mac on the old version, and the record of what was done on it.
//! @MainActor final class ScenarioMac {
//!     let name: String, id: String, history: History
//!     let container: ModelContainer, context: ModelContext, defaults: UserDefaults
//!     let goals: GoalStore, rewards: RewardStore, engine: TimerEngine, controller: SyncController
//!     let radio = ScenarioRadio(), baseline: URL
//!     private var newSessions: [String] = []
//!
//!     init(_ name: String, _ history: History) throws {
//!         self.name = name
//!         self.history = history
//!         id = String(repeating: name, count: 8) + "-0000-4000-8000-000000000000"
//!         container = try ModelContainer(for: Topic.self, TodoTask.self, FocusSession.self,
//!                                        configurations: .init(isStoredInMemoryOnly: true))
//!         context = container.mainContext
//!         let defaults = TestDefaults.make(), clock = history.clock, radio = self.radio
//!         self.defaults = defaults
//!         defaults.set(id, forKey: SyncController.deviceIDKey)
//!         goals = GoalStore(defaults: defaults)
//!         rewards = RewardStore(defaults: defaults)
//!         engine = TimerEngine(clock: { clock.date }, settings: { TimerSettings.load(from: defaults) })
//!         baseline = history.root.appendingPathComponent("\(name)/sync-baseline.json")
//!         controller = SyncController(
//!             context: context, defaults: defaults, goalStore: goals, rewards: rewards, engine: engine, radio: nil,
//!             notifications: nil, baselineURL: baseline, now: { clock.date }, radioIsStopped: { radio.stopped },
//!             schedules: false, notifyAttention: { _ in })
//!         // As SessionCoordinator does.
//!         engine.onSessionEnded = { [weak self] record in
//!             guard let self else { return }
//!             let session = FocusSession(kind: record.kind, startedAt: record.startedAt, endedAt: record.endedAt,
//!                                        activeSeconds: record.activeDuration, completed: record.completed, task: record.task)
//!             session.syncID = history.id(3, history.nextSession)
//!             history.nextSession += 1
//!             newSessions.append(session.syncID.uuidString)
//!             context.insert(session)
//!             try! context.save()
//!             guard record.kind == .focus, record.completed else { return }
//!             let all = try! context.fetch(FetchDescriptor(predicate: FocusSession.completedFocus))
//!             let progress = FocusProgress(sessions: all, goalStore: goals)
//!             _ = rewards.update(with: AchievementProgress(
//!                 totalSessions: all.count, longestStreak: progress.streak.longest, goalDays: progress.streak.metDays.count))
//!         }
//!     }
//!
//!     private func log(_ op: String, _ fields: [String: Any] = [:]) {
//!         var step = fields
//!         step["op"] = op
//!         step["mac"] = name
//!         step["now"] = history.clock.ms
//!         if !newSessions.isEmpty { step["sessions"] = newSessions }
//!         newSessions = []
//!         history.steps.append(step)
//!     }
//!     private func topic(_ n: Int) -> Topic {
//!         try! context.fetch(FetchDescriptor<Topic>()).first { $0.syncID == history.id(1, n) }!
//!     }
//!     private func task(_ n: Int) -> TodoTask {
//!         try! context.fetch(FetchDescriptor<TodoTask>()).first { $0.syncID == history.id(2, n) }!
//!     }
//!     private func key(_ kind: Int, _ n: Int) -> String { history.id(kind, n).uuidString }
//!
//!     // MARK: What the user does
//!
//!     func addTopic(_ n: Int, _ title: String) {
//!         let topic = Topic(name: title, createdAt: history.clock.date)
//!         topic.syncID = history.id(1, n)
//!         context.insert(topic)
//!         try! context.save()
//!         log("addTopic", ["id": key(1, n), "name": title, "color": topic.colorHex])
//!     }
//!     func rename(_ n: Int, _ title: String) {
//!         topic(n).name = title
//!         try! context.save()
//!         log("renameTopic", ["id": key(1, n), "name": title])
//!     }
//!     func deleteTopic(_ n: Int) {
//!         if let current = engine.currentTask, current.topic == topic(n) { engine.currentTask = nil }
//!         context.delete(topic(n))
//!         try! context.save()
//!         log("deleteTopic", ["id": key(1, n)])
//!     }
//!     func merge(_ source: Int, into target: Int) {
//!         try! TopicMerger.merge(topic(source), into: topic(target), context: context, defaults: defaults)
//!         log("mergeTopic", ["id": key(1, source), "into": key(1, target)])
//!     }
//!     func addTask(_ n: Int, _ title: String, in topicN: Int, deadline: Int? = nil) {
//!         let task = TodoTask(title: title, estimatedSessions: 2, topic: topic(topicN),
//!                             deadline: deadline.map { Date(timeIntervalSince1970: Double($0) / 1000) },
//!                             createdAt: history.clock.date)
//!         task.syncID = history.id(2, n)
//!         context.insert(task)
//!         try! context.save()
//!         log("addTask", ["id": key(2, n), "title": title, "topic": key(1, topicN), "estimate": 2,
//!                         "deadline": deadline as Any? ?? NSNull()])
//!     }
//!     func edit(_ n: Int, title: String? = nil, estimate: Int? = nil, topic topicN: Int? = nil, deadline: Int?? = nil) {
//!         let task = task(n)
//!         var fields: [String: Any] = ["id": key(2, n)]
//!         if let title { task.title = title; fields["title"] = title }
//!         if let estimate { task.estimatedSessions = estimate; fields["estimate"] = estimate }
//!         if let topicN { task.topic = topic(topicN); fields["topic"] = key(1, topicN) }
//!         if let deadline {
//!             task.deadline = deadline.map { Date(timeIntervalSince1970: Double($0) / 1000) }
//!             fields["deadline"] = deadline as Any? ?? NSNull()
//!         }
//!         try! context.save()
//!         log("editTask", fields)
//!     }
//!     func done(_ n: Int, _ done: Bool = true) {
//!         task(n).setDone(done, at: history.clock.date)
//!         try! context.save()
//!         log("setDone", ["id": key(2, n), "done": done])
//!     }
//!     func deleteTask(_ n: Int) {
//!         if engine.currentTask == task(n) { engine.currentTask = nil }
//!         context.delete(task(n))
//!         try! context.save()
//!         log("deleteTask", ["id": key(2, n)])
//!     }
//!     func goal(_ kind: DailyGoal.Kind, _ target: Int) {
//!         goals.setGoal(DailyGoal(kind: kind, target: target), now: history.clock.date)
//!         log("setGoal", ["kind": kind.rawValue, "target": target])
//!     }
//!     func set(_ key: String, _ value: SyncValue) {
//!         switch (key, value) {
//!         case ("goals.dayStartHour", .int(let hour)): goals.dayStartHour = hour
//!         case ("rewards.menuBarIcon", .string(let id)): rewards.select(MenuBarIcon.with(id: id)!)
//!         default: SyncedSetting.all.first { $0.key == key }!.write(value, to: defaults)
//!         }
//!         log("setSetting", ["key": key, "value": plain(value)])
//!     }
//!     func startFocus(_ n: Int) { engine.startFocus(on: task(n)); log("startFocus", ["id": key(2, n)]) }
//!     func select(_ n: Int) { engine.currentTask = task(n); log("selectTask", ["id": key(2, n)]) }
//!     func tick() { engine.tick(); log("tick") }
//!     func abandon() { engine.abandon(); log("abandon") }
//!     /// A completed session, and the break after it stopped at once.
//!     func focus(_ n: Int) { startFocus(n); history.wait(minutes: 25); tick(); abandon() }
//!
//!     // MARK: Sync
//!
//!     func enable() async { await pass { await self.controller.enable(folder: self.history.folder) } }
//!     func sync() async { await pass { await self.controller.syncNow() } }
//!     func choose(thisMac: Bool) async { await pass(choice: thisMac) { await self.controller.resolveFirstSync(useThisMac: thisMac) } }
//!     func disable() { controller.disable(); log("disable") }
//!     func cancelFirstSync() { controller.cancelFirstSync(); log("cancelFirstSync") }
//!     func remove(_ other: ScenarioMac) { try! controller.removeDevice(other.id); log("removeDevice") }
//!     func loseBaseline() { try! FileManager.default.removeItem(at: baseline); log("loseBaseline") }
//!
//!     private func pass(choice: Bool? = nil, _ run: () async -> Void) async {
//!         let names = (try? FileManager.default.contentsOfDirectory(atPath: history.devices.path).sorted()) ?? []
//!         let others = names.filter { $0.hasSuffix(".json") && $0 != "\(id).json" }
//!         let inputs = others.map { history.text(of: $0) }
//!         let incomplete = names.contains { $0.hasSuffix(".icloud") && !$0.contains(id) }
//!         let station = defaults.string(forKey: "radio.selectedStationID")
//!         let title = engine.isActive ? engine.currentTask?.title : nil
//!         await run()
//!         var step: [String: Any] = ["files": inputs, "incomplete": incomplete, "radioIsStopped": radio.stopped]
//!         if let choice { step["choice"] = choice }
//!         switch controller.status {
//!         case .synced: step["outcome"] = "done"
//!         case .waitingForDownload: step["outcome"] = "waiting"
//!         case .awaitingChoice(let differences): step["outcome"] = "choice"; step["differences"] = differences.count
//!         default: fatalError("\(history.name): \(controller.status)")
//!         }
//!         let after = defaults.string(forKey: "radio.selectedStationID")
//!         if let after, after != station { step["station"] = after }
//!         if let title, engine.currentTask == nil { step["deletedTitle"] = title }
//!         step["devices"] = controller.devices.map {
//!             ["id": $0.deviceID, "name": history.hide($0.deviceName), "exportedAt": Int(($0.exportedAt.timeIntervalSince1970 * 1000).rounded()),
//!              "isStale": $0.isStale] as [String: Any]
//!         }
//!         step["unreadable"] = others.indices.filter { n in controller.notes.contains { $0.hasPrefix("Couldn't read \(others[n])") } }
//!         step["newer"] = controller.notes.filter { $0.contains("uses a newer TuneNook") }.count
//!         // The name of this Mac is not for the file.
//!         let own = history.devices.appendingPathComponent("\(id).json")
//!         step["file"] = (try? Data(contentsOf: own)).map { _ in history.text(of: "\(id).json") } as Any? ?? NSNull()
//!         step["appVersion"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
//!         step["deviceName"] = history.hide(controller.deviceName, of: id)
//!         step["state"] = state()
//!         log("pass", step)
//!         history.wait(minutes: 1)
//!     }
//!
//!     private func plain(_ value: SyncValue) -> Any {
//!         switch value {
//!         case .int(let n): n
//!         case .bool(let on): on
//!         case .string(let text): text
//!         case .null: NSNull()
//!         }
//!     }
//!     private func ms(_ date: Date) -> Int { Int((date.timeIntervalSince1970 * 1000).rounded()) }
//!
//!     /// What the user sees.
//!     private func state() -> [String: Any] {
//!         func sorted(_ rows: [[String: Any]]) -> [[String: Any]] { rows.sorted { ($0["id"] as! String) < ($1["id"] as! String) } }
//!         var settings: [String: Any] = [:]
//!         for setting in SyncedSetting.all { settings[setting.key] = plain(setting.read(from: defaults)) }
//!         settings["goals.dayStartHour"] = goals.dayStartHour
//!         settings["rewards.menuBarIcon"] = rewards.selectedIconID
//!         return [
//!             "topics": sorted(try! context.fetch(FetchDescriptor<Topic>()).map {
//!                 ["id": $0.syncID.uuidString, "name": $0.name, "color": $0.colorHex, "createdAt": ms($0.createdAt)]
//!             }),
//!             "tasks": sorted(try! context.fetch(FetchDescriptor<TodoTask>()).map {
//!                 ["id": $0.syncID.uuidString, "title": $0.title, "estimate": $0.estimatedSessions, "done": $0.isDone,
//!                  "createdAt": ms($0.createdAt), "completedAt": $0.completedAt.map(ms) as Any? ?? NSNull(),
//!                  "deadline": $0.deadline.map(ms) as Any? ?? NSNull(), "topic": $0.topic?.syncID.uuidString as Any? ?? NSNull()]
//!             }),
//!             "sessions": sorted(try! context.fetch(FetchDescriptor<FocusSession>()).map {
//!                 ["id": $0.syncID.uuidString, "kind": $0.kindRaw, "startedAt": ms($0.startedAt), "endedAt": ms($0.endedAt),
//!                  "activeSeconds": $0.activeSeconds, "completed": $0.completed,
//!                  "task": $0.task?.syncID.uuidString as Any? ?? NSNull()]
//!             }),
//!             "goals": goals.history.entries.map {
//!                 ["day": ms($0.effectiveFrom), "kind": $0.goal.kind.rawValue, "target": $0.goal.target] as [String: Any]
//!             },
//!             "settings": settings,
//!             "icons": rewards.unlockedIDs.sorted(),
//!             "currentTask": engine.currentTask?.syncID.uuidString as Any? ?? NSNull(),
//!         ]
//!     }
//! }
//!
//! /// Two Macs, their folder, and everything that happened.
//! @MainActor final class History {
//!     let name: String, clock = ScenarioClock(), root: URL
//!     var steps: [[String: Any]] = [], texts: [String] = [], nextSession = 1
//!     var folder: URL { root.appendingPathComponent("folder", isDirectory: true) }
//!     var devices: URL { folder.appendingPathComponent("devices", isDirectory: true) }
//!     private(set) var a: ScenarioMac!, b: ScenarioMac!
//!
//!     init(_ name: String) throws {
//!         self.name = name
//!         root = FileManager.default.temporaryDirectory.appendingPathComponent("scenario-\(UUID().uuidString)")
//!         try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
//!         a = try ScenarioMac("A", self)
//!         b = try ScenarioMac("B", self)
//!     }
//!     func id(_ kind: Int, _ n: Int) -> UUID { UUID(uuidString: String(format: "%08d-0000-4000-8000-%012d", kind, n))! }
//!     func wait(minutes: Int) { clock.ms += minutes * 60_000 }
//!     func wait(days: Int) { clock.ms += days * 86_400_000 }
//!
//!     /// This computer's name, which both Macs have, becomes that of the Mac.
//!     func hide(_ text: String, of id: String? = nil) -> String {
//!         guard text == a.controller.deviceName else { return text }
//!         return id.map { "Mac \($0.first!)" } ?? "Mac"
//!     }
//!     /// The place in `texts` of a file's text.
//!     func text(of file: String) -> Int {
//!         var text = String(decoding: try! Data(contentsOf: devices.appendingPathComponent(file)), as: UTF8.self)
//!         let host = String(decoding: try! JSONEncoder().encode(a.controller.deviceName), as: UTF8.self)
//!         text = text.replacingOccurrences(of: "\"deviceName\":\(host)", with: "\"deviceName\":\"Mac \(file.first!)\"")
//!         if let place = texts.firstIndex(of: text) { return place }
//!         texts.append(text)
//!         return texts.count - 1
//!     }
//!
//!     // MARK: A third Mac, given as its file
//!
//!     func c(_ settings: [String: SyncSetting] = [:], goals: [SyncGoal] = [], icons: [String] = [], format: Int = 1,
//!            topics: [SyncTopic] = []) {
//!         let snapshot = DeviceSnapshot(
//!             formatVersion: format, deviceID: "CCCCCCCC-0000-4000-8000-000000000000", deviceName: "Mac C", appVersion: "9.0",
//!             exportedAt: clock.date, topics: topics, tasks: [], sessions: [], settings: settings, goals: goals, unlockedIcons: icons)
//!         try! FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
//!         try! snapshot.encoded().write(to: devices.appendingPathComponent("\(snapshot.deviceID).json"))
//!     }
//!     func setting(_ value: SyncValue, ago: Int = 0, gone: Bool = false) -> SyncSetting {
//!         SyncSetting(value: value, meta: meta(ago: ago, gone: gone))
//!     }
//!     func meta(ago: Int = 0, gone: Bool = false) -> SyncMeta {
//!         SyncMeta(modifiedAt: Date(timeIntervalSince1970: Double(clock.ms - ago) / 1000),
//!                  modifiedBy: "CCCCCCCC-0000-4000-8000-000000000000", deleted: gone)
//!     }
//!     func raw(_ name: String) -> URL { devices.appendingPathComponent(name) }
//!     func half(_ mac: ScenarioMac) -> Data {
//!         let file = raw("\(mac.id).json"), whole = try! Data(contentsOf: file)
//!         try! whole.prefix(whole.count / 2).write(to: file)
//!         return whole
//!     }
//! }
//!
//! @MainActor struct TemporarySyncScenarios {
//!     /// Both Macs know topics 1 and 2, tasks 1 (in 1) and 2 (in 2), and a session of task 1.
//!     static func together(_ h: History) async {
//!         h.a.addTopic(1, "Work"); h.a.addTask(1, "Report", in: 1); h.a.focus(1)
//!         h.b.addTopic(2, "Home"); h.b.addTask(2, "Dishes", in: 2)
//!         await h.a.enable(); await h.b.enable(); await h.a.sync(); await h.b.sync()
//!     }
//!
//!     static let scenarios: [(String, @MainActor (History) async -> Void)] = [
//!         ("a first sync with no differences", { h in
//!             await together(h)
//!             await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a first sync keeping this Mac's", { h in
//!             h.a.set("timer.focusMinutes", .int(50)); h.a.goal(.sessions, 6); h.a.set("celebrations.level", .string("off"))
//!             h.b.set("timer.focusMinutes", .int(30)); h.b.goal(.minutes, 90); h.b.addTopic(1, "Home")
//!             await h.a.enable(); await h.b.enable()
//!             h.b.addTask(1, "While choosing", in: 1)
//!             await h.b.choose(thisMac: true)
//!             await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a first sync keeping the other Mac's", { h in
//!             h.a.set("timer.focusMinutes", .int(50)); h.a.goal(.sessions, 6); h.a.set("goals.dayStartHour", .int(4))
//!             h.a.set("away.pauseOnLock", .bool(false)); h.a.set("music.breakStationID", .string("jazz"))
//!             h.b.set("timer.focusMinutes", .int(30)); h.b.goal(.minutes, 90)
//!             await h.a.enable(); await h.b.enable(); await h.b.choose(thisMac: false)
//!             await h.a.sync(); await h.b.sync()
//!         }),
//!         ("both edit the same records", { h in
//!             await together(h)
//!             h.a.edit(1, title: "Report A", estimate: 5); h.a.rename(2, "Home A"); await h.a.sync()
//!             h.b.edit(1, title: "Report B"); h.b.done(2); h.b.rename(2, "Home B"); await h.b.sync()
//!             await h.a.sync(); await h.b.sync()
//!             h.b.done(2, false); h.b.edit(2, topic: 1, deadline: .some(h.clock.ms + 86_400_000)); await h.b.sync()
//!             h.a.edit(2, title: "Dishes A"); await h.a.sync(); await h.b.sync()
//!             h.a.edit(2, deadline: .some(nil)); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("an edit after a delete", { h in
//!             await together(h)
//!             h.a.deleteTask(1); await h.a.sync()
//!             h.b.edit(1, title: "Still wanted"); await h.b.sync()
//!             await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a delete after an edit", { h in
//!             await together(h)
//!             h.b.edit(1, title: "Edited"); await h.b.sync()
//!             h.a.deleteTask(1); await h.a.sync(); await h.b.sync(); await h.a.sync()
//!         }),
//!         ("a deleted topic gets a task elsewhere", { h in
//!             await together(h)
//!             h.a.addTask(3, "Also gone", in: 1); await h.a.sync(); await h.b.sync()
//!             h.a.deleteTopic(1); await h.a.sync()
//!             h.b.addTask(4, "Too late", in: 1); h.b.focus(4); await h.b.sync()
//!             await h.a.sync(); await h.b.sync(); await h.a.sync()
//!         }),
//!         ("a deleted topic comes back", { h in
//!             await together(h)
//!             h.a.deleteTopic(1); await h.a.sync()
//!             h.b.rename(1, "Work again"); h.b.addTask(3, "New", in: 1); await h.b.sync()
//!             await h.a.sync(); await h.b.sync()
//!             h.a.edit(3, title: "New A"); h.a.deleteTopic(1); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a merged topic gets a task elsewhere", { h in
//!             await together(h)
//!             h.a.merge(1, into: 2); await h.a.sync()
//!             h.b.addTask(3, "Late", in: 1); h.b.edit(1, estimate: 7); await h.b.sync()
//!             await h.a.sync(); await h.b.sync()
//!             h.a.edit(3, title: "Late A"); await h.a.sync(); await h.b.sync()
//!             h.a.deleteTask(3); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("chains of merges", { h in
//!             await together(h)
//!             h.a.addTopic(3, "Third"); h.a.addTopic(4, "Fourth"); h.a.addTask(5, "In third", in: 3)
//!             await h.a.sync(); await h.b.sync()
//!             h.a.merge(1, into: 2); await h.a.sync()
//!             h.b.addTask(3, "Late", in: 1); await h.b.sync()
//!             h.a.merge(2, into: 3); await h.a.sync()
//!             await h.b.sync(); await h.a.sync()
//!             // Two at once: neither has been heard of.
//!             h.b.addTopic(5, "Fifth"); await h.b.sync(); await h.a.sync()
//!             h.b.merge(3, into: 4); h.b.merge(4, into: 5); await h.b.sync()
//!             await h.a.sync(); await h.b.sync()
//!             h.a.deleteTopic(5); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a merged topic comes back", { h in
//!             await together(h)
//!             h.a.merge(1, into: 2); await h.a.sync()
//!             h.b.rename(1, "Work B"); await h.b.sync()
//!             await h.a.sync(); await h.b.sync()
//!             h.a.deleteTopic(1); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("goals", { h in
//!             await together(h)
//!             h.a.goal(.minutes, 60); await h.a.sync()
//!             h.b.goal(.sessions, 3); await h.b.sync(); await h.a.sync()
//!             h.wait(days: 1)
//!             h.a.goal(.minutes, 90); await h.a.sync(); await h.b.sync()
//!             // Back to yesterday's goal, which leaves no entry for today.
//!             h.b.goal(.sessions, 3); await h.b.sync(); await h.a.sync()
//!             h.a.goal(.minutes, 90); await h.a.sync()
//!             h.b.goal(.minutes, 45); await h.b.sync(); await h.a.sync()
//!             h.a.set("goals.dayStartHour", .int(4)); h.a.goal(.minutes, 75); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a newer Mac's settings and icons", { h in
//!             h.c(["future.key": h.setting(.string("x")), "future.null": h.setting(.null), "timer.focusMinutes": h.setting(.int(40))],
//!                 icons: ["future-icon", "timer"])
//!             await h.a.enable(); await h.a.choose(thisMac: false)
//!             await h.b.enable(); await h.b.choose(thisMac: false)
//!             h.a.set("timer.focusMinutes", .int(45)); await h.a.sync()
//!             h.c(["future.key": h.setting(.int(2)), "future.gone": h.setting(.int(1), gone: true)], icons: [])
//!             await h.a.sync(); await h.b.sync(); await h.a.sync()
//!         }),
//!         ("values this version does not take", { h in
//!             await together(h)
//!             h.a.set("timer.longBreakMinutes", .int(20)); await h.a.sync(); await h.b.sync()
//!             h.c(["timer.longBreakMinutes": h.setting(.string("long")), "away.idleMinutes": h.setting(.null),
//!                  "goals.dayStartHour": h.setting(.null), "timer.autoStartFocus": h.setting(.bool(true), gone: true),
//!                  "music.breakAction": h.setting(.string("dance")), "timer.shortBreakMinutes": h.setting(.int(900))])
//!             await h.a.sync(); await h.a.sync(); await h.b.sync(); await h.a.sync(); await h.a.sync()
//!         }),
//!         ("a goal this version does not know", { h in
//!             await together(h)
//!             h.a.goal(.minutes, 60); await h.a.sync()
//!             h.c(goals: [SyncGoal(day: h.clock.date.addingTimeInterval(-5 * 86_400), meta: h.meta(), kind: "pages", target: 10)])
//!             await h.a.sync(); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a station chosen while the radio plays", { h in
//!             await together(h)
//!             h.a.set("radio.selectedStationID", .string("lofi")); await h.a.sync()
//!             h.b.radio.stopped = false; await h.b.sync(); await h.b.sync(); await h.a.sync()
//!             h.b.radio.stopped = true; await h.b.sync(); await h.b.sync(); await h.a.sync()
//!         }),
//!         ("a first sync while the radio plays", { h in
//!             h.a.set("radio.selectedStationID", .string("lofi")); h.b.set("radio.selectedStationID", .string("jazz"))
//!             await h.a.enable()
//!             h.b.radio.stopped = false
//!             await h.b.enable(); await h.b.choose(thisMac: false); await h.b.sync(); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("no station after a first sync", { h in
//!             h.a.set("timer.autoStartFocus", .bool(true)); h.b.set("radio.selectedStationID", .string("jazz"))
//!             await h.a.enable(); await h.b.enable(); await h.b.choose(thisMac: false); await h.b.sync(); await h.a.sync()
//!         }),
//!         ("an icon that is not unlocked", { h in
//!             await together(h)
//!             h.b.set("rewards.menuBarIcon", .string("timer")); await h.b.sync(); await h.a.sync()
//!             h.c(["rewards.menuBarIcon": h.setting(.string("crown"))]); await h.a.sync(); await h.a.sync(); await h.b.sync()
//!             h.c(["rewards.menuBarIcon": h.setting(.string("crown"))], icons: ["crown"]); await h.a.sync(); await h.b.sync()
//!             h.c(["rewards.menuBarIcon": h.setting(.string("future-icon"))], icons: ["future-icon"])
//!             await h.a.sync(); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a task deleted under a running timer", { h in
//!             await together(h)
//!             h.b.startFocus(1); h.a.deleteTask(1); await h.a.sync(); await h.b.sync()
//!             h.b.abandon(); await h.b.sync(); await h.a.sync()
//!             // Hidden is as good as deleted, in a break too.
//!             h.b.focus(2); await h.b.sync(); await h.a.sync()
//!             h.b.startFocus(2); h.a.deleteTopic(2); await h.a.sync()
//!             h.b.edit(2, title: "Dishes, all of them"); h.wait(minutes: 25); h.b.tick(); await h.b.sync(); await h.a.sync()
//!         }),
//!         ("a task deleted under an idle timer", { h in
//!             await together(h)
//!             h.b.select(1); h.a.deleteTask(1); await h.a.sync(); await h.b.sync()
//!             h.b.select(2); h.a.edit(2, title: "Dishes again"); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a delete of more than 90 days ago", { h in
//!             await together(h)
//!             h.a.deleteTask(1); h.a.merge(2, into: 1); await h.a.sync(); await h.b.sync()
//!             h.b.addTask(3, "Late", in: 1); await h.b.sync()
//!             h.wait(days: 60); await h.a.sync(); await h.b.sync()
//!             h.wait(days: 31); await h.a.sync(); await h.b.sync(); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a merge of more than 90 days ago", { h in
//!             await together(h)
//!             h.a.merge(1, into: 2); await h.a.sync()
//!             h.b.addTask(3, "Late", in: 1); h.b.focus(3); await h.b.sync(); await h.a.sync()
//!             h.wait(days: 60); await h.a.sync(); await h.b.sync()
//!             // Nobody shows task 3 any more, and both still have it.
//!             h.wait(days: 31); await h.a.sync(); await h.b.sync(); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a Mac that was off for 95 days", { h in
//!             await together(h)
//!             h.a.deleteTask(1); await h.a.sync()
//!             h.wait(days: 60); await h.a.sync()
//!             h.wait(days: 35); await h.a.sync()
//!             await h.b.sync(); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("an unreadable file", { h in
//!             h.a.addTopic(1, "Work"); await h.a.enable()
//!             var whole = h.half(h.a)
//!             await h.b.enable()
//!             try! whole.write(to: h.raw("\(h.a.id).json")); await h.b.sync(); await h.a.sync()
//!             h.a.rename(1, "Office"); await h.a.sync()
//!             whole = h.half(h.a); await h.b.sync()
//!             try! whole.write(to: h.raw("\(h.a.id).json")); await h.b.sync()
//!         }),
//!         ("a file still in iCloud", { h in
//!             h.a.set("timer.focusMinutes", .int(50)); await h.a.enable()
//!             let placeholder = h.raw(".CCCCCCCC-0000-4000-8000-000000000000.json.icloud")
//!             try! Data().write(to: placeholder)
//!             await h.b.enable(); await h.a.sync()
//!             try! FileManager.default.removeItem(at: placeholder)
//!             await h.b.sync(); await h.b.choose(thisMac: true); await h.a.sync()
//!             try! Data().write(to: placeholder)
//!             h.a.addTopic(1, "Work"); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("a file of a newer format", { h in
//!             h.c(["timer.focusMinutes": h.setting(.int(40))], format: 2)
//!             await together(h)
//!         }),
//!         ("nothing new for a day", { h in
//!             await together(h)
//!             await h.a.sync(); await h.b.sync()
//!             h.wait(minutes: 1_430); await h.a.sync(); await h.b.sync()
//!             h.wait(minutes: 10); await h.a.sync(); await h.b.sync(); await h.a.sync()
//!         }),
//!         ("sync turned off and on", { h in
//!             await together(h)
//!             h.a.disable(); h.a.edit(1, title: "Offline"); h.a.addTask(3, "Offline too", in: 1)
//!             h.b.deleteTopic(2); await h.b.sync()
//!             await h.a.enable(); await h.b.sync()
//!         }),
//!         ("a first sync cancelled", { h in
//!             h.a.set("timer.focusMinutes", .int(50)); h.b.addTopic(1, "Home")
//!             await h.a.enable(); await h.b.enable(); h.b.cancelFirstSync()
//!             h.b.addTask(1, "Later", in: 1); await h.b.enable(); await h.b.choose(thisMac: false); await h.a.sync()
//!         }),
//!         ("a device removed", { h in
//!             await together(h)
//!             h.a.remove(h.b); await h.a.sync()
//!             h.b.edit(2, title: "Back"); await h.b.sync(); await h.a.sync()
//!         }),
//!         ("a baseline lost", { h in
//!             await together(h)
//!             h.a.goal(.minutes, 60); await h.a.sync(); await h.b.sync()
//!             h.b.deleteTask(1); await h.b.sync(); await h.a.sync()
//!             h.a.merge(2, into: 1); await h.a.sync()
//!             h.a.loseBaseline(); await h.a.sync(); await h.b.sync(); await h.a.sync()
//!         }),
//!         ("changes that end where they began, or before anyone heard", { h in
//!             await together(h)
//!             h.a.edit(1, title: "Changed"); h.a.edit(1, title: "Report"); h.a.set("timer.focusMinutes", .int(30))
//!             h.a.set("timer.focusMinutes", .int(25)); await h.a.sync()
//!             h.a.addTopic(3, "Short"); h.a.addTask(3, "Lived", in: 3); h.a.deleteTask(3); h.a.deleteTopic(3); await h.a.sync()
//!             h.a.edit(1, title: "Renamed", estimate: 9); h.a.deleteTask(1); await h.a.sync(); await h.b.sync()
//!             h.a.edit(2, topic: 1); h.a.rename(2, "Empty"); h.a.merge(2, into: 1); h.a.deleteTopic(1); await h.a.sync()
//!             h.a.goal(.minutes, 60); h.a.goal(.minutes, 120); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("changes some time before the pass", { h in
//!             await together(h)
//!             h.a.edit(1, title: "Early"); h.wait(minutes: 5); h.a.rename(2, "Early too"); h.wait(minutes: 5)
//!             h.a.set("timer.focusMinutes", .int(50)); h.a.goal(.sessions, 5); h.wait(minutes: 5); h.a.focus(1); h.wait(minutes: 5)
//!             await h.a.sync(); await h.b.sync()
//!             h.b.deleteTopic(1); h.wait(minutes: 5); await h.b.sync(); await h.a.sync(); await h.b.sync()
//!         }),
//!         ("deletes while sync is off for 100 days", { h in
//!             await together(h)
//!             h.a.addTopic(3, "Gone"); h.a.addTask(3, "Gone too", in: 3); h.a.addTask(4, "Deleted", in: 1)
//!             await h.a.sync(); await h.b.sync()
//!             h.a.disable(); h.a.deleteTopic(3); h.a.deleteTask(4); h.a.merge(2, into: 1)
//!             h.wait(days: 100); await h.b.sync(); await h.a.enable(); await h.b.sync(); await h.a.sync()
//!         }),
//!         ("deletes sent after 80 days to a Mac that is back after 100", { h in
//!             await together(h)
//!             h.a.addTopic(3, "Gone"); h.a.addTask(3, "Gone too", in: 3); h.a.addTask(4, "Deleted", in: 1)
//!             await h.a.sync(); await h.b.sync()
//!             h.a.disable(); h.a.deleteTopic(3); h.a.deleteTask(4); h.a.merge(2, into: 1)
//!             h.wait(days: 80); await h.a.enable(); h.wait(days: 20); await h.b.sync(); await h.a.sync(); await h.b.sync()
//!         }),
//!     ]
//!
//!     @Test func write() async throws {
//!         NSTimeZone.default = TimeZone(identifier: "America/New_York")!
//!         var result: [[String: Any]] = []
//!         for (name, run) in Self.scenarios {
//!             let history = try History(name)
//!             await run(history)
//!             result.append(["name": name, "texts": history.texts, "steps": history.steps])
//!             try? FileManager.default.removeItem(at: history.root)
//!         }
//!         let json: [String: Any] = ["timeZone": Calendar.current.timeZone.identifier, "scenarios": result]
//!         let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
//!         let file = FileManager.default.temporaryDirectory.appendingPathComponent("sync_scenarios.json")
//!         try (data + Data("\n".utf8)).write(to: file)
//!         print("GOLDEN \(file.path) \(data.count) bytes, \(result.count) scenarios")
//!     }
//! }
//! ```

#![allow(clippy::unwrap_used, clippy::panic, clippy::indexing_slicing)]

use std::cell::RefCell;
use std::collections::BTreeSet;
use std::path::PathBuf;

use rusqlite::{Connection, params};
use serde::Deserialize;
use serde_json::{Value, json};
use tempfile::TempDir;
use tunenook_core::core::{
    Core, GoalKind, NewTask, OpenConfig, SettingKey, SettingValue, TaskPatch,
};
use tunenook_core::sync::{DeviceSnapshot, SyncEffect, SyncMeta, SyncPassInput, SyncPassOutcome};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Golden {
    time_zone: String,
    scenarios: Vec<Scenario>,
}

#[derive(Deserialize)]
struct Scenario {
    name: String,
    /// The text of every file, which the passes point into.
    texts: Vec<String>,
    steps: Vec<Step>,
}

#[derive(Deserialize)]
struct Step {
    mac: String,
    now: i64,
    op: String,
    /// The sessions saved since the last step, in order.
    #[serde(default)]
    sessions: Vec<String>,
    #[serde(flatten)]
    fields: Value,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Pass {
    files: Vec<usize>,
    incomplete: bool,
    radio_is_stopped: bool,
    choice: Option<bool>,
    app_version: String,
    device_name: String,
    outcome: String,
    /// What the folder then had of this Mac.
    file: Option<usize>,
    unreadable: Vec<u32>,
    newer: usize,
    devices: Vec<Device>,
    differences: Option<usize>,
    station: Option<String>,
    deleted_title: Option<String>,
    state: Value,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Device {
    id: String,
    exported_at: i64,
    is_stale: bool,
}

/// A Mac whose files are, from one step on, compared without the times of its own changes.
struct StampedEarlier {
    scenario: &'static str,
    mac: &'static str,
    from_step: usize,
}

/// All of them. The version before the core stamps an edit in the next pass, a core when it is made,
/// so they differ where time passes in between: Decision 4 of the plan. Everything else in these
/// files is compared, the stamps of deletes too, and the time of an edit has to be that of a step
/// since the Mac's last pass.
///
/// One more difference is known, which no scenario has: a session whose stamp is ahead of this
/// Mac's clock keeps the ID of its task in the file when the task is deleted here. The test
/// `a_session_stamped_ahead_keeps_its_deleted_task_in_the_file` of the pass holds it.
const STAMPED_EARLIER: [StampedEarlier; 8] = [
    // A task is added 25 minutes before, as a focus session on it follows.
    StampedEarlier {
        scenario: "a deleted topic gets a task elsewhere",
        mac: "B",
        from_step: 20,
    },
    // A task is added 25 minutes before, as a focus session on it follows.
    StampedEarlier {
        scenario: "a merge of more than 90 days ago",
        mac: "B",
        from_step: 17,
    },
    // A task is renamed 25 minutes before, while the timer runs.
    StampedEarlier {
        scenario: "a task deleted under a running timer",
        mac: "B",
        from_step: 28,
    },
    // A task is renamed and one added a minute before, while sync is off.
    StampedEarlier {
        scenario: "sync turned off and on",
        mac: "A",
        from_step: 16,
    },
    // A task, a topic, a setting, a goal and sessions, 5 to 45 minutes before.
    StampedEarlier {
        scenario: "changes some time before the pass",
        mac: "A",
        from_step: 18,
    },
    // A topic is deleted with its task 5 minutes before, and the task's session loses its task: an
    // edit of the session.
    StampedEarlier {
        scenario: "changes some time before the pass",
        mac: "B",
        from_step: 21,
    },
    // A merge moves a task 100 days before.
    StampedEarlier {
        scenario: "deletes while sync is off for 100 days",
        mac: "A",
        from_step: 21,
    },
    // A merge moves a task 80 days before.
    StampedEarlier {
        scenario: "deletes sent after 80 days to a Mac that is back after 100",
        mac: "A",
        from_step: 20,
    },
];

/// The three files with another `exportedAt`, by scenario, Mac and step. The file just read from the
/// other Mac has this one's edits as the version before the core stamped them, later than the core
/// did. To the core these are news, so it gives its file a new time where that version kept the old
/// one. The other Mac would have sent them as the core stamped them, and the file had kept its time.
const EXPORTED_LATER: [(&str, &str, usize); 3] = [
    ("a deleted topic gets a task elsewhere", "B", 22),
    ("changes some time before the pass", "B", 23),
    ("deletes while sync is off for 100 days", "A", 23),
];

/// One Mac of a scenario, on the core.
struct Mac<'a> {
    scenario: &'a Scenario,
    id: String,
    path: PathBuf,
    core: Core,
    /// The edits whose time a file had earlier than the recorded one: the record and both times.
    given: RefCell<BTreeSet<(String, i64, i64)>>,
    _dir: TempDir,
}

impl<'a> Mac<'a> {
    fn new(scenario: &'a Scenario, name: &str, time_zone: &str) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("tunenook.sqlite");
        let id = format!("{}-0000-4000-8000-000000000000", name.repeat(8));
        let core = Core::open(OpenConfig {
            db_path: path.to_str().unwrap().to_owned(),
            device_id: id.clone(),
            time_zone: time_zone.to_owned(),
            utc_offset_seconds: 0,
            first_weekday: 1,
            now_ms: 1_800_000_000_000,
        })
        .unwrap();
        Self {
            scenario,
            id,
            path,
            core,
            given: RefCell::default(),
            _dir: dir,
        }
    }

    fn raw(&self) -> Connection {
        Connection::open(&self.path).unwrap()
    }

    /// Gives a new row the ID it has in the scenario.
    fn rename(&self, table: &str, from: &str, to: &str) {
        let raw = self.raw();
        for table in [table.to_owned(), format!("published_{table}")] {
            if table != "published_sessions" {
                let sql = format!("UPDATE {table} SET id = ?2 WHERE id = ?1");
                raw.execute(&sql, [from, to]).unwrap();
            }
        }
    }

    fn rename_sessions(&self, ids: &[String]) {
        let sql = "SELECT id FROM sessions WHERE id NOT LIKE '00000003-%' ORDER BY rowid";
        let new = strings(&self.raw(), sql);
        assert_eq!(new.len(), ids.len(), "sessions saved");
        for (from, to) in new.iter().zip(ids) {
            self.rename("sessions", from, to);
        }
    }

    fn run(&self, n: usize) {
        let step = &self.scenario.steps[n];
        let (core, now) = (&self.core, step.now);
        let text = |key: &str| step.fields[key].as_str().unwrap();
        let optional_text = |key: &str| step.fields[key].as_str().map(str::to_owned);
        match step.op.as_str() {
            "addTopic" => {
                let topic = core.add_topic(text("name"), text("color"), now).unwrap();
                self.rename("topics", &topic.id, text("id"));
            }
            "renameTopic" => {
                core.update_topic(text("id"), Some(text("name")), None, now)
                    .unwrap();
            }
            "deleteTopic" => core.delete_topic(text("id"), now).unwrap(),
            "mergeTopic" => core.merge_topic(text("id"), text("into"), now).unwrap(),
            "addTask" => {
                let task = NewTask {
                    title: text("title").to_owned(),
                    estimated_sessions: step.fields["estimate"].as_i64().unwrap(),
                    topic_id: text("topic").to_owned(),
                    deadline_ms: step.fields["deadline"].as_i64(),
                };
                let task = core.add_task(task, now).unwrap();
                self.rename("tasks", &task.id, text("id"));
            }
            "editTask" => {
                let patch = TaskPatch {
                    title: optional_text("title"),
                    estimated_sessions: step.fields["estimate"].as_i64(),
                    topic_id: optional_text("topic"),
                    deadline_ms: step.fields.get("deadline").map(Value::as_i64),
                    is_done: None,
                };
                core.update_task(text("id"), patch, now).unwrap();
            }
            "setDone" => {
                let done = step.fields["done"].as_bool().unwrap();
                core.set_task_done(text("id"), done, now).unwrap();
            }
            "deleteTask" => core.delete_task(text("id"), now).unwrap(),
            "setGoal" => {
                let kind = match text("kind") {
                    "minutes" => GoalKind::Minutes,
                    "sessions" => GoalKind::Sessions,
                    other => panic!("{other}"),
                };
                let target = step.fields["target"].as_u64().unwrap();
                core.set_goal(kind, target.try_into().unwrap(), now)
                    .unwrap();
            }
            "setSetting" => {
                let value = match &step.fields["value"] {
                    Value::Bool(on) => SettingValue::Bool(*on),
                    Value::String(text) => SettingValue::Text(text.clone()),
                    number => SettingValue::Int(number.as_i64().unwrap()),
                };
                core.set_setting(setting_key(text("key")), value, now)
                    .unwrap();
            }
            "startFocus" => drop(core.timer_start_focus(text("id"), now).unwrap()),
            "selectTask" => drop(core.timer_set_current_task(Some(text("id"))).unwrap()),
            "tick" => drop(core.timer_tick(now).unwrap()),
            "abandon" => drop(core.timer_abandon(now).unwrap()),
            // As the core's own `sync_forget_baseline`, which only its unit tests can call.
            "loseBaseline" => self
                .raw()
                .execute_batch(
                    "DELETE FROM meta WHERE key LIKE 'sync.%';
                     DELETE FROM published_topics; DELETE FROM published_tasks;
                     DELETE FROM published_goals; DELETE FROM published_settings;",
                )
                .unwrap(),
            // None of them touches what is stored.
            "disable" | "cancelFirstSync" | "removeDevice" => {}
            "pass" => self.pass(n, step),
            other => panic!("{other}"),
        }
        self.rename_sessions(&step.sessions);
    }

    fn pass(&self, n: usize, step: &Step) {
        let expected = Pass::deserialize(&step.fields).unwrap();
        let file_text = |place: usize| self.scenario.texts[place].as_str();
        let input = SyncPassInput {
            remote_files: (expected.files.iter())
                .map(|&place| file_text(place).as_bytes().to_vec())
                .collect(),
            incomplete: expected.incomplete,
            first_sync_choice: expected.choice,
            radio_is_stopped: expected.radio_is_stopped,
            device_name: expected.device_name.clone(),
            app_version: expected.app_version.clone(),
            now_ms: step.now,
        };
        let (devices, newer, unreadable) = match self.core.sync_pass(input).unwrap() {
            SyncPassOutcome::WaitingForDownload {
                unreadable,
                devices,
                newer,
            } => {
                assert_eq!(expected.outcome, "waiting");
                (devices, newer, unreadable)
            }
            SyncPassOutcome::AwaitingChoice {
                differences,
                devices,
                newer,
            } => {
                assert_eq!(expected.outcome, "choice");
                assert_eq!(expected.differences, Some(differences.len()));
                (devices, newer, Vec::new())
            }
            SyncPassOutcome::Done {
                file,
                unreadable,
                effects,
                devices,
                newer,
            } => {
                assert_eq!(expected.outcome, "done");
                let station =
                    (expected.station.clone()).map(|id| SyncEffect::SetRadioStation { id });
                let deleted = (expected.deleted_title.clone())
                    .map(|title| SyncEffect::RunningTaskDeleted { title });
                let expected_effects: Vec<_> = station.into_iter().chain(deleted).collect();
                assert_eq!(effects, expected_effects);
                let file = String::from_utf8(file).unwrap();
                self.compare(n, &file, file_text(expected.file.unwrap()));
                (devices, newer, unreadable)
            }
        };
        let devices: Vec<_> = (devices.into_iter())
            .map(|d| (d.device_id, d.exported_at_ms, d.is_stale))
            .collect();
        let expected_devices: Vec<_> = (expected.devices.into_iter())
            .map(|d| (d.id, d.exported_at, d.is_stale))
            .collect();
        assert_eq!(devices, expected_devices);
        assert_eq!(unreadable, expected.unreadable);
        assert_eq!(newer.len(), expected.newer);
        assert_eq!(self.state(), expected.state, "what the views show");
    }

    fn compare(&self, n: usize, file: &str, expected: &str) {
        let is_listed = (STAMPED_EARLIER.iter()).any(|listed| {
            listed.scenario == self.scenario.name
                && self.id.starts_with(listed.mac)
                && n >= listed.from_step
        });
        if is_listed {
            let (mut file, expected) = (read(file), read(expected));
            self.take_times_of(n, &mut file, &expected);
            let is_later = (EXPORTED_LATER.iter()).any(|(scenario, mac, step)| {
                *scenario == self.scenario.name && self.id.starts_with(mac) && *step == n
            });
            if is_later {
                assert!(file.exported_at_ms > expected.exported_at_ms);
                file.exported_at_ms = expected.exported_at_ms;
            }
            assert_same(&text(&file), &text(&expected));
        } else {
            assert_same(file, expected);
        }
    }

    /// Gives the edits made on this Mac the times they have in `expected`, if those are later. An
    /// edit must have been made in one of this Mac's own steps since its last pass, or have been
    /// given the same later time in a file before this one. A delete has no such excuse: a core too
    /// stamps it in the pass.
    fn take_times_of(&self, n: usize, file: &mut DeviceSnapshot, expected: &DeviceSnapshot) {
        let steps = &self.scenario.steps[..n];
        let own = || (steps.iter().rev()).filter(|step| self.id.starts_with(&step.mac));
        let since_last_pass: Vec<i64> = own()
            .take_while(|step| step.op != "pass")
            .map(|step| step.now)
            .collect();
        let mut given = self.given.borrow_mut();
        let mut take = |record: String, meta: &mut SyncMeta, expected: Option<&SyncMeta>| {
            if let Some(expected) = expected
                && meta.modified_by == self.id
                && expected.modified_by == self.id
                && !meta.deleted
                && meta.modified_at_ms < expected.modified_at_ms
            {
                let change = (record, meta.modified_at_ms, expected.modified_at_ms);
                let is_new = since_last_pass.contains(&meta.modified_at_ms);
                assert!(is_new || given.contains(&change), "{change:?}");
                given.insert(change);
                meta.modified_at_ms = expected.modified_at_ms;
            }
        };
        macro_rules! take_all {
            ($records:ident, $key:ident) => {
                for record in &mut file.$records {
                    let other = expected.$records.iter().find(|o| o.$key == record.$key);
                    let name = format!("{} {}", stringify!($records), record.$key);
                    take(name, &mut record.meta, other.map(|other| &other.meta));
                }
            };
        }
        take_all!(topics, id);
        take_all!(tasks, id);
        take_all!(sessions, id);
        take_all!(goals, day_ms);
        for (key, setting) in &mut file.settings {
            let other = expected.settings.get(key).map(|s| &s.meta);
            take(format!("settings {key}"), &mut setting.meta, other);
        }
    }

    /// As the generator writes it.
    fn state(&self) -> Value {
        let raw = self.raw();
        let list = |sql: &str| -> Value {
            (strings(&raw, sql).iter())
                .map(|row| serde_json::from_str::<Value>(row).unwrap())
                .collect()
        };
        let mut settings = json!({});
        for setting in list("SELECT json_array(key, json(value)) FROM settings WHERE deleted = 0")
            .as_array()
            .unwrap()
        {
            let key = setting[0].as_str().unwrap();
            if !key.starts_with("future.") {
                settings[key] = setting[1].clone();
            }
        }
        json!({
            "topics": list("SELECT json_object('id', id, 'name', name, 'color', color_hex,
                                               'createdAt', created_at)
                            FROM topics WHERE deleted = 0 ORDER BY id"),
            "tasks": list("SELECT json_object('id', id, 'title', title,
                                              'estimate', estimated_sessions,
                                              'done', json(iif(is_done, 'true', 'false')),
                                              'createdAt', created_at, 'completedAt', completed_at,
                                              'deadline', deadline, 'topic', visible_topic_id)
                           FROM tasks WHERE visible_topic_id IS NOT NULL ORDER BY id"),
            "sessions": list("SELECT json_object('id', id, 'kind', kind, 'startedAt', started_at,
                                                 'endedAt', ended_at,
                                                 'activeSeconds',
                                                 iif(active_seconds = CAST(active_seconds AS INTEGER),
                                                     CAST(active_seconds AS INTEGER), active_seconds),
                                                 'completed', json(iif(completed, 'true', 'false')),
                                                 'task', visible_task_id)
                              FROM sessions WHERE deleted = 0 ORDER BY id"),
            "goals": list("SELECT json_object('day', day, 'kind', kind, 'target', target) FROM goals
                           WHERE deleted = 0 AND kind IN ('minutes', 'sessions') ORDER BY day"),
            "settings": settings,
            "icons": self.core.reward_state().unwrap().unlocked_ids,
            "currentTask": self.core.timer_state().current_task_id,
        })
    }
}

fn setting_key(name: &str) -> SettingKey {
    match name {
        "timer.focusMinutes" => SettingKey::FocusMinutes,
        "timer.longBreakMinutes" => SettingKey::LongBreakMinutes,
        "timer.autoStartFocus" => SettingKey::AutoStartFocus,
        "away.pauseOnLock" => SettingKey::PauseOnLock,
        "music.breakStationID" => SettingKey::BreakStationId,
        "radio.selectedStationID" => SettingKey::SelectedStationId,
        "celebrations.level" => SettingKey::CelebrationLevel,
        "goals.dayStartHour" => SettingKey::DayStartHour,
        "rewards.menuBarIcon" => SettingKey::MenuBarIcon,
        other => panic!("{other}"),
    }
}

fn strings(connection: &Connection, sql: &str) -> Vec<String> {
    let mut statement = connection.prepare(sql).unwrap();
    let rows = statement.query_map(params![], |row| row.get(0)).unwrap();
    rows.map(Result::unwrap).collect()
}

fn read(text: &str) -> DeviceSnapshot {
    DeviceSnapshot::decode(text.as_bytes()).unwrap()
}

fn text(snapshot: &DeviceSnapshot) -> String {
    String::from_utf8(snapshot.encode().unwrap()).unwrap()
}

/// Fails with the records that only one of the files has.
fn assert_same(file: &str, expected: &str) {
    if file == expected {
        return;
    }
    let records = |text: &str| -> BTreeSet<String> {
        let text = text.replace("},{", "},\n{").replace("},\"", "},\n\"");
        text.lines().map(str::to_owned).collect()
    };
    let (file, expected) = (records(file), records(expected));
    panic!(
        "only the core has {:#?}\nonly the version before it has {:#?}",
        file.difference(&expected).collect::<Vec<_>>(),
        expected.difference(&file).collect::<Vec<_>>()
    );
}

fn golden() -> Golden {
    serde_json::from_str(include_str!("golden/sync_scenarios.json")).unwrap()
}

/// Each scenario twice: each of its two Macs is the one on the core once, and gets the files the
/// other one wrote on the version before it.
#[test]
fn a_core_writes_what_the_version_before_it_would() {
    let golden = golden();
    let mut failures = BTreeSet::new();
    for scenario in &golden.scenarios {
        for name in ["A", "B"] {
            let mac = Mac::new(scenario, name, &golden.time_zone);
            for (n, step) in scenario.steps.iter().enumerate() {
                if step.mac == name {
                    let run = std::panic::AssertUnwindSafe(|| mac.run(n));
                    if std::panic::catch_unwind(run).is_err() {
                        failures.insert(format!("{}, Mac {name}, step {n}", scenario.name));
                        break;
                    }
                }
            }
        }
    }
    assert!(failures.is_empty(), "{failures:#?}");
}
