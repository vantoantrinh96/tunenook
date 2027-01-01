//! The core's estimate report and weekly totals against what the Swift code gives.
//!
//! `golden/stats_estimates.json` was written at commit f767d3f, on macOS 27.3, by the Swift
//! implementation: `EstimateStats` in `TuneNook/Progress`, through `EstimateReport`, which the view
//! shows, and as `StatsView` calls it. A temporary test in `TuneNookTests`, not part of the
//! repository, drove it. It holds 30 sets of raw records with the report for all of them and for
//! those done since some instant, and the last 0, 1, 12 and 30 weeks by first weekday 1 and 2.
//!
//! Swift got the records as its own store holds them: `SyncMerge.resolve` followed the merges and
//! left out the tasks without a topic. The tasks were given in the order of their creation, then of
//! their IDs, as the order of equal misses is that of the input. No two topics of a set have the
//! same name, as Swift leaves the order of those open.
//!
//! Swift added up a week one session at a time, in the order of an unsorted fetch. The core adds up
//! its days, which can round another way, so seconds are compared to the millisecond. Every session
//! is a whole number of them.
//!
//! # Making it again
//!
//! `JSONEncoder` with `sortedKeys` and `withoutEscapingSlashes` writes the file. The random numbers
//! are those of `stats_golden.rs`, one generator with seed 6 for all sets; `id()` is two `next()` as
//! 32 uppercase hex digits, with the hyphens of a UUID. Calls are made in the order written here.
//!
//! Set k = 0-29. Its zone and Sunday D are, by k % 4: New York, 8 March 2026; Lord Howe, 5 April
//! 2026; Ho Chi Minh City, 8 March 2026; Beirut, 31 March 2024. The clocks change on D, except in the
//! third. Days start at hour H = 0, 4, 2 by k % 3. `midnight(n)` starts the day n days after D.
//! 1. Now is `midnight(k / 4)` + 15 h if k < 8, else `midnight(between(0, 40))` + between(0, 1439)
//!    min. Since is now - 45 days of 24 h, as are all below.
//! 2. f = between(0, 14), then 8 topics n = 0-7: first an `id()` for each, and the name is
//!    `NAMES[(f + 4n) % 15]`, see below. 5 is merged into 0, 6 into 5, and 7 is deleted.
//! 3. 21 tasks, as title: estimate, sessions, topic. Each takes an `id()`, then its sessions, each
//!    ending at now - between(0, 120 days). Created 100 days before now and done at T = now - 10
//!    days, or as noted:
//!    estimate 0: 0, 2, 0. nothing at all: 0, 0, 0. below 0: -2, 2, 1. not done: 3, 5, 1, open. no
//!    sessions: 2, 0, 1. exact: 3, 3, 2. half: 4, 2, 2, created 2 ms later. double and double again:
//!    2, 4, 3, both created 1 ms later. double, later: 2, 4, 3, created 3 ms later, done at T + 1 ms.
//!    one short: 2, 1, 4, done at T - 1 day. one over: 1, 2, 4, done at T - 2 days. no topic: 1, 9,
//!    none. merged: 2, 3, 5. merged twice: 5, 9, 6. topic deleted: 1, 9, 7. at since: 9, 1, 1, done
//!    at since. just before since: 1, 9, 1, done 1 ms before. no time, after since: 1, 6, 2, created
//!    at since + 1 ms, with no time done. no time, before since: 1, 7, 2, the same at since - 1 ms.
//!    others do not count: 1, 1, 0.
//! 4. Four more sessions of the last one, ending at T: a short break, a long break, one not
//!    completed, and one deleted.
//! 5. between(5, 40) tasks "random n": topic between(0, 8), where 8 is none; done percent(80); done at
//!    now - between(0, 120 days); estimate between(0, 8), sessions between(0, 8); created
//!    between(0, 20 days) before it was done (drawn before the `id()`).
//! 6. Sessions without a task ending at `midnight(n)` + H h + d ms, for n in -7, -6, 0, 1, 7, 8, for d
//!    in -1, 0, 1.
//! 7. Sessions are sorted by end, then ID.
//!
//! A session takes: active = between(1000, 3000000) ms; pause = percent(20) ? between(0, 600000) : 0;
//! percent(6), if it has 0 active seconds; an `id()`. It starts at end - active - pause.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing
)]

use rusqlite::{Connection, params};
use serde::Deserialize;
use tunenook_core::core::{
    Core, EstimateMiss, EstimateReport, EstimateSummary, OpenConfig, SettingKey, SettingValue,
    TopicEstimate,
};

/// The names the generator picked from.
const NAMES: [&str; 15] = [
    "Work",
    "work",
    "\u{C9}tude",
    "E\u{301}criture",
    "Zebra",
    "apple",
    "\u{C4}pfel",
    "\u{2126}mega",
    "\u{3A9}mage",
    "\u{65E5}\u{672C}\u{8A9E}",
    "\u{1F3B8} Guitar",
    "\u{FB01}nance",
    "fjord",
    "To\u{E1}n",
    "Toa\u{301}m",
];

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TaskSet {
    time_zone: String,
    day_start_hour: i64,
    now_ms: i64,
    topics: Vec<Topic>,
    tasks: Vec<Task>,
    sessions: Vec<Session>,
    reports: Vec<Report>,
    weekly: Vec<Weekly>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Topic {
    id: String,
    name: String,
    deleted: bool,
    merged_into: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Task {
    id: String,
    title: String,
    estimated: i64,
    is_done: bool,
    created_at_ms: i64,
    completed_at_ms: Option<i64>,
    topic_id: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Session {
    id: String,
    kind: String,
    started_at_ms: i64,
    ended_at_ms: i64,
    active_seconds: f64,
    completed: bool,
    deleted: bool,
    task_id: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Report {
    since_ms: Option<i64>,
    summary: Summary,
    by_topic: Vec<TopicSummary>,
    /// The view's five.
    misses5: Vec<Miss>,
    misses: Vec<Miss>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Summary {
    tasks: u32,
    estimated: i64,
    actual: i64,
    under: u32,
    on_target: u32,
    over: u32,
    ratio: Option<f64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TopicSummary {
    topic_id: String,
    summary: Summary,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Miss {
    task_id: String,
    title: String,
    topic_id: String,
    estimated: i64,
    actual: i64,
    completed_at_ms: i64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Weekly {
    first_weekday: u8,
    weeks: u32,
    totals: Vec<Week>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Week {
    week_start_ms: i64,
    seconds: f64,
    sessions: u32,
}

impl From<Summary> for EstimateSummary {
    fn from(summary: Summary) -> Self {
        Self {
            tasks: summary.tasks,
            estimated: summary.estimated,
            actual: summary.actual,
            under: summary.under,
            on_target: summary.on_target,
            over: summary.over,
            ratio: summary.ratio,
        }
    }
}

impl From<Miss> for EstimateMiss {
    fn from(miss: Miss) -> Self {
        Self {
            task_id: miss.task_id,
            title: miss.title,
            topic_id: miss.topic_id,
            estimated: miss.estimated,
            actual: miss.actual,
            completed_at_ms: miss.completed_at_ms,
        }
    }
}

/// The set's records in a new store.
fn open(dir: &tempfile::TempDir, number: usize, set: &TaskSet) -> Core {
    let path = dir.path().join(format!("{number}.sqlite"));
    let core = Core::open(OpenConfig {
        db_path: path.to_str().unwrap().to_owned(),
        device_id: "6B0C2B54-3B0E-4C53-9C0A-2E6C5B8A0F11".to_owned(),
        time_zone: set.time_zone.clone(),
        utc_offset_seconds: 0,
        first_weekday: 1,
        now_ms: set.now_ms,
    })
    .unwrap();
    core.set_setting(
        SettingKey::DayStartHour,
        SettingValue::Int(set.day_start_hour),
        0,
    )
    .unwrap();
    let mut store = Connection::open(path).unwrap();
    let tx = store.transaction().unwrap();
    for topic in &set.topics {
        tx.execute(
            "INSERT INTO topics VALUES (?1, ?2, '#E5533D', 0, ?3, 1, 'other', ?4)",
            params![topic.id, topic.name, topic.merged_into, topic.deleted],
        )
        .unwrap();
    }
    // What `resolve` makes of a topic, which the store's own tests check.
    let shown = |id: &String| {
        let mut topic = set.topics.iter().find(|topic| topic.id == *id)?;
        while topic.deleted {
            let into = topic.merged_into.as_ref()?;
            topic = set.topics.iter().find(|topic| topic.id == *into)?;
        }
        Some(&topic.id)
    };
    // In another order than the one they were created in.
    for task in set.tasks.iter().rev() {
        tx.execute(
            "INSERT INTO tasks VALUES (?1, ?2, ?3, ?4, ?5, ?6, NULL, ?7, ?8, 1, 'other', 0)",
            params![
                task.id,
                task.title,
                task.estimated,
                task.is_done,
                task.created_at_ms,
                task.completed_at_ms,
                task.topic_id,
                task.topic_id.as_ref().and_then(shown)
            ],
        )
        .unwrap();
    }
    for session in &set.sessions {
        tx.execute(
            "INSERT INTO sessions VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7,
                 (SELECT id FROM tasks WHERE id = ?7 AND visible_topic_id IS NOT NULL AND NOT ?8),
                 1, 'other', ?8)",
            params![
                session.id,
                session.kind,
                session.started_at_ms,
                session.ended_at_ms,
                session.active_seconds,
                session.completed,
                session.task_id,
                session.deleted
            ],
        )
        .unwrap();
    }
    tx.commit().unwrap();
    core
}

fn to_ms(seconds: f64) -> i64 {
    (seconds * 1_000.0).round() as i64
}

#[test]
fn estimates_and_weeks_match_swift() {
    let sets: Vec<TaskSet> =
        serde_json::from_str(include_str!("golden/stats_estimates.json")).unwrap();
    assert_eq!(sets.len(), 30);
    let dir = tempfile::tempdir().unwrap();
    for (number, set) in sets.into_iter().enumerate() {
        let core = open(&dir, number, &set);
        assert!(set.topics.iter().all(|t| NAMES.contains(&t.name.as_str())));
        assert_eq!(set.reports.len(), 2);
        for expected in set.reports {
            let since = expected.since_ms;
            let report = core.estimate_report(since, 1_000).unwrap();
            let misses = |misses: Vec<Miss>| misses.into_iter().map(EstimateMiss::from).collect();
            let five: Vec<EstimateMiss> = misses(expected.misses5);
            let expected = EstimateReport {
                summary: expected.summary.into(),
                by_topic: (expected.by_topic.into_iter())
                    .map(|topic| TopicEstimate {
                        topic_id: topic.topic_id,
                        summary: topic.summary.into(),
                    })
                    .collect(),
                biggest_misses: misses(expected.misses),
            };
            assert_eq!(report, expected, "set {number} since {since:?}");
            let report = core.estimate_report(since, 5).unwrap();
            assert_eq!(report.biggest_misses, five);
        }
        assert_eq!(set.weekly.len(), 8);
        for expected in set.weekly {
            let Weekly {
                first_weekday,
                weeks,
                totals,
            } = expected;
            core.set_locale(&set.time_zone, 0, first_weekday);
            let found: Vec<_> = (core.weekly_totals(weeks, set.now_ms).unwrap().iter())
                .map(|week| (week.week_start_ms, to_ms(week.seconds), week.sessions))
                .collect();
            let expected: Vec<_> = (totals.iter())
                .map(|week| (week.week_start_ms, to_ms(week.seconds), week.sessions))
                .collect();
            assert_eq!(
                found, expected,
                "set {number}, {weeks} from {first_weekday}"
            );
        }
    }
}
