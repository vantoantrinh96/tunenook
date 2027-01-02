//! How well tasks are estimated, and focus by week: the rules of `EstimateStats`, with what its
//! callers `EstimateReport` and `StatsView` add to them.

use std::cmp::Ordering;
use std::collections::BTreeMap;

use unicode_normalization::UnicodeNormalization;

use super::{calendar, days};
use crate::core::Core;
use crate::error::CoreError;
use crate::store::tasks::ACTUAL_SESSIONS;

/// The most weeks `Core::weekly_totals` gives, about ten years.
const MAX_WEEKS: u32 = 520;

/// Done tasks added up: what was estimated, and what it took.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct EstimateSummary {
    pub tasks: u32,
    /// In sessions, as is `actual`.
    pub estimated: i64,
    pub actual: i64,
    /// Tasks that took fewer sessions than estimated, as many, and more.
    pub under: u32,
    pub on_target: u32,
    pub over: u32,
    /// Actual sessions for each estimated one: 1.25 means tasks take a quarter longer than planned.
    /// `None` without tasks.
    pub ratio: Option<f64>,
}

impl EstimateSummary {
    fn add(&mut self, estimated: i64, actual: i64) {
        self.tasks = self.tasks.saturating_add(1);
        self.estimated = self.estimated.saturating_add(estimated);
        self.actual = self.actual.saturating_add(actual);
        let outcome = match actual.cmp(&estimated) {
            Ordering::Less => &mut self.under,
            Ordering::Equal => &mut self.on_target,
            Ordering::Greater => &mut self.over,
        };
        *outcome = outcome.saturating_add(1);
        self.ratio = (self.estimated > 0).then(|| self.actual as f64 / self.estimated as f64);
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct TopicEstimate {
    pub topic_id: String,
    pub summary: EstimateSummary,
}

/// A task that took more or fewer sessions than estimated.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EstimateMiss {
    pub task_id: String,
    pub title: String,
    /// The topic the task shows in.
    pub topic_id: String,
    pub estimated: i64,
    pub actual: i64,
    /// When the task was created, if the time it was done is not known.
    pub completed_at_ms: i64,
}

impl EstimateMiss {
    fn size(&self) -> u64 {
        self.actual.abs_diff(self.estimated)
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct EstimateReport {
    pub summary: EstimateSummary,
    /// The topics with the most tasks first, then by name.
    pub by_topic: Vec<TopicEstimate>,
    /// The tasks furthest off first, in sessions, then the last done.
    pub biggest_misses: Vec<EstimateMiss>,
}

/// Focus in one week.
#[derive(Clone, Debug, PartialEq)]
pub struct WeekTotal {
    /// The start of its first day.
    pub week_start_ms: i64,
    pub seconds: f64,
    pub sessions: u32,
}

/// The done tasks with an estimate, in any order.
fn samples() -> String {
    format!(
        "SELECT t.id, t.title, t.visible_topic_id, t.estimated_sessions, {ACTUAL_SESSIONS},
                coalesce(t.completed_at, t.created_at) AS done_at, p.name, t.created_at
         FROM tasks t JOIN topics p ON p.id = t.visible_topic_id
         WHERE t.is_done = 1 AND t.estimated_sessions > 0 AND (?1 IS NULL OR done_at >= ?1)"
    )
}

impl Core {
    /// How the estimates of done tasks held up, for those done at `since_ms` or later, or for all.
    /// Tasks with no estimate or no completed focus session say nothing and are left out. At most
    /// `miss_limit` misses are listed.
    ///
    /// Changes with `Area::Tasks`, `Area::Sessions` and, for the order, `Area::Topics`.
    pub fn estimate_report(
        &self,
        since_ms: Option<i64>,
        miss_limit: u32,
    ) -> Result<EstimateReport, CoreError> {
        let mut report = EstimateReport::default();
        // By ID, with the name.
        let mut topics: BTreeMap<String, (String, EstimateSummary)> = BTreeMap::new();
        // With the time the task was created.
        let mut misses: Vec<(i64, EstimateMiss)> = Vec::new();
        self.read(|c| {
            let mut statement = c.prepare_cached(&samples())?;
            let mut rows = statement.query([since_ms])?;
            while let Some(row) = rows.next()? {
                let task = EstimateMiss {
                    task_id: row.get(0)?,
                    title: row.get(1)?,
                    topic_id: row.get(2)?,
                    estimated: row.get(3)?,
                    actual: row.get(4)?,
                    completed_at_ms: row.get(5)?,
                };
                // Left out here, as a condition in SQL would count the sessions twice.
                if task.actual == 0 {
                    continue;
                }
                report.summary.add(task.estimated, task.actual);
                if !topics.contains_key(&task.topic_id) {
                    let name = row.get(6)?;
                    topics.insert(task.topic_id.clone(), (name, EstimateSummary::default()));
                }
                if let Some((_, summary)) = topics.get_mut(&task.topic_id) {
                    summary.add(task.estimated, task.actual);
                }
                if task.size() > 0 {
                    misses.push((row.get(7)?, task));
                }
            }
            Ok(())
        })?;
        // Those equal in size and time go by their creation, then ID. In Swift they stayed in the
        // order of an unsorted fetch, which is none to rely on.
        misses.sort_unstable_by(|(a_created, a), (b_created, b)| {
            (b.size(), b.completed_at_ms)
                .cmp(&(a.size(), a.completed_at_ms))
                .then_with(|| (a_created, &a.task_id).cmp(&(b_created, &b.task_id)))
        });
        report.biggest_misses = (misses.into_iter())
            .map(|(_, miss)| miss)
            .take(usize::try_from(miss_limit).unwrap_or(usize::MAX))
            .collect();

        let mut topics: Vec<_> = topics.into_iter().collect();
        // Names compare as in Swift, where how an accent is written makes no difference. Topics of
        // one name, which Swift left in any order, stay in that of their IDs.
        topics.sort_by(|(_, (a_name, a)), (_, (b_name, b))| {
            (b.tasks.cmp(&a.tasks)).then_with(|| a_name.nfc().cmp(b_name.nfc()))
        });
        report.by_topic = (topics.into_iter())
            .map(|(topic_id, (_, summary))| TopicEstimate { topic_id, summary })
            .collect();
        Ok(report)
    }

    /// Focus in each of the last `weeks` weeks, at most 520, the oldest first and this one last.
    /// Weeks start on the locale's first weekday and are made of focus days. One without focus is
    /// there with zeros.
    ///
    /// Two traits of the Swift version are kept:
    /// - when days start at a later hour than 0, "this week" is that of yesterday, so on its first
    ///   day a week is not there yet: the start of today, midnight, is taken for a moment of the day
    ///   before;
    /// - in a week that starts at 01:00, as the clocks skip midnight, the weeks before it have no
    ///   focus: they are looked for at 01:00 too.
    ///
    /// Changes with `Area::Sessions` and `Area::Settings`, and with the day.
    pub fn weekly_totals(&self, weeks: u32, now_ms: i64) -> Result<Vec<WeekTotal>, CoreError> {
        let weeks = i64::from(weeks.min(MAX_WEEKS));
        if weeks == 0 {
            return Ok(Vec::new());
        }
        self.read_stats(now_ms, |c, rules| {
            let week_of = |day| calendar::week_start(day, &rules.locale);
            let today = rules.focus_day(now_ms);
            let current = week_of(rules.focus_day(today));
            let mut totals: Vec<WeekTotal> = (0..weeks)
                .rev()
                .map(|back| WeekTotal {
                    week_start_ms: calendar::add_days(current, back * -7, &rules.locale),
                    seconds: 0.0,
                    sessions: 0,
                })
                .collect();
            let first = totals.first().map_or(current, |week| week.week_start_ms);
            let end = calendar::add_days(current, 7, &rules.locale);
            for (day, total) in days::totals(c, first, end)? {
                let start = week_of(day);
                if let Ok(n) = totals.binary_search_by_key(&start, |week| week.week_start_ms)
                    && let Some(week) = totals.get_mut(n)
                {
                    week.seconds += total.seconds;
                    week.sessions = week.sessions.saturating_add(total.sessions);
                }
            }
            Ok(totals)
        })
    }
}

#[cfg(test)]
mod tests {
    use rusqlite::params;

    use super::*;
    use crate::core::{Area, SettingKey, SettingValue};
    use crate::store::testing::{Place, assert_counts_by_index, at, insert_session, listen};

    const HOUR: i64 = 3_600_000;
    const DAY: i64 = 24 * HOUR;

    /// A done task in topic `topic`, which is made if missing, with `actual` completed sessions.
    fn insert_task(core: &Core, topic: &str, estimated: i64, actual: u32, done_at: i64) -> String {
        let id = core
            .write(|tx| {
                let count: i64 = tx.query_row("SELECT count(*) FROM tasks", [], |r| r.get(0))?;
                let id = format!("{topic}{count}");
                tx.execute(
                    "INSERT INTO topics VALUES (?1, ?1, '#E5533D', 0, NULL, 1, 'other', 0)
                     ON CONFLICT DO NOTHING",
                    [topic],
                )?;
                tx.execute(
                    "INSERT INTO tasks VALUES (?1, ?1, ?2, 1, 0, ?3, NULL, ?4, ?4, 1, 'other', 0)",
                    params![id, estimated, done_at, topic],
                )?;
                Ok(id)
            })
            .unwrap();
        for n in 0..actual {
            insert_session(core, &format!("{id}-{n}"), Some(&id), "focus", true);
        }
        id
    }

    /// The cases of `EstimateStatsTests.swift`, under their names, but for the one of `verdict`,
    /// which stays in Swift.
    mod estimate_stats {
        use super::*;

        /// Noon on day `n` after Monday, 2 November 2026, in Ho Chi Minh City.
        fn noon(n: i64) -> i64 {
            at("2026-11-02T05:00") + n * DAY
        }

        /// Done tasks given as (estimated, actual, day, topic).
        fn filled(tasks: &[(i64, u32, i64, &str)]) -> (Core, Place) {
            let place = Place::new();
            let core = place.open().unwrap();
            for &(estimated, actual, day, topic) in tasks {
                insert_task(&core, topic, estimated, actual, noon(day));
            }
            (core, place)
        }

        fn report(tasks: &[(i64, u32, i64, &str)]) -> EstimateReport {
            filled(tasks).0.estimate_report(None, 5).unwrap()
        }

        /// With days that start at 4, and completed sessions given as (end, seconds).
        fn weekly(sessions: &[(i64, f64)], weeks: u32, now_ms: i64) -> Vec<WeekTotal> {
            let place = Place::new();
            let core = place.open().unwrap();
            core.set_setting(SettingKey::DayStartHour, SettingValue::Int(4), 1)
                .unwrap();
            insert_ended(&core, sessions);
            core.weekly_totals(weeks, now_ms).unwrap()
        }

        fn sessions(weeks: &[WeekTotal]) -> Vec<u32> {
            weeks.iter().map(|week| week.sessions).collect()
        }

        #[test]
        fn outcome_compares_actual_with_estimate() {
            let outcome = |estimated, actual| {
                let summary = report(&[(estimated, actual, 0, "A")]).summary;
                (summary.under, summary.on_target, summary.over)
            };
            assert_eq!(outcome(3, 2), (1, 0, 0));
            assert_eq!(outcome(3, 3), (0, 1, 0));
            assert_eq!(outcome(3, 5), (0, 0, 1));
        }

        #[test]
        fn eligible_skips_untimed_tasks_and_older_ones() {
            let tasks = [
                (2, 0, 0, "A"),
                (2, 2, -10, "A"),
                (2, 3, 0, "A"),
                (0, 1, 0, "A"),
            ];
            let (core, _place) = filled(&tasks);
            let count = |since| core.estimate_report(since, 5).unwrap().summary.tasks;
            assert_eq!(count(None), 2);
            assert_eq!(count(Some(noon(-5))), 1);
        }

        #[test]
        fn summary_adds_up_tasks_and_outcomes() {
            assert_eq!(
                report(&[(2, 1, 0, "A"), (2, 2, 0, "A"), (4, 7, 0, "A")]).summary,
                EstimateSummary {
                    tasks: 3,
                    estimated: 8,
                    actual: 10,
                    under: 1,
                    on_target: 1,
                    over: 1,
                    ratio: Some(1.25),
                }
            );
        }

        #[test]
        fn empty_summary_has_no_ratio() {
            assert_eq!(report(&[]), EstimateReport::default());
            assert_eq!(EstimateSummary::default().ratio, None);
        }

        /// A task without a topic is hidden, so the report does not count it at all.
        #[test]
        fn by_group_splits_per_topic_and_skips_tasks_without_one() {
            let tasks = [
                (2, 4, 0, "A"),
                (1, 1, 0, "B"),
                (3, 3, 0, "A"),
                (5, 1, 0, "-"),
            ];
            let (core, _place) = filled(&tasks);
            core.write(|tx| {
                tx.execute(
                    "UPDATE tasks SET topic_id = NULL, visible_topic_id = NULL WHERE topic_id = '-'",
                    [],
                )?;
                Ok(())
            })
            .unwrap();
            let report = core.estimate_report(None, 5).unwrap();
            let [a, b] = report.by_topic.as_slice() else {
                panic!("{report:?}");
            };
            assert_eq!((a.topic_id.as_str(), b.topic_id.as_str()), ("A", "B"));
            assert_eq!((a.summary.tasks, a.summary.actual), (2, 7));
            assert_eq!(b.summary.ratio, Some(1.0));
            assert_eq!(report.summary.tasks, 3);
        }

        #[test]
        fn biggest_misses_are_worst_first_and_skip_exact_ones() {
            let tasks = [
                (2, 2, 0, "A"),
                (1, 4, 0, "A"),
                (6, 2, 1, "A"),
                (2, 3, 0, "A"),
                (3, 6, 2, "A"),
            ];
            let misses = filled(&tasks).0.estimate_report(None, 3).unwrap();
            let misses = misses.biggest_misses;
            let sizes: Vec<u64> = misses.iter().map(EstimateMiss::size).collect();
            assert_eq!(sizes, [4, 3, 3]);
            // Equal misses: the more recent task comes first.
            assert_eq!(misses[1].completed_at_ms, noon(2));
        }

        #[test]
        fn weekly_buckets_by_week_with_empty_weeks() {
            let weeks = weekly(
                &[
                    (noon(0), 1_500.0),
                    (noon(6), 1_500.0),
                    (noon(14), 600.0),
                    (noon(-30), 900.0),
                ],
                3,
                noon(15),
            );
            assert_eq!(sessions(&weeks), [2, 0, 1]);
            assert_eq!(weeks[0].seconds, 3_000.0);
            assert_eq!(weeks[0].week_start_ms, noon(0) - 12 * HOUR);
        }

        #[test]
        fn weekly_uses_focus_day_for_late_night_work() {
            // 2 AM on the Monday of week 1 still belongs to Sunday, so to week 0.
            let weeks = weekly(&[(noon(7) - 10 * HOUR, 1_500.0)], 2, noon(8));
            assert_eq!(sessions(&weeks), [1, 0]);
        }
    }

    /// Adds completed focus sessions, given by their end and length.
    fn insert_ended(core: &Core, sessions: &[(i64, f64)]) {
        core.write(|tx| {
            for (ended_at, seconds) in sessions {
                tx.execute(
                    "INSERT INTO sessions VALUES (hex(randomblob(16)), 'focus', ?1, ?1, ?2, 1, NULL,
                                                  NULL, 1, 'other', 0)",
                    params![ended_at, seconds],
                )?;
            }
            days::forget(tx)
        })
        .unwrap();
    }

    #[test]
    fn ties_have_an_order() {
        let place = Place::new();
        let core = place.open_utc();
        // By name, where the two ways to write an accent are one, and then by ID.
        for topic in ["E", "D", "C", "B", "A"] {
            insert_task(&core, topic, 1, 2, 5);
        }
        core.write(|tx| {
            for (id, name) in [
                ("A", "Z"),
                ("B", "E\u{301}tude"),
                ("C", "\u{C4}pfel"),
                ("D", "\u{C9}tude"),
                ("E", "a"),
            ] {
                tx.execute("UPDATE topics SET name = ?2 WHERE id = ?1", [id, name])?;
            }
            tx.execute("UPDATE tasks SET created_at = 1 WHERE topic_id = 'A'", [])?;
            Ok(())
        })
        .unwrap();
        let report = core.estimate_report(None, 9).unwrap();
        let topics: Vec<_> = report
            .by_topic
            .iter()
            .map(|t| t.topic_id.as_str())
            .collect();
        assert_eq!(topics, ["A", "E", "C", "B", "D"]);
        // Misses that are equal: the first created, then by ID.
        let misses = |limit| -> Vec<String> {
            let report = core.estimate_report(None, limit).unwrap();
            (report.biggest_misses.into_iter())
                .map(|miss| miss.topic_id)
                .collect()
        };
        assert_eq!(misses(u32::MAX), ["B", "C", "D", "E", "A"]);
        assert_eq!(misses(2), ["B", "C"]);
        assert!(misses(0).is_empty());
    }

    /// The time budget has too wide a margin to tell.
    #[test]
    fn counting_sessions_reads_only_the_index() {
        let place = Place::new();
        let core = place.open_utc();
        assert_counts_by_index(&core, &samples());
    }

    #[test]
    fn numbers_of_any_size_add_up() {
        let place = Place::new();
        let core = place.open_utc();
        insert_task(&core, "A", i64::MAX, 1, i64::MAX);
        insert_task(&core, "A", i64::MAX, 1, i64::MIN);
        insert_task(&core, "A", i64::MIN, 1, 0);
        let report = core.estimate_report(Some(i64::MIN), 5).unwrap();
        assert_eq!(report.summary.tasks, 2);
        assert_eq!(report.summary.estimated, i64::MAX);
        assert_eq!(report.biggest_misses[0].completed_at_ms, i64::MAX);

        for now in [i64::MIN, i64::MAX, 0] {
            let weeks = core.weekly_totals(u32::MAX, now).unwrap();
            assert_eq!(weeks.len(), 520);
        }
        assert_eq!(core.weekly_totals(0, 0), Ok(Vec::new()));
    }

    #[test]
    fn weekly_totals_follow_the_first_weekday() {
        let place = Place::new();
        let core = place.open_utc();
        // A Sunday and the Monday after it.
        let sunday = at("2026-11-08T12:00");
        insert_ended(&core, &[(sunday, 60.0), (sunday + DAY, 1.0)]);
        let seconds = |first_weekday| -> Vec<f64> {
            core.set_locale("UTC", 0, first_weekday);
            let weeks = core.weekly_totals(2, sunday + DAY).unwrap();
            weeks.iter().map(|week| week.seconds).collect()
        };
        assert_eq!(seconds(1), [0.0, 61.0]);
        assert_eq!(seconds(2), [60.0, 1.0]);
        assert_eq!(seconds(7), [0.0, 61.0]);
    }

    /// A trait of the Swift version, kept as it is: see `Core::weekly_totals`.
    #[test]
    fn with_a_later_day_start_a_week_is_there_from_its_second_day() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_locale("UTC", 0, 2);
        let monday = at("2026-11-09T12:00");
        insert_ended(&core, &[(monday, 60.0)]);
        let sessions = |now| -> Vec<u32> {
            let weeks = core.weekly_totals(2, now).unwrap();
            weeks.iter().map(|week| week.sessions).collect()
        };
        assert_eq!(sessions(monday), [0, 1]);
        core.set_setting(SettingKey::DayStartHour, SettingValue::Int(4), 1)
            .unwrap();
        assert_eq!(sessions(monday), [0, 0]);
        assert_eq!(sessions(monday + DAY), [0, 1]);
    }

    /// The other one: Beirut's clocks skipped the first hour of Sunday, 31 March 2024.
    #[test]
    fn a_week_that_starts_late_hides_the_focus_before_it() {
        let place = Place::new();
        let core = place.open().unwrap();
        core.set_locale("Asia/Beirut", 0, 1);
        let sunday = at("2024-03-31T09:00");
        insert_ended(&core, &[(sunday - 2 * DAY, 60.0), (sunday, 60.0)]);
        let sessions = |now| -> Vec<u32> {
            let weeks = core.weekly_totals(3, now).unwrap();
            weeks.iter().map(|week| week.sessions).collect()
        };
        assert_eq!(sessions(sunday - DAY), [0, 0, 1]);
        assert_eq!(sessions(sunday), [0, 0, 1]);
        assert_eq!(sessions(sunday + 7 * DAY), [1, 1, 0]);
    }

    #[test]
    fn reports_are_no_change_and_weeks_read_no_session() {
        let place = Place::new();
        let core = place.open_utc();
        insert_task(&core, "A", 1, 2, 5);
        let revision = core.revision();
        let heard = listen(&core);
        core.estimate_report(None, 5).unwrap();
        let weeks = core.weekly_totals(12, 0).unwrap();
        assert_eq!(heard.take(), Vec::<Vec<Area>>::new());
        assert_eq!(core.revision(), revision);
        place
            .raw()
            .execute_batch("ALTER TABLE sessions RENAME TO gone")
            .unwrap();
        assert_eq!(core.weekly_totals(12, 0).unwrap(), weeks);
    }
}
