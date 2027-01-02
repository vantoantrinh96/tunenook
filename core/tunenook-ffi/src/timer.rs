//! The types of the focus timer across the bridge. The timer itself is the one of the open store.

use tunenook_core::timer;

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
