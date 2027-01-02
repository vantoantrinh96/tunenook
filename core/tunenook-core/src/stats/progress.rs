//! Totals, the streak and the heatmap: the rules of `FocusStats` and `FocusProgress`.

use std::collections::{BTreeMap, BTreeSet};

use rusqlite::{Connection, OptionalExtension, params};

use super::calendar;
use super::days::{self, Rules};
use crate::core::{CelebrationEvent, Core, FollowUp, Write, together};
use crate::error::CoreError;
use crate::rewards::{self, AchievementProgress, RewardSnapshot};
use crate::store::goals::{Goal, GoalKind};
use crate::store::icons;
use crate::store::sessions::active_seconds;
use crate::timer::SessionRecord;

/// A streak earns one freeze every `FREEZE_EVERY` met days, holding at most `MAX_FREEZES`.
pub const FREEZE_EVERY: u32 = 7;
pub const MAX_FREEZES: u32 = 2;

/// The most days one heatmap holds.
const MAX_CELLS: usize = 400;

/// Where the user stands today.
#[derive(Clone, Debug, PartialEq)]
pub struct Progress {
    /// The start of today's focus day.
    pub today_ms: i64,
    pub today_seconds: f64,
    pub today_sessions: u32,
    /// The goal in force today.
    pub goal: Goal,
    pub today_met: bool,
    /// Days in a row that met their goal. Today counts once it has; until then it breaks nothing.
    ///
    /// When days start at a later hour than 0, today is not counted before tomorrow, as in the
    /// Swift version: its walk takes the start of a day, midnight, for a moment of the day before.
    pub streak_current: u32,
    pub streak_longest: u32,
    /// Missed days the streak can still survive.
    pub freezes_available: u32,
    /// Today and the six days before it.
    pub last_seven_days_seconds: f64,
    pub achievements: AchievementProgress,
}

/// One day of the heatmap.
#[derive(Clone, Debug, PartialEq)]
pub struct DayCell {
    /// The start of the focus day.
    pub day_ms: i64,
    pub seconds: f64,
    pub sessions: u32,
    /// 0 is nothing, 1 to 3 partway to the goal, and 4 the goal met.
    pub level: u8,
    /// Whether the day's total meets the goal of that day.
    pub met: bool,
    /// Whether the streak used a freeze to survive the day.
    pub frozen: bool,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub(crate) struct DayTotal {
    pub(crate) seconds: f64,
    pub(crate) sessions: u32,
}

/// The goal's measure of a day.
fn achieved(goal: Goal, total: DayTotal) -> i64 {
    match goal.kind {
        // Whole minutes. The cast drops the fraction and never overflows.
        GoalKind::Minutes => (total.seconds / 60.0) as i64,
        GoalKind::Sessions => i64::from(total.sessions),
    }
}

fn is_met(goal: Goal, total: DayTotal) -> bool {
    achieved(goal, total) >= i64::from(goal.target)
}

fn level(goal: Goal, total: DayTotal) -> u8 {
    if total.sessions == 0 {
        return 0;
    }
    let progress = if goal.target > 0 {
        achieved(goal, total) as f64 / f64::from(goal.target)
    } else {
        0.0
    };
    match progress {
        1.0.. => 4,
        0.66.. => 3,
        0.33.. => 2,
        _ => 1,
    }
}

/// The streak after some day, with the lifetime numbers that come with it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Streak {
    pub(crate) current: u32,
    pub(crate) longest: u32,
    pub(crate) freezes: u32,
    pub(crate) met_days: u32,
}

impl Streak {
    /// Goes on over a day that met its goal.
    fn meet(&mut self) {
        self.current = self.current.saturating_add(1);
        self.longest = self.longest.max(self.current);
        self.met_days = self.met_days.saturating_add(1);
        if self.current.is_multiple_of(FREEZE_EVERY) {
            self.freezes = self.freezes.saturating_add(1).min(MAX_FREEZES);
        }
    }

    /// Goes on over a day that did not, and returns whether that took a freeze.
    fn miss(&mut self) -> bool {
        if self.current > 0 && self.freezes > 0 {
            self.freezes -= 1;
            true
        } else {
            self.current = 0;
            false
        }
    }
}

/// A day the walk passed.
struct Step {
    day: i64,
    frozen: bool,
    /// As the day left it.
    streak: Streak,
}

/// The walk over every day from the first with a session to today.
struct Walk {
    streak: Streak,
    /// The last day taken from `streak_days`, if any.
    saved_to: Option<i64>,
    /// The days after it.
    steps: Vec<Step>,
}

/// Walks on to today from the last saved day before it. The tables must be current.
///
/// `FocusStats.streak`, step for step, with two traits of its walk: it starts and ends on the focus
/// day of a day's start, which is the day before when days start at a later hour than 0, and each
/// step is a day on from the last, even from one that starts at 01:00 as the clocks skip midnight.
/// From then on it meets no day's total.
fn walk(c: &Connection, rules: &Rules, now_ms: i64) -> Result<Walk, CoreError> {
    let mut walk = Walk {
        streak: Streak::default(),
        saved_to: None,
        steps: Vec::new(),
    };
    let today = rules.focus_day(now_ms);
    let first = match days::first_day(c)? {
        Some(first) if first <= today => first,
        _ => return Ok(walk),
    };
    let last = rules.focus_day(today);
    let saved = c
        .prepare_cached(
            "SELECT day, current, longest, freezes, met_days FROM streak_days
             WHERE day < ?1 AND day <= ?2 ORDER BY day DESC LIMIT 1",
        )?
        .query_row([today, last], |row| {
            let streak = Streak {
                current: row.get(1)?,
                longest: row.get(2)?,
                freezes: row.get(3)?,
                met_days: row.get(4)?,
            };
            Ok((row.get(0)?, streak))
        })
        .optional()?;
    let mut day = match saved {
        Some((saved_to, streak)) => {
            walk.streak = streak;
            walk.saved_to = Some(saved_to);
            calendar::add_days(saved_to, 1, &rules.locale)
        }
        None => rules.focus_day(first),
    };
    let mut totals = days::totals(c, day, last)?.into_iter().peekable();
    while day <= last {
        while totals.next_if(|(of, _)| *of < day).is_some() {}
        let total = (totals.next_if(|(of, _)| *of == day)).map_or(DayTotal::default(), |(_, t)| t);
        let mut frozen = false;
        if is_met(rules.goals.on(day), total) {
            walk.streak.meet();
        } else if day != today {
            frozen = walk.streak.miss();
        }
        walk.steps.push(Step {
            day,
            frozen,
            streak: walk.streak,
        });
        let next = calendar::add_days(day, 1, &rules.locale);
        // At the end of time there is no next day.
        if next <= day {
            break;
        }
        day = next;
    }
    Ok(walk)
}

/// The days from `first` to `last` that the streak used a freeze for. The tables must be current.
fn frozen_days(
    c: &Connection,
    rules: &Rules,
    now_ms: i64,
    first: i64,
    last: i64,
) -> Result<BTreeSet<i64>, CoreError> {
    let walk = walk(c, rules, now_ms)?;
    let mut frozen = BTreeSet::new();
    if let Some(saved_to) = walk.saved_to {
        let mut saved = c.prepare_cached(
            "SELECT day FROM streak_days WHERE day BETWEEN ?1 AND ?2 AND frozen = 1",
        )?;
        for day in saved.query_map([first, last.min(saved_to)], |row| row.get(0))? {
            frozen.insert(day?);
        }
    }
    let steps = walk.steps.iter().filter(|step| step.frozen);
    frozen.extend(steps.map(|step| step.day));
    Ok(frozen)
}

/// Saves the walk up to yesterday, so the next one starts there. Today is not over yet.
pub(crate) fn save_walk(tx: &Connection, rules: &Rules, now_ms: i64) -> Result<(), CoreError> {
    let today = rules.focus_day(now_ms);
    let mut insert = tx.prepare_cached(
        "INSERT OR REPLACE INTO streak_days (day, frozen, current, longest, freezes, met_days)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
    )?;
    let walk = walk(tx, rules, now_ms)?;
    for step in walk.steps.iter().filter(|step| step.day < today) {
        let Streak {
            current,
            longest,
            freezes,
            met_days,
        } = step.streak;
        insert.execute(params![
            step.day,
            step.frozen,
            current,
            longest,
            freezes,
            met_days
        ])?;
    }
    Ok(())
}

/// Today's total and goal, and the streak.
struct Today {
    day: i64,
    total: DayTotal,
    goal: Goal,
    met: bool,
    streak: Streak,
}

impl Today {
    fn read(c: &Connection, rules: &Rules, now_ms: i64) -> Result<Self, CoreError> {
        let day = rules.focus_day(now_ms);
        let total = total_on(c, day)?;
        let goal = rules.goals.on(day);
        Ok(Today {
            day,
            total,
            goal,
            met: is_met(goal, total),
            streak: walk(c, rules, now_ms)?.streak,
        })
    }

    fn snapshot(&self) -> RewardSnapshot {
        RewardSnapshot {
            today_met: self.met,
            current_streak: self.streak.current,
        }
    }

    fn achievements(&self, c: &Connection) -> Result<AchievementProgress, CoreError> {
        Ok(AchievementProgress {
            total_sessions: days::total_sessions(c)?,
            longest_streak: self.streak.longest,
            goal_days: self.streak.met_days,
        })
    }
}

fn total_on(c: &Connection, day: i64) -> Result<DayTotal, CoreError> {
    let total = days::totals(c, day, day)?.pop();
    Ok(total.map_or(DayTotal::default(), |(_, total)| total))
}

/// The lifetime numbers that unlock icons, as of `now_ms`. The tables must be current.
pub(crate) fn achievements(
    c: &Connection,
    rules: &Rules,
    now_ms: i64,
) -> Result<AchievementProgress, CoreError> {
    Today::read(c, rules, now_ms)?.achievements(c)
}

/// Runs `save`, which saves the completed focus session in `record`, and returns what came of it.
/// Icons it earned are unlocked in the same transaction.
pub(crate) fn follow_up(
    tx: &mut Write<'_>,
    rules: &Rules,
    record: &SessionRecord,
    now_ms: i64,
    save: impl FnOnce(&mut Write<'_>) -> Result<(), CoreError>,
) -> Result<FollowUp, CoreError> {
    if days::are_current(tx, rules)? {
        save_walk(tx, rules, now_ms)?;
    } else {
        days::rebuild(tx, rules, now_ms)?;
    }
    let before = Today::read(tx, rules, now_ms)?.snapshot();
    save(tx)?;
    let seconds = days::focused_seconds(
        active_seconds(record),
        record.started_at_ms,
        record.ended_at_ms,
    );
    days::add(tx, rules, record.ended_at_ms, seconds)?;
    let today = Today::read(tx, rules, now_ms)?;
    let after = today.snapshot();

    let unlocked_ids = rewards::newly_unlocked(&today.achievements(tx)?, &icons::unlocked(tx)?);
    icons::unlock(tx, &unlocked_ids)?;
    let celebrations: Vec<CelebrationEvent> = rewards::celebrations(&before, &after, &unlocked_ids);
    Ok(FollowUp {
        goal_reached_streak: (!before.today_met && after.today_met).then_some(after.current_streak),
        celebrations,
        unlocked_ids,
    })
}

impl Core {
    /// Changes with `Area::Sessions`, `Area::Goals` and `Area::Settings`, and with the day.
    pub fn progress(&self, now_ms: i64) -> Result<Progress, CoreError> {
        self.read_stats(now_ms, |c, rules| progress(c, rules, now_ms))
    }

    /// `progress` and the `heatmap` of the last `days` days up to today, as of one moment. `Invalid` for
    /// more than 400 days; none counts as one.
    pub fn progress_with_days(
        &self,
        days: u32,
        now_ms: i64,
    ) -> Result<(Progress, Vec<DayCell>), CoreError> {
        self.read_stats(now_ms, |c, rules| {
            together(c, |c| {
                let progress = progress(c, rules, now_ms)?;
                let back = i64::from(days.saturating_sub(1));
                let first = calendar::add_days(progress.today_ms, -back, &rules.locale);
                let cells = cells(c, rules, first, progress.today_ms, now_ms)?;
                Ok((progress, cells))
            })
        })
    }

    /// Every day from the one `from_day_ms` is in to the one `to_day_ms` is in, both included.
    /// `Invalid` for more than 400 days, or if they are the wrong way round.
    pub fn heatmap(
        &self,
        from_day_ms: i64,
        to_day_ms: i64,
        now_ms: i64,
    ) -> Result<Vec<DayCell>, CoreError> {
        if from_day_ms > to_day_ms {
            return Err(invalid("the first day is after the last one"));
        }
        self.read_stats(now_ms, |c, rules| {
            let first = rules.locale.start_of_day(from_day_ms);
            let last = rules.locale.start_of_day(to_day_ms);
            cells(c, rules, first, last, now_ms)
        })
    }
}

fn progress(c: &Connection, rules: &Rules, now_ms: i64) -> Result<Progress, CoreError> {
    let today = Today::read(c, rules, now_ms)?;
    let mut last_seven_days_seconds = 0.0;
    // From today back, as the order decides how the sum is rounded.
    for back in 0..7 {
        let day = calendar::add_days(today.day, -back, &rules.locale);
        last_seven_days_seconds += total_on(c, day)?.seconds;
    }
    Ok(Progress {
        today_ms: today.day,
        today_seconds: today.total.seconds,
        today_sessions: today.total.sessions,
        goal: today.goal,
        today_met: today.met,
        streak_current: today.streak.current,
        streak_longest: today.streak.longest,
        freezes_available: today.streak.freezes,
        last_seven_days_seconds,
        achievements: today.achievements(c)?,
    })
}

/// Every day from `first` to `last`, which are starts of days.
fn cells(
    c: &Connection,
    rules: &Rules,
    first: i64,
    last: i64,
    now_ms: i64,
) -> Result<Vec<DayCell>, CoreError> {
    let mut days = Vec::new();
    let mut day = first;
    while day <= last {
        if days.len() == MAX_CELLS {
            return Err(invalid("more than 400 days"));
        }
        days.push(day);
        let next = calendar::next_day(day, &rules.locale);
        if next <= day {
            break;
        }
        day = next;
    }
    let totals: BTreeMap<i64, DayTotal> = days::totals(c, first, last)?.into_iter().collect();
    let frozen = frozen_days(c, rules, now_ms, first, last)?;
    Ok(days
        .into_iter()
        .map(|day| {
            let total = totals.get(&day).copied().unwrap_or_default();
            let goal = rules.goals.on(day);
            DayCell {
                day_ms: day,
                seconds: total.seconds,
                sessions: total.sessions,
                level: level(goal, total),
                met: is_met(goal, total),
                frozen: frozen.contains(&day),
            }
        })
        .collect())
}

fn invalid(reason: &str) -> CoreError {
    CoreError::Invalid {
        reason: reason.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::{Area, SettingKey, SettingValue, TimerEvent, TimerOutcome};
    use crate::locale::Locale;
    use crate::store::meta;
    use crate::store::testing::{Place, at, listen, strings};

    const MINUTE: i64 = 60_000;
    const HOUR: i64 = 60 * MINUTE;
    const DAY: i64 = 24 * HOUR;

    /// Adds completed focus sessions, given by their end and length, as a sync would.
    fn insert(core: &Core, sessions: impl IntoIterator<Item = (i64, f64)>) {
        core.write(|tx| {
            for (ended_at, seconds) in sessions {
                tx.execute(
                    "INSERT INTO sessions (id, kind, started_at, ended_at, active_seconds,
                                           completed, modified_at, modified_by, deleted)
                     VALUES (hex(randomblob(16)), 'focus', ?1, ?1, ?2, 1, 1, 'other', 0)",
                    params![ended_at, seconds],
                )?;
            }
            days::forget(tx)
        })
        .unwrap();
    }

    fn set_day_start(core: &Core, hour: i64) {
        core.set_setting(SettingKey::DayStartHour, SettingValue::Int(hour), 1)
            .unwrap();
    }

    /// The cases of `FocusStatsTests.swift`, under their names.
    mod focus_stats {
        use super::*;

        /// Noon on day `n` after 1 November 2026, in Ho Chi Minh City.
        fn noon(n: i64) -> i64 {
            at("2026-11-01T05:00") + n * DAY
        }

        fn day(n: i64) -> i64 {
            noon(n) - 12 * HOUR
        }

        struct Fixture {
            core: Core,
            _place: Place,
        }

        impl Fixture {
            /// A goal of 50 minutes, and two sessions of 25 on each of `days`.
            fn new(days: impl IntoIterator<Item = i64>) -> Self {
                let place = Place::new();
                let core = place.open().unwrap();
                core.set_goal(GoalKind::Minutes, 50, noon(-100)).unwrap();
                let sessions = days.into_iter().flat_map(|n| [(noon(n), 1_500.0); 2]);
                insert(&core, sessions);
                Self {
                    core,
                    _place: place,
                }
            }

            fn progress(&self, today: i64) -> Progress {
                self.core.progress(noon(today)).unwrap()
            }

            /// The days from -5 to `today` for which `is` holds.
            fn days(&self, today: i64, is: fn(&DayCell) -> bool) -> Vec<i64> {
                let cells = self.core.heatmap(day(-5), day(today), noon(today)).unwrap();
                cells.iter().filter(|c| is(c)).map(|c| c.day_ms).collect()
            }
        }

        #[test]
        fn consecutive_days_build_streak() {
            let progress = Fixture::new([0, 1, 2]).progress(2);
            assert_eq!((progress.streak_current, progress.streak_longest), (3, 3));
        }

        #[test]
        fn unfinished_today_does_not_break_streak() {
            assert_eq!(Fixture::new([0, 1, 2]).progress(3).streak_current, 3);
        }

        #[test]
        fn missed_day_resets_without_freeze() {
            let progress = Fixture::new([0, 1, 3, 4]).progress(4);
            assert_eq!((progress.streak_current, progress.streak_longest), (2, 2));
        }

        #[test]
        fn below_goal_counts_as_missed() {
            let f = Fixture::new([0, 1, 3]);
            insert(&f.core, [(noon(2), 1_500.0)]);
            assert_eq!(f.progress(3).streak_current, 1);
        }

        #[test]
        fn seven_day_streak_earns_freeze_that_covers_miss() {
            // Days 0 to 6 met (earns a freeze), day 7 missed, days 8 and 9 met.
            let f = Fixture::new([0, 1, 2, 3, 4, 5, 6, 8, 9]);
            assert_eq!(f.days(9, |cell| cell.frozen), [day(7)]);
            let progress = f.progress(9);
            assert_eq!(progress.streak_current, 9);
            assert_eq!(progress.freezes_available, 0);
        }

        #[test]
        fn freezes_are_capped() {
            let f = Fixture::new(0..28);
            assert_eq!(f.progress(27).freezes_available, MAX_FREEZES);
        }

        #[test]
        fn goal_change_does_not_rewrite_past() {
            let f = Fixture::new([0, 1, 2]);
            f.core.set_goal(GoalKind::Sessions, 5, noon(2)).unwrap();
            // Days 0 and 1 met the old goal of 50 minutes; day 2 has only 2 sessions.
            assert_eq!(f.days(3, |cell| cell.met), [day(0), day(1)]);
            let progress = f.progress(3);
            assert_eq!(progress.streak_current, 0);
            assert_eq!(progress.achievements.goal_days, 2);
        }

        #[test]
        fn day_start_hour_shifts_late_night_work() {
            let f = Fixture::new([]);
            let two_am = day(1) + 2 * HOUR;
            assert_eq!(f.core.progress(two_am).unwrap().today_ms, day(1));
            set_day_start(&f.core, 4);
            assert_eq!(f.core.progress(two_am).unwrap().today_ms, day(0));
        }

        #[test]
        fn heatmap_levels() {
            let goal = Goal {
                kind: GoalKind::Minutes,
                target: 100,
            };
            let level = |minutes: f64, sessions| {
                let seconds = minutes * 60.0;
                super::level(goal, DayTotal { seconds, sessions })
            };
            let levels = [(0.0, 0), (10.0, 1), (50.0, 2), (75.0, 3), (100.0, 4)];
            assert_eq!(levels.map(|(m, n)| level(m, n)), [0, 1, 2, 3, 4]);
        }
    }

    const NOON: &str = "2026-11-25T12:00";

    /// Everything the day tables are for, as of `now_ms`.
    fn stats(core: &Core, now_ms: i64) -> (Progress, Vec<DayCell>) {
        let days = core.heatmap(now_ms - 390 * DAY, now_ms + 5 * DAY, now_ms);
        (core.progress(now_ms).unwrap(), days.unwrap())
    }

    /// Checks that the tables, however they came to be, say what new ones would. Leaves them alone.
    fn assert_as_rebuilt(core: &Core, now_ms: i64) {
        let held = stats(core, now_ms);
        core.write(|tx| {
            tx.execute_batch(
                "CREATE TEMP TABLE held_days AS SELECT * FROM focus_days;
                 CREATE TEMP TABLE held_streak AS SELECT * FROM streak_days;",
            )?;
            days::forget(tx)
        })
        .unwrap();
        assert!(held == stats(core, now_ms), "the tables are not current");
        core.write(|tx| {
            tx.execute_batch(
                "DELETE FROM focus_days; INSERT INTO focus_days SELECT * FROM held_days;
                 DELETE FROM streak_days; INSERT INTO streak_days SELECT * FROM held_streak;
                 DROP TABLE held_days; DROP TABLE held_streak;",
            )?;
            Ok(())
        })
        .unwrap();
    }

    /// Runs one focus session to its end.
    fn focus(core: &Core, start: i64, minutes: i64) -> TimerOutcome {
        core.set_setting(SettingKey::FocusMinutes, SettingValue::Int(minutes), 1)
            .unwrap();
        core.timer_abandon(start).unwrap();
        core.timer_start(None, start).unwrap();
        core.timer_tick(start + minutes * MINUTE).unwrap()
    }

    fn follow_ups(outcome: &TimerOutcome) -> Vec<FollowUp> {
        (outcome.events.iter())
            .filter_map(|event| match event {
                TimerEvent::SessionEnded { follow_up, .. } => follow_up.clone(),
                _ => None,
            })
            .collect()
    }

    fn quiet_breaks(core: &Core) {
        core.set_setting(SettingKey::AutoStartBreaks, SettingValue::Bool(false), 1)
            .unwrap();
    }

    #[test]
    fn progress_reads_one_aggregate_not_all_sessions() {
        let place = Place::new();
        let core = place.open_utc();
        let now = at(NOON);
        insert(&core, (0..3_000).map(|n| (now - n * HOUR, 600.0)));
        core.set_goal(GoalKind::Minutes, 60, now - 365 * DAY)
            .unwrap();

        // The sessions are added up by day inside SQLite: the statement hands no row to Rust.
        core.read(|c| {
            assert_eq!(c.prepare(&days::add_up())?.column_count(), 0);
            Ok(())
        })
        .unwrap();
        let before = stats(&core, now);
        let count = |table: &str| {
            let sql = format!("SELECT CAST(count(*) AS TEXT) FROM {table}");
            core.read(|c| Ok(strings(c, &sql))).unwrap()
        };
        assert_eq!(count("focus_days"), ["126"]);
        // All but today.
        assert_eq!(count("streak_days"), ["125"]);

        // From then on nothing looks at a session: without the table the answers are the same.
        let raw = place.raw();
        raw.execute_batch("ALTER TABLE sessions RENAME TO gone")
            .unwrap();
        assert!(before == stats(&core, now));
        assert_eq!(
            core.reward_state().unwrap().achievements.total_sessions,
            3_000
        );
        // And a day later only the days since are walked.
        assert!(core.progress(now + DAY).is_ok());
        core.write(|tx| days::forget(tx)).unwrap();
        assert!(core.progress(now).is_err(), "a rebuild does need them");
    }

    #[test]
    fn reads_are_no_change() {
        let place = Place::new();
        let core = place.open_utc();
        insert(&core, [(at(NOON), 600.0)]);
        let revision = core.revision();
        let heard = listen(&core);
        stats(&core, at(NOON));
        core.reward_state().unwrap();
        assert!(heard.take().is_empty());
        assert_eq!(core.revision(), revision);
    }

    /// Each way the tables can go out of date, one after the other, with the tables made before.
    #[test]
    fn every_change_reaches_the_stats() {
        let place = Place::new();
        let core = place.open_utc();
        quiet_breaks(&core);
        let now = at(NOON);
        // At 22:00 or at 02:00, so a few hours decide the day.
        insert(
            &core,
            (0..40).map(|n| {
                let hours = if n % 3 == 0 { 10 } else { -10 };
                (now - n * DAY + hours * HOUR, 1_800.0 + n as f64)
            }),
        );
        let now = now + 11 * HOUR;
        core.set_goal(GoalKind::Minutes, 30, now - 100 * DAY)
            .unwrap();
        let mut last = stats(&core, now);
        assert_eq!(last.0.streak_current, 40);
        let mut changed = |core: &Core, what: &str| {
            let new = stats(core, now);
            assert!(new != last, "{what} changed nothing");
            assert_as_rebuilt(core, now);
            last = new;
        };

        // A session the timer saved.
        focus(&core, now - 20 * MINUTE, 10);
        changed(&core, "a session");
        // A goal, from today and from a day long past.
        core.set_goal(GoalKind::Sessions, 9, now).unwrap();
        changed(&core, "a goal");
        core.set_goal(GoalKind::Sessions, 2, now - 20 * DAY)
            .unwrap();
        changed(&core, "an old goal");
        // The hour days start at.
        set_day_start(&core, 4);
        changed(&core, "the hour");
        set_day_start(&core, 0);
        changed(&core, "the hour again");
        // The zone, by name and by offset. The first weekday is no part of it.
        core.set_locale("Asia/Ho_Chi_Minh", 0, 1);
        changed(&core, "the zone");
        core.set_locale("nowhere", 3_600, 1);
        changed(&core, "an offset");
        core.set_locale("nowhere", 7_200, 1);
        changed(&core, "another offset");
        // Rows put in or taken out behind the timer's back.
        insert(&core, [(now - 60 * DAY, 9_000.0)]);
        changed(&core, "a sync");
        core.write(|tx| {
            tx.execute(
                "UPDATE sessions SET deleted = 1 WHERE ended_at < ?1",
                [now - 5 * DAY],
            )?;
            days::forget(tx)
        })
        .unwrap();
        changed(&core, "a sync that deletes");

        // The zone may also change while the app is closed.
        drop(core);
        let core = place.open().unwrap();
        changed(&core, "the zone at the start");
    }

    /// Saving sessions one by one gives what adding them all up gives, to the last bit.
    #[test]
    fn sessions_added_one_by_one_give_the_same_as_all_at_once() {
        for (zone, hour) in [
            ("America/New_York", 0),
            ("America/New_York", 4),
            ("Asia/Beirut", 0),
        ] {
            let place = Place::new();
            let core = place.open_utc();
            core.set_locale(zone, 0, 1);
            set_day_start(&core, hour);
            quiet_breaks(&core);
            // Both zones change their clocks in the weeks after this.
            let start = at("2024-03-01T04:00");
            core.set_goal(GoalKind::Minutes, 40, start).unwrap();
            let mut now = start;
            for n in 0..160 {
                // At all hours, with some days left out and some focus cut into odd pieces.
                now += (n * 7 % 11 + 1) * HOUR + if n % 29 == 28 { 2 * DAY } else { 0 };
                let first = now - 7;
                core.timer_start(None, first).unwrap();
                core.timer_pause(None, first + n * 1_001).unwrap();
                core.timer_resume(first + n * 1_001 + 77).unwrap();
                now = first + 30 * MINUTE;
                core.timer_tick(now).unwrap();
                core.timer_skip_break(now).unwrap();
                if n % 40 == 20 {
                    core.set_goal(GoalKind::Minutes, 20 + u32::try_from(n).unwrap() / 4, now)
                        .unwrap();
                }
                if n % 16 == 0 {
                    assert_as_rebuilt(&core, now);
                }
            }
            assert_as_rebuilt(&core, now);
            assert_as_rebuilt(&core, now + 9 * DAY);
            // With the clock set back, and a session saved then.
            assert_as_rebuilt(&core, now - 20 * DAY);
            // Long enough to meet the goal, so the days after it count on from there.
            let met_days = || core.progress(now).unwrap().achievements.goal_days;
            let before = met_days();
            let missed = (20..40).map(|n| now - n * DAY).find(|past| {
                let past = core.progress(*past).unwrap();
                !past.today_met
            });
            focus(&core, missed.unwrap(), 90);
            assert_eq!(met_days(), before + 1);
            assert_as_rebuilt(&core, missed.unwrap());
            assert_as_rebuilt(&core, now);
            // Even before the first one.
            focus(&core, start - 9 * DAY, 25);
            assert_as_rebuilt(&core, start - 9 * DAY);
            assert_as_rebuilt(&core, now);
        }
    }

    #[test]
    fn progress_with_days_is_both() {
        let place = Place::new();
        let core = place.open_utc();
        let now = at("2026-11-25T12:00");
        insert(&core, [0, 1, 6, 7].map(|back| (now - back * DAY, 3_600.0)));
        for (days, back) in [(0, 0), (1, 0), (7, 6), (400, 399)] {
            let both = core.progress_with_days(days, now).unwrap();
            assert_eq!(both.0, core.progress(now).unwrap());
            assert_eq!(both.1, core.heatmap(now - back * DAY, now, now).unwrap());
        }
        assert!(matches!(
            core.progress_with_days(401, now),
            Err(CoreError::Invalid { .. })
        ));
    }

    #[test]
    fn a_heatmap_has_every_day_and_at_most_400() {
        let place = Place::new();
        let core = place.open().unwrap();
        core.set_locale("America/New_York", 0, 1);
        let now = at("2026-03-20T12:00");
        let first = at("2026-03-07T05:00");
        // Over the change to summer time, on the 8th.
        let days = |from, to| -> Vec<i64> {
            let cells = core.heatmap(from, to, now).unwrap();
            cells.iter().map(|cell| cell.day_ms).collect()
        };
        let expected = [first, first + DAY, first + 2 * DAY - HOUR];
        assert_eq!(days(expected[0], expected[2]), expected);
        // Any moment stands for its day.
        assert_eq!(days(first + 5 * HOUR, expected[2] + 9 * HOUR), expected);
        assert_eq!(days(first, first), [first]);

        let last = core.locale().add_days(first, 399);
        assert_eq!(days(first, last).len(), 400);
        let invalid = |from, to| {
            let result = core.heatmap(from, to, now);
            assert!(matches!(result, Err(CoreError::Invalid { .. })));
        };
        invalid(first, last + DAY);
        invalid(i64::MIN, i64::MAX);
        invalid(first, first - 1);
        // The ends of time are days like any other.
        assert_eq!(days(i64::MAX, i64::MAX).len(), 1);
        assert_eq!(days(i64::MIN, i64::MIN).len(), 1);
    }

    /// A trait of the Swift version, kept as it is: see `walk`.
    #[test]
    fn with_a_later_day_start_today_joins_the_streak_tomorrow() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_goal(GoalKind::Sessions, 1, at(NOON) - 9 * DAY)
            .unwrap();
        insert(&core, (0..3).map(|n| (at(NOON) - n * DAY, 60.0)));
        for (hour, streak) in [(0, 3), (4, 2)] {
            set_day_start(&core, hour);
            let today = core.progress(at(NOON)).unwrap();
            assert!(today.today_met);
            assert_eq!(today.streak_current, streak, "from {hour}");
            let tomorrow = core.progress(at(NOON) + DAY).unwrap();
            assert_eq!(tomorrow.streak_current, 3);
        }
    }

    #[test]
    fn each_session_of_one_tick_has_its_own_follow_up() {
        let place = Place::new();
        let core = place.open_utc();
        for key in [SettingKey::AutoStartBreaks, SettingKey::AutoStartFocus] {
            core.set_setting(key, SettingValue::Bool(true), 1).unwrap();
        }
        let start = at(NOON);
        core.set_goal(GoalKind::Sessions, 2, start - 9 * DAY)
            .unwrap();
        insert(
            &core,
            (1..=2).flat_map(|n| [(start - n * DAY, 60.0), (start - n * DAY, 60.0)]),
        );
        core.timer_start(None, start).unwrap();
        let heard = listen(&core);
        // Three times 25 minutes with two breaks of 5 between them.
        let outcome = core.timer_tick(start + 85 * MINUTE).unwrap();
        let icon = |id: &str| CelebrationEvent::IconUnlocked {
            icon_id: id.to_owned(),
        };
        assert_eq!(
            follow_ups(&outcome),
            [
                FollowUp {
                    goal_reached_streak: None,
                    celebrations: vec![icon("timer")],
                    unlocked_ids: vec!["timer".to_owned()],
                },
                // The third day in a row is a milestone.
                FollowUp {
                    goal_reached_streak: Some(3),
                    celebrations: vec![
                        CelebrationEvent::StreakMilestone { days: 3 },
                        icon("flame")
                    ],
                    unlocked_ids: vec!["flame".to_owned()],
                },
                FollowUp {
                    goal_reached_streak: None,
                    celebrations: vec![CelebrationEvent::SessionComplete],
                    unlocked_ids: Vec::new(),
                },
            ]
        );
        assert_eq!(
            heard.take(),
            [[Area::Tasks, Area::Sessions, Area::Rewards, Area::Timer]]
        );
        assert_eq!(
            core.reward_state().unwrap().unlocked_ids,
            ["flame", "note", "timer"]
        );
        assert_as_rebuilt(&core, start + 85 * MINUTE);

        // With nothing unlocked the rewards are no news.
        core.timer_abandon(start + 85 * MINUTE).unwrap();
        heard.take();
        let later = start + 2 * HOUR;
        core.timer_start(None, later).unwrap();
        core.timer_tick(later + 25 * MINUTE).unwrap();
        assert!(!heard.take().concat().contains(&Area::Rewards));
    }

    #[test]
    fn a_follow_up_that_fails_saves_nothing() {
        let place = Place::new();
        let core = place.open_utc();
        quiet_breaks(&core);
        let start = at(NOON);
        let before = stats(&core, start + HOUR);
        core.timer_start(None, start).unwrap();
        let raw = place.raw();
        raw.execute_batch(
            "CREATE TRIGGER full BEFORE INSERT ON unlocked_icons
             BEGIN SELECT RAISE(ABORT, 'full'); END;",
        )
        .unwrap();
        assert!(core.timer_tick(start + 25 * MINUTE).is_err());
        assert!(before == stats(&core, start + HOUR));
        raw.execute_batch("DROP TRIGGER full").unwrap();
        let outcome = core.timer_tick(start + 25 * MINUTE).unwrap();
        assert_eq!(follow_ups(&outcome).len(), 1);
        assert_as_rebuilt(&core, start + HOUR);
    }

    /// Times at the ends of what an integer holds, as a damaged file or another app may have left.
    #[test]
    fn sessions_at_the_ends_of_time_are_counted() {
        for (zone, hour) in [("America/New_York", 4), ("nowhere", 0), ("nowhere", 4)] {
            let place = Place::new();
            let core = place.open().unwrap();
            core.set_locale(zone, 3_600, 1);
            set_day_start(&core, hour);
            quiet_breaks(&core);
            core.set_goal(GoalKind::Sessions, 1, at("1965-01-01T12:00"))
                .unwrap();
            let past = at("1965-03-01T20:00");
            let days = [(past, 60.0), (past + DAY, 60.0), (i64::MAX, 60.0)];
            insert(&core, days.into_iter().chain([(i64::MAX - 1, 60.0)]));
            let now = at(NOON);
            let progress = core.progress(now).unwrap();
            assert_eq!(progress.achievements.total_sessions, 4, "{zone} {hour}");
            assert_eq!(progress.achievements.goal_days, 2);
            assert_eq!(core.progress(past).unwrap().today_sessions, 1);
            let end = core.heatmap(i64::MAX, i64::MAX, now).unwrap();
            assert_eq!(end[0].sessions, 2);

            // And a session is saved, whether the tables are there or not.
            assert_eq!(follow_ups(&focus(&core, now, 25)).len(), 1);
            core.timer_skip_break(now + 30 * MINUTE).unwrap();
            core.write(|tx| days::forget(tx)).unwrap();
            assert_eq!(follow_ups(&focus(&core, now + HOUR, 25)).len(), 1);
            let progress = core.progress(now + 2 * HOUR).unwrap();
            assert_eq!(progress.today_sessions, 2);
            assert_eq!(progress.achievements.total_sessions, 6);
        }
    }

    /// What the rebuild works out in SQL is what `Rules::focus_day` says, for any time there is.
    #[test]
    fn a_rebuild_gives_every_session_its_focus_day() {
        let (first, last) = Locale::bounds_ms();
        let times = [
            i64::MIN,
            i64::MIN + 1,
            first - 1,
            first,
            first + 30 * HOUR,
            -4_000_000_000_000,
            -1,
            0,
            at(NOON),
            last - 30 * HOUR,
            last,
            last + HOUR,
            last + 5 * HOUR,
            i64::MAX,
        ];
        for (zone, offset, hour) in [
            ("America/New_York", 0, 0),
            ("America/New_York", 0, 4),
            ("Asia/Ho_Chi_Minh", 0, 4),
            ("nowhere", 0, 0),
            ("nowhere", -7 * 3_600, 4),
            ("nowhere", 9 * 3_600, 4),
        ] {
            let place = Place::new();
            let core = place.open_utc();
            core.set_locale(zone, offset, 1);
            set_day_start(&core, hour);
            insert(&core, times.map(|time| (time, 1.0)));
            core.write(|tx| {
                let rules = Rules::read(tx, core.locale())?;
                // Long before any session, as the walk would take a step for each day since.
                days::rebuild(tx, &rules, i64::MIN)?;
                let mut expected = BTreeMap::new();
                for time in times {
                    *expected.entry(rules.focus_day(time)).or_insert(0) += 1;
                }
                let found: BTreeMap<i64, u32> = days::totals(tx, i64::MIN, i64::MAX)?
                    .into_iter()
                    .map(|(day, total)| (day, total.sessions))
                    .collect();
                assert_eq!(found, expected, "{zone} {offset} {hour}");
                Ok(())
            })
            .unwrap();
        }
    }

    #[test]
    fn tables_made_by_older_rules_are_made_again() {
        let place = Place::new();
        let core = place.open_utc();
        insert(&core, [(at(NOON), 600.0)]);
        core.progress(at(NOON)).unwrap();
        let name = core.read(|c| meta::get(c, meta::STATS)).unwrap().unwrap();
        assert!(name.starts_with("1 "), "{name}");
        core.write(|tx| {
            tx.execute("DELETE FROM focus_days", [])?;
            meta::set(tx, meta::STATS, &name.replacen('1', "0", 1))
        })
        .unwrap();
        assert_eq!(core.progress(at(NOON)).unwrap().today_sessions, 1);
    }

    /// The same calls on ten years of data.
    #[test]
    fn ten_years_add_up() {
        let data = crate::testkit::ten_years(1);
        let place = Place::new();
        let core = place.open().unwrap();
        crate::testkit::fill(&core, &data);
        let progress = core.progress(data.now_ms).unwrap();
        let counted =
            (data.sessions.iter()).filter(|s| s.kind == "focus" && s.completed && !s.stamp.deleted);
        let ms: i64 = counted.clone().map(|session| session.active_ms).sum();
        assert_eq!(
            progress.achievements.total_sessions,
            u32::try_from(counted.count()).unwrap()
        );
        let seconds: f64 = core
            .read(|c| Ok(c.query_row("SELECT sum(seconds) FROM focus_days", [], |r| r.get(0))?))
            .unwrap();
        assert!((seconds - ms as f64 / 1_000.0).abs() < 1e-3);
        assert_as_rebuilt(&core, data.now_ms);
    }
}
