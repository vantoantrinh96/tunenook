# Shared Rust core with a native UI per OS

## Intent

TuneNook is a macOS-only app today. The owner has decided it will also ship as an iPhone app and an Android app, and wants the architecture settled before that work and before the next feature (the musician room, on hold): **one core shared by every platform, and a native UI layer on each OS**. The model is "Rust + OS-native UI", as opposed to a web view shell.

This project moves the current Mac app onto that core and merges it into `main`. No iPhone or Android app is built here. What this buys: the rules that must never differ between devices (timer, streaks, merge, and later the credit ledger) are written and tested once, and the data has one owner that every platform shares.

## Goals

- A Rust core that owns the timer state machine, the data (topics, tasks, focus sessions, goals, synced settings, unlocked icons), the stats, the reward rules and the sync merge.
- The Mac app keeps every feature and behaves the same to the user. Only the inside changes.
- Every existing user's data moves into the core's store on first launch of the new version, with nothing lost.
- A Mac on the new version and a Mac on an old version keep syncing with each other through the same iCloud Drive folder.
- `main` stays releasable throughout; the work lands as two stacks of pull requests.
- The core's API and schema can take the ledger and the item catalog later without reshaping what exists.
- Performance is measured against stated budgets, on a synthetic ten-year data set, in CI.

## Non-goals

- An iPhone or Android app, or any Kotlin code.
- Sync that reaches Android (the iCloud Drive folder does not). The core must not be tied to that folder, but a new transport is its own design.
- The ledger, the catalog, the musician room and rendering it to a pixel buffer.
- Any change to what the user sees, to the MCP tool list, or to the snapshot file format.
- Moving audio, YouTube Music, notifications, the menu bar, the global shortcut, launch at login, Sparkle or the MCP HTTP server out of Swift.
- Intel Macs, macOS below 14.

## Anti-goals

- A user opening the new version and finding topics, tasks, sessions, streaks, goals or unlocked icons missing or changed.
- The app starting with an empty store because the import failed, then syncing that emptiness to the other Mac as deletions.
- Two sources of truth in a released build (some code reading SwiftData while other code reads the core).
- A snapshot file that an old version cannot read, or that makes an old version drop or duplicate records.
- A released build that cannot be built from a clean checkout by CI (for example, depending on a binary built on the owner's Mac).
- Whole tables crossing the Swift–Rust boundary to compute something the core could have computed.
- A Rust panic taking the app down in the middle of a focus session.

## Constraints

- `main` changes only through pull requests with Conventional Commit titles. CI runs Gitleaks, Semgrep and the tests. A merged `feat:`/`fix:`/`perf:`/`chore:` PR triggers a release that Sparkle delivers to real users; `refactor:`, `build:`, `test:`, `docs:`, `ci:` do not. A stack merged at once becomes **one** release with the biggest bump among its PRs (`.github/workflows/release.yml`).
- The Xcode project is generated from `project.yml`. Apple silicon only, macOS 14+, Swift 6 language mode.
- App Sandbox and Hardened Runtime are on, signing is ad-hoc. The core must be linked **statically** so there is no extra binary to sign or validate.
- Release builds run on a `macos-15` GitHub runner, so the Rust toolchain must be installed and pinned there, and the build must be reproducible from the repo alone.
- Data today: SwiftData models `Topic`, `TodoTask`, `FocusSession` in `default.store` (in the app container's Application Support); `@Query` in 4 views; `ModelContext` in 10 files, among them the MCP tools and sync. Settings are in `UserDefaults.standard`, bound with `@AppStorage`. `GoalStore` and `RewardStore` keep state in memory and write through to defaults.
- `TimerEngine` is `@MainActor @Observable`, holds a `TodoTask` object, and reports through three callbacks that `SessionCoordinator` turns into a saved session, rewards, notifications and music.
- Sync: each Mac writes `devices/<deviceID>.json` (`DeviceSnapshot`, `formatVersion` 1) and reads the others. Local changes are found by diffing the store against a saved baseline (`sync-baseline.json`), because SwiftData rows carry no modified date. Encoding is deterministic: sorted keys, records sorted by uppercase UUID string, dates as ISO 8601 with milliseconds, and the file is not rewritten when its bytes would not change.
- UniFFI (0.33 at the time of writing) supports Swift 6 only in part: generated async code is not `Sendable` (uniffi-rs #2448, not known to be fixed).
- Earlier specs and plans are in `docs/superpowers/specs` and `docs/superpowers/plans`.

## Approaches

Each of these was put to the owner, who chose.

**Core language**

1. **Rust** (chosen). The logic that can move (about 2,000 of 12,300 lines) is rewritten and its tests ported. Rust on iOS and Android is a well-used path.
2. A Swift package. Almost no rewrite now, but Swift on Android became official only with Swift 6.3 (March 2026) and its Java interop is unfinished, so whether the core runs on Android would stay unknown until tried. The owner is certain about Android, so this risk was not worth the saving.
3. Kotlin Multiplatform. A rewrite as well, with no advantage over Rust for the Mac app. Dropped.

**Where the data lives**

1. **The core owns it, in SQLite** (chosen). One place reads and writes; every platform shares storage, merge and tests; the ledger is written once.
2. The core is logic only and each platform stores its own data (SwiftData, Room). Least work now, but capture and apply would be written twice, in the place where data loss is most likely.
3. The core keeps one JSON snapshot file. Simplest, but rewrites the whole file on every change and is weaker against a kill in the middle of a write.

**How the UI talks to the core**

1. **A stateful core object with commands, queries and change notices, all synchronous** (chosen). It is the shape Mozilla's components, the Bitwarden SDK and Element X use. Synchronous calls avoid the UniFFI async gap. A call costs about 165 ns from Swift and about 3 µs from Kotlin, far below what this app needs; the cost that matters is how much data crosses, which the rules under Design control.
2. Crux (Elm style: events in, view model and effects out). All screen behavior becomes testable in the core, but each event re-sends the view model, every timer tick and notification takes a round trip, and the API is still before 1.0.
3. BoltFFI in place of UniFFI. Its own numbers claim it is hundreds of times faster, with no independent measurement, and call overhead is not a limit here. The Swift side only calls generated functions, so changing the bridge later does not mean rewriting the core.

**How the work lands**

1. **Two stacks of small PRs made with `gh stack`, merged apart** (chosen). Stack A brings the Rust build and the logic that does not touch user data. Stack B moves the data. A problem with a Rust-built release (signing, sandbox, Sparkle, the disk image) shows up before any data is moved.
2. One stack merged once. No in-between release, but every risk arrives in one update.
3. One long branch and one large PR. Hard to review and conflicts with fixes on `main`.

## Design

### Layout

```
core/                       Cargo workspace; Cargo.lock committed; toolchain pinned in rust-toolchain.toml
  tunenook-core/            Plain Rust, no FFI types: timer, store, stats, rewards, music rules, sync
  tunenook-ffi/             The UniFFI facade; builds the static library and the Swift bindings
  benches/                  Criterion benchmarks and the synthetic data generator
scripts/build-core.sh       Builds the static library for aarch64-apple-darwin, generates the Swift
                            bindings, and assembles TuneNookCore.xcframework
TuneNook/Core/              Swift wrappers over the generated bindings (observable facades)
TuneNook/Migration/         The one-time import from the SwiftData store
```

`TuneNook/` stays where it is. The generated bindings and the xcframework are build products and are not committed. XcodeGen needs the generated Swift file to exist when it writes the project, so a clean checkout builds with `scripts/build-core.sh && xcodegen generate && xcodebuild`, on a developer Mac and in CI. `project.yml` also runs the script as a pre-build step, so later edits to the Rust code are picked up by a normal build. The generated bindings compile in their own small target, so the app target keeps Swift 6 strict checking whatever the generated code needs.

`tunenook-core` knows nothing about UniFFI, so its tests run with plain `cargo test` on Linux, and a different bridge could be put in front of it.

### The boundary

One object, `Core`, opened with the path of the database file and the device's time zone identifier. It is `Send + Sync`; Swift may call it from any thread.

- **Commands** change state and return a small result or a typed error: `add_task`, `update_topic`, `timer_start`, `timer_tick`, `apply_snapshot`, and so on.
- **Queries** return plain records shaped for a screen.
- **Change notices**: the platform registers one listener. After a write commits, the core calls it with the set of areas that changed (`Topics`, `Tasks`, `Sessions`, `Goals`, `Settings`, `Rewards`, `Timer`). The listener may be called on any thread.

Rules for everything that crosses:

1. The core returns computed results, not raw rows. The heatmap, streaks, weekly totals, estimate accuracy and today's progress are computed inside.
2. Long lists are paged. Session history never crosses in one piece.
3. Change notices name areas, not data. A screen asks again for what it shows.
4. Every call is synchronous. No `async` in the UniFFI interface.
5. Time goes in as an argument (milliseconds since 1970). The core never reads the clock, so its tests are deterministic.
6. Text the user reads stays in the UI. The core returns identifiers and enums (`SessionKind::ShortBreak`, icon ID `flame`); Swift maps them to titles and SF Symbols.
7. No panic crosses the boundary. Fallible functions return `Result` with a typed error enum; the Swift wrapper turns it into a Swift error.

On the Swift side, `TuneNook/Core/` holds a few `@MainActor @Observable` facades (timer, tasks and topics, progress, settings). Each one holds the values its views show, re-queries when a change notice names its area (hopping to the main actor), and forwards user actions as commands. They replace `@Query`, `GoalStore`, `RewardStore` and the `@AppStorage` bindings of synced settings.

### Timer

The state machine moves to the core with the same rules as `TimerEngine` today: phase, status (`idle`, `running(ends_at)`, `paused(remaining)`), the long-break cycle that restarts each day, backdated pause, abandon, skip break, auto-start, and catching up after sleep. The current task is held as a UUID.

The native side calls `timer_tick(now)` once a second and on wake. Each timer command returns a list of events for the platform to act on:

- `RunningScheduled { kind, ends_at }` → schedule the phase-end notification, steer the music
- `RunningCancelled { paused }` → cancel the notification, pause the music
- `SessionEnded { record }` → in stack A the Swift side saves it; from stack B the core has already saved it and the event also carries what followed: goal reached, streak, icons unlocked, celebrations to show

The timer's running state stays in memory and is not synced, as today.

### Store

SQLite through `rusqlite` with its bundled SQLite, so every platform runs the same version. The file is `tunenook.sqlite` in the app container's Application Support, next to the old store. WAL mode; one write connection behind a mutex; reads may use a second connection.

The schema has a version number and only moves forward, one numbered migration per change, each in a transaction. Tables:

- `topics`, `tasks`, `sessions`, keyed by the existing sync UUID
- `goals` (the goal history, one row per effective day)
- `settings` (key and value) for the 14 synced keys listed in `SyncedSetting.all`
- `unlocked_icons`
- `meta` (schema version, device ID, import marker, sync baseline)

Every synced row carries what a snapshot record carries: `modified_at`, `modified_by` and a `deleted` flag. A delete becomes a tombstone row, not a missing row. This replaces today's diff against a baseline: capturing a snapshot becomes a read. Indexes: sessions by `ended_at` and by `task_id`, tasks by `topic_id`.

Settings tied to one Mac stay in `UserDefaults`: MCP on/off, port and token, the global shortcut, launch at login, update preferences, the sync folder bookmark, and view state such as the selected settings tab and the estimate range.

### Stats and rewards

`FocusStats`, `FocusCalendar`, `EstimateStats`, the weekly totals, `DailyGoal`/`GoalHistory`, the icon requirements and the celebration rules move to the core and read from the store. Day boundaries use the time zone identifier given at open plus the day-start hour, through a time zone library, and must give the same days as `Calendar` does today, daylight saving changes included. The rule that changing today's goal never rewrites past days still holds.

The icon list in the core is IDs and requirements. It is data in one table-like constant, so that the later catalog can replace it with loaded data.

### Sync

The core takes over `DeviceSnapshot` encoding and decoding, `SyncMerge`, `resolve`, `FirstSync`, the topic merge, capture and apply. Swift keeps `SyncFolder` (security-scoped bookmark, reading and writing files, iCloud download state), the schedule, and the `SyncController` status the settings tab shows. A pass becomes: Swift reads the other devices' files as bytes → core merges, applies and returns this device's file as bytes → Swift writes it if the bytes changed.

The file format does not change: `formatVersion` 1, the same keys, sorted keys, records sorted by uppercase UUID string, millisecond ISO 8601 dates, settings keys the core does not know carried through untouched, and byte-identical output when nothing changed. The behaviors the applier has today stay: a running focus session is never stopped by a remote delete of its task (it goes on without one and the user is told), and the two settings the Mac may defer (the station while the radio plays, an icon not yet unlocked) are reported back to Swift so it can defer them as now.

### Import from SwiftData

On launch, if the core store has no import marker and `default.store` exists:

1. Open the old store read-only with the SwiftData models, which are kept in `TuneNook/Migration/` under `Legacy` names for this purpose only.
2. Read all topics, tasks and sessions, the goal history, the synced settings and the unlocked icons from `UserDefaults`, and, when sync is on, the baseline file.
3. Hand them to the core in one call, which writes everything in one transaction. Rows take their `modified_at`/`modified_by` from the baseline when there is one, and the same "distant past" stamp a first capture uses today when there is not. Pending topic merges (`sync.mergedTopics`) come along as tombstones with `mergedInto`.
4. The core checks its counts against the counts it was given and only then sets the import marker.

If any step fails, nothing is committed, the marker is not set, sync does not run, and the app shows an error that names the problem and offers to retry or quit. It never continues on an empty store. The old store, the old defaults keys and the baseline file are left untouched and are not deleted in this project; they are the fallback. Going back to an older version after the import is not supported: it would show the data as it was at import time.

A fresh install has no old store and simply starts with an empty core store and the marker set.

### MCP

The server, HTTP layer and tool catalog stay in Swift. `TuneNookTools` keeps its tool names, arguments and JSON results and calls the core where it used `ModelContext`, `UserDefaults` and `GoalStore`. The "task is busy" and "deselect" hooks become timer queries and commands.

### Build, CI and release

- `rust-toolchain.toml` pins the toolchain; CI and the release job install it and cache Cargo.
- A new CI job on Linux runs `cargo fmt --check`, `cargo clippy` with warnings as errors, and `cargo test` for `tunenook-core`. The macOS Test job builds the core through `scripts/build-core.sh` and runs the Swift tests as now.
- The security scan gains Rust: Semgrep's Rust rules and a check of dependencies against the advisory database.
- The release job builds the core in Release mode for `aarch64-apple-darwin` before `xcodebuild`.

### Performance

- A generator in `core/benches` builds a ten-year data set: about 50,000 sessions, 5,000 tasks, 200 topics.
- Budgets on that data, on an Apple silicon Mac: any command under 1 ms, any query that fills one screen under 5 ms, opening the core under 20 ms, one sync pass (merge of two devices' full snapshots plus apply) under 200 ms.
- Criterion benchmarks run in CI from stack A and post their numbers on each PR. They inform; they do not fail the build, because shared runners are noisy.
- The first PR measures the real cost of a call across the bridge in a Release build of the app and records it in the PR, to check the figures this design relies on.

### Tests

Rust tests replace the Swift tests of everything that moves: `TimerEngineTests`, `FocusStatsTests`, `EstimateStatsTests`, `RewardsTests`, `MusicRulesTests`, and the sync tests (`SyncMerge`, `SyncResolve`, `SyncSnapshot`, `FirstSync`, `SnapshotCapture`, `SnapshotApplier`, `TopicMerger`). Every case is ported, not summarized.

Before a Swift implementation is deleted, it produces golden files (inputs and outputs) that the Rust implementation must match exactly. For sync this includes whole snapshot files, compared byte for byte.

Swift tests remain for the facades, the import (against a fixture SwiftData store made by the current version), the MCP tools and everything native.

### Room for the musician room

Nothing of it is built. The shape leaves space: a ledger is one more synced table merged by union of entry IDs and one more array in the snapshot (old versions ignore keys they do not know, and each device rewrites only its own file); the catalog replaces the icon constant with loaded data; a rendered frame can cross as bytes.

## Delivery

Two stacks, made and submitted with `gh stack`. Every PR passes CI on its own.

**Stack A: the core arrives, no user data is touched.** Each PR here is safe to release alone.

1. `build:` Cargo workspace, UniFFI, `scripts/build-core.sh`, `project.yml`, CI and release changes. The app links the core and writes its version to the diagnostic log. Bridge cost measured.
2. `refactor:` music rules in the core.
3. `refactor:` reward and celebration rules in the core.
4. `refactor:` timer state machine in the core; `TimerEngine` becomes a Swift facade with the same surface, mapping the task UUID to the `TodoTask` object until stack B.

None of these titles triggers a release, so stack A reaches users with the next `fix:` or `feat:` merged after it. Stack B is not merged until a release containing stack A has been out and shown no problem with building, signing, updating or running.

**Stack B: the data moves.** The PRs below the top are steps for review; the stack is merged as a whole and is one release, because a build between them would have two sources of truth.

1. `refactor:` store, schema and commands and queries for topics, tasks, sessions, goals and settings; data generator and benchmarks. Core only.
2. `refactor:` stats and progress in the core, with golden tests. Core only.
3. `refactor:` sync in the core (codec, merge, resolve, first sync, capture, apply), with byte-for-byte golden files. Core only.
4. `refactor:` Swift facades and the import from SwiftData.
5. `refactor:` views, `SessionCoordinator` and the menu bar read and write through the facades.
6. `refactor:` MCP tools call the core.
7. `feat:` `SyncController` calls the core; SwiftData models leave the app except the `Legacy` ones; the README's Development and Structure sections are updated.

Before stack B merges, the import is run against a copy of the owner's real store and against two Macs in sync, one on the old version.

## Left to the builder

- Crate choices beyond `rusqlite` and `uniffi` (time zone library, UUID, JSON), and the exact pinned versions.
- The exact names and signatures of commands, queries and records, within the boundary rules.
- How the Swift facades are divided, and whether the second read connection is needed to meet the budgets.
- The SQL of each table and index beyond what is stated.
- Which dependency advisory tool the security scan uses.
- How the benchmark numbers are posted on a PR.

## Calls made while writing this (not decided by the owner)

- UniFFI as the bridge, and a synchronous-only interface.
- The timer moves to the core; sync behavior is unchanged and its folder I/O stays in Swift.
- Sync metadata and tombstones live on the rows, replacing the diff against a baseline.
- Synced settings, goal history and unlocked icons move into the core store; machine-tied settings stay in `UserDefaults`.
- The old store and defaults are kept and never deleted here; going back to an older version is not supported.
- User-facing text and SF Symbol names stay in Swift.
- `TuneNook/` is not moved into an `apps/` folder.
- Stack A holds timer, rewards and music rules only; stats and sync merge wait for stack B, so that stack A cannot affect stored data.
- The budgets (1 ms, 5 ms, 20 ms, 200 ms) and the size of the synthetic data set.
- Benchmarks report but do not fail CI.

## As built

Stack B, January 2027. The plan is in `docs/superpowers/plans/2027-01-01-shared-core-stack-b.md`, and `2027-01-01-shared-core-stack-b-test-map.md` next to it names the test that replaced each deleted Swift test.

### The plan's nine decisions

1. **Rows are raw merged records.** Built so, with the two derived `visible_*` columns. Added: `published_*` tables, filled by triggers, that keep a record as the last file had it once it is changed. The rows alone could not reproduce files of the Swift version, which compared the store with its last file: an edit taken back, or a record made and deleted between two passes, must leave no trace.
2. **A first pass stamps everything distant past.** Built so. The plan's number for that date was two days off. It is `-62_135_769_600_000`, Foundation's `Date.distantPast`, and has to tie with the stamps of old Macs.
3. **The import is the old capture, run once.** Changed for a Mac that has synced: the baseline's records are written first, and then what differs from them, as edits. Otherwise deletes made just before the update and not yet sent would have expired after 90 days, and the data would have come back. Also:
   - SwiftData only ever opens a copy of the old store. The models live in `TuneNook/Migration`, inside `LegacyStore`.
   - The device ID is taken over.
   - An empty old store, or none but old preferences, imports what there is without the baseline, so nothing counts as deleted.
   - A missing or empty store next to a log with content, a log nothing can be read from while the baseline has records, unknown tables and a newer version all stop at the failure screen. Nothing is written then, and the updater still runs.
   - The failure screen links to the project's issues. It says that the previous version can be reinstalled safely, but not for a store that is damaged or unknown: with sync on, the old version could take what it misses for deleted and tell the other Macs.
   - Tasks without a topic get one named "No topic".
   - If `default.store` is gone before the import, only the settings, goals and unlocked icons are taken over, for good.
   - After the import the old files are a backup only. `sync-baseline.json` has to go before or with the three store files: an old version that finds it without them takes everything in it for deleted and tells the other Macs. The README says how.
4. **Local deletes mirror the old capture.** Built so, except for the stamp: a delete or merge takes the time of the pass that first sends it, as before, while an edit keeps the time it was made.
5. **The same bytes without comparing files.** Built differently. Whether `exportedAt` may stay is decided by the `published_*` tables, the number of records and the device's name and version, not by a stored revision. The write helper raises `meta.revision` itself, so no command can forget to. The app writes the file only if its bytes differ from those on disk.
6. **The locale is an input.** Built so, with the fixed offset for names the time zone database does not know.
7. **The timer is inside `Core`.** Built so. Added because a session is now saved in the same step that ends it:
   - If that fails, the session is held and tried again after 2, 4, 8, 16 and then every 30 seconds, and the app says so. Once it is saved the timer waits; it does not go on by itself and count phases nobody saw.
   - Quitting with a held session asks first. A logout, restart or shutdown is never called off: the save is tried for about 5 seconds, and then the quit goes on and the loss is logged.
   - No command waits more than about 250 ms for another process's lock. Callers off the main thread try again for about 5 seconds.
   - "The task is running" and "the store is in use" are separate errors.
8. **MCP IDs are UUIDs.** Built so. Marking a done task done again keeps its completion time; before, this was a way around the rule that a task done on a past day stays done.
9. **First-sync differences are raw values.** Built so.

Beyond the plan: an `application_id`, so that another app's database is refused; `CoreError::Database` carries SQLite's reason; focus days and streak days are kept in derived tables with a version of the rules that made them; the log is written back by a second connection in the background; `set_settings` changes several settings and the goal as one; `sessions_page` filters by topic.

### Measured against the budgets

Apple M4, release build, 200 topics, 5,000 tasks and 50,000 sessions. Medians of `cargo test --release --features testkit --test budgets`. It allows five times each budget by default and none with `STRICT_BUDGETS=1`.

| Budget | Measured |
|---|---|
| Any command under 1 ms | 0.012–0.10 ms: a setting 0.012, a task edited 0.018, a task added 0.03, a completed focus session 0.10 |
| Any query for one screen under 5 ms | 0.02–0.9 ms; the estimate report 3.8 ms |
| Opening under 20 ms | 0.3 ms |
| One sync pass under 200 ms | 165 ms with the full files of two other Macs, 83 ms when nothing is new |

- Deleting a task, and deleting or merging a topic, were exempted with a limit of 100 ms, as their sessions have to be rewritten: 0.1, 4.5–6.8 and 0.8 ms; about 54 ms for a topic of 500 tasks and 5,000 sessions when first measured.
- The sync budget is for passes after the first. The first pass of an empty store takes 350 ms.
- The sync pass has little room: in one run with other work on the Mac its median was 211 ms, and in the three that followed 165 to 166 ms.
- The first read of the stats after a change of time zone or day start takes 22 ms.
- Single writes can take longer: the slowest commands of these runs took up to 17 ms.
- The import's core part takes 0.49 s with a baseline and 0.22 s without. The whole import, with SwiftData, took about 1.65 s, off the main thread and with "Updating your data…" on screen.

### Known differences that were accepted

- Dates no version writes (an exponent, digits other than ASCII, a month by name, a year out of range), a number written `0e5` and icon names other than ASCII are read or ordered differently. Such a file shows "Couldn't read" instead.
- Rows with equal times are ordered by UUID, and estimates with equal misses by creation. Weekly seconds agree to the millisecond.
- In 3 steps of the recorded histories `exportedAt` is later than the Swift version's. The contents are the same.
- An edit carries the time it was made, not that of the next pass.
- The done list loads 200 tasks at a time.
- A failed save shows an alert where the app used to say nothing.
- If the radio starts in the milliseconds while a pass is saved, a station from another Mac is set by the first later pass that finds the radio stopped.
- A pass that fails in the store leaves the list of Macs as it was. If the store was only in use, the status says so and no notification is sent.
- A pass that is in the store when sync is turned off, or another folder is chosen, finishes there but writes no file. The next pass writes it, to the folder chosen by then.
- `get_settings` reads the settings and the goal one after the other, and `get_progress` reads the goal and the day start just before the rest, so a write of another process in between can show in one and not the other.
- If the old store's log is damaged further in, the changes after that point are lost without a word, as in the old app. A log that cannot be read at all is not noticed on a Mac that never synced.

### Swift's calendar

`FocusCalendar` still works out a focus day. It labels the heatmap and the deadline rows, picks the start of the estimate range and notices when a new day begins, so that the numbers are read again. What counts for which day is decided in the core only.

### Bugs carried over on purpose

The stack changes no behavior, and the golden files pin these. They are for a `fix:` of their own.

- With a day that starts at 1:00 or later, today joins the streak only tomorrow.
- In zones whose clocks skip midnight (Beirut, Cairo, Havana, Santiago, the Azores) the streak stops at that day, and a weekly chart that starts with such a week has 11 empty bars. On that day itself "Last 7 days" counts only today.
- With a day that starts at 1:00 or later, the weekly chart lacks the current week on its first day.
- Deletes can come back once they are more than 90 days old and no longer kept. That takes a Mac that was away that long, or only the file of one that wrote it last after the delete but before hearing of it; that Mac need not return.
- A task another Mac added to a topic before it heard of the topic's merge is hidden once the merge is 90 days old. It is not deleted.
- Two changes with the same millisecond and device but different content stay different on two Macs until the next edit.
- "Keep this Mac's" in the first sync can lose to a Mac whose clock is ahead.

### Before this is merged

- Stack A has to be released from `main` and seen to work on a real Mac first.
- CI has never run on these commits. Run it by `workflow_dispatch` on all seven branch tips; the runner's Xcode is 16.4, and the code was only ever compiled with 27.3.
- The stack has to be merged as a whole, with no other merge to `main` meanwhile. A release cut from the state of PR 5 or PR 6 would strand data: the import has taken over the old store by then, while sync and, in PR 5, the MCP server still use it.
- `Package.resolved` is not committed, so the Swift packages that `project.yml` does not pin can be other versions in CI and in a release than here.

### Not checked yet

- The import of the owner's real data, compared with the shipping version.
- Two real Macs in one iCloud Drive folder, one on the old version. What was checked is the old sync code of 0.17.3 running next to the new controller on one Mac: 150 random histories on two to three simulated Macs in every mix of old and new, 16,099 passes, all files the same to the byte, and 650 more runs to see that all Macs end up with the same data.
- The update from the current release through Sparkle, and that the second launch does not import again.
- macOS 14 and 15: that Foundation writes the same bytes there, and that the import runs. The golden files were made on macOS 27.3, and files 01 to 13 among them were re-encoded, not built from values, so a check has to build some.
- iCloud Drive itself, sleep and wake, and quitting during a pass. The code for these was only read.
- The radio and the notifications in the running app. Tests use stand-ins; the wiring in `AppServices` was only compiled.
- The screens themselves. No one has looked at the app on the new core yet.
