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
