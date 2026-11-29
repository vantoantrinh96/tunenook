# Today / Tomorrow Tasks Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every task is due today or tomorrow; the task list groups open tasks into Overdue / Today / Tomorrow with counts, Done is collapsed, and a done task whose day has passed cannot be reopened.

**Architecture:** Grouping and the lock rule are pure functions on `TodoTask` (no data change, no migration), used by the SwiftUI views and by the MCP tools. Deadline entry is narrowed to `DeadlinePreset` (`today`, `tomorrow`) in the new-task bar, the Edit sheet and MCP.

**Tech Stack:** Swift, SwiftUI, SwiftData, Swift Testing, xcodebuild.

**Spec:** `docs/superpowers/specs/2026-11-29-today-tomorrow-tasks-design.md`

## Global Constraints

- UI labels in English: section titles `Overdue (n)`, `Today (n)`, `Tomorrow (n)`, `Done` (no count).
- Deadlines are stored as the start of the chosen day in the relevant calendar (`Calendar.current` in the app, `TuneNookTools.calendar` in MCP).
- No change to the SwiftData model, sync, or the Progress page (`StatsView`).
- Tests: `xcodebuild -scheme TuneNook -destination 'platform=macOS' -derivedDataPath build test` (add `-only-testing:TuneNookTests/<Suite>` to scope).
- Work on branch `feat/today-tomorrow-tasks`; commit messages follow the repo style (`feat(tasks): …`) and end with the attribution line.

## Review Focus

1. Midnight rollover with the window open: Tomorrow tasks must move to Today, Today open tasks to Overdue, and a done-yesterday task becomes locked — without relaunching. (Pinned by group/lock tests at two `now` values in Task 1; views refresh on `NSCalendarDayChanged` in Task 3.)
2. MCP deadline given as a full ISO timestamp late in the day (e.g. `2027-01-16T23:30:00+07:00`) must count as that calendar day and be stored as its start. (Test in Task 2.)
3. Legacy data: open task with no deadline → Overdue; open task due in 5 days → Tomorrow; done task with no deadline → locked. (Tests in Task 1.)
4. Reopening from the menu-bar mini player must obey the same lock as the list. (Task 3, manual check.)
5. MCP `create_task` without `topic_id` must still report the topic error first (existing `MCPAdapterTests.toolErrorBecomesIsError`). (Task 2 keeps check order.)

---

### Task 1: Pure grouping, lock rule and trimmed presets

**Files:**
- Modify: `TuneNook/Models/DeadlinePreset.swift`
- Create: `TuneNook/Models/TaskGroups.swift`
- Modify: `TuneNookTests/DeadlinePresetTests.swift`
- Create: `TuneNookTests/TaskGroupsTests.swift`

**Interfaces:**
- Produces:
  - `enum DeadlinePreset: CaseIterable { case today, tomorrow }` with `title`, `date(from:calendar:) -> Date`, and new `static func matching(_ deadline: Date?, now: Date = .now, calendar: Calendar = .current) -> DeadlinePreset?` (the preset whose day equals the deadline's day, else nil). Remove `nextWeek`, `unexpired`, `shortLabel`.
  - `enum TaskBucket { case overdue, today, tomorrow }`
  - `extension TodoTask { func bucket(now: Date = .now, calendar: Calendar = .current) -> TaskBucket?` (nil when done) `; func isLocked(now: Date = .now, calendar: Calendar = .current) -> Bool }`
  - `struct TaskGroups { let overdue, today, tomorrow, done: [TodoTask]; init(_ tasks: [TodoTask], now: Date = .now, calendar: Calendar = .current) }`

Rules (from spec): bucket by deadline's start-of-day vs today: `< today` or `nil` → overdue; `== today` → today; `>= tomorrow` → tomorrow. Locked = `isDone && (deadline == nil || startOfDay(deadline) < today)`. Ordering: today/tomorrow by `createdAt` ascending; overdue by deadline ascending with nil-deadline tasks last (then `createdAt`); done by `completedAt ?? createdAt` descending (same as `Topic.doneTasks`).

- [ ] **Step 0: Branch and commit spec + plan**

```bash
git switch -c feat/today-tomorrow-tasks
git add docs/superpowers/specs/2026-11-29-today-tomorrow-tasks-design.md docs/superpowers/plans/2026-11-29-today-tomorrow-tasks.md
git commit -m "docs: design and plan for today/tomorrow tasks"
```

- [ ] **Step 1: Write failing tests**

In `DeadlinePresetTests` delete the `nextWeek*`, `shortLabel*`, `pickedDayThatHasPassedIsDropped` tests; change `titles` to expect `["Today", "Tomorrow"]`; add:

```swift
@Test func matchingFindsTodayAndTomorrowOnly() {
    let now = date(2026, 11, 25, 15, 30)
    #expect(DeadlinePreset.matching(date(2026, 11, 25), now: now, calendar: calendar) == .today)
    #expect(DeadlinePreset.matching(date(2026, 11, 26, 18), now: now, calendar: calendar) == .tomorrow)
    #expect(DeadlinePreset.matching(date(2026, 11, 24), now: now, calendar: calendar) == nil)
    #expect(DeadlinePreset.matching(date(2026, 11, 27), now: now, calendar: calendar) == nil)
    #expect(DeadlinePreset.matching(nil, now: now, calendar: calendar) == nil)
}
```

New `TaskGroupsTests` (UTC gregorian calendar, same `date(...)` helper; `TodoTask` instances need no ModelContext). `now = date(2026, 11, 25, 15)`:

```swift
@Test func bucketsByDeadlineDay()      // deadline 11-24 → .overdue, nil → .overdue, 11-25 → .today, 11-26 → .tomorrow, 11-30 → .tomorrow; done task → nil
@Test func rollsOverAtMidnight()       // task due 11-26: .tomorrow at now, .today at date(2026,11,26,0,1); task due 11-25: .today at now, .overdue at date(2026,11,26,0,1)
@Test func lockOnlyDoneAndPastOrNoDeadline() // done+11-24 → true; done+nil → true; done+11-25 → false; open+11-24 → false; done+11-25 at date(2026,11,26,0,1) → true
@Test func groupsAndOrders()           // overdue order: [due 11-20, due 11-23, no deadline]; today/tomorrow by createdAt; done newest completedAt first
```

- [ ] **Step 2: Run, expect FAIL** (`-only-testing:TuneNookTests/DeadlinePresetTests -only-testing:TuneNookTests/TaskGroupsTests`): compile errors for `matching`, `TaskGroups`.

- [ ] **Step 3: Implement** the Produces list above. `TaskListView` still references `nextWeek`/`unexpired`/`shortLabel`; to keep the app building, in this task also replace those call sites in `NewTaskBar`/`DeadlineButton` with a minimal stub (`DeadlineButton` deleted, `NewTaskBar` gets `@State private var day: DeadlinePreset = .today` and passes `day.date(from: .now)` to `TodoTask`). Task 3 adds the real control.

- [ ] **Step 4: Run, expect PASS**, plus full test suite still green.

- [ ] **Step 5: Commit** `feat(tasks): group tasks by day and lock past done tasks`

---

### Task 2: MCP enforces today/tomorrow and the lock

**Files:**
- Modify: `TuneNook/MCP/Tools/TaskTools.swift`
- Modify: `TuneNook/MCP/MCPToolCatalog.swift:29-43`
- Modify: `TuneNookTests/TopicTaskToolsTests.swift`

**Interfaces:**
- Consumes: `DeadlinePreset.matching`, `TodoTask.isLocked(now:calendar:)` from Task 1.
- Produces: `func validDeadline(_ string: String) throws -> Date` on `TuneNookTools` (parse with `parseDate`, return `calendar.startOfDay`, throw unless `DeadlinePreset.matching(_, now: now(), calendar: calendar) != nil`).

Exact error messages:
- missing on create: `"deadline is required: today or tomorrow (YYYY-MM-DD)."`
- not today/tomorrow: `"deadline must be today or tomorrow."`
- null on update: `"deadline cannot be null; a task must be due today or tomorrow."`
- reopen locked: `"This task is done and its day has passed; it cannot be reopened."`

`createTask` check order: title → topic_id → estimate → deadline (keeps `toolErrorBecomesIsError` passing).

Catalog: `create_task` `deadline` description `"Deadline: today or tomorrow, as YYYY-MM-DD or ISO 8601."`, add `"deadline"` to `required`; `update_task` `deadline` becomes `string("New deadline: today or tomorrow, as YYYY-MM-DD or ISO 8601.")`; `done` description `"True marks the task done, false reopens it (not allowed once a done task's day has passed)."`

- [ ] **Step 1: Update tests.** Test `fixedNow` is 2027-01-15 15:00 in Asia/Ho_Chi_Minh, so today = `2027-01-15`, tomorrow = `2027-01-16`.
  - `createTask` helper: when `json` has no `"deadline"`, merge in `"deadline":"2027-01-15"`.
  - Replace `2026-12-01`/`2026-12-05` deadlines in existing tests with `2027-01-15`/`2027-01-16`; the test that cleared with `null` now expects the null error and `task.deadline` unchanged; the test at line ~75 asserting `created["deadline"] == nil` must create with a deadline and assert it is a String.
  - New tests:

```swift
@Test func createRequiresTodayOrTomorrow()  // no deadline → "deadline is required: today or tomorrow (YYYY-MM-DD)."; "2027-01-14" and "2027-01-17" → "deadline must be today or tomorrow."
@Test func lateTimestampCountsAsThatDay()   // "2027-01-16T23:30:00+07:00" accepted; stored deadline == calendar.date(from: 2027-01-16)
@Test func updateRejectsNullAndFarDeadline()
@Test func cannotReopenLockedTask()         // insert TodoTask(deadline: 2027-01-14 start, done) directly in context, setDone(true); update done:false → reopen error; a done task due today can still be reopened
```

  - Existing done/undone test (line ~155–161) uses a today task, so reopening still works.

- [ ] **Step 2: Run `-only-testing:TuneNookTests/TopicTaskToolsTests -only-testing:TuneNookTests/MCPAdapterTests`, expect FAIL** on the new tests.

- [ ] **Step 3: Implement** `validDeadline` and the checks in `createTask`/`updateTask`; update the catalog.

- [ ] **Step 4: Run full suite, expect PASS.**

- [ ] **Step 5: Commit** `feat(mcp): require a today or tomorrow deadline on tasks`

---

### Task 3: Task list, new-task bar, Edit sheet, menu bar

**Files:**
- Modify: `TuneNook/Views/Main/TaskListView.swift`
- Modify: `TuneNook/Views/MenuBar/MenuBarView.swift:154-161`

**Interfaces:**
- Consumes: `TaskGroups`, `TodoTask.isLocked`, `TodoTask.bucket`, `DeadlinePreset` from Task 1.

Behavior (from spec, UI only — verified by building and running the app):

- [ ] **Step 1: List sections.** `TaskListView` holds `@State today = Calendar.current.startOfDay(for: .now)` refreshed on `NSCalendarDayChanged` (move the publisher from `NewTaskBar` up here and pass `today` down); build `TaskGroups(topic.tasks, now: today)`. Sections in order: `Overdue (n)` only when non-empty; `Today (n)` with empty hint `"Nothing for today. Add a task above."`; `Tomorrow (n)` with empty hint `"Nothing planned for tomorrow."`; then a `DisclosureGroup("Done")` (collapsed by default, `@State`), shown only when there are done tasks. Subtitle unchanged.

- [ ] **Step 2: Row.** `DueLabel` shown only on open tasks whose `DeadlinePreset.matching(task.deadline)` is nil; for nil deadline it reads `"No deadline"` with the red warning style. Checkbox `.disabled(task.isLocked(now: today))` with `.help("Done tasks from a past day can't be reopened")` when locked. Context menu for open tasks adds `Move to Today` / `Move to Tomorrow` (hide the one matching the current deadline), setting `deadline = preset.date(from: .now)` and saving.

- [ ] **Step 3: New-task bar.** Replace the stub with `Picker("Deadline", selection: $day) { ForEach(DeadlinePreset.allCases) … }.pickerStyle(.segmented).labelsHidden().fixedSize()` between the title field and the ♪ stepper. After Add, keep `day`; reset `day = .today` when `today` changes.

- [ ] **Step 4: Edit sheet.** Replace the toggle + `DatePicker` with the same segmented picker, initial value `DeadlinePreset.matching(task.deadline) ?? .today`; Save writes `preset.date(from: .now)`. Disable the picker when `task.isLocked()`.

- [ ] **Step 5: Menu bar.** In `MenuBarView` the done button gets `.disabled(task.isLocked())`.

- [ ] **Step 6: Verify.** Build and run the full test suite (expect PASS); launch the app and check: adding with Enter creates a Today task; switching to Tomorrow keeps it for the next add; counts match; Done is collapsed; a legacy/no-deadline task appears under Overdue; Move to Today moves it.

- [ ] **Step 7: Commit** `feat(tasks): split the task list into overdue, today and tomorrow`
