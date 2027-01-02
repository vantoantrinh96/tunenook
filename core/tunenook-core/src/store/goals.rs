//! The daily goal: every goal the user has set, each counting from a focus day onward. Days before
//! the first one were judged by the default.

use rusqlite::{Connection, OptionalExtension, params};

use super::settings::SyncedSettings;
use crate::core::{Area, Core, Write};
use crate::error::CoreError;
use crate::locale::Locale;
use crate::stats::{calendar, days};

/// What a goal counts.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GoalKind {
    /// Minutes of focus.
    Minutes,
    /// Completed focus sessions.
    Sessions,
}

impl GoalKind {
    /// As a snapshot writes it.
    fn name(self) -> &'static str {
        match self {
            GoalKind::Minutes => "minutes",
            GoalKind::Sessions => "sessions",
        }
    }

    pub(crate) fn from_name(name: &str) -> Option<Self> {
        [GoalKind::Minutes, GoalKind::Sessions]
            .into_iter()
            .find(|kind| kind.name() == name)
    }
}

/// What to reach each day.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Goal {
    pub kind: GoalKind,
    pub target: u32,
}

impl Default for Goal {
    fn default() -> Self {
        Goal {
            kind: GoalKind::Minutes,
            target: 120,
        }
    }
}

impl Core {
    /// The goal set last, or the default.
    pub fn current_goal(&self) -> Result<Goal, CoreError> {
        self.read(current)
    }

    /// Sets the goal from today's focus day on. Whether past days met theirs never changes. Any
    /// target is taken; the ranges offered to the user are the caller's.
    pub fn set_goal(&self, kind: GoalKind, target: u32, now_ms: i64) -> Result<(), CoreError> {
        let goal = Goal { kind, target };
        let device_id = self.device_id();
        let locale = self.locale();
        self.write(|tx| store(tx, goal, now_ms, &locale, &device_id))
    }
}

/// Saves a goal from today's focus day on, unless it is in force already.
pub(super) fn store(
    tx: &mut Write<'_>,
    goal: Goal,
    now_ms: i64,
    locale: &Locale,
    device_id: &str,
) -> Result<(), CoreError> {
    let hour = SyncedSettings::read(tx)?.day_start_hour;
    let today = calendar::focus_day(now_ms, locale, hour);
    // The goal that stays in force if today has no entry of its own.
    let needs_entry = last_goal(tx, today.saturating_sub(1))? != Some(goal);
    let mut changed = tx
        .prepare_cached(
            "UPDATE goals SET deleted = 1, modified_at = ?3, modified_by = ?4
             WHERE deleted = 0 AND kind IN ('minutes', 'sessions')
                 AND (day > ?1 OR (day = ?1 AND NOT ?2))",
        )?
        .execute(params![today, needs_entry, now_ms, device_id])?;
    if needs_entry {
        changed += tx
            .prepare_cached(
                "INSERT INTO goals (day, kind, target, modified_at, modified_by, deleted)
                 VALUES (?1, ?2, ?3, ?4, ?5, 0)
                 ON CONFLICT (day) DO UPDATE SET
                     kind = excluded.kind, target = excluded.target, deleted = 0,
                     modified_at = excluded.modified_at, modified_by = excluded.modified_by
                 WHERE deleted = 1 OR kind <> excluded.kind OR target <> excluded.target",
            )?
            .execute(params![
                today,
                goal.kind.name(),
                goal.target,
                now_ms,
                device_id
            ])?;
    }
    if changed > 0 {
        days::forget_streak_from(tx, today)?;
        tx.changed(Area::Goals);
    }
    Ok(())
}

/// The goal set last, or the default.
pub(super) fn current(c: &Connection) -> Result<Goal, CoreError> {
    Ok(last_goal(c, i64::MAX)?.unwrap_or_default())
}

/// The goal of the last entry up to `day`. An entry of a kind this version does not know counts as
/// not there.
fn last_goal(c: &Connection, day: i64) -> Result<Option<Goal>, CoreError> {
    let entry = c
        .prepare_cached(
            "SELECT kind, target FROM goals
             WHERE deleted = 0 AND kind IN ('minutes', 'sessions') AND day <= ?1
             ORDER BY day DESC LIMIT 1",
        )?
        .query_row([day], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?))
        })
        .optional()?;
    Ok(entry.and_then(|(kind, target)| goal(&kind, target)))
}

/// Every goal set, by the day it counts from.
pub(crate) struct GoalHistory(Vec<(i64, Goal)>);

impl GoalHistory {
    pub(crate) fn read(c: &Connection) -> Result<Self, CoreError> {
        let entries = c
            .prepare_cached(
                "SELECT day, kind, target FROM goals
                 WHERE deleted = 0 AND kind IN ('minutes', 'sessions') ORDER BY day",
            )?
            .query_map([], |row| {
                let goal = goal(&row.get::<_, String>(1)?, row.get(2)?);
                Ok((row.get(0)?, goal.unwrap_or_default()))
            })?
            .collect::<Result<_, _>>()?;
        Ok(Self(entries))
    }

    /// The goal in force on `day`.
    pub(crate) fn on(&self, day: i64) -> Goal {
        let later = self.0.partition_point(|(from, _)| *from <= day);
        let entry = later.checked_sub(1).and_then(|last| self.0.get(last));
        entry.map_or(Goal::default(), |(_, goal)| *goal)
    }
}

/// An entry as the store has it. A target out of range counts as the nearest one.
fn goal(kind: &str, target: i64) -> Option<Goal> {
    Some(Goal {
        kind: GoalKind::from_name(kind)?,
        target: u32::try_from(target.max(0)).unwrap_or(u32::MAX),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::{SettingKey, SettingValue};
    use crate::store::testing::{DEVICE, Place, at, listen, strings};

    const MONDAY: &str = "2026-11-23T00:00";
    const WEDNESDAY: &str = "2026-11-25T00:00";
    const NOW: &str = "2026-11-25T15:00";

    fn minutes(target: u32) -> Goal {
        Goal {
            kind: GoalKind::Minutes,
            target,
        }
    }

    fn set(core: &Core, goal: Goal, now: &str) {
        core.set_goal(goal.kind, goal.target, at(now)).unwrap();
    }

    /// Every entry with its stamp, by day.
    fn records(core: &Core) -> Vec<String> {
        core.read(|c| {
            Ok(strings(
                c,
                "SELECT concat_ws(' ', day, kind, target, modified_at, modified_by, deleted)
                 FROM goals ORDER BY day",
            ))
        })
        .unwrap()
    }

    fn record(day: &str, content: &str, stamp: &str, deleted: u8) -> String {
        format!("{} {content} {} {DEVICE} {deleted}", at(day), at(stamp))
    }

    /// Puts in an entry as a sync would.
    fn insert(core: &Core, day: &str, kind: &str, target: i64) {
        core.write(|tx| {
            tx.execute(
                "INSERT INTO goals VALUES (?1, ?2, ?3, 1, 'other', 0)",
                params![at(day), kind, target],
            )?;
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn without_entries_the_goal_is_the_default() {
        let place = Place::new();
        let core = place.open_utc();
        assert_eq!(core.current_goal(), Ok(minutes(120)));
        // Choosing it is an entry all the same, as in `GoalHistory.set`.
        set(&core, minutes(120), NOW);
        assert_eq!(records(&core), [record(WEDNESDAY, "minutes 120", NOW, 0)]);
    }

    #[test]
    fn set_goal_today_never_rewrites_past_days() {
        let place = Place::new();
        let core = place.open_utc();
        set(&core, minutes(60), "2026-11-23T10:00");
        let heard = listen(&core);
        set(&core, minutes(90), NOW);
        let sessions = Goal {
            kind: GoalKind::Sessions,
            target: 4,
        };
        set(&core, sessions, "2026-11-25T16:00");

        assert_eq!(core.current_goal(), Ok(sessions));
        assert_eq!(
            records(&core),
            [
                record(MONDAY, "minutes 60", "2026-11-23T10:00", 0),
                record(WEDNESDAY, "sessions 4", "2026-11-25T16:00", 0)
            ]
        );
        assert_eq!(heard.take(), [[Area::Goals], [Area::Goals]]);
    }

    #[test]
    fn set_goal_equal_to_current_is_a_no_op() {
        let place = Place::new();
        let core = place.open_utc();
        set(&core, minutes(60), "2026-11-23T10:00");
        let before = (records(&core), core.revision());
        let heard = listen(&core);
        // On the day it was set, and on a later one.
        set(&core, minutes(60), "2026-11-23T11:00");
        set(&core, minutes(60), NOW);
        assert_eq!((records(&core), core.revision()), before);
        assert!(heard.take().is_empty());
    }

    #[test]
    fn going_back_to_the_goal_before_today_deletes_todays_entry() {
        let place = Place::new();
        let core = place.open_utc();
        set(&core, minutes(60), "2026-11-23T10:00");
        set(&core, minutes(90), NOW);
        set(&core, minutes(60), "2026-11-25T16:00");
        assert_eq!(core.current_goal(), Ok(minutes(60)));
        let monday = record(MONDAY, "minutes 60", "2026-11-23T10:00", 0);
        assert_eq!(
            records(&core),
            [
                monday.clone(),
                record(WEDNESDAY, "minutes 90", "2026-11-25T16:00", 1)
            ]
        );
        // The same day can get an entry again.
        set(&core, minutes(90), "2026-11-25T17:00");
        assert_eq!(
            records(&core),
            [
                monday,
                record(WEDNESDAY, "minutes 90", "2026-11-25T17:00", 0)
            ]
        );
    }

    #[test]
    fn entries_after_today_are_deleted() {
        let place = Place::new();
        let core = place.open_utc();
        // From a Mac in a zone that is ahead.
        insert(&core, "2026-11-26T00:00", "sessions", 3);
        set(&core, minutes(60), NOW);
        assert_eq!(core.current_goal(), Ok(minutes(60)));
        assert_eq!(
            records(&core),
            [
                record(WEDNESDAY, "minutes 60", NOW, 0),
                record("2026-11-26T00:00", "sessions 3", NOW, 1)
            ]
        );
    }

    #[test]
    fn a_goal_counts_from_the_focus_day() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_setting(SettingKey::DayStartHour, SettingValue::Int(4), 1)
            .unwrap();
        // 3 AM still belongs to the day before, 4 AM does not.
        set(&core, minutes(60), "2026-11-25T03:59");
        set(&core, minutes(90), "2026-11-25T04:00");
        assert_eq!(
            records(&core),
            [
                record("2026-11-24T00:00", "minutes 60", "2026-11-25T03:59", 0),
                record(WEDNESDAY, "minutes 90", "2026-11-25T04:00", 0)
            ]
        );
        // And the day is the locale's: 22:00 UTC is 05:00 there.
        core.set_locale("Asia/Ho_Chi_Minh", 0, 2);
        set(&core, minutes(75), "2026-11-26T22:00");
        assert_eq!(
            records(&core)[2],
            record("2026-11-26T17:00", "minutes 75", "2026-11-26T22:00", 0)
        );
    }

    /// What `GoalHistory.set` in TuneNook/Progress/DailyGoal.swift does here: it drops every entry
    /// from the computed day on and adds one for that day. When a later day start moves the day
    /// back, that rewrites the goal of yesterday, a day that had passed.
    #[test]
    fn a_later_day_start_can_rewrite_yesterday() {
        let place = Place::new();
        let core = place.open_utc();
        set(&core, minutes(60), "2026-11-25T02:00");
        assert_eq!(
            records(&core),
            [record(WEDNESDAY, "minutes 60", "2026-11-25T02:00", 0)]
        );
        core.set_setting(SettingKey::DayStartHour, SettingValue::Int(4), 1)
            .unwrap();
        // Still Tuesday, now that days start at 4.
        set(&core, minutes(90), "2026-11-25T02:30");
        assert_eq!(core.current_goal(), Ok(minutes(90)));
        assert_eq!(
            records(&core),
            [
                record("2026-11-24T00:00", "minutes 90", "2026-11-25T02:30", 0),
                record(WEDNESDAY, "minutes 60", "2026-11-25T02:30", 1),
            ]
        );
    }

    /// `GoalHistory.set` again: with the clock set back, the entries after the day it shows go.
    #[test]
    fn a_clock_set_back_drops_the_entries_after_it() {
        for (target, tuesday) in [(75, true), (60, false)] {
            let place = Place::new();
            let core = place.open_utc();
            set(&core, minutes(60), "2026-11-23T10:00");
            set(&core, minutes(90), NOW);
            let now = "2026-11-24T10:00";
            set(&core, minutes(target), now);
            assert_eq!(core.current_goal(), Ok(minutes(target)));
            let mut expected = vec![record(MONDAY, "minutes 60", "2026-11-23T10:00", 0)];
            // Monday's goal goes on by itself, so that one needs no entry.
            if tuesday {
                expected.push(record("2026-11-24T00:00", "minutes 75", now, 0));
            }
            expected.push(record(WEDNESDAY, "minutes 90", now, 1));
            assert_eq!(records(&core), expected);
        }
    }

    #[test]
    fn entries_this_version_cannot_read_do_no_harm() {
        let place = Place::new();
        let core = place.open_utc();
        insert(&core, MONDAY, "minutes", -5);
        insert(&core, "2026-11-26T00:00", "pages", 10);
        assert_eq!(core.current_goal(), Ok(minutes(0)));
        set(&core, minutes(60), NOW);
        assert_eq!(core.current_goal(), Ok(minutes(60)));
        assert!(records(&core)[2].ends_with("pages 10 1 other 0"));
        for now_ms in [i64::MIN, i64::MAX] {
            core.set_goal(GoalKind::Minutes, u32::MAX, now_ms).unwrap();
        }
    }
}
