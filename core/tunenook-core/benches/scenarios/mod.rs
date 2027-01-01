//! What `benches/store.rs` and `benches/sync.rs` measure and `tests/budgets.rs` holds to its budget:
//! the store's calls on ten years of data.
//!
//! Each scenario starts from the original store, whichever ran before it: `Original::restore` is
//! part of the untimed setup of its first run. The store then keeps its size and shape however often
//! the scenario runs. One that only rewrites a row goes back and forth between two values; the
//! others are restored again, before every run if a run deletes something, and before every 50th if
//! it adds one row.

use std::cell::RefCell;
use std::convert::Infallible;
use std::hint::black_box;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use tempfile::TempDir;
use tunenook_core::core::{
    Core, GoalKind, NewTask, OpenConfig, SessionFilter, SettingKey, SettingValue, TaskPatch,
    TaskRow, TopicRow,
};
use tunenook_core::sync::{
    DeviceSnapshot, SyncMeta, SyncPassInput, SyncPassOutcome, merge, resolve,
};
use tunenook_core::testkit::{self, Original};

const MINUTE_MS: i64 = 60_000;
const DAY_MS: i64 = 24 * 60 * MINUTE_MS;
const ZONE: &str = "Asia/Ho_Chi_Minh";
/// What one screen shows of a long list.
const PAGE: u32 = 50;

const COMMAND: Option<Duration> = Some(Duration::from_millis(1));
/// Deletes and merges rewrite every row that pointed to what is gone.
const CASCADE: Option<Duration> = Some(Duration::from_millis(100));
const QUERY: Option<Duration> = Some(Duration::from_millis(5));
const OPEN: Option<Duration> = Some(Duration::from_millis(20));
const ENCODE: Option<Duration> = Some(Duration::from_millis(60));
const DECODE: Option<Duration> = Some(Duration::from_millis(80));
const MERGE: Option<Duration> = Some(Duration::from_millis(60));
const RESOLVE: Option<Duration> = Some(Duration::from_millis(20));
/// A whole pass with two other Macs: both files read, this Mac's written.
const PASS: Option<Duration> = Some(Duration::from_millis(200));
const PASS_WITH_NOTHING_NEW: Option<Duration> = Some(Duration::from_millis(100));
const IDLE_TICK: Option<Duration> = Some(Duration::from_micros(50));

/// Before which runs the store is put back as it was.
#[derive(Clone, Copy)]
pub enum Restored {
    /// The first one only.
    Once,
    /// The first one and every so many after it.
    Every(u32),
}

pub struct Scenario<'a> {
    pub name: &'static str,
    /// For the median, on an Apple silicon Mac in release. `None` for what no budget covers.
    #[allow(dead_code, reason = "only the test of the budgets reads it")]
    pub budget: Option<Duration>,
    restored: Restored,
    /// Run before each `run`, and not timed.
    pub setup: Box<dyn FnMut() + 'a>,
    pub run: Box<dyn FnMut() + 'a>,
}

/// A store with `ten_years(1)` in it, and a copy of its file for opening.
pub struct Store {
    core: Core,
    original: Original,
    /// Later than any stamp in the data.
    now_ms: i64,
    /// The topic whose size is nearest to the typical 25 tasks, and the one after it.
    typical: [TopicRow; 2],
    /// A task with 10 completed sessions.
    task: TaskRow,
    /// The topic with the most tasks.
    largest: TopicRow,
    copy: PathBuf,
    opened: RefCell<Option<Core>>,
    _dir: TempDir,
}

#[allow(dead_code, reason = "only the test of the budgets imports")]
pub fn empty_store(now_ms: i64) -> (TempDir, Core) {
    let dir = tempfile::tempdir().expect("a temporary folder");
    let core = Core::open(config(&dir.path().join("tunenook.sqlite"), now_ms)).expect("a store");
    (dir, core)
}

fn config(path: &Path, now_ms: i64) -> OpenConfig {
    OpenConfig {
        db_path: path.to_str().expect("a UTF-8 path").to_owned(),
        device_id: "6B0C2B54-3B0E-4C53-9C0A-2E6C5B8A0F11".to_owned(),
        time_zone: ZONE.to_owned(),
        utc_offset_seconds: 7 * 3600,
        first_weekday: 2,
        now_ms,
    }
}

impl Store {
    /// Also returns how long `fill` took.
    pub fn new() -> (Self, Duration) {
        let data = testkit::ten_years(1);
        let now_ms = data.now_ms + 1;
        let dir = tempfile::tempdir().expect("a temporary folder");
        let (path, copy) = (dir.path().join("a.sqlite"), dir.path().join("b.sqlite"));
        let core = Core::open(config(&path, now_ms)).expect("a new store");
        let start = Instant::now();
        testkit::fill(&core, &data);
        let filled_in = start.elapsed();
        // Closing it moves everything from the WAL into the file.
        drop(core);
        std::fs::copy(&path, &copy).expect("a copy of the store");

        let core = Core::open(config(&path, now_ms)).expect("the store");
        core.set_setting(
            SettingKey::AutoStartBreaks,
            SettingValue::Bool(false),
            data.now_ms,
        )
        .expect("a setting");
        let mut topics = core.topics().expect("topics");
        let size = |topic: &TopicRow| topic.open_tasks + topic.done_tasks;
        let largest = topics.iter().max_by_key(|topic| size(topic)).cloned();
        topics.sort_by_key(|topic| size(topic).abs_diff(25));
        let task = core
            .done_tasks(None, 0, u32::MAX, now_ms)
            .expect("tasks")
            .into_iter()
            .find(|task| task.actual_sessions == 10)
            .expect("a task with 10 sessions");
        let mut topics = topics.into_iter();
        let mut next = || topics.next().expect("a topic");
        let store = Self {
            original: Original::keep(&core, data.now_ms),
            now_ms,
            typical: [next(), next()],
            task,
            largest: largest.expect("a topic"),
            copy,
            opened: RefCell::new(None),
            core,
            _dir: dir,
        };
        (store, filled_in)
    }

    pub fn scenarios(&self) -> Vec<Scenario<'_>> {
        let core = &self.core;
        let now = self.now_ms;
        let [topic, other] = &self.typical;
        let task = &self.task;
        let all = SessionFilter {
            from_ms: i64::MIN,
            to_ms: i64::MAX,
            kind: None,
            task_id: None,
            topic_id: None,
            completed: None,
        };
        let of_task = SessionFilter {
            task_id: Some(task.id.clone()),
            ..all.clone()
        };
        let of_topic = SessionFilter {
            topic_id: Some(topic.id.clone()),
            ..all.clone()
        };
        let of_largest_topic = SessionFilter {
            topic_id: Some(self.largest.id.clone()),
            ..all.clone()
        };
        let sessions = move |name, filter: SessionFilter| {
            query(name, move || core.sessions_page(filter.clone(), 0, PAGE))
        };
        let (mut title, mut done, mut minutes, mut target) = (false, true, 25, 90);
        let mut west = false;
        let scenarios = vec![
            Scenario {
                name: "open",
                budget: OPEN,
                restored: Restored::Once,
                // Closes the one before.
                setup: Box::new(|| drop(self.opened.take())),
                run: Box::new(move || {
                    let core = Core::open(config(&self.copy, now)).expect("the store");
                    self.opened.replace(Some(core));
                }),
            },
            query("topics", || core.topics()),
            query("task_board", move || core.task_board(None, now)),
            query("done_tasks", move || core.done_tasks(None, 0, PAGE, now)),
            sessions("sessions_page", all),
            sessions("sessions_page_of_a_task", of_task),
            sessions("sessions_page_of_a_topic", of_topic),
            sessions("sessions_page_of_the_largest_topic", of_largest_topic),
            query("reward_state", || core.reward_state()),
            query("progress", move || core.progress(now)),
            // A year, as 53 weeks.
            query("heatmap", move || {
                core.heatmap(now - 370 * DAY_MS, now, now)
            }),
            // For all time, with as many misses and weeks as the views show.
            query("estimate_report", || core.estimate_report(None, 5)),
            query("weekly_totals", move || core.weekly_totals(12, now)),
            Scenario {
                name: "progress_after_a_change_of_zone",
                budget: None,
                ..query("progress", move || {
                    west = !west;
                    let zone = if west { "America/New_York" } else { ZONE };
                    core.set_locale(zone, 0, 2);
                    core.progress(now)
                })
            },
            Scenario {
                name: "add_task",
                budget: COMMAND,
                restored: Restored::Every(50),
                setup: Box::new(|| {}),
                run: Box::new(move || {
                    let task = NewTask {
                        title: "Write the quarterly report".to_owned(),
                        estimated_sessions: 3,
                        topic_id: topic.id.clone(),
                        deadline_ms: Some(now),
                    };
                    black_box(core.add_task(task, now).expect("a new task"));
                }),
            },
            command("update_task", move || {
                title = !title;
                let patch = TaskPatch {
                    title: Some(if title { "One title" } else { "Another title" }.to_owned()),
                    ..TaskPatch::default()
                };
                core.update_task(&task.id, patch, now)
            }),
            command("set_task_done", move || {
                done = !done;
                core.set_task_done(&task.id, done, now)
            }),
            command("set_setting", move || {
                minutes = 75 - minutes;
                core.set_setting(SettingKey::FocusMinutes, SettingValue::Int(minutes), now)
            }),
            // Today's goal, so there is one entry of it however often it changes.
            command("set_goal", move || {
                target = 165 - target;
                core.set_goal(GoalKind::Minutes, target, now)
            }),
            cascade("delete_task", move || core.delete_task(&task.id, now)),
            cascade("delete_topic", move || core.delete_topic(&topic.id, now)),
            cascade("merge_topic", move || {
                core.merge_topic(&topic.id, &other.id, now)
            }),
            Scenario {
                name: "timer_tick",
                budget: IDLE_TICK,
                restored: Restored::Once,
                setup: Box::new(move || {
                    if core.timer_state().current_task_id.is_none() {
                        core.timer_start_focus(&task.id, now).expect("a session");
                    }
                }),
                run: Box::new(move || {
                    black_box(core.timer_tick(now + 1_000).expect("a tick"));
                }),
            },
            Scenario {
                name: "a_completed_focus_session",
                budget: COMMAND,
                restored: Restored::Every(50),
                setup: Box::new(move || {
                    core.timer_start_focus(&task.id, now).expect("a session");
                }),
                run: Box::new(move || {
                    let outcome = core.timer_tick(now + 90 * MINUTE_MS).expect("a tick");
                    assert_eq!(outcome.events.len(), 1, "one session ended");
                }),
            },
            Scenario {
                name: "resolve_nothing_to_change",
                budget: None,
                restored: Restored::Once,
                setup: Box::new(|| {}),
                run: Box::new(|| assert_eq!(testkit::resolve(core), 0)),
            },
        ];
        scenarios.into_iter().map(|s| self.restoring(s)).collect()
    }

    /// Puts restoring the store into the scenario's setup, by a count of the scenario's own runs.
    fn restoring<'a>(&'a self, scenario: Scenario<'a>) -> Scenario<'a> {
        let (restored, mut setup) = (scenario.restored, scenario.setup);
        let mut runs: u32 = 0;
        Scenario {
            setup: Box::new(move || {
                let is_due = match restored {
                    Restored::Once => runs == 0,
                    Restored::Every(n) => runs.is_multiple_of(n),
                };
                if is_due {
                    self.core.set_locale(ZONE, 7 * 3600, 2);
                    self.original.restore(&self.core);
                    // Restoring has the stats rebuilt by the next call that needs them.
                    self.core.progress(self.now_ms).expect("progress");
                }
                runs += 1;
                setup();
            }),
            ..scenario
        }
    }
}

/// The same ten years as a snapshot and as its file, and what sync does with those.
pub struct SnapshotFile {
    snapshot: DeviceSnapshot,
    bytes: Vec<u8>,
    /// What two other Macs have: the same, but for one record in a hundred.
    others: [DeviceSnapshot; 2],
    merged: DeviceSnapshot,
}

const OTHERS: [&str; 2] = [
    "0E6F5B1C-7D0A-4B58-A1C3-5F2D9E8B7A60",
    "F19A3C52-2B7E-4D64-9E0F-8C6B1D4A5E73",
];

/// `snapshot` as the file of another Mac, which has changed every 100th record, from `first` on,
/// `times` times.
fn changed(snapshot: &DeviceSnapshot, device: &str, first: usize, times: u16) -> DeviceSnapshot {
    let mut other = snapshot.clone();
    other.device_id = device.to_owned();
    let change = |meta: &mut SyncMeta| {
        meta.modified_at_ms += i64::from(times);
        meta.modified_by = device.to_owned();
    };
    for topic in other.topics.iter_mut().skip(first).step_by(100) {
        topic.name += &format!(" {times}");
        change(&mut topic.meta);
    }
    for task in other.tasks.iter_mut().skip(first).step_by(100) {
        task.title += &format!(" {times}");
        change(&mut task.meta);
    }
    for session in other.sessions.iter_mut().skip(first).step_by(100) {
        session.active_seconds += f64::from(times);
        change(&mut session.meta);
    }
    other
}

impl SnapshotFile {
    pub fn new() -> Self {
        let snapshot = testkit::snapshot(&testkit::ten_years(1));
        let bytes = snapshot.encode().expect("a file");
        let others = [
            changed(&snapshot, OTHERS[0], 0, 1),
            changed(&snapshot, OTHERS[1], 50, 1),
        ];
        let merged = Self::merge(&snapshot, &others);
        Self {
            snapshot,
            bytes,
            others,
            merged,
        }
    }

    fn merge(snapshot: &DeviceSnapshot, [a, b]: &[DeviceSnapshot; 2]) -> DeviceSnapshot {
        merge(&[snapshot, a, b], snapshot, snapshot.exported_at_ms)
    }

    pub fn scenarios(&self) -> Vec<Scenario<'_>> {
        vec![
            Scenario {
                budget: ENCODE,
                ..query("snapshot_encode", || self.snapshot.encode())
            },
            Scenario {
                budget: DECODE,
                ..query("snapshot_decode", || DeviceSnapshot::decode(&self.bytes))
            },
            Scenario {
                budget: MERGE,
                ..query("snapshot_merge_three", || {
                    Ok::<_, Infallible>(Self::merge(&self.snapshot, &self.others))
                })
            },
            Scenario {
                budget: RESOLVE,
                ..query("snapshot_resolve", || {
                    Ok::<_, Infallible>(resolve(&self.merged))
                })
            },
        ]
    }
}

/// A store that syncs with two other Macs, each with the same ten years.
pub struct SyncedStore {
    snapshot: DeviceSnapshot,
    dir: TempDir,
    core: Core,
    /// The next pass, and how often the others have changed their records for it.
    next: RefCell<(SyncPassInput, u16)>,
    empty: RefCell<Option<Core>>,
}

impl SyncedStore {
    pub fn new() -> Self {
        let snapshot = testkit::snapshot(&testkit::ten_years(1));
        let dir = tempfile::tempdir().expect("a temporary folder");
        let core = Core::open(config(
            &dir.path().join("a.sqlite"),
            snapshot.exported_at_ms,
        ));
        let store = Self {
            dir,
            core: core.expect("a new store"),
            next: RefCell::new((Self::input(&snapshot, 0), 0)),
            empty: RefCell::new(None),
            snapshot,
        };
        store.pass(&store.core);
        store
    }

    fn input(snapshot: &DeviceSnapshot, times: u16) -> SyncPassInput {
        let file = |device, first| changed(snapshot, device, first, times).encode();
        SyncPassInput {
            remote_files: vec![
                file(OTHERS[0], 0).expect("a file"),
                file(OTHERS[1], 50).expect("a file"),
            ],
            incomplete: false,
            first_sync_choice: None,
            radio_is_stopped: true,
            device_name: "Mac".to_owned(),
            app_version: "1.0".to_owned(),
            now_ms: snapshot.exported_at_ms + i64::from(times),
        }
    }

    fn pass(&self, core: &Core) {
        let input = self.next.borrow().0.clone();
        let done = core.sync_pass(input).expect("a pass");
        assert!(matches!(black_box(done), SyncPassOutcome::Done { .. }));
    }

    pub fn scenarios(&self) -> Vec<Scenario<'_>> {
        let mut stores = 0;
        vec![
            Scenario {
                name: "sync_pass",
                budget: PASS,
                restored: Restored::Once,
                setup: Box::new(|| {
                    let mut next = self.next.borrow_mut();
                    let times = next.1 + 1;
                    *next = (Self::input(&self.snapshot, times), times);
                }),
                run: Box::new(|| self.pass(&self.core)),
            },
            Scenario {
                name: "sync_pass_nothing_new",
                budget: PASS_WITH_NOTHING_NEW,
                restored: Restored::Once,
                // The one before may have been another scenario's.
                setup: Box::new(|| self.pass(&self.core)),
                run: Box::new(|| self.pass(&self.core)),
            },
            Scenario {
                name: "sync_pass_of_an_empty_store",
                budget: None,
                restored: Restored::Once,
                setup: Box::new(move || {
                    stores += 1;
                    let path = self.dir.path().join(format!("empty-{stores}.sqlite"));
                    let core = Core::open(config(&path, self.snapshot.exported_at_ms));
                    self.empty.replace(Some(core.expect("a new store")));
                }),
                run: Box::new(|| self.pass(self.empty.borrow().as_ref().expect("a store"))),
            },
        ]
    }
}

/// A command that deletes something, which is put back before each run.
fn cascade<'a, T, E: std::fmt::Debug>(
    name: &'static str,
    run: impl FnMut() -> Result<T, E> + 'a,
) -> Scenario<'a> {
    Scenario {
        budget: CASCADE,
        restored: Restored::Every(1),
        ..query(name, run)
    }
}

fn command<'a, T, E: std::fmt::Debug>(
    name: &'static str,
    run: impl FnMut() -> Result<T, E> + 'a,
) -> Scenario<'a> {
    Scenario {
        budget: COMMAND,
        ..query(name, run)
    }
}

fn query<'a, T, E: std::fmt::Debug>(
    name: &'static str,
    mut run: impl FnMut() -> Result<T, E> + 'a,
) -> Scenario<'a> {
    Scenario {
        name,
        budget: QUERY,
        restored: Restored::Once,
        setup: Box::new(|| {}),
        run: Box::new(move || {
            black_box(run().expect(name));
        }),
    }
}
