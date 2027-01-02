//! The core's focus days, totals, streaks and levels against what the Swift code gives.
//!
//! Both files were written by the Swift implementation (`FocusCalendar`, `FocusStats` and
//! `FocusProgress` in `TuneNook/Progress`, with a `GoalStore`) at commit 5d82ef9, on macOS 27.3. A
//! temporary test in `TuneNookTests`, not part of the repository, drove it with a hand-written
//! generator and fixed seeds.
//!
//! - `golden/stats_days.json`: for three zones, 2,000 random instants from 2024 to 2027 and, where
//!   the clocks change, the instants around each change and each edge of the days next to it; for
//!   each the focus day it counts for when days start at 0 and at 4.
//! - `golden/stats_streak.json`: 40 histories, 23 written for a rule each and 17 random. Each has
//!   the goals in the order they were set, the sessions in the order they were added up, and the
//!   numbers `FocusProgress` had at `nowMs`. Doubles are compared exactly.
//!
//! # Making them again
//!
//! `JSONEncoder` with `sortedKeys` and `withoutEscapingSlashes` writes each file; times are rounded
//! to milliseconds. The random numbers are SplitMix64, where `between(a, b)` is
//! `a + next() % (b - a + 1)`, `percent(n)` is `between(0, 99) < n` and `pick` takes the element at
//! `between(0, count - 1)`. Calls are made in the order written here, from left to right, and a
//! condition that fails takes no more of them. The zones are Z = New York, Lord Howe, Ho Chi Minh
//! City, and calendars are Gregorian with Sunday as the first weekday.
//!
//! `stats_days.json`, one generator with seed 20270101 for the three zones of Z in turn:
//! - 2,000 times `between` the first ms of 2024 and the last of 2027, local time;
//! - then for each clock change t in those years: for m in -60, -30, -15, 0, 15, 29, 30, 45, 60,
//!   90, 120, for h in 0, 4, for d in -1, 0, 1: t + m minutes + h hours + d ms; and for n in -1 to
//!   2, for h in 0, 4, for d in -1, 0, 1: the start of the day n days from t + h hours + d ms.
//!
//! `stats_streak.json`. Day n is n days after 1 March 2026. `add(end, minutes)` is a completed
//! focus session with that active time, started 1,234 ms before `end` less that time; `meet(days)`
//! adds 25 minutes ending at 12:00 and at 12:30 on each. Unless given, the goal is 50 minutes, set
//! on day -10 at 12:00, and days start at 0. Goals go through `GoalStore.setGoal`, in order. First
//! the scripted histories, as name (zone, now): sessions.
//! - empty (Ho Chi Minh City, day 3 15:00): none, and no goal.
//! - only breaks (New York, 4 15:00): on days 0-4 a long break of 15 min at 12:00 and a short one
//!   of 5 at 13:00.
//! - at the edge of the day, from H (H = 0, 4, and for each New York, Lord Howe; 39 H:00): days
//!   start at H, goal 2 sessions; on days 0-39 10 min ending 1 ms before, at and 1 ms after H:00.
//! - goal changes in minutes (Ho Chi Minh City, 11 15:00): meet 0-11; minutes 60 on day 4 at 9:00,
//!   45 on 6 at 9:00, 90 on 9 at 9:00, 50 on 9 at 20:00.
//! - goal changes between kinds (Lord Howe, 13 15:00): meet 0-13; at 9:00 sessions 2 on day 3, 3 on
//!   6, minutes 30 on 8, sessions 1 on 12.
//! - gaps use freezes (New York, 24 15:00): meet 0-13, 15-19, 21-24.
//! - gaps break the streak (Ho Chi Minh City, 18 15:00): meet 0-4, 6-12, 15-17.
//! - a freeze earned at the cap (Lord Howe, 29 15:00): meet 0-20, 23-25, 27-29.
//! - a freeze earned right after one is used (Ho Chi Minh City, 22 15:00): meet 0-19, 21-22.
//! - no active time recorded (New York, 8 15:00): goal 30 minutes; on days d = 0-8, 20 min ending
//!   at 12:00 + 137d ms and 10.01 min at 14:00 + 7919d ms; then session number i (from 0) starts
//!   331i ms earlier and has 0 active seconds.
//! - abandoned sessions (Ho Chi Minh City, 7 17:00): meet 0-3; on days 0-7 24 min at 16:00, not
//!   completed.
//! - nothing yet today (Lord Howe, 9 8:00): meet 0-8.
//! - today met, from 4 (New York, 8 15:00): days start at 4; meet 0-8.
//! - met today only, from 4 (Ho Chi Minh City, 3 15:00): days start at 4; meet 3.
//! - after midnight, from 4 (Ho Chi Minh City, 9 2:00): days start at 4; meet 0-8.
//! - all sessions after today (Ho Chi Minh City, 3 15:00): meet 5-7.
//! - some sessions after today (New York, 4 15:00): meet 0-7.
//! - a goal of nothing (Lord Howe, 10 15:00): days start at 4, goal 0 sessions; meet 2 and 5.
//! - levels (Ho Chi Minh City, 8 15:00): goal 100 minutes; on days 0-8 at 12:00 0.5, 1, 32.99, 33,
//!   65.99, 66, 99.99, 100 and 250 min.
//! - a midnight the clocks skip (Beirut, 19 15:00, from 20 March 2024): goal 1 session, set on day
//!   -1; 25 min at 12:00 on days 0-19.
//!
//! Then the random ones, number k = 0-16, one generator with seed 5 for all. Zone Z[k % 3]; days
//! start at 0 if k is even, else at 4.
//! 1. N = between(30, k % 5 == 0 ? 500 : 150); day 0 is in 2025, in month between(1, 12), on
//!    between(1, 28); busy = pick(70, 85, 95).
//! 2. between(0, 4) goals: day between(-5, N), is it minutes = percent(50), hour between(0, 23) and
//!    17 past, target between(10, 90) minutes or between(1, 4) sessions. Sorted by time.
//! 3. For each of the N days, if percent(busy), between(1, 6) sessions: end = 0:00 + between(0,
//!    86399999) ms; active = between(1000, 3000000) ms; pause = percent(20) ? between(0, 600000) :
//!    0; kind = percent(75) ? focus : pick(shortBreak, longBreak); active seconds = percent(6) ? 0
//!    : active / 1000; completed = percent(90). It starts at end - active - pause.
//! 4. Unless k % 4 == 1, the sessions are sorted by their end.
//! 5. Now is day N - between(0, 3), hour between(0, 23), 42 past.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing
)]

use std::collections::{BTreeMap, BTreeSet};

use rusqlite::{Connection, params};
use serde::Deserialize;
use tunenook_core::core::{
    Core, DayCell, Goal, GoalKind, OpenConfig, Progress, SettingKey, SettingValue,
};
use tunenook_core::rewards::AchievementProgress;

const DAY_MS: i64 = 86_400_000;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ZoneDays {
    time_zone: String,
    instants_ms: Vec<i64>,
    days_from0_ms: Vec<i64>,
    days_from4_ms: Vec<i64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct History {
    name: String,
    time_zone: String,
    day_start_hour: i64,
    now_ms: i64,
    goals: Vec<GoalChange>,
    sessions: Vec<Session>,
    expected: Expected,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct GoalChange {
    at_ms: i64,
    kind: String,
    target: u32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Session {
    kind: String,
    started_at_ms: i64,
    ended_at_ms: i64,
    active_seconds: f64,
    completed: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Expected {
    today_ms: i64,
    today_seconds: f64,
    today_sessions: u32,
    goal_kind: String,
    goal_target: u32,
    today_met: bool,
    streak_current: u32,
    streak_longest: u32,
    freezes_available: u32,
    last_seven_days_seconds: f64,
    total_sessions: u32,
    met_days_ms: Vec<i64>,
    frozen_days_ms: Vec<i64>,
    /// The days with sessions.
    days: Vec<Day>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Day {
    day_ms: i64,
    seconds: f64,
    sessions: u32,
    level: u8,
    met: bool,
}

fn open(dir: &tempfile::TempDir, name: &str, time_zone: &str, day_start_hour: i64) -> Core {
    let core = Core::open(OpenConfig {
        db_path: dir.path().join(name).to_str().unwrap().to_owned(),
        device_id: "6B0C2B54-3B0E-4C53-9C0A-2E6C5B8A0F11".to_owned(),
        time_zone: time_zone.to_owned(),
        utc_offset_seconds: 0,
        first_weekday: 1,
        now_ms: 0,
    })
    .unwrap();
    core.set_setting(
        SettingKey::DayStartHour,
        SettingValue::Int(day_start_hour),
        0,
    )
    .unwrap();
    core
}

fn goal(kind: &str, target: u32) -> Goal {
    let kind = match kind {
        "minutes" => GoalKind::Minutes,
        "sessions" => GoalKind::Sessions,
        other => panic!("unknown kind {other}"),
    };
    Goal { kind, target }
}

#[test]
fn focus_days_match_swift() {
    let zones: Vec<ZoneDays> =
        serde_json::from_str(include_str!("golden/stats_days.json")).unwrap();
    let counts: Vec<usize> = zones.iter().map(|zone| zone.instants_ms.len()).collect();
    assert_eq!(counts, [2_720, 2_720, 2_000]);
    let dir = tempfile::tempdir().unwrap();
    for zone in zones {
        for (hour, days) in [(0, &zone.days_from0_ms), (4, &zone.days_from4_ms)] {
            let core = open(&dir, "days.sqlite", &zone.time_zone, hour);
            assert_eq!(days.len(), zone.instants_ms.len());
            for (&instant, &day) in zone.instants_ms.iter().zip(days) {
                let today = core.progress(instant).unwrap().today_ms;
                assert_eq!(today, day, "{instant} in {} from {hour}", zone.time_zone);
            }
        }
    }
}

#[test]
fn progress_and_heatmap_match_swift() {
    let histories: Vec<History> =
        serde_json::from_str(include_str!("golden/stats_streak.json")).unwrap();
    assert_eq!(histories.len(), 40);
    let dir = tempfile::tempdir().unwrap();
    for (number, history) in histories.into_iter().enumerate() {
        let file = format!("{number}.sqlite");
        let core = open(&dir, &file, &history.time_zone, history.day_start_hour);
        for change in &history.goals {
            let goal = goal(&change.kind, change.target);
            core.set_goal(goal.kind, goal.target, change.at_ms).unwrap();
        }
        add_sessions(
            &mut Connection::open(dir.path().join(&file)).unwrap(),
            &history.sessions,
        );

        let name = &history.name;
        let expected = &history.expected;
        let progress = core.progress(history.now_ms).unwrap();
        assert_eq!(
            progress,
            Progress {
                today_ms: expected.today_ms,
                today_seconds: expected.today_seconds,
                today_sessions: expected.today_sessions,
                goal: goal(&expected.goal_kind, expected.goal_target),
                today_met: expected.today_met,
                streak_current: expected.streak_current,
                streak_longest: expected.streak_longest,
                freezes_available: expected.freezes_available,
                last_seven_days_seconds: expected.last_seven_days_seconds,
                achievements: AchievementProgress {
                    total_sessions: expected.total_sessions,
                    longest_streak: expected.streak_longest,
                    goal_days: expected.met_days_ms.len().try_into().unwrap(),
                },
            },
            "{name}"
        );
        assert_heatmap(&core, &history);
    }
}

fn add_sessions(store: &mut Connection, sessions: &[Session]) {
    let tx = store.transaction().unwrap();
    for (number, session) in sessions.iter().enumerate() {
        tx.execute(
            "INSERT INTO sessions (id, kind, started_at, ended_at, active_seconds, completed,
                                   modified_at, modified_by, deleted)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, 1, 'other', 0)",
            params![
                number.to_string(),
                session.kind,
                session.started_at_ms,
                session.ended_at_ms,
                session.active_seconds,
                session.completed
            ],
        )
        .unwrap();
    }
    tx.commit().unwrap();
}

/// Checks every day from a few before the first session to a few after the last one or today.
fn assert_heatmap(core: &Core, history: &History) {
    let (name, expected) = (&history.name, &history.expected);
    let days = || (expected.days.iter().map(|day| day.day_ms)).chain([expected.today_ms]);
    let last = days().max().unwrap() + 5 * DAY_MS;
    let mut from = days().min().unwrap() - 5 * DAY_MS;
    let mut cells: BTreeMap<i64, DayCell> = BTreeMap::new();
    while from <= last {
        let to = from + 390 * DAY_MS;
        for cell in core.heatmap(from, to.min(last), history.now_ms).unwrap() {
            cells.insert(cell.day_ms, cell);
        }
        from = to;
    }

    let mut with_sessions = BTreeSet::new();
    for day in &expected.days {
        with_sessions.insert(day.day_ms);
        let cell = &cells[&day.day_ms];
        assert_eq!(
            (cell.seconds, cell.sessions, cell.level, cell.met),
            (day.seconds, day.sessions, day.level, day.met),
            "{name}, {}",
            day.day_ms
        );
    }
    let empty = cells
        .values()
        .filter(|cell| !with_sessions.contains(&cell.day_ms));
    for cell in empty {
        assert_eq!((cell.seconds, cell.sessions, cell.level), (0.0, 0, 0));
        assert_eq!(cell.met, history.name == "a goal of nothing", "{name}");
    }

    let frozen: Vec<i64> = (cells.values())
        .filter(|cell| cell.frozen)
        .map(|cell| cell.day_ms)
        .collect();
    if history.time_zone == "Asia/Beirut" {
        // Swift's walk goes on at 01:00 from the day that starts then, so it froze an instant that
        // starts no day, and its heatmap showed nothing of it either.
        assert_eq!(expected.frozen_days_ms, [1_711_922_400_000]);
        assert!(frozen.is_empty());
    } else {
        assert_eq!(frozen, expected.frozen_days_ms, "{name}");
    }
}
