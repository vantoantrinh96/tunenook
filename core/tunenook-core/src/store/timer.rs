//! The focus timer's commands: the rules of `crate::timer`, with the settings read from the store
//! and every session that ends saved there.

use rusqlite::Connection;

use super::{parse_id, sessions};
use crate::core::{CelebrationEvent, Core, Write};
use crate::error::CoreError;
use crate::locale::Locale;
use crate::stats::days::Rules;
use crate::stats::progress;
use crate::timer::{self, SessionKind, SessionRecord, TimerState};

/// What a timer command did, in order, and the state it left.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TimerOutcome {
    pub state: TimerState,
    pub events: Vec<TimerEvent>,
}

/// `timer::TimerEvent`, with what the core made of a session that ended.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TimerEvent {
    /// A phase started or resumed running.
    RunningScheduled { kind: SessionKind, ends_at_ms: i64 },
    /// A running phase stopped before its end date, by a pause or for good.
    RunningCancelled { paused: bool },
    /// A phase ended, completed or not, and its session is saved.
    SessionEnded {
        record: SessionRecord,
        /// For a completed focus session.
        follow_up: Option<FollowUp>,
    },
}

/// What a completed focus session led to.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FollowUp {
    /// The current streak, if this session met the day's goal.
    pub goal_reached_streak: Option<u32>,
    /// The most important first.
    pub celebrations: Vec<CelebrationEvent>,
    /// The icons it unlocked, in catalogue order.
    pub unlocked_ids: Vec<String>,
}

impl From<timer::TimerEvent> for TimerEvent {
    fn from(event: timer::TimerEvent) -> Self {
        match event {
            timer::TimerEvent::RunningScheduled { kind, ends_at_ms } => {
                TimerEvent::RunningScheduled { kind, ends_at_ms }
            }
            timer::TimerEvent::RunningCancelled { paused } => {
                TimerEvent::RunningCancelled { paused }
            }
            timer::TimerEvent::SessionEnded { record } => TimerEvent::SessionEnded {
                record,
                follow_up: None,
            },
        }
    }
}

/// A command that fails leaves the timer as it was. One that takes a task fails with `NotFound` if
/// the views show no task with that ID, and with `Invalid` if it is not a UUID.
///
/// Every command, `timer_tick` too, waits for the store's connection, so it can take as long as
/// another thread's write. `timer_state` and `timer_is_task_locked` do not.
impl Core {
    pub fn timer_state(&self) -> TimerState {
        self.timer().state()
    }

    /// Whether a focus session on this task is in progress: switching tasks or deleting it means
    /// stopping the session.
    pub fn timer_is_task_locked(&self, task_id: &str) -> bool {
        let timer = self.timer();
        timer.is_task_locked()
            && (timer.state().current_task_id)
                .is_some_and(|current| current.eq_ignore_ascii_case(task_id))
    }

    /// Replaces the task without touching a session in progress.
    pub fn timer_set_current_task(&self, task_id: Option<&str>) -> Result<TimerOutcome, CoreError> {
        // The time is for stamping sessions that end, and none does here.
        self.run_timer(0, |c, timer, _| {
            timer.set_current_task(shown_task(c, task_id)?);
            Ok(Vec::new())
        })
    }

    /// Starts the current phase if the timer is idle. Passing a task switches the active task,
    /// idle or not.
    pub fn timer_start(
        &self,
        task_id: Option<&str>,
        now_ms: i64,
    ) -> Result<TimerOutcome, CoreError> {
        self.run_timer(now_ms, |c, timer, settings| {
            Ok(timer.start(shown_task(c, task_id)?, settings, now_ms))
        })
    }

    /// Picks the task to focus on, stopping a focus session in progress for another task.
    pub fn timer_select_task(
        &self,
        task_id: Option<&str>,
        now_ms: i64,
    ) -> Result<TimerOutcome, CoreError> {
        self.run_timer(now_ms, |c, timer, _| {
            Ok(timer.select_task(shown_task(c, task_id)?, now_ms))
        })
    }

    /// Starts a focus session on the task, abandoning any phase in progress.
    pub fn timer_start_focus(&self, task_id: &str, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        self.run_timer(now_ms, |c, timer, settings| {
            Ok(timer.start_focus(require_task(c, task_id)?, settings, now_ms))
        })
    }

    /// Pauses the running phase, as of `as_of_ms` if that is earlier than now.
    pub fn timer_pause(
        &self,
        as_of_ms: Option<i64>,
        now_ms: i64,
    ) -> Result<TimerOutcome, CoreError> {
        self.run_timer(now_ms, |_, timer, _| Ok(timer.pause(as_of_ms, now_ms)))
    }

    pub fn timer_resume(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        self.run_timer(now_ms, |_, timer, _| Ok(timer.resume(now_ms)))
    }

    /// Starts, pauses or resumes, whichever comes next.
    pub fn timer_toggle(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        self.run_timer(now_ms, |_, timer, settings| {
            Ok(timer.toggle(settings, now_ms))
        })
    }

    /// Stops the current phase without counting it. A stopped break returns to focus.
    pub fn timer_abandon(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        self.run_timer(now_ms, |_, timer, _| Ok(timer.abandon(now_ms)))
    }

    /// Stops the current phase like `timer_abandon`, but throws its session away instead of saving it.
    /// For when it cannot be saved and the user would rather lose it than wait; it touches no store,
    /// so it cannot fail.
    pub fn timer_discard(&self, now_ms: i64) -> TimerOutcome {
        self.run_timer_unsaved(|timer| {
            let mut events = timer.abandon(now_ms);
            events.retain(|event| !matches!(event, timer::TimerEvent::SessionEnded { .. }));
            TimerOutcome {
                state: timer.state(),
                events: events.into_iter().map(Into::into).collect(),
            }
        })
    }

    /// Ends a break early and moves on to focus.
    pub fn timer_skip_break(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        self.run_timer(now_ms, |_, timer, settings| {
            Ok(timer.skip_break(settings, now_ms))
        })
    }

    /// Moves the clock on, completing every phase that has ended since. To be called about once a
    /// second. If a session cannot be saved, the next call tries again.
    pub fn timer_tick(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        self.run_timer(
            now_ms,
            |_, timer, settings| Ok(timer.tick(settings, now_ms)),
        )
    }

    /// Saves the phase that has ended and leaves the timer idle, whatever starts by itself. For when a
    /// tick could not save it: the phases that would have followed never ran for the user. Does nothing
    /// if no phase has ended by `now_ms`.
    pub fn timer_finish_phase(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        self.run_timer(now_ms, |_, timer, settings| {
            Ok(timer.finish_phase(settings, now_ms))
        })
    }
}

/// Saves the sessions that ended, one after the other, as each is part of what the next one's
/// follow-up starts from.
pub(crate) fn save_ended(
    tx: &mut Write<'_>,
    events: Vec<timer::TimerEvent>,
    now_ms: i64,
    device_id: &str,
    locale: Locale,
) -> Result<Vec<TimerEvent>, CoreError> {
    let rules = Rules::read(tx, locale)?;
    let mut saved = Vec::with_capacity(events.len());
    for event in events {
        saved.push(match event {
            timer::TimerEvent::SessionEnded { record } => {
                let follow_up = if record.completed && record.kind == SessionKind::Focus {
                    Some(progress::follow_up(tx, &rules, &record, now_ms, |tx| {
                        sessions::save(tx, &record, now_ms, device_id)
                    })?)
                } else {
                    sessions::save(tx, &record, now_ms, device_id)?;
                    None
                };
                TimerEvent::SessionEnded { record, follow_up }
            }
            event => event.into(),
        });
    }
    Ok(saved)
}

fn shown_task(c: &Connection, id: Option<&str>) -> Result<Option<String>, CoreError> {
    id.map(|id| require_task(c, id)).transpose()
}

/// The ID as the store writes it, if the views show that task.
fn require_task(c: &Connection, id: &str) -> Result<String, CoreError> {
    let id = parse_id(id)?;
    let is_shown = c
        .prepare_cached("SELECT 1 FROM tasks WHERE id = ?1 AND visible_topic_id IS NOT NULL")?
        .exists([&id])?;
    if is_shown {
        Ok(id)
    } else {
        Err(CoreError::NotFound)
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex, Weak};

    use super::*;
    use crate::core::{Area, ChangeListener, SettingKey, SettingValue};
    use crate::store::testing::{
        DEVICE, Place, add_task, assert_resolved, insert_session, listen, strings,
    };
    use crate::timer::TimerStatus;

    const START: i64 = 1_800_000_000_000;
    const MINUTE: i64 = 60_000;
    const FOCUS: i64 = 25 * MINUTE;
    const MISSING: &str = "00000000-0000-4000-8000-000000000000";

    /// A store with one topic of two tasks. Breaks do not start by themselves.
    struct Fixture {
        core: Core,
        topic: String,
        task: String,
        other: String,
        place: Place,
    }

    impl Fixture {
        fn new() -> Self {
            let place = Place::new();
            let core = place.open_utc();
            let topic = core.add_topic("Work", "#E5533D", 1).unwrap().id;
            let task = add_task(&core, &topic, "Write", None, 1).id;
            let other = add_task(&core, &topic, "Review", None, 2).id;
            let f = Self {
                core,
                topic,
                task,
                other,
                place,
            };
            f.set(SettingKey::AutoStartBreaks, SettingValue::Bool(false));
            f
        }

        fn set(&self, key: SettingKey, value: SettingValue) {
            self.core.set_setting(key, value, 1).unwrap();
        }

        fn sessions(&self) -> Vec<String> {
            self.core
                .read(|c| {
                    Ok(strings(
                        c,
                        "SELECT concat_ws(' ', kind, started_at, ended_at, active_seconds,
                                completed, coalesce(task_id, '-'), coalesce(visible_task_id, '-'),
                                modified_at, modified_by, deleted)
                         FROM sessions ORDER BY started_at, ended_at",
                    ))
                })
                .unwrap()
        }

        fn actual(&self, task: &str) -> u32 {
            let task = self.core.task(task, START).unwrap().unwrap();
            task.actual_sessions
        }
    }

    #[test]
    fn a_completed_focus_session_is_saved_with_its_task() {
        let f = Fixture::new();
        f.core
            .timer_start(Some(&f.task.to_lowercase()), START)
            .unwrap();
        let heard = listen(&f.core);
        let revision = f.core.revision().unwrap();
        // Noticed a little late: the session still ended on time, but was saved now.
        let now = START + FOCUS + 700;
        let outcome = f.core.timer_tick(now).unwrap();

        assert_eq!(
            outcome.events,
            [TimerEvent::SessionEnded {
                record: SessionRecord {
                    kind: SessionKind::Focus,
                    started_at_ms: START,
                    ended_at_ms: START + FOCUS,
                    active_ms: FOCUS,
                    completed: true,
                    task_id: Some(f.task.clone()),
                },
                follow_up: Some(FollowUp {
                    goal_reached_streak: None,
                    celebrations: vec![CelebrationEvent::IconUnlocked {
                        icon_id: "timer".to_owned()
                    }],
                    unlocked_ids: vec!["timer".to_owned()],
                }),
            }]
        );
        assert_eq!(outcome.state.phase, SessionKind::ShortBreak);
        assert_eq!(outcome.state, f.core.timer_state());
        assert_eq!(
            f.sessions(),
            [format!(
                "focus {START} {} 1500.0 1 {} {} {now} {DEVICE} 0",
                START + FOCUS,
                f.task,
                f.task
            )]
        );
        assert_eq!(f.actual(&f.task), 1);
        assert_eq!(
            heard.take(),
            [[Area::Tasks, Area::Sessions, Area::Rewards, Area::Timer]]
        );
        assert_eq!(f.core.revision(), Ok(revision + 1));
        assert_resolved(&f.core);
    }

    #[test]
    fn an_abandoned_session_is_saved_as_not_completed() {
        let f = Fixture::new();
        f.core.timer_start(Some(&f.task), START).unwrap();
        f.core.timer_pause(None, START + 1_500).unwrap();
        f.core.timer_abandon(START + MINUTE).unwrap();
        // A break has no task.
        f.core.timer_start(None, START + MINUTE).unwrap();
        f.core.timer_tick(START + MINUTE + FOCUS).unwrap();
        let break_start = START + MINUTE + FOCUS;
        f.core.timer_start(None, break_start).unwrap();
        f.core.timer_skip_break(break_start + 1).unwrap();

        let sessions = f.sessions();
        assert_eq!(
            sessions[0],
            format!(
                "focus {START} {} 1.5 0 {} {} {} {DEVICE} 0",
                START + MINUTE,
                f.task,
                f.task,
                START + MINUTE
            )
        );
        assert_eq!(
            sessions[2],
            format!(
                "shortBreak {break_start} {end} 0.001 0 - - {end} {DEVICE} 0",
                end = break_start + 1
            )
        );
        assert_eq!(sessions.len(), 3);
        assert_eq!(f.actual(&f.task), 1, "only the completed one");
        assert_resolved(&f.core);
    }

    #[test]
    fn a_tick_saves_every_phase_slept_through() {
        let f = Fixture::new();
        f.set(SettingKey::AutoStartBreaks, SettingValue::Bool(true));
        f.set(SettingKey::AutoStartFocus, SettingValue::Bool(true));
        f.core.timer_start(Some(&f.task), START).unwrap();
        let heard = listen(&f.core);
        let outcome = f.core.timer_tick(START + 2 * FOCUS + 5 * MINUTE).unwrap();
        assert_eq!(outcome.events.len(), 6);
        assert_eq!(f.sessions().len(), 3);
        assert_eq!(f.actual(&f.task), 2);
        assert_eq!(heard.take().len(), 1);
        assert_resolved(&f.core);
    }

    #[test]
    fn a_session_whose_task_is_gone_keeps_its_id() {
        let f = Fixture::new();
        f.core.timer_start(Some(&f.task), START).unwrap();
        // As a sync would take the topic away.
        f.core
            .write(|tx| {
                tx.execute("UPDATE topics SET deleted = 1", [])?;
                crate::store::resolve::resolve(tx)
            })
            .unwrap();
        f.core.timer_abandon(START + 1).unwrap();
        assert!(f.sessions()[0].contains(&format!(" {} - ", f.task)));
        assert_resolved(&f.core);
    }

    #[test]
    fn timer_reads_settings_from_the_store() {
        let f = Fixture::new();
        let ends = |outcome: TimerOutcome| match outcome.state.status {
            TimerStatus::Running { ends_at_ms } => ends_at_ms,
            other => panic!("{other:?}"),
        };
        f.set(SettingKey::FocusMinutes, SettingValue::Int(50));
        assert_eq!(
            ends(f.core.timer_start(None, START).unwrap()),
            START + 50 * MINUTE
        );
        // A change counts from the next phase on.
        f.set(SettingKey::FocusMinutes, SettingValue::Int(10));
        f.set(SettingKey::LongBreakInterval, SettingValue::Int(2));
        f.set(SettingKey::ShortBreakMinutes, SettingValue::Int(7));
        f.set(SettingKey::LongBreakMinutes, SettingValue::Int(30));
        f.set(SettingKey::AutoStartBreaks, SettingValue::Bool(true));
        let now = START + 50 * MINUTE;
        assert_eq!(ends(f.core.timer_tick(now).unwrap()), now + 7 * MINUTE);
        f.set(SettingKey::AutoStartFocus, SettingValue::Bool(true));
        assert_eq!(
            ends(f.core.timer_skip_break(now).unwrap()),
            now + 10 * MINUTE
        );
        let now = now + 10 * MINUTE;
        let outcome = f.core.timer_tick(now).unwrap();
        assert_eq!(outcome.state.phase, SessionKind::LongBreak);
        assert_eq!(ends(outcome), now + 30 * MINUTE);
    }

    #[test]
    fn commands_report_only_what_changed() {
        let f = Fixture::new();
        let heard = listen(&f.core);
        let revision = f.core.revision();
        let core = &f.core;
        // None of these finds anything to do; the clock alone is no news.
        core.timer_tick(START).unwrap();
        core.timer_pause(None, START).unwrap();
        core.timer_resume(START).unwrap();
        core.timer_abandon(START).unwrap();
        core.timer_skip_break(START).unwrap();
        core.timer_select_task(None, START).unwrap();
        assert!(heard.take().is_empty());
        assert_eq!(core.timer_state().now_ms, START);

        core.timer_set_current_task(Some(&f.task)).unwrap();
        core.timer_toggle(START).unwrap();
        core.timer_tick(START + 1).unwrap();
        core.timer_toggle(START + 2).unwrap();
        core.timer_toggle(START + 3).unwrap();
        assert_eq!(heard.take(), [[Area::Timer]; 4]);
        assert_eq!(core.revision(), revision);
        assert!(f.sessions().is_empty());

        // Stopping one session to start another.
        core.timer_start_focus(&f.other, START + 4).unwrap();
        assert_eq!(heard.take(), [[Area::Tasks, Area::Sessions, Area::Timer]]);
    }

    #[test]
    fn a_session_that_cannot_be_saved_has_not_ended() {
        let f = Fixture::new();
        f.core.timer_start(Some(&f.task), START).unwrap();
        let raw = f.place.raw();
        raw.execute_batch(
            "CREATE TRIGGER full BEFORE INSERT ON sessions WHEN NEW.kind = 'shortBreak'
             BEGIN SELECT RAISE(ABORT, 'full'); END;",
        )
        .unwrap();
        f.set(SettingKey::AutoStartBreaks, SettingValue::Bool(true));
        let before = f.core.timer_state();
        let heard = listen(&f.core);
        // Two sessions ended and the second fails: neither is kept.
        let now = START + FOCUS + 6 * MINUTE;
        assert!(matches!(
            f.core.timer_tick(now),
            Err(CoreError::Database { .. })
        ));
        assert_eq!(f.core.timer_state(), before);
        assert!(f.sessions().is_empty());
        assert!(heard.take().is_empty());

        // The next tick makes up for it.
        raw.execute_batch("DROP TRIGGER full").unwrap();
        let outcome = f.core.timer_tick(now + 1_000).unwrap();
        assert_eq!(outcome.events.len(), 3);
        assert_eq!(f.sessions().len(), 2);
    }

    #[test]
    fn a_tick_does_not_need_the_write_lock() {
        let f = Fixture::new();
        f.core.timer_start(Some(&f.task), START).unwrap();
        f.core
            .read(|c| Ok(c.busy_timeout(std::time::Duration::ZERO)?))
            .unwrap();
        let other = f.place.raw();
        other.execute_batch("BEGIN IMMEDIATE").unwrap();
        assert!(f.core.timer_tick(START + 1).is_ok());
        assert!(f.core.timer_pause(None, START + 2).is_ok());
        // Saving a session does.
        assert_eq!(f.core.timer_abandon(START + 3), Err(CoreError::Busy));
        other.execute_batch("ROLLBACK").unwrap();
        assert!(f.core.timer_abandon(START + 3).is_ok());
    }

    #[test]
    fn a_session_waits_only_briefly_for_the_write_lock() {
        let f = Fixture::new();
        f.core.timer_start(Some(&f.task), START).unwrap();
        let other = f.place.raw();
        other.execute_batch("BEGIN IMMEDIATE").unwrap();
        let begin = std::time::Instant::now();
        assert_eq!(f.core.timer_tick(START + FOCUS), Err(CoreError::Busy));
        // Far less than the five seconds other commands wait, with room for a slow machine.
        assert!(begin.elapsed() < std::time::Duration::from_secs(2));
        // Those still do, whether the session could be saved or not.
        let patience = || {
            f.core
                .read(|c| {
                    Ok(c.pragma_query_value(None, "busy_timeout", |row| row.get::<_, i64>(0))?)
                })
                .unwrap()
        };
        assert_eq!(patience(), 5_000);
        other.execute_batch("ROLLBACK").unwrap();
        f.core.timer_tick(START + FOCUS + 1).unwrap();
        assert_eq!(patience(), 5_000);
        assert_eq!(f.sessions().len(), 1);
    }

    #[test]
    fn a_phase_saved_late_is_the_only_one() {
        let f = Fixture::new();
        f.set(SettingKey::AutoStartBreaks, SettingValue::Bool(true));
        f.set(SettingKey::AutoStartFocus, SettingValue::Bool(true));
        f.core.timer_start(Some(&f.task), START).unwrap();
        // Not over yet, so there is nothing to save.
        assert!(
            f.core
                .timer_finish_phase(START + 1)
                .unwrap()
                .events
                .is_empty()
        );
        assert_ne!(f.core.timer_state().status, TimerStatus::Idle);
        let other = f.place.raw();
        other.execute_batch("BEGIN IMMEDIATE").unwrap();
        assert!(f.core.timer_tick(START + FOCUS).is_err());
        other.execute_batch("ROLLBACK").unwrap();

        let now = START + FOCUS + 91 * MINUTE;
        let outcome = f.core.timer_finish_phase(now).unwrap();
        assert!(matches!(
            outcome.events.as_slice(),
            [TimerEvent::SessionEnded {
                record: SessionRecord { ended_at_ms, active_ms: FOCUS, completed: true, .. },
                follow_up: Some(_),
            }] if *ended_at_ms == START + FOCUS
        ));
        assert_eq!(outcome.state.status, TimerStatus::Idle);
        assert_eq!(outcome.state.phase, SessionKind::ShortBreak);
        assert_eq!(outcome.state.completed_focus_count, 1);
        f.core.timer_tick(now + 91 * MINUTE).unwrap();
        assert!(
            f.core
                .timer_finish_phase(now + 91 * MINUTE)
                .unwrap()
                .events
                .is_empty()
        );
        assert_eq!(f.sessions().len(), 1);
    }

    #[test]
    fn a_discarded_session_is_gone_without_the_store() {
        let f = Fixture::new();
        f.core.timer_start(Some(&f.task), START).unwrap();
        let other = f.place.raw();
        other.execute_batch("BEGIN IMMEDIATE").unwrap();
        assert!(f.core.timer_tick(START + FOCUS).is_err());
        let heard = listen(&f.core);
        let outcome = f.core.timer_discard(START + FOCUS + 1);
        assert_eq!(
            outcome.events,
            [TimerEvent::RunningCancelled { paused: false }]
        );
        assert_eq!(outcome.state, f.core.timer_state());
        assert_eq!(outcome.state.status, TimerStatus::Idle);
        assert_eq!(outcome.state.phase, SessionKind::Focus);
        assert_eq!(outcome.state.completed_focus_count, 0);
        assert_eq!(heard.take(), [[Area::Timer]]);
        other.execute_batch("ROLLBACK").unwrap();

        // Nothing of it turns up later, and the next one is a session like any other.
        assert!(
            f.core
                .timer_tick(START + FOCUS + 2)
                .unwrap()
                .events
                .is_empty()
        );
        assert!(f.sessions().is_empty());
        f.core.timer_start(None, START + 2 * FOCUS).unwrap();
        f.core.timer_tick(START + 3 * FOCUS).unwrap();
        assert_eq!(f.sessions().len(), 1);
        // Idle, there is nothing to discard.
        assert!(f.core.timer_discard(START + 4 * FOCUS).events.is_empty());
    }

    #[test]
    fn unknown_tasks_are_refused_and_leave_the_timer_alone() {
        let f = Fixture::new();
        f.core.delete_task(&f.other, 3).unwrap();
        f.core.timer_start(Some(&f.task), START).unwrap();
        let before = f.core.timer_state();
        for (id, error) in [
            (MISSING, CoreError::NotFound),
            (&f.other, CoreError::NotFound),
            (
                "a",
                CoreError::Invalid {
                    reason: "the ID is not a UUID".to_owned(),
                },
            ),
        ] {
            let now = START + 1;
            let error = Err(error);
            assert_eq!(f.core.timer_start(Some(id), now), error);
            assert_eq!(f.core.timer_select_task(Some(id), now), error);
            assert_eq!(f.core.timer_set_current_task(Some(id)), error);
            assert_eq!(f.core.timer_start_focus(id, now), error);
        }
        assert_eq!(f.core.timer_state(), before);
        assert!(f.sessions().is_empty());
    }

    #[test]
    fn only_the_task_of_a_focus_session_in_progress_is_locked() {
        let f = Fixture::new();
        let locked = |id: &str| f.core.timer_is_task_locked(id);
        f.core.timer_select_task(Some(&f.task), START).unwrap();
        assert!(!locked(&f.task));
        f.core.timer_start(None, START).unwrap();
        assert!(locked(&f.task) && locked(&f.task.to_lowercase()));
        assert!(!locked(&f.other) && !locked("x"));
        f.core.timer_pause(None, START + 1).unwrap();
        assert!(locked(&f.task));
        f.core.timer_resume(START + 1).unwrap();
        f.core.timer_tick(START + 1 + FOCUS).unwrap();
        f.core.timer_start(None, START + 1 + FOCUS).unwrap();
        assert!(!locked(&f.task), "a break");
    }

    #[test]
    fn deleting_the_running_task_is_refused() {
        let f = Fixture::new();
        insert_session(&f.core, "s1", Some(&f.task), "focus", true);
        f.core.timer_start(Some(&f.task), START).unwrap();
        let before = (f.core.timer_state(), f.sessions(), f.core.revision());
        let heard = listen(&f.core);
        for paused in [false, true] {
            if paused {
                f.core.timer_pause(None, START).unwrap();
                heard.take();
            }
            assert_eq!(
                f.core.delete_task(&f.task, START),
                Err(CoreError::TaskInUse)
            );
            assert_eq!(
                f.core.delete_topic(&f.topic, START),
                Err(CoreError::TaskInUse)
            );
            assert!(heard.take().is_empty());
        }
        f.core.timer_resume(START).unwrap();
        assert_eq!(
            (f.core.timer_state(), f.sessions(), f.core.revision()),
            before
        );
        // Another task, or a topic without it, is free to go.
        f.core.delete_task(&f.other, START).unwrap();
        let home = f.core.add_topic("Home", "#43AA8B", 1).unwrap().id;
        add_task(&f.core, &home, "Cook", None, 1);
        f.core.delete_topic(&home, START).unwrap();
        assert!(f.core.timer_is_task_locked(&f.task));
        // So is the task itself once the session is stopped.
        f.core.timer_abandon(START + 1).unwrap();
        f.core.delete_task(&f.task, START + 1).unwrap();
        assert_eq!(f.core.timer_state().current_task_id, None);
        assert_resolved(&f.core);
    }

    #[test]
    fn deleting_the_selected_idle_task_deselects_it() {
        let f = Fixture::new();
        f.core.timer_select_task(Some(&f.task), START).unwrap();
        let heard = listen(&f.core);
        f.core.delete_task(&f.other, START).unwrap();
        assert_eq!(f.core.timer_state().current_task_id, Some(f.task.clone()));
        f.core.delete_task(&f.task, START).unwrap();
        assert_eq!(f.core.timer_state().current_task_id, None);
        assert_eq!(
            heard.take(),
            [vec![Area::Tasks], vec![Area::Tasks, Area::Timer]]
        );
    }

    #[test]
    fn a_delete_that_fails_leaves_the_task_selected() {
        let f = Fixture::new();
        f.core.timer_select_task(Some(&f.task), START).unwrap();
        let raw = f.place.raw();
        // The timer has let go of the task by the time its row is written.
        raw.execute_batch(
            "CREATE TRIGGER full BEFORE UPDATE ON tasks BEGIN SELECT RAISE(ABORT, 'full'); END;",
        )
        .unwrap();
        let before = (f.core.timer_state(), f.core.revision());
        let heard = listen(&f.core);
        for result in [
            f.core.delete_task(&f.task, START),
            f.core.delete_topic(&f.topic, START),
        ] {
            assert!(matches!(result, Err(CoreError::Database { .. })));
        }
        assert_eq!((f.core.timer_state(), f.core.revision()), before);
        assert_eq!(before.0.current_task_id, Some(f.task.clone()));
        assert!(heard.take().is_empty());

        raw.execute_batch("DROP TRIGGER full").unwrap();
        f.core.delete_task(&f.task, START).unwrap();
        assert_eq!(f.core.timer_state().current_task_id, None);
    }

    #[test]
    fn deleting_the_topic_of_the_selected_task_deselects_it_and_a_break_goes_on() {
        let f = Fixture::new();
        f.core.timer_start(Some(&f.task), START).unwrap();
        f.core.timer_tick(START + FOCUS).unwrap();
        let on_break = f.core.timer_start(None, START + FOCUS).unwrap().state;
        f.core.delete_topic(&f.topic, START + FOCUS).unwrap();
        assert_eq!(
            f.core.timer_state(),
            TimerState {
                current_task_id: None,
                ..on_break
            }
        );
        assert_resolved(&f.core);
    }

    /// `runningTaskKeepsRunning` in TopicMergerTests.swift.
    #[test]
    fn running_task_keeps_running() {
        let f = Fixture::new();
        let target = f.core.add_topic("Home", "#43AA8B", 1).unwrap().id;
        f.core.timer_start_focus(&f.task, START).unwrap();
        let before = f.core.timer_state();
        assert!(matches!(before.status, TimerStatus::Running { .. }));

        f.core.merge_topic(&f.topic, &target, START).unwrap();

        assert_eq!(f.core.timer_state(), before);
        assert_eq!(before.current_task_id, Some(f.task.clone()));
        let task = f.core.task(&f.task, START).unwrap().unwrap();
        assert_eq!(task.topic_id, target);
        // Its session goes to the task all the same.
        f.core.timer_tick(START + FOCUS).unwrap();
        assert_eq!(f.actual(&f.task), 1);
    }

    #[test]
    fn the_cycle_follows_the_days_of_the_locale() {
        let place = Place::new();
        let mut config = place.config();
        // No IANA name, so days are those of the offset, for the timer as for the stats.
        config.time_zone = "GMT+0530".to_owned();
        config.utc_offset_seconds = 5 * 3600 + 1800;
        let midnight = 1_800_037_800_000; // 2027-01-16T00:00+05:30
        config.now_ms = midnight - 2 * FOCUS;
        let core = Core::open(config).unwrap();
        assert_eq!(core.locale().start_of_day(midnight), midnight);
        core.set_setting(SettingKey::AutoStartBreaks, SettingValue::Bool(false), 1)
            .unwrap();
        core.timer_start(None, midnight - 2 * FOCUS).unwrap();
        let count = |now| core.timer_tick(now).unwrap().state.completed_focus_count;
        assert_eq!(count(midnight - 1), 1);
        assert_eq!(count(midnight), 0);

        core.timer_skip_break(midnight).unwrap();
        core.timer_start(None, midnight).unwrap();
        assert_eq!(count(midnight + FOCUS), 1);
        // Further west it is still the evening before. The cycle goes on until midnight there.
        let heard = listen(&core);
        core.set_locale("UTC", 0, 1);
        assert!(heard.take().is_empty());
        let utc_midnight = midnight + 330 * MINUTE;
        assert_eq!(core.locale().start_of_day(utc_midnight), utc_midnight);
        assert_eq!(count(utc_midnight - 1), 1);
        assert_eq!(count(utc_midnight), 0);
    }

    #[test]
    fn a_listener_may_use_the_timer() {
        struct Nosy {
            core: Weak<Core>,
            seen: Arc<Mutex<Vec<Option<i64>>>>,
        }
        impl ChangeListener for Nosy {
            fn changed(&self, areas: Vec<Area>) {
                let core = self.core.upgrade().unwrap();
                let end = match core.timer_state().status {
                    TimerStatus::Running { ends_at_ms } => Some(ends_at_ms),
                    _ => None,
                };
                self.seen.lock().unwrap().push(end);
                if areas.contains(&Area::Sessions) {
                    core.timer_start(None, START + FOCUS).unwrap();
                }
            }
        }
        let place = Place::new();
        let core = Arc::new(place.open_utc());
        core.set_setting(SettingKey::AutoStartBreaks, SettingValue::Bool(false), 1)
            .unwrap();
        let seen = Arc::new(Mutex::new(Vec::new()));
        core.set_listener(Some(Box::new(Nosy {
            core: Arc::downgrade(&core),
            seen: seen.clone(),
        })));
        core.timer_start(None, START).unwrap();
        core.timer_tick(START + FOCUS).unwrap();
        assert_eq!(
            *seen.lock().unwrap(),
            [Some(START + FOCUS), None, Some(START + FOCUS + 5 * MINUTE)]
        );
    }

    #[test]
    fn threads_can_mix_timer_store_and_locale_commands() {
        let f = Fixture::new();
        let core = &f.core;
        std::thread::scope(|scope| {
            scope.spawn(|| {
                for n in 0..100 {
                    core.timer_start_focus(&f.task, START + n).unwrap();
                }
            });
            scope.spawn(|| {
                for n in 0..100 {
                    core.set_locale(if n % 2 == 0 { "UTC" } else { "Asia/Beirut" }, 0, 1);
                }
            });
            scope.spawn(|| {
                for n in 0..100 {
                    let id = add_task(core, &f.topic, "T", None, n).id;
                    core.delete_task(&id, n).unwrap();
                    core.timer_state();
                }
            });
        });
        // Every start but the first stopped the one before.
        assert_eq!(f.sessions().len(), 99);
        assert!(core.timer_is_task_locked(&f.task));
    }

    /// A session about to end, which one thread ticks to its end while another abandons it.
    #[test]
    fn a_tick_and_an_abandon_at_once_save_each_phase_once() {
        let end = START + FOCUS;
        let started = |auto_start_breaks| {
            let f = Fixture::new();
            f.set(
                SettingKey::AutoStartBreaks,
                SettingValue::Bool(auto_start_breaks),
            );
            f.core.timer_start(None, START).unwrap();
            f
        };
        let result = |f: &Fixture| (f.core.timer_state(), f.sessions());
        for auto_start_breaks in [false, true] {
            // What the two orders give, one after the other.
            let f = started(auto_start_breaks);
            f.core.timer_tick(end).unwrap();
            f.core.timer_abandon(end).unwrap();
            let tick_first = result(&f);
            // A break that started by itself is a phase of its own, which the abandon stopped.
            assert_eq!(tick_first.1.len(), if auto_start_breaks { 2 } else { 1 });
            assert_eq!(tick_first.0.completed_focus_count, 1);
            let f = started(auto_start_breaks);
            f.core.timer_abandon(end).unwrap();
            f.core.timer_tick(end).unwrap();
            let abandon_first = result(&f);
            assert_eq!(abandon_first.1.len(), 1);
            assert_eq!(abandon_first.0.completed_focus_count, 0);

            for round in 0..50 {
                let f = started(auto_start_breaks);
                let barrier = std::sync::Barrier::new(2);
                let run = |command: &(dyn Fn() -> Result<TimerOutcome, CoreError> + Sync)| {
                    barrier.wait();
                    command().unwrap().events
                };
                let events = std::thread::scope(|scope| {
                    let tick = scope.spawn(|| run(&|| f.core.timer_tick(end)));
                    let abandon = scope.spawn(|| run(&|| f.core.timer_abandon(end)));
                    [tick.join().unwrap(), abandon.join().unwrap()].concat()
                });
                let count = |is: fn(&TimerEvent) -> bool| events.iter().filter(|e| is(e)).count();
                let phases_started =
                    1 + count(|event| matches!(event, TimerEvent::RunningScheduled { .. }));
                let ended = count(|event| matches!(event, TimerEvent::SessionEnded { .. }));
                let result = result(&f);
                assert_eq!(result.1.len(), phases_started, "round {round}");
                assert_eq!(ended, phases_started, "round {round}");
                assert!(
                    result == tick_first || result == abandon_first,
                    "round {round}: {result:?}"
                );
            }
        }
    }

    #[test]
    fn a_completed_focus_session_has_a_follow_up() {
        let f = Fixture::new();
        f.core
            .set_goal(crate::core::GoalKind::Sessions, 1, START)
            .unwrap();
        let follow_up = |outcome: TimerOutcome| match outcome.events.as_slice() {
            [TimerEvent::SessionEnded { follow_up, .. }] => follow_up.clone(),
            other => panic!("{other:?}"),
        };
        f.core.timer_start(Some(&f.task), START).unwrap();
        assert_eq!(
            follow_up(f.core.timer_tick(START + FOCUS).unwrap()),
            Some(FollowUp {
                goal_reached_streak: Some(1),
                celebrations: vec![
                    CelebrationEvent::GoalReached { streak: 1 },
                    CelebrationEvent::IconUnlocked {
                        icon_id: "timer".to_owned()
                    },
                ],
                unlocked_ids: vec!["timer".to_owned()],
            })
        );
        assert_eq!(
            f.core.reward_state().unwrap().unlocked_ids,
            ["note", "timer"]
        );
        // A break has none.
        f.core.timer_start(None, START + FOCUS).unwrap();
        let outcome = f.core.timer_tick(START + FOCUS + 5 * MINUTE).unwrap();
        assert_eq!(follow_up(outcome), None);
    }
}
