//! What `benches/store.rs` measures and `tests/budgets.rs` holds to its budget: the store's calls on
//! ten years of data.
//!
//! The store keeps its size and shape however often a scenario runs. One that only rewrites a row
//! goes back and forth between two values; the others have what they added or deleted undone in
//! their untimed setup, by `Original::restore`: before every run if a run deletes something, and
//! before every 50th if it adds one row.

use std::cell::{Cell, RefCell};
use std::hint::black_box;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use tempfile::TempDir;
use tunenook_core::core::{
    Core, GoalKind, NewTask, OpenConfig, SessionFilter, SettingKey, SettingValue, TaskPatch,
    TaskRow, TopicRow,
};
use tunenook_core::testkit::{self, Original};

const MINUTE_MS: i64 = 60_000;
/// What one screen shows of a long list.
const PAGE: u32 = 50;

const COMMAND: Option<Duration> = Some(Duration::from_millis(1));
/// Deletes and merges rewrite every row that pointed to what is gone.
const CASCADE: Option<Duration> = Some(Duration::from_millis(100));
const QUERY: Option<Duration> = Some(Duration::from_millis(5));
const OPEN: Option<Duration> = Some(Duration::from_millis(50));
const IDLE_TICK: Option<Duration> = Some(Duration::from_micros(50));

pub struct Scenario<'a> {
    pub name: &'static str,
    /// For the median, on an Apple silicon Mac in release. `None` for what no budget covers.
    #[allow(dead_code, reason = "only the test of the budgets reads it")]
    pub budget: Option<Duration>,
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
    /// How often a setup that adds rows has run.
    runs: Cell<u32>,
    copy: PathBuf,
    opened: RefCell<Option<Core>>,
    _dir: TempDir,
}

fn config(path: &Path, now_ms: i64) -> OpenConfig {
    OpenConfig {
        db_path: path.to_str().expect("a UTF-8 path").to_owned(),
        device_id: "6B0C2B54-3B0E-4C53-9C0A-2E6C5B8A0F11".to_owned(),
        time_zone: "Asia/Ho_Chi_Minh".to_owned(),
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
            now_ms,
        )
        .expect("a setting");
        let mut topics = core.topics().expect("topics");
        topics.sort_by_key(|topic| (topic.open_tasks + topic.done_tasks).abs_diff(25));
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
            runs: Cell::new(0),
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
        let sessions = move |name, filter: SessionFilter| {
            query(name, move || core.sessions_page(filter.clone(), 0, PAGE))
        };
        let (mut title, mut done, mut minutes, mut target) = (false, true, 25, 90);
        vec![
            Scenario {
                name: "open",
                budget: OPEN,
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
            query("reward_state", || core.reward_state()),
            Scenario {
                name: "add_task",
                budget: COMMAND,
                setup: Box::new(|| self.restore_at_times()),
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
            self.cascade("delete_task", move || core.delete_task(&task.id, now)),
            self.cascade("delete_topic", move || core.delete_topic(&topic.id, now)),
            self.cascade("merge_topic", move || {
                core.merge_topic(&topic.id, &other.id, now)
            }),
            Scenario {
                name: "timer_tick",
                budget: IDLE_TICK,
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
                setup: Box::new(move || {
                    self.restore_at_times();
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
                setup: Box::new(|| self.original.restore(core)),
                run: Box::new(|| assert_eq!(testkit::resolve(core), 0)),
            },
        ]
    }

    fn restore_at_times(&self) {
        let runs = self.runs.get();
        if runs.is_multiple_of(50) {
            self.original.restore(&self.core);
        }
        self.runs.set(runs + 1);
    }

    /// A command that deletes something, which is put back before each run.
    fn cascade<'a, T, E: std::fmt::Debug>(
        &'a self,
        name: &'static str,
        run: impl FnMut() -> Result<T, E> + 'a,
    ) -> Scenario<'a> {
        Scenario {
            budget: CASCADE,
            setup: Box::new(|| self.original.restore(&self.core)),
            ..query(name, run)
        }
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
        setup: Box::new(|| {}),
        run: Box::new(move || {
            black_box(run().expect(name));
        }),
    }
}
