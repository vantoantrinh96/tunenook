# Shared Core, Stack B Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move TuneNook's data (topics, tasks, sessions, goals, synced settings, unlocked icons), its stats and its sync merge into the Rust core's SQLite store, import every existing user's data on first launch, and remove SwiftData from the app, with nothing the user sees changing.

**Architecture:** One `Core` object (in `tunenook-core`, exposed by `tunenook-ffi`) owns a SQLite file and the timer. Swift sends commands and queries and listens for change notices that name areas; `@MainActor @Observable` facades in `TuneNook/Core/` replace `@Query`, `GoalStore`, `RewardStore` and the `@AppStorage` bindings of synced settings. Sync folder I/O, notifications, audio and the MCP server stay in Swift.

**Tech Stack:** Rust 1.99.1, `rusqlite` (bundled SQLite, WAL), `jiff` (bundled tz data), `uuid`, `serde`/`serde_json` (decoding only; encoding is hand-written, see Task 7), UniFFI 0.33 (synchronous), Criterion; Swift 6, SwiftData (legacy import only), Swift Testing; `gh stack`.

**Spec:** `docs/superpowers/specs/2027-01-01-shared-core-design.md`

**Starts when:** Stack A (PRs #48–#51) is merged and a release that contains it has been out without a build, signing, update or launch problem. Branch from `main` at that point.

## Global Constraints

- Everything in Stack A's Global Constraints still holds: static linking, `scripts/build-core.sh` → `xcodegen generate` → `xcodebuild`, synchronous UniFFI, time as `i64` ms since 1970 passed in (the core never reads the clock), user text and SF Symbols in Swift, no panic across the bridge (Clippy denies `unwrap_used`, `expect_used`, `panic`, `indexing_slicing` outside tests; checked or saturating arithmetic on outside values; poisoned mutex → `into_inner`). Follow `ffi-conventions` as used in Stack A (one FFI module per domain, FFI types named as in the core with `From` impls, Swift names use `Id`).
- Every exported function that can fail returns `Result<_, CoreError>` (typed enum); Swift wrappers turn it into a Swift error. No exported function that touches the store is infallible.
- The snapshot file format does not change: `formatVersion` 1, same keys, and **bytes equal to what the Swift encoder writes** for the same content.
- The MCP tool list, argument names and JSON result shapes do not change.
- The old store (`default.store` and its `-wal`/`-shm`), the old `UserDefaults` keys and `sync-baseline.json` are never written or deleted by this stack.
- The app never continues on an empty store after a failed import, and sync never runs before the import marker is set.
- Seven branches, one PR each, stacked with `gh stack`, titles exactly as given below. Only the top of the stack is a runnable product: lower PRs must build and pass CI, but between PR 5 and PR 7 parts of the app still read SwiftData. **The stack is merged as a whole** (one release, `feat:` from PR 7). Never push to `main`; never merge.
- Run every `gh` command as `GH_TOKEN=$(gh auth token --user vantoantrinh96) gh …`. PR bodies end with `🤖 Generated with [Claude Code](https://claude.com/claude-code)`; commits end with a `Co-Authored-By` line naming the model that wrote them. Commit types inside the stack: `refactor`, `test`, `docs`, `ci`, `build` (and `feat` only for the last commit of PR 7).
- "The Rust checks": from `core/`, `cargo fmt --check && cargo clippy --all-targets --all-features -- -D warnings && cargo test`. "The suite": `scripts/build-core.sh debug && xcodegen generate && xcodebuild test -project TuneNook.xcodeproj -scheme TuneNook -destination 'platform=macOS' -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO` reporting `TEST SUCCEEDED`. Every task ends with both passing, then a commit.
- Golden files: before a Swift implementation is replaced, a temporary Swift test (not committed) runs the **old** implementation and writes inputs and outputs as JSON under `core/tunenook-core/tests/golden/`; the Rust test that replays it says in a header comment which commit and how it was produced. If Rust disagrees with a golden file, stop and report; never adjust either side to make them agree.
- Performance budgets on the generated ten-year data set (Task 4), Apple silicon, Release: any command < 1 ms, any one-screen query < 5 ms, `Core::open` < 20 ms, one sync pass with two full remote snapshots < 200 ms. Benchmarks report in CI and do not fail it; a budget missed locally is a finding to fix in that task.

## Decisions this plan makes (the spec left them open)

1. **The tables hold raw merged records, like the baseline file did.** A row is a snapshot record plus `modified_at`, `modified_by`, `deleted`. Two derived columns say what the UI sees: `tasks.visible_topic_id` (NULL = hidden) and `sessions.visible_task_id`, recomputed by `resolve` inside the same transaction as any apply, topic delete or topic merge. A task whose topic was deleted on another Mac stays in the file as a live record and is hidden here, exactly as today.
2. **A pass with no baseline sends what the old first capture sent:** every live row stamped distant past (`0001-01-01T00:00:00.000Z`), no tombstones. After the pass, rows take the merged stamps and `sync.has_baseline` is set.
3. **The import is the old capture algorithm, run once.** `SnapshotCapture.diff` is ported as `import_legacy`: given the old store's rows, the old defaults and the baseline bytes, it produces the snapshot the old version would have written at that moment, and that becomes the rows.
4. **Local deletes mirror what the old capture produced:** deleting a task tombstones it and clears and restamps its sessions' `task_id`; deleting a topic tombstones it and its tasks; merging a topic moves its tasks (restamped) and tombstones it with `merged_into`.
5. **Byte-identical output without comparing files:** `meta.revision` goes up in every transaction that changes a synced row. If the revision, device name and app version equal those of the last publish and less than 24 h passed, the file keeps its old `exportedAt`.
6. **Locale is an input:** `Core::open` takes the time zone identifier, the current UTC offset (used as a fixed-offset fallback when the identifier is unknown, replacing Stack A's UTC fallback) and the first weekday (1 = Sunday … 7 = Saturday, from `Calendar.current.firstWeekday`; weekly totals depend on it). Swift calls `set_locale` on `NSSystemTimeZoneDidChange` and `NSLocale.currentLocaleDidChangeNotification`.
7. **The timer moves inside `Core`** (`TimerCore` from Stack A is removed). A completed focus session is saved by the core, and the `SessionEnded` event carries what followed.
8. **MCP IDs become the row's UUID string.** Today they are base64 of SwiftData's `PersistentIdentifier`, which cannot exist without SwiftData. An ID an agent kept from before the update answers "not found". Shapes and names are unchanged.
9. **First-sync differences cross as raw values;** labels and descriptions (`FirstSync.describe`) stay in Swift.

## Review Focus

1. A failed or interrupted import (unreadable old store, count mismatch, kill in the middle) leaves no rows and no marker, shows the error screen, and never starts sync (Task 11: Rust test kills the transaction; Swift test with a corrupt fixture).
2. Snapshot bytes for awkward content equal Swift's: a `/` in a title (`\/`), non-ASCII and control characters, `activeSeconds` that is whole (`1500`), fractional (`1499.123`), tiny or huge, the distant-past date, an omitted `nil` field, `value: null`, and a settings key this version does not know (Task 7 golden).
3. Focus days and weeks equal `Calendar`'s across a daylight-saving change, with `dayStartHour` 0 and 4, first weekday Sunday and Monday, and an unknown zone identifier with a fixed offset (Task 5 golden, generated in `America/New_York`, `Asia/Ho_Chi_Minh`, `Europe/Berlin`).
4. A Mac on the old version and one on the new keep converging: hidden rows stay in the file, a tombstone older than 90 days is dropped, a newer remote edit revives a locally deleted row, unknown settings keys pass through (Task 9 scenario tests replayed from the old Swift capture/apply pair).
5. The old store has rows sharing one `syncID` (pre-0.9 data, what `SyncIDBackfill` fixes today): the import gives every duplicate after the oldest a fresh UUID in memory and imports all of them, without writing to the old store (Task 11).

---

## PR 1 — branch `core/store` — `refactor(core): add the SQLite store with commands and queries`

### Task 1: Open, schema, migrations, locale, change notices

**Files:**
- Create: `core/tunenook-core/src/store/{mod.rs,schema.rs,meta.rs}`, `core/tunenook-core/src/locale.rs`, `core/tunenook-core/src/core.rs`
- Modify: `core/tunenook-core/Cargo.toml` (`rusqlite` with `bundled`, `uuid`), `core/tunenook-core/src/{lib.rs,error.rs}`

**Produces:**
- `OpenConfig { db_path: String, device_id: String, time_zone: String, utc_offset_seconds: i32, first_weekday: u8, now_ms: i64 }`
- `Core::open(config) -> Result<Core, CoreError>`; `Core` is `Send + Sync` (one write connection in a `Mutex`; add a read connection only if Task 4 shows a budget missed).
- `Core::set_locale(time_zone, utc_offset_seconds, first_weekday)`, `Core::set_listener(Option<Box<dyn ChangeListener>>)` with `trait ChangeListener: Send + Sync { fn changed(&self, areas: Vec<Area>); }` and `enum Area { Topics, Tasks, Sessions, Goals, Settings, Rewards, Timer }`. The listener is called after commit, outside the lock, never for a transaction that rolled back or changed nothing.
- `CoreError { Database, NotFound, Invalid { reason }, Busy, Import { reason }, Snapshot { reason }, SchemaTooNew }`
- Schema version 1 (`PRAGMA user_version`), `journal_mode = WAL`, `foreign_keys = OFF` (references are soft, as in a snapshot), `synchronous = NORMAL`:
  - `topics(id TEXT PRIMARY KEY, name, color_hex, created_at INTEGER, merged_into TEXT, modified_at INTEGER, modified_by TEXT, deleted INTEGER)`
  - `tasks(id, title, estimated_sessions, is_done, created_at, completed_at, deadline, topic_id, visible_topic_id, modified_at, modified_by, deleted)`; index on `visible_topic_id`
  - `sessions(id, kind TEXT, started_at, ended_at, active_seconds REAL, completed, task_id, visible_task_id, modified_at, modified_by, deleted)`; indexes on `ended_at` and `visible_task_id`
  - `goals(day INTEGER PRIMARY KEY, kind TEXT, target INTEGER, modified_at, modified_by, deleted)`
  - `settings(key TEXT PRIMARY KEY, value TEXT /* JSON primitive */, modified_at, modified_by, deleted)`
  - `unlocked_icons(id TEXT PRIMARY KEY)`
  - `meta(key TEXT PRIMARY KEY, value TEXT)`: `device_id`, `import`, `revision`, `sync.has_baseline`, `sync.published_revision`, `sync.published_at`, `sync.published_identity`
  - IDs are stored as uppercase UUID strings. Dates are ms. `DISTANT_PAST_MS = -62_135_596_800_000`.
- On open: the 14 keys of `SyncedSetting.all` (`TuneNook/Sync/SyncSnapshot.swift`) are inserted when missing with their default values and a distant-past stamp; icon `note` is inserted into `unlocked_icons`.

- [ ] **Step 1: Failing tests** (`store/mod.rs`): `open_creates_schema_version_1`, `open_twice_keeps_data`, `open_refuses_a_newer_schema` (`user_version = 99` → `SchemaTooNew`), `open_seeds_the_14_settings_and_the_free_icon`, `unknown_time_zone_uses_the_fixed_offset`, `listener_hears_committed_areas_only`, `a_failed_migration_rolls_back` (inject a failing statement, reopen, version unchanged).
- [ ] **Step 2:** They fail.
- [ ] **Step 3:** Implement. Migrations are a numbered list, each run in its own transaction.
- [ ] **Step 4:** The Rust checks pass.
- [ ] **Step 5: Commit** `refactor(core): open a versioned SQLite store`

### Task 2: Topics and tasks

**Files:** Create `core/tunenook-core/src/store/{topics.rs,tasks.rs,resolve.rs}`; modify `core.rs`.

**Consumes:** Task 1. Day math for buckets uses `locale.rs` with plain midnight (no `dayStartHour`), as `TaskGroups.swift` and `DeadlinePreset.swift` do.

**Produces** (all on `Core`; every command takes `now_ms` and stamps `modified_at = now`, `modified_by = device_id`, bumps `meta.revision`; a command whose values equal the stored ones changes nothing and notifies nobody):
- `topics() -> Vec<TopicRow { id, name, color_hex, created_at_ms, open_tasks: u32, done_tasks: u32 }>` sorted by `created_at`
- `add_topic(name, color_hex, now_ms) -> TopicRow`, `update_topic(id, name: Option, color_hex: Option, now_ms) -> TopicRow`
- `delete_topic(id, now_ms)`, `merge_topic(source_id, target_id, now_ms)` (`Invalid` when equal; earlier merges that pointed at the source now point at the target)
- `TaskRow { id, title, estimated_sessions, actual_sessions, is_done, created_at_ms, completed_at_ms, deadline_ms, topic_id, bucket: Option<TaskBucket>, locked: bool }`, `enum TaskBucket { Overdue, Today, Tomorrow }`
- `task_board(topic_id: Option, now_ms) -> TaskBoard { overdue, today, tomorrow: Vec<TaskRow>, done_count: u32 }` with the orders of `TaskGroups.init`
- `done_tasks(topic_id: Option, offset: u32, limit: u32, now_ms) -> Vec<TaskRow>` (most recently completed first)
- `task(id, now_ms) -> Option<TaskRow>`, `add_task(NewTask { title, estimated_sessions, topic_id, deadline_ms }, now_ms)`, `update_task(id, TaskPatch, now_ms)` (each field `Option`; `deadline` is `Option<Option<i64>>`), `set_task_done(id, done, now_ms)`, `delete_task(id, now_ms)`
- `resolve(tx)`: the rules of `SyncMerge.resolve` (`TuneNook/Sync/SyncMerge.swift`: follow `merged_into` up to 16 hops, cycle or missing topic hides the task, a task without a topic is hidden, a session whose task is not visible loses it) written to the two `visible_*` columns.
- Only rows with `deleted = 0` and a visible topic are returned by queries.

- [ ] **Step 1: Failing tests:** port every case of `TuneNookTests/TaskGroupsTests.swift`, `DeadlinePresetTests.swift` and `TopicMergerTests.swift` by name; plus `deleting_a_topic_tombstones_its_tasks`, `deleting_a_task_clears_and_restamps_its_sessions`, `merge_repoints_earlier_merges`, `an_unchanged_update_does_not_stamp_or_notify`, `resolve_hides_a_task_whose_topic_chain_loops`, `actual_sessions_counts_completed_focus_only`, `a_task_done_before_today_is_locked`.
- [ ] **Step 2–4:** Fail, implement, the Rust checks pass.
- [ ] **Step 5: Commit** `refactor(core): topics and tasks in the store`

### Task 3: Sessions, goals, settings, icons, and the timer inside `Core`

**Files:** Create `core/tunenook-core/src/store/{sessions.rs,goals.rs,settings.rs,icons.rs}`; modify `core.rs`, `timer.rs` (no rule changes; `Timer` is now owned by `Core`).

**Produces:**
- `sessions_page(SessionFilter { from_ms, to_ms, kind: Option<SessionKind>, task_id: Option, completed: Option<bool> }, offset, limit) -> Vec<SessionRow { id, kind, started_at_ms, ended_at_ms, active_seconds, completed, task_id, task_title }>` newest first
- `current_goal() -> Goal { kind: GoalKind, target: u32 }`, `set_goal(kind, target, now_ms)` with the rule of `GoalHistory.set` (`TuneNook/Progress/DailyGoal.swift`): entries from today's focus day on are removed, then one is added unless it equals the last; past days are never rewritten. Removed entries become tombstones.
- `settings() -> SyncedSettings` (one typed field per known key, defaults applied when the stored value has the wrong type), `set_setting(key: SettingKey, value: SettingValue, now_ms)` (`Invalid` for a value of the wrong type or out of the ranges `SettingsTools.swift` enforces), `enum SettingValue { Int(i64), Bool(bool), Text(String), Null }`
- `reward_state() -> RewardState { unlocked_ids: Vec<String>, selected_id: String, achievements: AchievementProgress }`, `select_icon(id, now_ms)` (`Invalid` unless unlocked)
- Timer commands on `Core` with Stack A's names and rules, settings read from the store: `timer_state()`, `timer_start(task_id, now_ms)`, `timer_select_task`, `timer_start_focus`, `timer_pause(as_of_ms, now_ms)`, `timer_resume`, `timer_toggle`, `timer_abandon`, `timer_skip_break`, `timer_tick`, `timer_is_task_locked(task_id)`. Each returns `TimerOutcome { state, events }`.
- `SessionEnded { record, follow_up: Option<FollowUp> }` where `FollowUp { goal_reached_streak: Option<u32>, celebrations: Vec<CelebrationEvent>, unlocked_ids: Vec<String> }` is present for a completed focus session. The core saves every ended session (as `SessionCoordinator.sessionEnded` does today) in the same transaction in which it computes `before`/`after` (uses Task 5's progress; until Task 5 lands, `follow_up` is `None` and a test marked `#[ignore = "Task 5"]` holds the expectation).
- Deleting the timer's current task through `delete_task`/`delete_topic` returns `Busy` when `timer_is_task_locked`, otherwise deselects it (the MCP hooks' rule in `TuneNookApp.swift`).

- [ ] **Step 1: Failing tests:** `set_goal_today_never_rewrites_past_days`, `set_goal_equal_to_current_is_a_no_op`, `setting_of_wrong_type_is_refused`, `select_locked_icon_is_refused`, `a_completed_focus_session_is_saved_with_its_task`, `an_abandoned_session_is_saved_as_not_completed`, `deleting_the_running_task_is_busy`, `deleting_the_selected_idle_task_deselects_it`, `timer_reads_settings_from_the_store`, `sessions_page_is_newest_first_and_bounded`; keep Stack A's timer tests and golden replay passing against `Core`.
- [ ] **Step 2–4:** Fail, implement, the Rust checks pass.
- [ ] **Step 5: Commit** `refactor(core): sessions, goals, settings, icons and the timer in the store`

### Task 4: Data generator and benchmarks

**Files:** Create `core/tunenook-core/src/testkit.rs` (behind feature `testkit`), `core/tunenook-core/benches/store.rs`; modify `core/tunenook-core/Cargo.toml`, `.github/workflows/ci.yml` (the existing benchmark step runs both benches).

**Produces:** `testkit::ten_years(seed: u64) -> GeneratedData` (200 topics, 5,000 tasks, 50,000 sessions over ten years, deterministic) and `testkit::fill(&Core, &GeneratedData)`.

- [ ] **Step 1:** Benchmarks: `open`, `task_board`, `done_tasks` (first page), `sessions_page`, `add_task`, `set_task_done`, `timer_tick`, `a_completed_focus_session`.
- [ ] **Step 2:** Run in Release on this Mac; record the numbers in the commit body. Any number over its budget is fixed here (index, query shape, or the second read connection).
- [ ] **Step 3: Commit** `test(core): ten-year data set and store benchmarks`

---

## PR 2 — branch `core/stats` — `refactor(core): compute stats and progress in the core`

### Task 5: Focus days, totals, streak, progress

**Files:** Create `core/tunenook-core/src/stats/{mod.rs,calendar.rs,progress.rs}`, `core/tunenook-core/tests/{stats_golden.rs,golden/stats_days.json,golden/stats_streak.json}`; modify `core.rs`, `store/sessions.rs`.

**Produces:**
- `calendar::focus_day(ms, locale, day_start_hour) -> i64` = local midnight of `ms − day_start_hour h` (`FocusCalendar.day`), `add_days`, `days_between`, `week_start(day, first_weekday)`
- `Core::progress(now_ms) -> Progress { today_ms, today_seconds: f64, today_sessions: u32, goal: Goal, today_met: bool, streak_current, streak_longest, freezes_available: u32, last_seven_days_seconds: f64, achievements: AchievementProgress }`
- `Core::heatmap(from_day_ms, to_day_ms, now_ms) -> Vec<DayCell { day_ms, seconds, sessions, level: u8, met: bool, frozen: bool }>` (at most 400 days per call; `Invalid` beyond)
- Constants `FREEZE_EVERY = 7`, `MAX_FREEZES = 2`, levels as `FocusStats.level`. Session duration is `active_seconds` when > 0, else `ended − started` (`FocusSession.focusedDuration`).
- `FollowUp` of Task 3 is now filled; un-ignore its test.

- [ ] **Step 1: Golden files** from the old Swift (`FocusCalendar`, `FocusStats`, `FocusProgress`): for three zones, `dayStartHour` 0 and 4, 2,000 random instants across 2024–2027 → day start; and 40 generated histories (sessions + goal history + today) → totals, streak summary, met and frozen days, levels, last seven days.
- [ ] **Step 2: Failing tests:** replay both golden files; port every case of `TuneNookTests/FocusStatsTests.swift` by name; `progress_reads_one_aggregate_not_all_sessions` (asserts the SQL groups by day; no per-row callback).
- [ ] **Step 3–4:** Implement; the Rust checks pass; `progress` and a 53-week `heatmap` meet the 5 ms budget on the generated data (add to `benches/store.rs`).
- [ ] **Step 5: Commit** `refactor(core): focus days, streaks and progress`

### Task 6: Estimate accuracy and weekly totals

**Files:** Create `core/tunenook-core/src/stats/estimates.rs`, `core/tunenook-core/tests/golden/stats_estimates.json`; modify `core.rs`.

**Produces:**
- `Core::estimate_report(since_ms: Option<i64>, miss_limit: u32) -> EstimateReport { summary: EstimateSummary, by_topic: Vec<TopicEstimate { topic_id, summary }>, biggest_misses: Vec<EstimateMiss { task_id, title, topic_id, estimated, actual, completed_at_ms }> }` with the rules of `EstimateStats` (`eligible`, `summary`, `byGroup`, `biggestMisses`, `isWorseMiss`)
- `Core::weekly_totals(weeks: u32, now_ms) -> Vec<WeekTotal { week_start_ms, seconds, sessions }>` (`EstimateStats.weekly`; weeks start on the locale's first weekday)
- The verdict sentence (`EstimateStats.verdict`) stays in Swift; the core returns the ratio.

- [ ] **Step 1:** Golden file from the old Swift (30 generated task sets, first weekday 1 and 2). **Step 2:** Replay it; port every case of `EstimateStatsTests.swift`. **Step 3–4:** Implement; checks pass; budget met. **Step 5: Commit** `refactor(core): estimate accuracy and weekly totals`

---

## PR 3 — branch `core/sync` — `refactor(core): merge and apply snapshots in the core`

### Task 7: Snapshot codec, byte for byte

**Files:** Create `core/tunenook-core/src/sync/{mod.rs,snapshot.rs,json.rs}`, `core/tunenook-core/tests/{snapshot_golden.rs,golden/snapshots/*.json}`; modify `Cargo.toml` (`serde`, `serde_json`).

**Produces:** `DeviceSnapshot`, `SyncTopic`, `SyncTask`, `SyncSession`, `SyncSetting`, `SyncGoal`, `SyncMeta`, `SyncValue` with the fields of `TuneNook/Sync/SyncSnapshot.swift`; `DeviceSnapshot::decode(&[u8]) -> Result<_, CoreError>`; `DeviceSnapshot::encode(&self) -> Vec<u8>`.

Rules the encoder must reproduce (it is hand-written in `json.rs`; `serde_json`'s writer differs from Foundation's): keys sorted; records sorted by uppercase UUID string, goals by day, icons as strings; `nil` fields omitted; `SyncValue::Null` written as `null`; dates as `yyyy-MM-ddTHH:mm:ss.SSSZ` in UTC, including year 0001; `/` escaped as `\/`; numbers, control characters and non-ASCII text exactly as `JSONEncoder` writes them; no whitespace. The decoder accepts what Swift's accepts: unknown keys ignored, lowercase UUIDs, dates through the fast shape or general ISO 8601, a setting value that is not null/bool/integer/string fails the whole file.

- [ ] **Step 1: Golden files** from the old Swift: `DeviceSnapshot.encoded()` output for at least 12 snapshots covering Review Focus 2 and the empty snapshot, each stored as the exact bytes.
- [ ] **Step 2: Failing tests:** `decode_then_encode_is_byte_identical` over every golden file; `doubles_match_swift` (a golden list of 200 doubles with their Swift text); port every case of `SyncSnapshotTests.swift`.
- [ ] **Step 3–4:** Implement; checks pass. Encoding the generated 50,000-session snapshot takes < 60 ms, decoding < 80 ms (benchmark).
- [ ] **Step 5: Commit** `refactor(core): snapshot codec that matches the Swift bytes`

### Task 8: Merge, resolve, first-sync differences

**Files:** Create `core/tunenook-core/src/sync/{merge.rs,first_sync.rs}`, golden `tests/golden/merge_cases.json`.

**Produces:** `merge(snapshots, identity, now_ms) -> DeviceSnapshot` (`SyncMerge.merge`: newest `modified_at` wins, tie to the larger `modified_by`, tombstones older than 90 days dropped, icons united), `resolve(&DeviceSnapshot) -> ResolvedState`, `first_sync::differences(local, remote) -> Vec<Difference>` with `enum Difference { Setting { key, here: SyncValue, there: SyncValue }, Goal { day_ms, here: Goal, there: Goal } }` in the order `FirstSync.differingSettings`/`differingGoals` give, `first_sync::choose(use_this_device, local, remote, now_ms)`.

- [ ] **Step 1:** Golden file: 60 generated merge inputs (2–4 snapshots each) with the old Swift's merged bytes and resolved state. **Step 2:** Replay; port every case of `SyncMergeTests.swift`, `SyncResolveTests.swift`, `FirstSyncTests.swift` (assert raw values where the Swift test asserts labels). **Step 3–4:** Implement; checks pass. **Step 5: Commit** `refactor(core): snapshot merge, resolve and first-sync choice`

### Task 9: Capture from rows, apply, and the sync pass

**Files:** Create `core/tunenook-core/src/sync/{capture.rs,apply.rs,pass.rs}`, `core/tunenook-core/tests/{sync_scenarios.rs,golden/sync_scenarios.json}`; modify `core.rs`.

**Produces:**
- `Core::sync_pass(SyncPassInput { remote_files: Vec<Vec<u8>>, incomplete: bool, first_sync_choice: Option<bool>, radio_is_stopped: bool, device_name: String, app_version: String, now_ms: i64 }) -> Result<SyncPassOutcome, CoreError>`
- `enum SyncPassOutcome { WaitingForDownload { unreadable: Vec<u32> }, AwaitingChoice { differences: Vec<Difference> }, Done { file: Vec<u8>, unreadable: Vec<u32>, effects: Vec<SyncEffect> } }`
- `enum SyncEffect { SetRadioStation { id }, RunningTaskDeleted { title } }`
- `Core::sync_has_baseline() -> bool`, `Core::sync_forget_baseline()` (called wherever `SyncController` deletes or ignores the baseline today: read `disable()`, `cancelFirstSync()` and `removeDevice` and mirror them).
- The pass, in one transaction, mirrors `SyncController.pass` (`TuneNook/Sync/SyncController.swift:223`): no baseline and (`incomplete` or an unreadable file) → `WaitingForDownload`; capture (Decision 2 when there is no baseline, rows as they are otherwise); first-sync differences → `AwaitingChoice` unless a choice is given; merge; apply (rows replaced by merged records with their stamps, expired tombstones removed, `resolve`, icons united, settings and goals taken when they differ); deferred settings keep this device's record (`deferringUnappliedSettings`: the station while `radio_is_stopped` is false, an icon not unlocked here); the timer's current task is cleared when it is no longer visible, with `RunningTaskDeleted` when the timer is active, and the session is never stopped; Decision 5 for `exportedAt`; pending merges whose tombstone expired, was pruned or is live again are forgotten (`clearSettledMerges`).
- An apply that changes nothing bumps no revision and notifies nobody.

- [ ] **Step 1: Golden scenarios** from the old Swift pair (`SnapshotCapture` + `SnapshotApplier` + `SyncMerge`, driven as `SyncController.pass` does): 25 scripted two-device histories (edits, deletes, topic merges, revive after delete, goal changes, unknown settings keys, deferred station and icon, task deleted under a running timer, 91-day-old tombstone). For each step: the files each device wrote, as bytes. The Rust test runs one `Core` as device A against the recorded files of device B and must write A's files byte for byte, except where Decision 4 intentionally stamps at write time instead of at capture time; those steps compare with stamps normalized, and the test lists them.
- [ ] **Step 2: Failing tests:** the replay; port every case of `SnapshotCaptureTests.swift` and `SnapshotApplierTests.swift` that describes behavior still present; `a_second_pass_with_nothing_new_returns_identical_bytes`; `after_24_hours_the_file_gets_a_new_exported_at`; `a_failing_apply_changes_nothing`.
- [ ] **Step 3–4:** Implement; checks pass; the two-remote full-size pass meets 200 ms (benchmark `benches/sync.rs`).
- [ ] **Step 5: Commit** `refactor(core): capture, apply and the sync pass`

---

## PR 4 — branch `core/swift-import` — `refactor: add the core facades and the import from SwiftData`

### Task 10: `Core` across the bridge and the Swift facades

**Files:**
- Create: `core/tunenook-ffi/src/{core.rs,store.rs,stats.rs,sync.rs}`; remove `TimerCore` from `core/tunenook-ffi/src/timer.rs` once `TimerEngine` uses `Core` (this task)
- Create: `TuneNook/Core/{CoreStore.swift,TaskStore.swift,ProgressStore.swift,SettingsStore.swift,CoreLocale.swift}`
- Modify: `TuneNook/Timer/TimerEngine.swift` (holds `CoreStore`; `currentTask` becomes `currentTaskID: UUID?` plus `currentTaskTitle: String?`; keep a deprecated `currentTask: TodoTask?` shim only until Task 13 removes its last reader)
- Test: `TuneNookTests/{CoreStoreTests,TaskStoreTests,ProgressStoreTests,SettingsStoreTests}.swift`

**Produces:**
- `CoreStore` (`final class`, `Sendable`): opens `tunenook.sqlite` in `URL.applicationSupportDirectory` (tests pass a temp path), wraps every `Core` call, throws `CoreStoreError`, and fans change notices out on the main actor: `func observe(_ areas: Set<Area>, _ body: @escaping @MainActor () -> Void) -> Observation`.
- `TaskStore` (`@MainActor @Observable`): `topics`, `board` for the current `TopicFilter` (now `case all, topic(UUID)`), `doneTasks` with `loadMoreDone()`, and the commands the views use today (add, rename, set done, move, set deadline, delete, merge topic).
- `ProgressStore`: `progress`, `heatmap(range)`, `weeklyTotals`, `estimateReport(range)`; re-queries on `Sessions`, `Goals`, `Settings`, `Tasks`.
- `SettingsStore`: one observable property per synced setting with `Binding`s for the settings views, `goal`, `dayStartHour`, `rewardState`, `selectIcon`. It replaces `GoalStore`, `RewardStore` and reads of the 14 keys from `UserDefaults`.
- Facades are not yet used by the app; nothing in `TuneNookApp.swift` changes except how `TimerEngine` is built.

- [ ] **Step 1: Failing Swift tests:** `aChangeInTheCoreRefreshesTheBoard`, `noticesArriveOnTheMainActor`, `aFailedCommandLeavesTheFacadeUnchanged`, `settingsBindingWritesThroughAndNotifies`, `progressRefreshesWhenASessionEnds`; `TimerEngineTests` keep passing with tasks given as IDs.
- [ ] **Step 2–4:** Implement; both check sets pass.
- [ ] **Step 5: Commit** `refactor: expose the core store and add the Swift facades`

### Task 11: The import

**Files:**
- Create: `core/tunenook-core/src/import.rs`, `core/tunenook-ffi/src/import.rs`
- Create: `TuneNook/Migration/{LegacyStore.swift,LegacyImporter.swift,ImportGate.swift}`, `TuneNook/Views/Main/ImportFailedView.swift`
- Create fixtures: `TuneNookTests/Fixtures/legacy/{default.store,defaults.plist,sync-baseline.json}` and `…/legacy-duplicates/default.store`, written by a temporary test on the commit **before** this task with the shipping models (topics, tasks with and without deadlines, done tasks, sessions of all kinds, a goal history, unlocked icons, a pending topic merge, a baseline), checkpointed into one file
- Test: `TuneNookTests/LegacyImportTests.swift`; Rust tests in `import.rs`

**Produces:**
- `Core::import_legacy(LegacyData { topics, tasks, sessions, goals, settings: Vec<(String, SettingValue)>, unlocked_icons, selected_icon, merged_topics: Vec<(String, String)>, baseline: Option<Vec<u8>>, now_ms }) -> Result<ImportReport { topics, tasks, sessions, goals: u32 }, CoreError>`: one transaction; rows and stamps by the ported `SnapshotCapture.diff` (Decision 3); then counts of visible rows are compared with the counts given, and only then `meta.import = "done:<now>"`, `sync.has_baseline` (true when a baseline was given) and, from the baseline, `sync.published_at` (its `exportedAt`), `sync.published_identity` (its device name and app version) and `sync.published_revision` are written, so an unchanged first pass keeps the file's bytes. Any error rolls everything back. A second call after success returns `Import { reason: "already imported" }`.
- `Core::import_state() -> ImportState { Pending, Done, Fresh }`, `Core::mark_fresh_install(now_ms)`.
- `LegacyStore`: the three shipping `@Model` classes moved here unchanged inside `enum LegacyStore` so their entity names stay `Topic`, `TodoTask`, `FocusSession`; opened with `ModelConfiguration(url:allowsSave: false)`. Duplicate `syncID`s get fresh UUIDs in memory, oldest keeps its own (the rule of `SyncIDBackfill`).
- `ImportGate.run(store:defaults:oldStoreURL:baselineURL:now:) -> ImportGate.Result { ready, failed(String) }`: `Done`/`Fresh` → ready; no old store file → `mark_fresh_install`; otherwise import. `ImportFailedView` names the problem and offers Retry and Quit.

- [ ] **Step 1: Failing tests.** Rust: `import_writes_everything_or_nothing` (fail after half the rows → zero rows, no marker), `count_mismatch_refuses_the_marker`, `baseline_stamps_are_kept_for_unchanged_rows`, `no_baseline_gives_distant_past_stamps`, `pending_merge_becomes_a_tombstone_with_merged_into`, `import_twice_is_refused`. Swift: `importsTheFixtureStore` (every row, field by field), `theOldStoreIsByteIdenticalAfterImport`, `duplicateSyncIDsAreAllImported`, `aCorruptStoreFailsAndLeavesNoMarker`, `aFreshInstallStartsEmptyWithTheMarker`, `firstPassAfterImportWritesTheBaselineBytes` (import the fixture, run `sync_pass` with no remote files at the baseline's time: the file equals `sync-baseline.json` byte for byte).
- [ ] **Step 2–4:** Implement; both check sets pass.
- [ ] **Step 5: Commit** `refactor: import the SwiftData store into the core`

---

## PR 5 — branch `core/views` — `refactor: read and write through the core facades`

### Task 12: Launch, session handling and settings readers

**Files:** Modify `TuneNook/App/{TuneNookApp.swift,SessionCoordinator.swift}`, `TuneNook/Timer/TimerSettings.swift`, `TuneNook/System/AwayMonitor.swift`, `TuneNook/Audio/{MusicRules.swift,RadioPlayer.swift}`, `TuneNook/Rewards/{Celebration.swift,CelebrationCenter.swift,Rewards.swift}`, `TuneNook/Progress/DailyGoal.swift`, `TuneNook/Views/MenuBar/*`, `TuneNook/Views/Rewards/*`.

- `TuneNookApp.init` opens `CoreStore`, runs `ImportGate`, and on failure shows only `ImportFailedView` (no timer, no sync, no MCP). `fatalError` on a store that cannot open is replaced by the same screen.
- `SessionCoordinator` no longer saves or computes: it acts on `FollowUp` (goal notification, celebrations, music) and on the other two events as now.
- The 14 synced settings are read from `SettingsStore` everywhere; `RadioPlayer` keeps applying a station change itself and writes its selection through the store. `GoalStore` and `RewardStore` are deleted; their tests move to the facades.

- [ ] **Step 1: Failing tests:** `aCompletedFocusSessionCelebratesFromTheFollowUp`, `importFailureShowsOnlyTheErrorScreen`, `changingFocusMinutesInSettingsChangesTheNextPhase`. **Step 2–4:** Implement; both check sets pass. **Step 5: Commit** `refactor(app): launch on the core store and act on its events`

### Task 13: Views

**Files:** Modify `TuneNook/Views/Main/{TasksView,TopicChips,TopicEditor,MergeTopicSheet}.swift`, `TuneNook/Views/Focus/TimerHero.swift`, `TuneNook/Views/Progress/{StatsView,EstimateCard,FocusHeatmap}.swift`, `TuneNook/Views/Settings/SettingsView.swift`, `TuneNook/Views/Timer/TaskSwitch.swift`, `TuneNook/Models/{TaskGroups,TopicFilter,DeadlinePreset}.swift` (value types over `TaskRow`/`TopicRow`; the SwiftData versions go).

No `@Query`, `modelContext` or `ModelContext` remains under `TuneNook/Views`. View-state keys (`estimateRange`, settings tab, last new-task topic, now a UUID string; an old value that is not a UUID is ignored) stay in `@AppStorage`. The done list loads a page of 200 and more on scroll.

- [ ] **Step 1:** `grep -rn "@Query\|modelContext\|SwiftData" TuneNook/Views TuneNook/Models` lists what must go. **Step 2:** Update the view-model tests (`TaskGroupsTests`, `TopicFilterTests`, `DeadlinePresetTests`, `WindowNavigationTests`) to the row types. **Step 3:** Implement. **Step 4:** Both check sets pass; the grep is empty. **Step 5:** Launch a signed Debug build under a separate bundle identifier with the fixture imported, and walk: add/edit/complete/delete a task, add/merge/delete a topic, run a one-minute focus session to completion, open Stats and Settings. Record what was seen. **Step 6: Commit** `refactor(views): tasks, stats and settings on the core facades`

---

## PR 6 — branch `core/mcp` — `refactor(mcp): serve the tools from the core`

### Task 14: MCP tools

**Files:** Modify `TuneNook/MCP/Tools/{TuneNookTools,TopicTools,TaskTools,HistoryTools,SettingsTools,EntityID}.swift`, `TuneNook/App/TuneNookApp.swift`; tests `TuneNookTests/{TopicTaskToolsTests,HistoryToolsTests,SettingsToolsTests,MCPAdapterTests}.swift`.

`TuneNookTools` takes `CoreStore` (and `stations`, `now`, `calendar`). IDs are UUID strings (Decision 8); `EntityID` validates and canonicalizes them. `isBusy`/`deselect` closures go: the core answers `Busy`, mapped to the existing busy `ToolError`. Every DTO, error message and validation stays as it is; `list_sessions` keeps its limit and order using `sessions_page`; `get_progress` uses `progress`/`heatmap`.

- [ ] **Step 1:** Before changing code, record the JSON of every tool for a fixed data set as a golden file with IDs replaced by placeholders (temporary test on the old implementation). **Step 2: Failing tests:** the golden replay; existing tool tests rewritten only where they build SwiftData objects; `anIdFromBeforeTheUpdateIsNotFound`. **Step 3–4:** Implement; both check sets pass. **Step 5: Commit** `refactor(mcp): tools call the core`

---

## PR 7 — branch `core/sync-switch` — `feat: keep TuneNook's data in the shared core`

### Task 15: `SyncController` on the core

**Files:** Modify `TuneNook/Sync/{SyncController.swift,SyncFolder.swift}`, `TuneNook/Views/Settings/SyncSettingsTab.swift`; delete `TuneNook/Sync/{SnapshotCapture,SnapshotApplier,SyncMerge,SyncIDBackfill,TopicMerger}.swift` and the model parts of `SyncSnapshot.swift`, keeping in `FirstSync.swift` only the labels and descriptions; tests `SyncControllerTests.swift`, `SyncFolderTests.swift`.

`SyncFolder.read` returns file bytes plus the header fields it already decodes (`formatVersion`, `deviceID`, `deviceName`, `exportedAt`) and no longer decodes whole snapshots; "newer TuneNook" and placeholder handling stay. A pass is: read → `sync_pass` → map `unreadable` to the existing notes → apply `SyncEffect`s (`setRadioStation`, `notifyTaskDeleted`) → `writeIfChanged`. Scheduling, debounce (now triggered by core change notices instead of `ModelContext` saves), status and the first-sync dialog are unchanged. Sync does not start unless `import_state` is `Done` or `Fresh`.

- [ ] **Step 1: Failing tests:** all 21 cases of `SyncControllerTests.swift` kept by name, driven through a temp folder and a temp `CoreStore`; `aNoticeFromTheCoreSchedulesAPass`; `syncDoesNotStartBeforeImport`. **Step 2–4:** Implement; both check sets pass. **Step 5: Commit** `refactor(sync): run passes through the core`

### Task 16: SwiftData leaves the app; docs

**Files:** Delete `TuneNook/Models/{Topic,TodoTask,FocusSession}.swift` (the `Legacy` copies remain), `TuneNook/Progress/{FocusStats,FocusCalendar,EstimateStats}.swift` except types the views still show, and the Swift tests whose cases now live in Rust (`FocusStatsTests`, `EstimateStatsTests`, `SyncMergeTests`, `SyncResolveTests`, `SyncSnapshotTests`, `FirstSyncTests` model cases, `SnapshotCaptureTests`, `SnapshotApplierTests`, `TopicMergerTests`, `SyncIDBackfillTests`); modify `README.md` (Development, Structure, where data lives, how to reset a dev store), `docs/superpowers/specs/2027-01-01-shared-core-design.md` (append "As built": the nine decisions above).

- [ ] **Step 1:** For each Swift test file to delete, list its cases next to the Rust test that replaced each one, in the PR body. A case with no replacement is ported first.
- [ ] **Step 2:** `grep -rn "import SwiftData" TuneNook` shows only `TuneNook/Migration/`.
- [ ] **Step 3:** Both check sets pass; `actionlint` clean; a Release build from a clean clone succeeds and is statically linked (same checks as Stack A's PR 1).
- [ ] **Step 4: Commit** `feat: keep TuneNook's data in the shared core`

---

## Stack, pull requests and the gates before merge

- Create the stack with `gh stack init` on the first branch and `gh stack add` for each next one; submit with `gh stack submit --auto --open`, then set the seven titles above with `gh pr edit`. Each body says what moved, how it was verified, and (PRs 1–6) that it is not releasable alone. PR 7's body carries the performance numbers against the four budgets, the list of Decisions, and the checklist below.
- After each task: task review. After Task 16: one whole-stack review on the most capable model, one fix wave (each fix on the branch that owns the code, then `gh stack rebase --no-trunk`), one re-review.
- **Owner's gates, not done by agents, before anything merges** (spec, Delivery):
  1. Copy the real container's `default.store`, defaults and `sync-baseline.json` into a test bundle identifier's container; launch the PR 7 build; compare counts, today's progress, streak, goal history, unlocked icons and a sample of tasks with the shipping app.
  2. Two Macs in one sync folder, one on the shipping version and one on the PR 7 build: edit, delete, merge a topic and change a setting on each side; both converge and neither drops or duplicates a record.
  3. Update path: install the current release, use it, then update to a build of PR 7 through a local Sparkle feed or by replacing the app; the import runs once and the second launch does not import again.
- When the stack is merged and released, tell the owner so the musician-room feature can resume.
