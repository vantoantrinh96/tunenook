//! The focus timer across the bridge: mirrors of the core's types and an object that holds one
//! timer.

use std::fmt;
use std::sync::{Mutex, MutexGuard, PoisonError};

use tunenook_core::{error, timer};

#[derive(Debug, uniffi::Error)]
pub enum CoreError {
    /// `id` is not in the IANA time zone database.
    UnknownTimeZone { id: String },
}

#[derive(Clone, Copy, uniffi::Record)]
pub struct TimerSettings {
    pub focus_minutes: i32,
    pub short_break_minutes: i32,
    pub long_break_minutes: i32,
    /// Focus sessions per long break; less than one counts as one.
    pub long_break_interval: i32,
    pub auto_start_breaks: bool,
    pub auto_start_focus: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, uniffi::Enum)]
pub enum SessionKind {
    Focus,
    ShortBreak,
    LongBreak,
}

#[derive(Clone, Copy, Debug, PartialEq, uniffi::Enum)]
pub enum TimerStatus {
    Idle,
    Running { ends_at_ms: i64 },
    Paused { remaining_ms: i64 },
}

/// A finished or abandoned phase.
#[derive(Debug, PartialEq, uniffi::Record)]
pub struct SessionRecord {
    pub kind: SessionKind,
    pub started_at_ms: i64,
    pub ended_at_ms: i64,
    /// Running time, excluding pauses.
    pub active_ms: i64,
    pub completed: bool,
    /// Set only for focus.
    pub task_id: Option<String>,
}

#[derive(Debug, PartialEq, uniffi::Enum)]
pub enum TimerEvent {
    /// A phase started or resumed running.
    RunningScheduled { kind: SessionKind, ends_at_ms: i64 },
    /// A running phase stopped before its end date, by a pause or for good.
    RunningCancelled { paused: bool },
    /// A phase ended, completed or not.
    SessionEnded { record: SessionRecord },
}

#[derive(Debug, PartialEq, uniffi::Record)]
pub struct TimerState {
    pub phase: SessionKind,
    pub status: TimerStatus,
    /// Focus sessions completed today; drives the long-break cycle, which starts over each day.
    pub completed_focus_count: u32,
    pub current_task_id: Option<String>,
    /// The time of the last call that read the clock.
    pub now_ms: i64,
}

impl fmt::Display for CoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnknownTimeZone { id } => write!(f, "unknown time zone: {id}"),
        }
    }
}

impl std::error::Error for CoreError {}

impl From<error::CoreError> for CoreError {
    fn from(error: error::CoreError) -> Self {
        match error {
            error::CoreError::UnknownTimeZone { id } => Self::UnknownTimeZone { id },
        }
    }
}

impl From<TimerSettings> for timer::TimerSettings {
    fn from(settings: TimerSettings) -> Self {
        Self {
            focus_minutes: settings.focus_minutes,
            short_break_minutes: settings.short_break_minutes,
            long_break_minutes: settings.long_break_minutes,
            long_break_interval: settings.long_break_interval,
            auto_start_breaks: settings.auto_start_breaks,
            auto_start_focus: settings.auto_start_focus,
        }
    }
}

impl From<timer::SessionKind> for SessionKind {
    fn from(kind: timer::SessionKind) -> Self {
        match kind {
            timer::SessionKind::Focus => Self::Focus,
            timer::SessionKind::ShortBreak => Self::ShortBreak,
            timer::SessionKind::LongBreak => Self::LongBreak,
        }
    }
}

impl From<timer::TimerStatus> for TimerStatus {
    fn from(status: timer::TimerStatus) -> Self {
        match status {
            timer::TimerStatus::Idle => Self::Idle,
            timer::TimerStatus::Running { ends_at_ms } => Self::Running { ends_at_ms },
            timer::TimerStatus::Paused { remaining_ms } => Self::Paused { remaining_ms },
        }
    }
}

impl From<timer::SessionRecord> for SessionRecord {
    fn from(record: timer::SessionRecord) -> Self {
        Self {
            kind: record.kind.into(),
            started_at_ms: record.started_at_ms,
            ended_at_ms: record.ended_at_ms,
            active_ms: record.active_ms,
            completed: record.completed,
            task_id: record.task_id,
        }
    }
}

impl From<timer::TimerEvent> for TimerEvent {
    fn from(event: timer::TimerEvent) -> Self {
        match event {
            timer::TimerEvent::RunningScheduled { kind, ends_at_ms } => Self::RunningScheduled {
                kind: kind.into(),
                ends_at_ms,
            },
            timer::TimerEvent::RunningCancelled { paused } => Self::RunningCancelled { paused },
            timer::TimerEvent::SessionEnded { record } => Self::SessionEnded {
                record: record.into(),
            },
        }
    }
}

impl From<timer::TimerState> for TimerState {
    fn from(state: timer::TimerState) -> Self {
        Self {
            phase: state.phase.into(),
            status: state.status.into(),
            completed_focus_count: state.completed_focus_count,
            current_task_id: state.current_task_id,
            now_ms: state.now_ms,
        }
    }
}

/// One focus timer. Every method returns what happened, in order; `state` has the result.
#[derive(uniffi::Object)]
pub struct TimerCore {
    timer: Mutex<timer::Timer>,
}

impl TimerCore {
    fn lock(&self) -> MutexGuard<'_, timer::Timer> {
        self.timer.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

#[uniffi::export]
impl TimerCore {
    /// An idle timer whose days are those of `time_zone`, an IANA name.
    #[uniffi::constructor]
    pub fn new(time_zone: String, now_ms: i64) -> Result<Self, CoreError> {
        let timer = timer::Timer::new(&time_zone, now_ms)?;
        Ok(Self {
            timer: Mutex::new(timer),
        })
    }

    pub fn state(&self) -> TimerState {
        self.lock().state().into()
    }

    /// Replaces the task without touching a session in progress.
    pub fn set_current_task(&self, task_id: Option<String>) {
        self.lock().set_current_task(task_id);
    }

    /// Starts the current phase if the timer is idle. Passing a task switches the active task,
    /// idle or not.
    pub fn start(
        &self,
        task_id: Option<String>,
        settings: TimerSettings,
        now_ms: i64,
    ) -> Vec<TimerEvent> {
        events(self.lock().start(task_id, &settings.into(), now_ms))
    }

    /// Picks the task to focus on, stopping a focus session in progress for another task.
    pub fn select_task(&self, task_id: Option<String>, now_ms: i64) -> Vec<TimerEvent> {
        events(self.lock().select_task(task_id, now_ms))
    }

    /// Starts a focus session on `task_id`, abandoning any phase in progress.
    pub fn start_focus(
        &self,
        task_id: String,
        settings: TimerSettings,
        now_ms: i64,
    ) -> Vec<TimerEvent> {
        events(self.lock().start_focus(task_id, &settings.into(), now_ms))
    }

    /// Pauses the running phase, as of `as_of_ms` if that is earlier than now.
    pub fn pause(&self, as_of_ms: Option<i64>, now_ms: i64) -> Vec<TimerEvent> {
        events(self.lock().pause(as_of_ms, now_ms))
    }

    pub fn resume(&self, now_ms: i64) -> Vec<TimerEvent> {
        events(self.lock().resume(now_ms))
    }

    /// Starts, pauses or resumes, whichever comes next.
    pub fn toggle(&self, settings: TimerSettings, now_ms: i64) -> Vec<TimerEvent> {
        events(self.lock().toggle(&settings.into(), now_ms))
    }

    /// Stops the current phase without counting it. A stopped break returns to focus.
    pub fn abandon(&self, now_ms: i64) -> Vec<TimerEvent> {
        events(self.lock().abandon(now_ms))
    }

    /// Ends a break early and moves on to focus.
    pub fn skip_break(&self, settings: TimerSettings, now_ms: i64) -> Vec<TimerEvent> {
        events(self.lock().skip_break(&settings.into(), now_ms))
    }

    /// Moves the clock on, completing every phase that has ended since.
    pub fn tick(&self, settings: TimerSettings, now_ms: i64) -> Vec<TimerEvent> {
        events(self.lock().tick(&settings.into(), now_ms))
    }
}

fn events(events: Vec<timer::TimerEvent>) -> Vec<TimerEvent> {
    events.into_iter().map(Into::into).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const START_MS: i64 = 1_800_000_000_000;
    const SETTINGS: TimerSettings = TimerSettings {
        focus_minutes: 25,
        short_break_minutes: 5,
        long_break_minutes: 15,
        long_break_interval: 4,
        auto_start_breaks: false,
        auto_start_focus: false,
    };

    #[test]
    fn unknown_time_zone_is_an_error() {
        let error = TimerCore::new("GMT+0325".into(), START_MS).err().unwrap();
        assert_eq!(error.to_string(), "unknown time zone: GMT+0325");
    }

    #[test]
    fn a_focus_session_crosses_the_bridge() {
        let core = TimerCore::new("UTC".into(), START_MS).unwrap();
        let ends_at_ms = START_MS + 1_500_000;
        assert_eq!(
            core.start(Some("a".into()), SETTINGS, START_MS),
            [TimerEvent::RunningScheduled {
                kind: SessionKind::Focus,
                ends_at_ms
            }]
        );
        assert_eq!(
            core.tick(SETTINGS, ends_at_ms),
            [TimerEvent::SessionEnded {
                record: SessionRecord {
                    kind: SessionKind::Focus,
                    started_at_ms: START_MS,
                    ended_at_ms: ends_at_ms,
                    active_ms: 1_500_000,
                    completed: true,
                    task_id: Some("a".into()),
                }
            }]
        );
        assert_eq!(
            core.state(),
            TimerState {
                phase: SessionKind::ShortBreak,
                status: TimerStatus::Idle,
                completed_focus_count: 1,
                current_task_id: Some("a".into()),
                now_ms: ends_at_ms,
            }
        );
    }

    #[test]
    fn a_poisoned_lock_is_recovered() {
        let core = TimerCore::new("UTC".into(), START_MS).unwrap();
        std::thread::scope(|scope| {
            let holder = scope.spawn(|| {
                let _guard = core.timer.lock().unwrap();
                panic!("poison the lock");
            });
            assert!(holder.join().is_err());
        });
        assert!(core.timer.is_poisoned());
        assert_eq!(core.start(None, SETTINGS, START_MS).len(), 1);
    }
}
