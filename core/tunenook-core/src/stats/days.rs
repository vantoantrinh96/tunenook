//! Two tables worked out from the sessions, so that no screen has to add them all up again.
//!
//! - `focus_days`: for each focus day with completed focus sessions, their time and number.
//! - `streak_days`: the walk of `progress::walk`, one row for each day it has passed: the streak as
//!   it stood when the day was over.
//!
//! Neither is ever in a snapshot. They are right as long as `meta.stats` names the rules they were
//! made by (`RULES_VERSION`, the time zone, the version of its database, and the hour days start at),
//! so a new zone or hour needs no call from here: the next read sees another name and rebuilds both.
//! What else they follow is told to them:
//!
//! - a completed focus session is saved: `add`;
//! - the goal changes from some day on: `forget_streak_from`;
//! - sessions or goals change in any other way, as in a sync: `forget`, once per transaction.

use rusqlite::{Connection, OptionalExtension, params};

use super::calendar::{self, DayRange};
use super::progress::{self, DayTotal};
use crate::error::CoreError;
use crate::locale::Locale;
use crate::store::goals::GoalHistory;
use crate::store::meta;
use crate::store::settings::SyncedSettings;

/// Raise it when the rules of the walk or of the tables change, so tables made by the old ones are
/// made again.
const RULES_VERSION: u32 = 1;

/// What decides which day a session counts for, and whether the day met its goal.
pub(crate) struct Rules {
    pub(crate) locale: Locale,
    pub(crate) day_start_hour: i64,
    pub(crate) goals: GoalHistory,
}

impl Rules {
    pub(crate) fn read(c: &Connection, locale: Locale) -> Result<Self, CoreError> {
        Ok(Self {
            locale,
            day_start_hour: SyncedSettings::read(c)?.day_start_hour,
            goals: GoalHistory::read(c)?,
        })
    }

    pub(crate) fn focus_day(&self, ms: i64) -> i64 {
        calendar::focus_day(ms, &self.locale, self.day_start_hour)
    }

    fn name(&self) -> String {
        format!(
            "{RULES_VERSION} {} {}",
            self.locale.day_rules(),
            self.day_start_hour
        )
    }
}

/// Whether the tables are there and were made by these rules.
pub(crate) fn are_current(c: &Connection, rules: &Rules) -> Result<bool, CoreError> {
    Ok(meta::get(c, meta::STATS)? == Some(rules.name()))
}

/// Has both tables rebuilt before they are read again. Cheap, whatever they hold.
#[cfg_attr(
    not(any(test, feature = "testkit")),
    expect(dead_code, reason = "for the sync pass to come")
)]
pub(crate) fn forget(tx: &Connection) -> Result<(), CoreError> {
    meta::remove(tx, meta::STATS)
}

/// Has the walk go over `day` and the days after it again.
pub(crate) fn forget_streak_from(tx: &Connection, day: i64) -> Result<(), CoreError> {
    tx.prepare_cached("DELETE FROM streak_days WHERE day >= ?1")?
        .execute([day])?;
    Ok(())
}

/// The sessions that count: `FocusSession.completedFocus` in Swift.
const COUNTED: &str = "deleted = 0 AND kind = 'focus' AND completed = 1";

/// Adds up every session by its focus day. `?1` holds the `DayRange`s as JSON lists, each after the
/// first and the last time it is for; `?3` and `?4` are the first and last time to reckon with, as
/// the difference of any two would not fit an integer.
///
/// The sums are made one addition at a time, in the order of the rows, as Swift made them and as
/// `add` goes on: `sum()` rounds in another way, and a day can miss its goal by the last bit.
pub(super) fn add_up() -> String {
    format!(
        "INSERT INTO focus_days (day, seconds, sessions)
SELECT r.day + r.repeats * ((min(max(s.ended_at, ?3), ?4) - r.starts) / ?2 * ?2),
       CASE WHEN s.active_seconds > 0 THEN s.active_seconds
            ELSE s.ended_at / 1000.0 - s.started_at / 1000.0 END,
       1
FROM (SELECT value ->> 0 AS first, value ->> 1 AS last, value ->> 2 AS starts, value ->> 3 AS day,
             value ->> 4 AS repeats
      FROM json_each(?1)) r
    CROSS JOIN sessions s ON s.ended_at BETWEEN r.first AND r.last
WHERE {COUNTED}
ORDER BY s.rowid
ON CONFLICT (day) DO UPDATE SET
    seconds = seconds + excluded.seconds, sessions = sessions + excluded.sessions"
    )
}

/// Time in focus, in seconds: `FocusSession.focusedDuration`. `add_up` has the same rule. Each time
/// is divided by itself, as the difference of two Swift dates is rounded.
pub(crate) fn focused_seconds(active_seconds: f64, started_at_ms: i64, ended_at_ms: i64) -> f64 {
    if active_seconds > 0.0 {
        active_seconds
    } else {
        ended_at_ms as f64 / 1000.0 - started_at_ms as f64 / 1000.0
    }
}

/// Makes both tables from the sessions and goals, the walk up to the day before `now_ms`.
pub(crate) fn rebuild(tx: &Connection, rules: &Rules, now_ms: i64) -> Result<(), CoreError> {
    tx.execute_batch("DELETE FROM focus_days; DELETE FROM streak_days;")?;
    let first_and_last = tx
        .prepare_cached(&format!(
            "SELECT min(ended_at), max(ended_at) FROM sessions WHERE {COUNTED}"
        ))?
        .query_row([], |row| {
            Ok((row.get::<_, Option<i64>>(0)?, row.get::<_, Option<i64>>(1)?))
        })?;
    if let (Some(first), Some(last)) = first_and_last {
        let ranges = calendar::day_ranges(first, last, &rules.locale, rules.day_start_hour);
        let end = ranges.len().saturating_sub(1);
        let ranges: Vec<String> = (ranges.iter().enumerate())
            .map(|(n, range)| {
                // The outer two also take the times beyond those there are.
                let first = if n == 0 { i64::MIN } else { range.starts_ms };
                let last = if n == end {
                    i64::MAX
                } else {
                    range.ends_ms.saturating_sub(1)
                };
                format!(
                    "[{first},{last},{},{},{}]",
                    range.starts_ms,
                    range.day_ms,
                    u8::from(range.repeats)
                )
            })
            .collect();
        // Those of `focus_day`, which clamps after it has taken the day's start off.
        let shift = calendar::day_start(rules.day_start_hour);
        let (first, last) = Locale::bounds_ms();
        tx.prepare_cached(&add_up())?.execute(params![
            format!("[{}]", ranges.join(",")),
            DayRange::DAY_MS,
            first.saturating_add(shift),
            last.saturating_add(shift)
        ])?;
    }
    meta::set(tx, meta::STATS, &rules.name())?;
    progress::save_walk(tx, rules, now_ms)
}

/// Adds a completed focus session that was just saved, after every other in the order of the rows.
/// The tables must be current.
pub(crate) fn add(
    tx: &Connection,
    rules: &Rules,
    ended_at_ms: i64,
    seconds: f64,
) -> Result<(), CoreError> {
    let day = rules.focus_day(ended_at_ms);
    tx.prepare_cached(
        "INSERT INTO focus_days (day, seconds, sessions) VALUES (?1, ?2, 1)
         ON CONFLICT (day) DO UPDATE SET
             seconds = seconds + excluded.seconds, sessions = sessions + 1",
    )?
    .execute(params![day, seconds])?;
    // If this is the new first day, the walk starts here from now on, and nothing of it is left.
    forget_streak_from(tx, day)
}

/// The first day with a session.
pub(crate) fn first_day(c: &Connection) -> Result<Option<i64>, CoreError> {
    let day = c
        .prepare_cached("SELECT day FROM focus_days ORDER BY day LIMIT 1")?
        .query_row([], |row| row.get(0))
        .optional()?;
    Ok(day)
}

/// The days from `first` to `last` that have sessions, in order.
pub(crate) fn totals(
    c: &Connection,
    first: i64,
    last: i64,
) -> Result<Vec<(i64, DayTotal)>, CoreError> {
    let totals = c
        .prepare_cached(
            "SELECT day, seconds, sessions FROM focus_days WHERE day BETWEEN ?1 AND ?2
             ORDER BY day",
        )?
        .query_map([first, last], |row| {
            let total = DayTotal {
                seconds: row.get(1)?,
                sessions: row.get(2)?,
            };
            Ok((row.get(0)?, total))
        })?
        .collect::<Result<_, _>>()?;
    Ok(totals)
}

/// How many sessions count, on any day.
pub(crate) fn total_sessions(c: &Connection) -> Result<u32, CoreError> {
    let count = c
        .prepare_cached("SELECT coalesce(sum(sessions), 0) FROM focus_days")?
        .query_row([], |row| row.get(0))?;
    Ok(count)
}
