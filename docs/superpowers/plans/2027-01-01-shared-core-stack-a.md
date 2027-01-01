# Shared Core, Stack A Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring a Rust core into the Mac app (built by CI and the release job) and move the music rules, the reward and celebration rules and the timer state machine into it, without touching stored user data.

**Architecture:** A Cargo workspace in `core/` with a plain Rust crate (`tunenook-core`) and a UniFFI facade crate (`tunenook-ffi`) built as a static library. A script builds the library and the Swift bindings; a small `CoreBindings` target compiles the bindings; the app's existing Swift types keep their public surface and call the core inside.

**Tech Stack:** Rust 1.99.1, UniFFI 0.33 (proc-macro mode, synchronous interface only), jiff (bundled time zone data), Criterion 0.8; Swift 6, XcodeGen, Swift Testing; GitHub Actions; `gh stack`.

**Spec:** `docs/superpowers/specs/2027-01-01-shared-core-design.md`

## Global Constraints

- Apple silicon only (`aarch64-apple-darwin`), macOS 14.0 minimum. The core is linked **statically**; no dylib or extra bundle.
- `TuneNook.xcodeproj` is generated and ignored. The build order from a clean checkout is `scripts/build-core.sh` → `xcodegen generate` → `xcodebuild`. Nothing built is committed: `core/target/` and `core/generated/` are git-ignored.
- The UniFFI interface is synchronous. No `async` in any exported function.
- Time crosses the bridge as `i64` milliseconds since 1970. The core never reads the clock.
- User-facing text and SF Symbol names stay in Swift. The core returns enums and IDs.
- No panic may cross the bridge. In `tunenook-core` and `tunenook-ffi`, outside tests, Clippy denies `unwrap_used`, `expect_used`, `panic` and `indexing_slicing`, and arithmetic on values that come from outside (times, minutes, counts) is checked or saturating. A poisoned mutex is recovered with `into_inner`, not unwrapped.
- Behavior the user sees does not change. Existing Swift tests for code that moves stay **unchanged** and must pass through the bridge; they are the parity proof. Every case in them is also ported to a Rust test.
- No stored data is read or written differently: SwiftData, `UserDefaults` keys and the sync files are untouched in this stack.
- Four branches, one PR each, stacked with `gh stack`. Run every `gh` command as `GH_TOKEN=$(gh auth token --user vantoantrinh96) gh …`. PR titles are exactly the ones given below (Conventional Commits; none of them triggers a release). PR bodies end with `🤖 Generated with [Claude Code](https://claude.com/claude-code)`; commits end with `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`. Never push to `main`; never merge.
- "The Rust checks" means, from `core/`: `cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test`. "The suite" means `scripts/build-core.sh && xcodegen generate && xcodebuild test -project TuneNook.xcodeproj -scheme TuneNook -destination 'platform=macOS' -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO` reporting `TEST SUCCEEDED`. Every task ends with both passing, then a commit.

## Review Focus

1. A clean checkout builds: no step depends on a file that only exists on the developer's Mac (Task 2, verified with a fresh clone in a temp directory; Task 3, verified by the CI run on the PR).
2. Settings with a zero or negative value from hand-edited defaults (`longBreakInterval` 0, minutes ≤ 0) do not crash the timer; 0 behaves as 1 (Task 6, Rust test).
3. The system clock moving backwards while a phase runs never yields a negative remaining time or active duration, and never panics (Task 6, Rust test).
4. A time zone identifier the core does not know falls back to UTC day boundaries and the timer still works (Task 7, Swift test).
5. A task deselected while its focus session runs (the MCP `deselect` hook sets `currentTask = nil`) ends as a session with no task, not with the old one (Task 7, Swift test).

---

## PR 1 — branch `core/build-pipeline` — `build: add the Rust core and link it into the app`

### Task 1: Cargo workspace and the two crates

**Files:**
- Create: `core/Cargo.toml` (workspace, `resolver = "3"`, shared lints table with the denied Clippy lints), `core/rust-toolchain.toml` (`channel = "1.99.1"`, components `rustfmt`, `clippy`, target `aarch64-apple-darwin`), `core/Cargo.lock` (committed)
- Create: `core/tunenook-core/Cargo.toml`, `core/tunenook-core/src/lib.rs`
- Create: `core/tunenook-ffi/Cargo.toml` (`crate-type = ["staticlib", "lib"]`, depends on `uniffi = "0.33"` and `tunenook-core`), `core/tunenook-ffi/src/lib.rs`, `core/tunenook-ffi/src/bin/uniffi-bindgen.rs` (`uniffi::uniffi_bindgen_main()`, behind the `cli` feature of `uniffi`)
- Modify: `.gitignore` (add `core/target/`, `core/generated/`)

**Produces:**
- `tunenook_core::version() -> &'static str` (the crate version)
- FFI, namespace `tunenook_ffi` (`uniffi::setup_scaffolding!()`):
  - `core_version() -> String`
  - `bridge_probe_noop()` and `bridge_probe_echo(value: String) -> String` (used once to measure call cost; they stay, they are tiny)
- Release profile in the workspace: `lto = "thin"`, `codegen-units = 1`, `panic = "unwind"`, `strip = "debuginfo"`

- [ ] **Step 1: Failing test** in `tunenook-core/src/lib.rs`: `version_matches_the_manifest` asserts `version() == env!("CARGO_PKG_VERSION")` and that it is not empty. In `tunenook-ffi`: `echo_returns_its_input` asserts `bridge_probe_echo("nốt ♪".into()) == "nốt ♪"`.
- [ ] **Step 2:** `cd core && cargo test` fails to compile.
- [ ] **Step 3:** Implement the functions above.
- [ ] **Step 4:** The Rust checks pass.
- [ ] **Step 5: Commit** `build(core): add the Cargo workspace and the FFI crate`

### Task 2: Build script, bindings target and the first call from Swift

**Files:**
- Create: `scripts/build-core.sh`
- Create: `TuneNook/Core/CoreInfo.swift`
- Modify: `project.yml`, `TuneNook/App/TuneNookApp.swift` (one log line at launch), `README.md` (Development and Structure sections)
- Test: `TuneNookTests/CoreBridgeTests.swift`

**Consumes:** the FFI functions of Task 1.

**Produces:**
- `scripts/build-core.sh [debug|release]` (default `release`; also reads Xcode's `CONFIGURATION` when set). It prepends `$HOME/.cargo/bin` to `PATH`, builds `tunenook-ffi` for `aarch64-apple-darwin`, runs the crate's `uniffi-bindgen generate --library … --language swift`, and writes:
  - `core/generated/TuneNookCoreFFI.xcframework` (the static library plus `Headers/` holding the generated header and a `module.modulemap`)
  - `core/generated/Swift/tunenook_ffi.swift`
  It is idempotent and exits non-zero with a one-line message when `cargo` is missing.
- `project.yml`: a new target `CoreBindings` (`library.static`, macOS, sources `core/generated/Swift`, dependency on the xcframework, not embedded). Try `SWIFT_VERSION: "6.0"` first; if the generated file does not compile in Swift 6 mode, set `"5"` **for this target only** and say so in the task report. The `TuneNook` target depends on `CoreBindings` and gets a pre-build script phase that runs `scripts/build-core.sh` (with `ENABLE_USER_SCRIPT_SANDBOXING: NO`), so editing Rust and pressing Build in Xcode works.
- `enum CoreInfo { static var version: String }` in the app, wrapping `coreVersion()`.
- At launch the app writes `core <version>` through the existing `DiagnosticLog` (pick the category the launch lines already use).

- [ ] **Step 1: Failing test** `CoreBridgeTests`:

```swift
@Test func coreReportsItsVersion()   // CoreInfo.version matches #"^\d+\.\d+\.\d+$"#
@Test func echoSurvivesNonASCII()    // bridgeProbeEcho(value: "nốt ♪") == "nốt ♪"
@Test func bridgeCallCost()          // 100_000 calls each of bridgeProbeNoop() and bridgeProbeEcho("hello");
                                     // prints "bridge noop: <n> ns/call, echo: <n> ns/call"; expects noop < 50_000 ns/call
```

- [ ] **Step 2:** The suite fails (no such symbols).
- [ ] **Step 3:** Write the script, the target, `CoreInfo` and the log line. Update the README: Rust via rustup is a requirement, the build order, `core/` and `TuneNook/Core/` in Structure.
- [ ] **Step 4:** The suite passes. Then prove a clean checkout builds: `git clone . "$TMPDIR/tn-clean"` after committing, and in it run `scripts/build-core.sh && xcodegen generate && xcodebuild -scheme TuneNook -destination 'platform=macOS' -derivedDataPath build build CODE_SIGNING_ALLOWED=NO`; expect `BUILD SUCCEEDED`. Delete the clone.
- [ ] **Step 5:** Run `bridgeCallCost` once against a Release build (`-configuration Release ENABLE_TESTABILITY=YES`) and keep the printed line for the PR body.
- [ ] **Step 6: Commit** `build(core): build the core with a script and call it from the app`

### Task 3: CI, release job and security scan

**Files:**
- Modify: `.github/workflows/ci.yml`, `.github/workflows/release.yml`

**Produces:**
- `ci.yml`, job `security`: Semgrep gains `--config p/rust`; a new step checks `core/Cargo.lock` against the RustSec advisory database with `cargo-audit`, installed as a prebuilt binary pinned by version and SHA-256 in `env`, the way Gitleaks is pinned.
- `ci.yml`, new job `core` (name `Core`, `ubuntu-latest`, `needs: security`, 15 minutes): caches `~/.cargo/registry`, `~/.cargo/git` and `core/target` keyed on `core/Cargo.lock` and `core/rust-toolchain.toml` (with `actions/cache` pinned by commit SHA); runs `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `cargo test -p tunenook-core -p tunenook-ffi` from `core/`. The toolchain comes from `rust-toolchain.toml` (rustup is on the runner).
- `ci.yml`, job `test`: `needs: [security, core]` (so the required check "Test" also gates on the core), the same cache with a macOS key, and `scripts/build-core.sh` before "Generate project".
- `release.yml`, job `build`: the same cache and `scripts/build-core.sh release` before `xcodegen generate`.
- Workflow permissions stay `contents: read` in CI. Every third-party action is pinned by commit SHA with the version in a comment, as the existing ones are.

- [ ] **Step 1:** Make the changes.
- [ ] **Step 2:** Validate locally: `docker run --rm -v "$PWD:/src" -w /src semgrep/semgrep:1.184.0 semgrep scan --metrics=off --error --config p/swift --config p/secrets --config p/github-actions --config p/rust` exits 0 (if Docker is not running, say so in the report and rely on the PR's CI run); `ruby -ryaml -e 'YAML.load_file(ARGV[0])' <file>` parses both workflows.
- [ ] **Step 3:** The Rust checks and the suite pass.
- [ ] **Step 4: Commit** `ci: build, test and scan the Rust core`

---

## PR 2 — branch `core/music-rules` — `refactor(music): move the music rules into the core`

### Task 4: Music rules

**Files:**
- Create: `core/tunenook-core/src/music.rs`, `core/tunenook-core/tests/music_golden.rs`, `core/tunenook-core/tests/golden/music_rules.json`, `core/tunenook-ffi/src/music.rs`
- Modify: `core/tunenook-core/src/lib.rs`, `core/tunenook-ffi/src/lib.rs`, `TuneNook/Audio/MusicRules.swift`
- Tests that must pass unchanged: `TuneNookTests/MusicRulesTests.swift`, `TuneNookTests/YouTubeMusicRulesTests.swift`

**Produces (core, mirrored one-to-one as UniFFI enums and functions):**

```rust
pub enum BreakAction { KeepPlaying, LowerVolume, Stop, SwitchStation }
pub enum MusicMoment { Focus, BreakTime, FocusReady, Paused, Stopped }
pub enum RadioCommand { LeaveAlone, Play { station_id: String, volume: f32 }, Suspend, Stop }
pub enum YouTubeCommand { LeaveAlone, Pause, Suspend, Resume { volume: f32 }, SetVolume { volume: f32 } }
pub const BREAK_VOLUME: f32 = 0.3;
pub fn radio_command(moment: MusicMoment, playing: bool, suspended: bool, break_action: BreakAction,
                     break_station_id: Option<&str>, focus_station_id: &str) -> RadioCommand;
pub fn youtube_command(moment: MusicMoment, playing: bool, suspended: bool, break_action: BreakAction) -> YouTubeCommand;
```

**Swift after this task:** `MusicRules`, `MusicMoment`, `MusicCommand`, `YouTubeMusicCommand`, `YouTubeMusicRules` and `MusicDirector` keep their names, cases, raw values and titles. The bodies of `MusicRules.command(for:playing:suspended:focusStationID:)` and `YouTubeMusicRules.command(for:playing:suspended:breakAction:)` become a call to the core plus a mapping between the Swift and generated enums. `MusicRules.breakVolume` reads the core's constant. No other Swift file changes.

- [ ] **Step 1: Golden file from the current Swift code.** Add a temporary test that writes, for every combination of 5 moments × `playing` × `suspended` × 4 break actions × break station (`nil`, `"b"`) with focus station `"f"`, the radio command and the YouTube command, as JSON, to `FileManager.default.temporaryDirectory`. Run it, copy the file to `core/tunenook-core/tests/golden/music_rules.json` (160 rows), delete the temporary test.
- [ ] **Step 2: Failing Rust tests.** `music_golden.rs`: `matches_the_swift_table` loads the JSON and asserts both functions row by row. In `music.rs`, port every case of `MusicRulesTests` (6 tests) and the 6 pure-rule tests of `YouTubeMusicRulesTests` (`breakFollowsTheBreakSetting` through `stopAndSkippedPausedBreakStayOff`), same names in snake case, same inputs and expected values.
- [ ] **Step 3:** `cargo test` fails to compile. Implement `music.rs` and the FFI mirror.
- [ ] **Step 4:** The Rust checks pass. Switch the Swift bodies to the core.
- [ ] **Step 5:** The suite passes with both Swift test files unchanged (`git diff --stat main -- TuneNookTests/MusicRulesTests.swift TuneNookTests/YouTubeMusicRulesTests.swift` is empty).
- [ ] **Step 6: Commit** `refactor(music): move the music rules into the core`

---

## PR 3 — branch `core/reward-rules` — `refactor(rewards): move reward and celebration rules into the core`

### Task 5: Icon requirements and celebrations

**Files:**
- Create: `core/tunenook-core/src/rewards.rs`, `core/tunenook-ffi/src/rewards.rs`
- Modify: the two `lib.rs`, `TuneNook/Rewards/Rewards.swift`, `TuneNook/Rewards/Celebration.swift`
- Tests that must pass unchanged: `TuneNookTests/RewardsTests.swift`

**Produces (core, mirrored in the FFI):**

```rust
pub struct AchievementProgress { pub total_sessions: u32, pub longest_streak: u32, pub goal_days: u32 }
pub enum Requirement { Free, Sessions { count: u32 }, Streak { days: u32 }, GoalDays { days: u32 } }
pub struct IconRule { pub id: String, pub requirement: Requirement }
pub fn icon_rules() -> Vec<IconRule>;            // catalogue order: note, timer, flame, leaf, star, headphones,
                                                 // sparkles, mountain, trophy, crown with Free, Sessions 1, Streak 3,
                                                 // Sessions 10, Streak 7, Sessions 25, Streak 14, GoalDays 20,
                                                 // Sessions 100, Streak 30
pub fn is_earned(requirement: &Requirement, progress: &AchievementProgress) -> bool;
pub fn completion(requirement: &Requirement, progress: &AchievementProgress) -> f64;   // 0.0 ... 1.0
pub fn newly_unlocked(progress: &AchievementProgress, unlocked_ids: &[String]) -> Vec<String>; // catalogue order

pub struct RewardSnapshot { pub today_met: bool, pub current_streak: u32 }
pub enum Celebration { SessionComplete, GoalReached { streak: u32 }, StreakMilestone { days: u32 }, IconUnlocked { icon_id: String } }
pub const STREAK_MILESTONES: [u32; 11] = [3, 7, 14, 21, 30, 50, 75, 100, 150, 200, 365];
pub fn celebrations(before: &RewardSnapshot, after: &RewardSnapshot, unlocked_icon_ids: &[String]) -> Vec<Celebration>;
pub enum CelebrationLevel { Off, Milestones, EverySession }
pub fn level_allows(level: CelebrationLevel, celebration: &Celebration) -> bool;
```

**Swift after this task:** `MenuBarIcon` keeps `id`, `symbol`, `name`, `requirement`, `requirementText`, `progressText`, `classic`, `all`, `with(id:)`. `MenuBarIcon.all` is built from `iconRules()` joined with a Swift table of `id → (symbol, name)`; an ID the Swift table does not know is skipped. `isEarned(by:)` and `completion(for:)` call the core. `RewardStore.update(with:)` uses `newlyUnlocked`. `Celebrations.events(before:after:unlocked:taskTitle:)` calls `celebrations` and maps back, attaching `taskTitle` to `.sessionComplete` and the `MenuBarIcon` to `.iconUnlocked`. `Celebrations.streakMilestones` reads the core's constant. `CelebrationLevel.allows` calls `levelAllows`. Negative Swift `Int`s are clamped to 0 before crossing.

- [ ] **Step 1: Failing Rust tests** in `rewards.rs`: the 7 cases of `RewardsTests` ported by name (the store-level ones expressed through `newly_unlocked`: `first_session_unlocks_stopwatch` → `newly_unlocked({1,0,0}, ["note"]) == ["timer"]`; `unlocks_survive_lower_progress` → `newly_unlocked({0,0,0}, ["note","timer"])` is empty), plus:
  - `catalogue_is_the_ten_icons_in_order` asserts the IDs and requirements listed above
  - `completion_is_clamped` → `completion(Sessions{10}, {25,0,0}) == 1.0`, `completion(Streak{7}, {0,3,0}) ≈ 3/7`
  - `zero_requirement_does_not_divide_by_zero` → `completion(Sessions{0}, {0,0,0}) == 1.0`
  - `unknown_unlocked_ids_are_ignored` → `newly_unlocked({1,0,0}, ["note","future-icon"]) == ["timer"]`
  - `milestone_replaces_goal_message_for_each_milestone` loops `STREAK_MILESTONES`
- [ ] **Step 2:** Fails to compile. Implement core and FFI.
- [ ] **Step 3:** The Rust checks pass. Switch the Swift bodies.
- [ ] **Step 4:** The suite passes with `RewardsTests.swift` unchanged.
- [ ] **Step 5: Commit** `refactor(rewards): move reward and celebration rules into the core`

---

## PR 4 — branch `core/timer` — `refactor(timer): move the timer state machine into the core`

### Task 6: Timer state machine in the core

**Files:**
- Create: `core/tunenook-core/src/timer.rs`, `core/tunenook-core/src/error.rs`, `core/tunenook-core/benches/timer.rs`
- Modify: `core/tunenook-core/Cargo.toml` (`jiff` with the bundled time zone database always on, so every platform computes the same days; `criterion` as a dev-dependency), `core/tunenook-core/src/lib.rs`, `.github/workflows/ci.yml` (job `core`: after the tests, run the benchmark once and append its summary lines to `$GITHUB_STEP_SUMMARY`; it never fails the job)

**Produces:**

```rust
pub enum CoreError { UnknownTimeZone { id: String } }
pub struct TimerSettings { pub focus_minutes: i32, pub short_break_minutes: i32, pub long_break_minutes: i32,
                           pub long_break_interval: i32, pub auto_start_breaks: bool, pub auto_start_focus: bool }
pub enum SessionKind { Focus, ShortBreak, LongBreak }
pub enum TimerStatus { Idle, Running { ends_at_ms: i64 }, Paused { remaining_ms: i64 } }
pub struct SessionRecord { pub kind: SessionKind, pub started_at_ms: i64, pub ended_at_ms: i64,
                           pub active_ms: i64, pub completed: bool, pub task_id: Option<String> }
pub enum TimerEvent { RunningScheduled { kind: SessionKind, ends_at_ms: i64 },
                      RunningCancelled { paused: bool },
                      SessionEnded { record: SessionRecord } }
pub struct TimerState { pub phase: SessionKind, pub status: TimerStatus, pub completed_focus_count: u32,
                        pub current_task_id: Option<String>, pub now_ms: i64 }

impl Timer {
    pub fn new(time_zone: &str, now_ms: i64) -> Result<Timer, CoreError>;
    pub fn state(&self) -> TimerState;
    pub fn set_current_task(&mut self, task_id: Option<String>);                 // no events, no abandon
    pub fn start(&mut self, task_id: Option<String>, s: &TimerSettings, now_ms: i64) -> Vec<TimerEvent>;
    pub fn select_task(&mut self, task_id: Option<String>, now_ms: i64) -> Vec<TimerEvent>;
    pub fn start_focus(&mut self, task_id: String, s: &TimerSettings, now_ms: i64) -> Vec<TimerEvent>;
    pub fn pause(&mut self, as_of_ms: Option<i64>, now_ms: i64) -> Vec<TimerEvent>;
    pub fn resume(&mut self, now_ms: i64) -> Vec<TimerEvent>;
    pub fn toggle(&mut self, s: &TimerSettings, now_ms: i64) -> Vec<TimerEvent>;
    pub fn abandon(&mut self, now_ms: i64) -> Vec<TimerEvent>;
    pub fn skip_break(&mut self, s: &TimerSettings, now_ms: i64) -> Vec<TimerEvent>;
    pub fn tick(&mut self, s: &TimerSettings, now_ms: i64) -> Vec<TimerEvent>;
}
pub fn duration_ms(s: &TimerSettings, kind: SessionKind) -> i64;   // max(minutes, 1) * 60_000
```

**Rules:** exactly those of `TuneNook/Timer/TimerEngine.swift` as it is on `main`; read it line by line and keep each one, including: events are emitted in the order the Swift code calls its callbacks; `RunningCancelled.paused` is true only when the cancel came from `pause`; a completed focus chooses long or short break by `completed_focus_count % interval`; an auto-started next phase starts at the previous end date and `tick` catches up through several phases after sleep; the long-break count restarts when the local day (in `time_zone`) changes; `pause(as_of)` never backdates past the start of the current run; `SessionRecord.task_id` is set only for focus. `long_break_interval <= 0` is treated as 1.

- [ ] **Step 1: Failing Rust tests** in `timer.rs`, clock starting at `1_800_000_000_000` ms, zone `"UTC"`, settings with both auto-starts off unless the Swift test sets them: port all 12 tests of `TimerEngineTests` by name with the same steps and expectations (`focus_completes_into_short_break`, `pause_freezes_remaining_time` → remaining `900_000`, `active_duration_excludes_pauses` → `1_500_000`, `abandon_does_not_count`, `long_break_after_interval`, `long_break_cycle_starts_over_on_a_new_day`, `focus_finishing_after_midnight_counts_for_the_new_day`, `sleeping_through_phases_catches_up`, `skip_break_returns_to_focus`, `picking_task_after_starting_without_one_keeps_timer`, `switching_task_mid_session_needs_confirm_and_resets`, `switching_during_break_is_free`; the two `requestSwitch` tests are expressed with `select_task`/`start_focus` and the `is task locked` condition `phase == Focus && status != Idle && current_task_id.is_some()`). Add:
  - `events_follow_the_swift_callback_order`: start → `[RunningScheduled{Focus, now+1_500_000}]`; pause → `[RunningCancelled{paused:true}]`; abandon while running → `[RunningCancelled{paused:false}, SessionEnded{completed:false}]`; completion with `auto_start_breaks` → `[SessionEnded{completed:true}, RunningScheduled{ShortBreak, end+300_000}]`
  - `zero_interval_and_zero_minutes_do_not_crash`: interval 0 and all minutes 0 → durations are `60_000`, every focus is followed by a long break, no panic
  - `clock_going_backwards_is_harmless`: start, move the clock back one hour, tick, pause → remaining is within `0..=1_500_000`, then abandon → `active_ms >= 0`
  - `day_boundary_uses_the_time_zone`: zone `"America/New_York"`, two focus sessions either side of local midnight on 2026-11-01 (the day clocks go back) → the count restarts at local midnight, not at UTC midnight
  - `unknown_time_zone_is_an_error`: `Timer::new("Mars/Olympus", 0)` is `Err(UnknownTimeZone)`
  - `deselecting_mid_session_drops_the_task`: start with a task, `set_current_task(None)`, run to completion → the record's `task_id` is `None`
- [ ] **Step 2:** Fails to compile. Implement.
- [ ] **Step 3:** Benchmark `timer_tick` (a running timer, one `tick` per iteration) and `timer_full_cycle` (start → complete → break → complete). The Rust checks pass; `cargo bench --bench timer -- --quick` prints both.
- [ ] **Step 4: Commit** `refactor(core): add the timer state machine`

### Task 7: `TimerEngine` becomes a facade over the core

**Files:**
- Create: `core/tunenook-ffi/src/timer.rs`
- Modify: `core/tunenook-ffi/src/lib.rs`, `TuneNook/Timer/TimerEngine.swift`, `TuneNook/Timer/TimerSettings.swift` (a mapping to the core's settings record only)
- Test: `TuneNookTests/TimerEngineTests.swift` (existing tests unchanged; two added)

**Consumes:** everything Task 6 produces.

**Produces:**
- FFI: the records and enums of Task 6 as UniFFI types; `CoreError` as a UniFFI error; an object `TimerCore` (a `Mutex<Timer>` inside, constructor `new(time_zone: String, now_ms: i64)` that throws) with one method per `Timer` method, same names and parameters.
- Swift: `TimerEngine` keeps its whole public surface and observable behavior: `init(clock:settings:calendar:)`, `phase`, `status` (`Status` with `Date` and `TimeInterval`), `completedFocusCount`, `now`, settable `currentTask: TodoTask?`, the three callbacks, `settings`, `remaining`, `progress`, `isRunning`, `isPaused`, `isActive`, `isTaskLocked`, `cyclePosition`, `start(task:)`, `selectTask`, `startFocus(on:)`, `pause(asOf:)`, `resume`, `toggle`, `abandon`, `skipBreak`, `startTicking`, `tick`. `SessionRecord` (Swift) is unchanged. No other Swift file changes.

**How the facade works:**
- The time zone is `calendar.timeZone.identifier`. If the core rejects it, the facade retries with `"UTC"` and writes one line to `DiagnosticLog`.
- `Date` ↔ milliseconds: `Int64((date.timeIntervalSince1970 * 1000).rounded())` and back.
- Task identity is `TodoTask.syncID.uuidString`. The facade owns `currentTask`; setting it from outside calls `setCurrentTask`.
- After each core call: copy `state()` into the stored observable properties (assign only what changed), then deliver the returned events to the callbacks in order. A `SessionEnded` record's `task` is the facade's `currentTask` **as it was before the call** when the record's `task_id` equals that task's ID, otherwise `nil`. In `selectTask` and `startFocus(on:)` the facade's `currentTask` changes to the new task only after the events are delivered.

- [ ] **Step 1: Failing Swift tests** added to `TimerEngineTests`:

```swift
@Test func unknownTimeZoneFallsBackToUTC()
// a Calendar whose timeZone is TimeZone(secondsFromGMT: 12_345)! (identifier "GMT+0325", not in the database)
// → the engine is created, start(); advance 25 min; tick() → phase == .shortBreak
@Test func deselectedTaskIsNotRecorded()
// start(task: t); engine.currentTask = nil; advance 25 min; tick()
// → records.count == 1, records[0].completed, records[0].task == nil
```

- [ ] **Step 2:** The suite fails on these two (the second may already pass on the old code; the first must be written so it compiles against both).
- [ ] **Step 3:** Implement the FFI object and rewrite `TimerEngine` as the facade. Delete the state-machine code from Swift.
- [ ] **Step 4:** The Rust checks and the suite pass; `git diff main -- TuneNookTests/TimerEngineTests.swift` shows only the two added tests. Launch the built app once (`open build/dd/Build/Products/Debug/TuneNook.app`), start a focus session, pause, resume and stop it, and confirm the menu bar time moves and the diagnostic log shows `core <version>`; then quit that instance (by its process ID).
- [ ] **Step 5: Commit** `refactor(timer): run the timer on the core`

---

## Stack and pull requests

- [ ] Before Task 1: from an up-to-date `main`, start the stack with `gh stack init` on branch `core/build-pipeline` (read `gh stack init --help` first; v0.1.1). Commit the spec and this plan on that branch as `docs: design and plan for the shared core` so they travel with PR 1.
- [ ] After Task 3, 4, 5: `gh stack add core/music-rules`, then `core/reward-rules`, then `core/timer`, each before the task that belongs to it.
- [ ] After Task 7: `gh stack submit` (read its `--help` for how titles and bodies are given), then set each PR's title to the one in this plan and a body that says what moved, how it was verified, and, for PR 1, the measured bridge cost line. PR 1's body also states: none of these titles triggers a release, and stack B must wait for a release that contains stack A.
- [ ] Wait for CI on all four PRs. Fix what fails on the branch that owns it, then `gh stack rebase`/`push` so the branches above follow. Do not merge.
