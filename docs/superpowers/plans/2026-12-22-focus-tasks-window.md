# Focus + Tasks Window Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move everything in the menu bar popover into the main window (Focus and Tasks screens) and reduce the menu bar item to a short menu.

**Architecture:** New SwiftUI views over the existing engine, players and models. Small core additions: a music "session" flag, a user volume, a full music stop, and pure helpers for task grouping and topic filtering.

**Tech Stack:** Swift 6, SwiftUI, SwiftData, Observation, AppKit, Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-22-focus-tasks-window-design.md`

## Global Constraints

- macOS 14.0 minimum; Apple silicon; no new dependencies.
- UI copy is English. Model, sync, MCP and timer rules don't change.
- `TuneNook.xcodeproj` is generated and ignored: run `xcodegen generate` after adding or removing files.
- Every task ends with `xcodebuild test -project TuneNook.xcodeproj -scheme TuneNook -destination 'platform=macOS' -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO` reporting `TEST SUCCEEDED` (called "the suite" below), then a local commit. No push.

## Review Focus

1. Pressing Space inside the music search field types a space and doesn't toggle the timer (Task 4, manual).
2. A topic deleted by an agent or sync while it filters the list falls back to All (Task 2, test).
3. Music stopped while the timer is paused stays off when the timer resumes (Task 1, test).
4. YouTube paused by hand in a lowered break is back at full rule volume at focus (Task 1, test).
5. Signing out of YouTube while the radio plays leaves the radio's bar and card alone (Task 1, test).

---

### Task 1: Music session, volume and full stop

**Files:**
- Modify: `TuneNook/Audio/{MusicSources,MusicRules,NowPlaying,RadioPlayer}.swift`, `TuneNook/YouTubeMusic/YouTubeMusicPlayer.swift`, `TuneNook/App/TuneNookApp.swift`
- Test: `TuneNookTests/{MusicSourcesTests,YouTubeMusicRulesTests}.swift`

**Produces:**
- `MusicSource: CaseIterable` with `var title: String` ("Radio", "YouTube Music")
- `MusicSources.hasSession: Bool` (true from `willPlay`), `endSession()`, `volume: Float` (0…1, key `music.userVolume`, default 1), `onVolumeChange: ((Float) -> Void)?`
- `RadioPlayer.userVolume: Float`, `RadioPlayer.pick(_ id: String)`; `YouTubeMusicPlayer.userVolume: Float`
- `YouTubePlayback.stop()`; `MusicDirector.stopMusic()`

- [ ] **Step 1: Failing tests**

```swift
// MusicSourcesTests
@Test func sessionLastsFromPlayToStop()        // false → willPlay(.radio) → true → endSession() → false
@Test func signOutEndsOnlyAYouTubeSession()    // willPlay(.youtube); resetToRadio() → false.  willPlay(.radio); resetToRadio() → true
@Test func volumeIsRememberedClampedAndReported() // default 1; set 0.4 → reported 0.4, new instance reads 0.4; set 2 → 1; set -1 → 0
// YouTubeMusicRulesTests (FakeYouTube gains `stops`)
@Test func focusRestoresVolumeEvenWhenPausedByHand() // breakTime → volume 0.3; pause(); .focus → volume 1, resumes 0
@Test func stopMusicForgetsTheTimerSuspension()      // .paused → suspended; stopMusic() → stops 1, volume 1; .focus → resumes 0
@Test func pickPlaysTheStationAlreadySelected()      // radio off, pick(selectedStationID) → isOn; stop() at the end
```

- [ ] **Step 2: Run the suite; expect these to fail to compile.**
- [ ] **Step 3: Implement.** `MusicDirector.handleYouTube` resets the volume to 1 on `.leaveAlone` for `.focus`, `.focusReady` and `.stopped` only. Players output `rule volume × userVolume`; `volume` keeps meaning the rule factor. `NowPlayingController` replaces `claimed` with `sources.hasSession`: when a claimed session ends it sets `nowPlayingInfo = nil`, `playbackState = .stopped` once; every remote command is ignored without a session. The app wires `onVolumeChange` to both players and provides the director's `stopMusic` plus `sources.endSession()` as one `StopMusicAction` environment value.
- [ ] **Step 4: Suite passes. Commit** `feat(music): add volume and a full stop`

### Task 2: Topic filter and grouping

**Files:**
- Create: `TuneNook/Models/TopicFilter.swift`, `TuneNookTests/TopicFilterTests.swift`

**Produces:**
- `enum TopicFilter: Hashable { case all, topic(Topic); func keeping(_ topics: [Topic]) -> TopicFilter }`
- `struct TopicTaskGroup: Identifiable { let topic: Topic?; let tasks: [TodoTask] }`
- `TopicTaskGroup.groups(_ tasks: [TodoTask], topics: [Topic], includeEmpty: Bool) -> [TopicTaskGroup]`: topic order kept, task order kept, no-topic group last and never shown empty
- `NewTaskTopic.lastKey = "tasks.lastTopicID"`; `NewTaskTopic.pick(from: [Topic], lastID: String) -> Topic?`

- [ ] **Step 1: Failing tests** for: deleted topic → `.all`, live topic kept; groups with and without empties; orphan task lands in the `nil` group; `pick` returns last used, else first, else nil.
- [ ] **Step 2: Implement; suite passes. Commit** `feat(tasks): group tasks by topic`

### Task 3: Tasks screen

**Files:**
- Create: `TuneNook/Views/Main/TasksView.swift` (chips, list, Progress section), `TuneNook/Views/Main/TopicChips.swift` (chips plus the edit, merge and delete flows from `TopicSidebar`)
- Modify: `TaskListView.swift` (takes `TopicFilter`, no `dismissWindow`), `StatsView.swift` (keep `StatsContent`, drop the icons card)

**Consumes:** Task 2. **Produces:** `TasksView(filter: Binding<TopicFilter>, progressOpen: Binding<Bool>)`

- [ ] **Step 1:** Build the views to the spec's "Màn Tasks" section. `NewTaskBar` shows a topic menu only for `.all` and stores the used topic's `syncID`.
- [ ] **Step 2: Suite passes. Commit** with Task 4 (the old `MainView` can't compile without it).

### Task 4: Focus screen and window shell

**Files:**
- Create: `TuneNook/App/WindowNavigation.swift`, `TuneNook/Views/Focus/{FocusView,TimerHero,MusicBrowser,PlayerBar}.swift`
- Modify: `MainView.swift`, `TuneNookApp.swift`, `QuickPicksTests.swift`
- Delete: `TopicSidebar.swift`, `ChooseMusicView.swift`, `SidebarSelectionTests.swift`, `YouTubeMusicPanel.swift`

**Produces:**
- `@Observable WindowNavigation { var screen: MainScreen; var filter: TopicFilter; var progressOpen: Bool }` (`progressOpen` persisted under `tasks.progressOpen`), `enum MainScreen { case focus, tasks }`
- `QuickPicks.count = 5`; `QuickPicks.picks(from:excluding:)` returns at most 5, or 4 when something plays

- [ ] **Step 1: Failing tests:** `showsUpToFiveSuggestions` and `leavesRoomForThePlayingCover` (6 items, `b` playing → `a c d e`).
- [ ] **Step 2:** Build the views to the spec's Focus sections. The Space shortcut is nil while the search field is focused.
- [ ] **Step 3: Suite passes. Commit** `feat(window): add Focus and Tasks screens`

### Task 5: Menu bar menu and Dock icon

**Files:**
- Create: `TuneNook/Views/MenuBar/MenuBarMenu.swift`, `TuneNook/App/DockIcon.swift`
- Modify: `TuneNookApp.swift` (`.menuBarExtraStyle(.menu)`)
- Delete: `MenuBarView.swift`, `MenuBarWindowFit.swift`, `MenuBarWindowFitTests.swift`

- [ ] **Step 1:** Menu per the spec. `DockIcon` watches the main window: `.regular` when it appears, `.accessory` on `willClose`.
- [ ] **Step 2: Suite passes. Commit** `feat(menu-bar): replace the popover with a menu`

### Task 6: Copy, docs and checks in the real app

- [ ] **Step 1:** Settings → Music: "press play in the main window when you want it"; README feature and structure lines.
- [ ] **Step 2:** Run a separately identified debug build, so the installed app's data isn't touched, and go through the spec's manual checks. Record what couldn't be checked.
- [ ] **Step 3:** Commit `docs: describe the Focus and Tasks window`; fresh whole-branch review; fix real findings.
