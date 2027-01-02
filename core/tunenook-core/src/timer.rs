//! The focus timer's state machine.
//!
//! Remaining time is always derived from an end date, so the timer stays correct across sleep,
//! throttling or a closed menu. The caller passes the time and the settings into each call, and
//! acts on the events it returns, in order.

use jiff::Timestamp;
use jiff::civil::Date;
use jiff::tz::{TimeZone, TimeZoneDatabase};

use crate::error::CoreError;

const MINUTE_MS: i64 = 60_000;

/// The most phases one `tick` completes. After a longer absence the next ticks carry on from
/// there, so a clock that jumps by years cannot block the caller or fill the memory.
const MAX_PHASES_PER_TICK: usize = 10_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TimerSettings {
    pub focus_minutes: i32,
    pub short_break_minutes: i32,
    pub long_break_minutes: i32,
    /// Focus sessions per long break; less than one counts as one.
    pub long_break_interval: i32,
    pub auto_start_breaks: bool,
    pub auto_start_focus: bool,
}

impl TimerSettings {
    fn auto_starts(&self, kind: SessionKind) -> bool {
        if kind.is_break() {
            self.auto_start_breaks
        } else {
            self.auto_start_focus
        }
    }
}

/// How long a phase lasts: at least a minute.
pub fn duration_ms(s: &TimerSettings, kind: SessionKind) -> i64 {
    let minutes = match kind {
        SessionKind::Focus => s.focus_minutes,
        SessionKind::ShortBreak => s.short_break_minutes,
        SessionKind::LongBreak => s.long_break_minutes,
    };
    i64::from(minutes.max(1)).saturating_mul(MINUTE_MS)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SessionKind {
    Focus,
    ShortBreak,
    LongBreak,
}

impl SessionKind {
    fn is_break(self) -> bool {
        self != SessionKind::Focus
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TimerStatus {
    Idle,
    Running { ends_at_ms: i64 },
    Paused { remaining_ms: i64 },
}

/// A finished or abandoned phase.
#[derive(Clone, Debug, PartialEq, Eq)]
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

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TimerEvent {
    /// A phase started or resumed running.
    RunningScheduled { kind: SessionKind, ends_at_ms: i64 },
    /// A running phase stopped before its end date, by a pause or for good.
    RunningCancelled { paused: bool },
    /// A phase ended, completed or not.
    SessionEnded { record: SessionRecord },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TimerState {
    pub phase: SessionKind,
    pub status: TimerStatus,
    /// Focus sessions completed today; drives the long-break cycle, which starts over each day.
    pub completed_focus_count: u32,
    pub current_task_id: Option<String>,
    /// The time of the last call that read the clock.
    pub now_ms: i64,
}

#[derive(Clone, Debug)]
pub struct Timer {
    time_zone: TimeZone,
    phase: SessionKind,
    status: TimerStatus,
    completed_focus_count: u32,
    current_task_id: Option<String>,
    now_ms: i64,
    /// The local day `completed_focus_count` belongs to.
    counted_day: Date,
    phase_started_at_ms: Option<i64>,
    run_started_at_ms: Option<i64>,
    /// Running time of the current phase before the current run.
    accumulated_ms: i64,
}

impl Timer {
    /// An idle timer whose days are those of `time_zone`, an IANA name.
    pub fn new(time_zone: &str, now_ms: i64) -> Result<Timer, CoreError> {
        let time_zone =
            TimeZoneDatabase::bundled()
                .get(time_zone)
                .map_err(|_| CoreError::UnknownTimeZone {
                    id: time_zone.to_owned(),
                })?;
        Ok(Timer::in_zone(time_zone, now_ms))
    }

    /// An idle timer whose days are those of `time_zone`.
    pub(crate) fn in_zone(time_zone: TimeZone, now_ms: i64) -> Timer {
        let counted_day = local_day(&time_zone, now_ms);
        Timer {
            time_zone,
            phase: SessionKind::Focus,
            status: TimerStatus::Idle,
            completed_focus_count: 0,
            current_task_id: None,
            now_ms,
            counted_day,
            phase_started_at_ms: None,
            run_started_at_ms: None,
            accumulated_ms: 0,
        }
    }

    /// Counts days in another zone from now on. The cycle in progress goes on, and starts over at
    /// the next midnight there.
    pub(crate) fn set_time_zone(&mut self, time_zone: TimeZone) {
        self.start_new_cycle_if_new_day(self.now_ms);
        self.counted_day = local_day(&time_zone, self.now_ms);
        self.time_zone = time_zone;
    }

    pub fn state(&self) -> TimerState {
        TimerState {
            phase: self.phase,
            status: self.status,
            completed_focus_count: self.completed_focus_count,
            current_task_id: self.current_task_id.clone(),
            now_ms: self.now_ms,
        }
    }

    /// Replaces the task without touching a session in progress.
    pub fn set_current_task(&mut self, task_id: Option<String>) {
        self.current_task_id = task_id;
    }

    /// Starts the current phase if the timer is idle. Passing a task switches the active task,
    /// idle or not.
    pub fn start(
        &mut self,
        task_id: Option<String>,
        s: &TimerSettings,
        now_ms: i64,
    ) -> Vec<TimerEvent> {
        let mut events = Vec::new();
        if task_id.is_some() {
            self.current_task_id = task_id;
        }
        self.start_phase(s, now_ms, &mut events);
        events
    }

    /// Picks the task to focus on. If a focus session for another task is in progress, it is
    /// stopped without counting and the timer resets.
    pub fn select_task(&mut self, task_id: Option<String>, now_ms: i64) -> Vec<TimerEvent> {
        let mut events = Vec::new();
        if task_id == self.current_task_id {
            return events;
        }
        if self.is_task_locked() {
            self.stop(now_ms, &mut events);
        }
        self.current_task_id = task_id;
        events
    }

    /// Starts a focus session on `task_id`, abandoning any phase in progress.
    pub fn start_focus(
        &mut self,
        task_id: String,
        s: &TimerSettings,
        now_ms: i64,
    ) -> Vec<TimerEvent> {
        let mut events = Vec::new();
        self.stop(now_ms, &mut events);
        self.phase = SessionKind::Focus;
        self.current_task_id = Some(task_id);
        self.start_phase(s, now_ms, &mut events);
        events
    }

    /// Pauses the running phase. `as_of_ms` backdates the pause, e.g. to when the user went idle,
    /// so time away isn't counted. It never goes back past the start of the current run.
    pub fn pause(&mut self, as_of_ms: Option<i64>, now_ms: i64) -> Vec<TimerEvent> {
        let TimerStatus::Running { ends_at_ms } = self.status else {
            return Vec::new();
        };
        self.now_ms = now_ms;
        let run_started_at_ms = self.run_started_at_ms.unwrap_or(now_ms);
        let paused_at_ms = as_of_ms
            .unwrap_or(now_ms)
            .max(run_started_at_ms)
            .min(now_ms);
        self.status = TimerStatus::Paused {
            remaining_ms: ends_at_ms.saturating_sub(paused_at_ms).max(0),
        };
        self.accumulate_run(paused_at_ms);
        vec![TimerEvent::RunningCancelled { paused: true }]
    }

    pub fn resume(&mut self, now_ms: i64) -> Vec<TimerEvent> {
        let mut events = Vec::new();
        if let TimerStatus::Paused { remaining_ms } = self.status {
            self.now_ms = now_ms;
            self.run(now_ms, remaining_ms, &mut events);
        }
        events
    }

    /// Starts, pauses or resumes, whichever comes next.
    pub fn toggle(&mut self, s: &TimerSettings, now_ms: i64) -> Vec<TimerEvent> {
        match self.status {
            TimerStatus::Idle => self.start(None, s, now_ms),
            TimerStatus::Running { .. } => self.pause(None, now_ms),
            TimerStatus::Paused { .. } => self.resume(now_ms),
        }
    }

    /// Stops the current phase without counting it. A stopped break returns to focus.
    pub fn abandon(&mut self, now_ms: i64) -> Vec<TimerEvent> {
        let mut events = Vec::new();
        self.stop(now_ms, &mut events);
        events
    }

    /// Ends a break early and moves on to focus.
    pub fn skip_break(&mut self, s: &TimerSettings, now_ms: i64) -> Vec<TimerEvent> {
        let mut events = Vec::new();
        if !self.phase.is_break() {
            return events;
        }
        self.stop(now_ms, &mut events);
        self.phase = SessionKind::Focus;
        if s.auto_starts(SessionKind::Focus) {
            self.start_phase(s, now_ms, &mut events);
        }
        events
    }

    /// Moves the clock on, completing every phase that has ended since. To be called about once
    /// a second.
    pub fn tick(&mut self, s: &TimerSettings, now_ms: i64) -> Vec<TimerEvent> {
        let mut events = Vec::new();
        self.now_ms = now_ms;
        self.start_new_cycle_if_new_day(now_ms);
        // A next phase that starts by itself may have ended too while the computer slept.
        for _ in 0..MAX_PHASES_PER_TICK {
            match self.status {
                TimerStatus::Running { ends_at_ms } if now_ms >= ends_at_ms => {
                    self.complete(ends_at_ms, s, &mut events);
                }
                _ => break,
            }
        }
        events
    }

    /// Completes the phase that has ended and stops there, whatever starts by itself. For a phase whose
    /// end was noticed but could not be saved until now: nobody saw a next one run meanwhile.
    pub fn finish_phase(&mut self, s: &TimerSettings, now_ms: i64) -> Vec<TimerEvent> {
        let s = TimerSettings {
            auto_start_breaks: false,
            auto_start_focus: false,
            ..*s
        };
        self.tick(&s, now_ms)
    }

    /// A focus session in progress belongs to its task: switching tasks means starting over.
    pub(crate) fn is_task_locked(&self) -> bool {
        self.phase == SessionKind::Focus
            && self.status != TimerStatus::Idle
            && self.current_task_id.is_some()
    }

    fn start_phase(&mut self, s: &TimerSettings, now_ms: i64, events: &mut Vec<TimerEvent>) {
        if self.status != TimerStatus::Idle {
            return;
        }
        self.now_ms = now_ms;
        self.phase_started_at_ms = Some(now_ms);
        self.run(now_ms, duration_ms(s, self.phase), events);
    }

    fn stop(&mut self, now_ms: i64, events: &mut Vec<TimerEvent>) {
        if self.status == TimerStatus::Idle {
            return;
        }
        self.now_ms = now_ms;
        if matches!(self.status, TimerStatus::Running { .. }) {
            self.accumulate_run(now_ms);
            events.push(TimerEvent::RunningCancelled { paused: false });
        }
        self.end_session(false, now_ms, events);
        self.status = TimerStatus::Idle;
        self.phase = SessionKind::Focus;
    }

    fn run(&mut self, from_ms: i64, duration_ms: i64, events: &mut Vec<TimerEvent>) {
        let ends_at_ms = from_ms.saturating_add(duration_ms);
        self.run_started_at_ms = Some(from_ms);
        self.status = TimerStatus::Running { ends_at_ms };
        events.push(TimerEvent::RunningScheduled {
            kind: self.phase,
            ends_at_ms,
        });
    }

    fn accumulate_run(&mut self, until_ms: i64) {
        if let Some(run_started_at_ms) = self.run_started_at_ms.take() {
            let run_ms = until_ms.saturating_sub(run_started_at_ms).max(0);
            self.accumulated_ms = self.accumulated_ms.saturating_add(run_ms);
        }
    }

    fn complete(&mut self, end_ms: i64, s: &TimerSettings, events: &mut Vec<TimerEvent>) {
        self.accumulate_run(end_ms);
        self.end_session(true, end_ms, events);
        let next = if self.phase == SessionKind::Focus {
            self.start_new_cycle_if_new_day(end_ms);
            self.completed_focus_count = self.completed_focus_count.saturating_add(1);
            let interval = s.long_break_interval.max(1).unsigned_abs();
            if self.completed_focus_count.is_multiple_of(interval) {
                SessionKind::LongBreak
            } else {
                SessionKind::ShortBreak
            }
        } else {
            SessionKind::Focus
        };
        self.phase = next;
        self.status = TimerStatus::Idle;
        if s.auto_starts(next) {
            // The next phase starts when the previous one ended, so time spent asleep still counts.
            self.phase_started_at_ms = Some(end_ms);
            self.run(end_ms, duration_ms(s, next), events);
        }
    }

    /// Resets the long-break cycle once `at_ms` falls on a later day than the count.
    fn start_new_cycle_if_new_day(&mut self, at_ms: i64) {
        let day = local_day(&self.time_zone, at_ms);
        if day > self.counted_day {
            self.counted_day = day;
            self.completed_focus_count = 0;
        }
    }

    fn end_session(&mut self, completed: bool, ended_at_ms: i64, events: &mut Vec<TimerEvent>) {
        let task_id = match self.phase {
            SessionKind::Focus => self.current_task_id.clone(),
            SessionKind::ShortBreak | SessionKind::LongBreak => None,
        };
        let record = SessionRecord {
            kind: self.phase,
            started_at_ms: self.phase_started_at_ms.take().unwrap_or(ended_at_ms),
            ended_at_ms,
            active_ms: self.accumulated_ms,
            completed,
            task_id,
        };
        self.run_started_at_ms = None;
        self.accumulated_ms = 0;
        events.push(TimerEvent::SessionEnded { record });
    }
}

/// The calendar day in `time_zone` at `at_ms`. Times beyond the years jiff covers fall on its
/// first or last day.
fn local_day(time_zone: &TimeZone, at_ms: i64) -> Date {
    let timestamp = Timestamp::from_millisecond(at_ms).unwrap_or(if at_ms < 0 {
        Timestamp::MIN
    } else {
        Timestamp::MAX
    });
    time_zone.to_datetime(timestamp).date()
}

#[cfg(test)]
mod tests {
    use super::*;

    const START_MS: i64 = 1_800_000_000_000;

    /// A timer with a clock the test moves, and every event it has returned.
    struct Bench {
        timer: Timer,
        settings: TimerSettings,
        now_ms: i64,
        events: Vec<TimerEvent>,
    }

    impl Bench {
        fn new() -> Bench {
            Bench::in_zone("UTC", START_MS)
        }

        fn in_zone(time_zone: &str, now_ms: i64) -> Bench {
            Bench {
                timer: Timer::new(time_zone, now_ms).unwrap(),
                settings: TimerSettings {
                    focus_minutes: 25,
                    short_break_minutes: 5,
                    long_break_minutes: 15,
                    long_break_interval: 4,
                    auto_start_breaks: false,
                    auto_start_focus: false,
                },
                now_ms,
                events: Vec::new(),
            }
        }

        fn advance(&mut self, minutes: i64) {
            self.now_ms += minutes * MINUTE_MS;
        }

        fn log(&mut self, events: Vec<TimerEvent>) -> Vec<TimerEvent> {
            self.events.extend(events.iter().cloned());
            events
        }

        fn start(&mut self) -> Vec<TimerEvent> {
            let events = self.timer.start(None, &self.settings, self.now_ms);
            self.log(events)
        }

        fn start_with(&mut self, task_id: &str) -> Vec<TimerEvent> {
            let events = self
                .timer
                .start(Some(task_id.to_owned()), &self.settings, self.now_ms);
            self.log(events)
        }

        fn select_task(&mut self, task_id: Option<&str>) -> Vec<TimerEvent> {
            let events = self
                .timer
                .select_task(task_id.map(str::to_owned), self.now_ms);
            self.log(events)
        }

        fn start_focus(&mut self, task_id: &str) -> Vec<TimerEvent> {
            let events = self
                .timer
                .start_focus(task_id.to_owned(), &self.settings, self.now_ms);
            self.log(events)
        }

        fn pause(&mut self) -> Vec<TimerEvent> {
            self.pause_as_of(None)
        }

        fn pause_as_of(&mut self, as_of_ms: Option<i64>) -> Vec<TimerEvent> {
            let events = self.timer.pause(as_of_ms, self.now_ms);
            self.log(events)
        }

        fn resume(&mut self) -> Vec<TimerEvent> {
            let events = self.timer.resume(self.now_ms);
            self.log(events)
        }

        fn toggle(&mut self) -> Vec<TimerEvent> {
            let events = self.timer.toggle(&self.settings, self.now_ms);
            self.log(events)
        }

        fn abandon(&mut self) -> Vec<TimerEvent> {
            let events = self.timer.abandon(self.now_ms);
            self.log(events)
        }

        fn skip_break(&mut self) -> Vec<TimerEvent> {
            let events = self.timer.skip_break(&self.settings, self.now_ms);
            self.log(events)
        }

        fn tick(&mut self) -> Vec<TimerEvent> {
            let events = self.timer.tick(&self.settings, self.now_ms);
            self.log(events)
        }

        /// Runs one whole focus session from idle.
        fn finish_focus(&mut self) {
            self.start();
            self.advance(25);
            self.tick();
        }

        fn phase(&self) -> SessionKind {
            self.timer.state().phase
        }

        fn status(&self) -> TimerStatus {
            self.timer.state().status
        }

        fn is_running(&self) -> bool {
            matches!(self.status(), TimerStatus::Running { .. })
        }

        fn count(&self) -> u32 {
            self.timer.state().completed_focus_count
        }

        fn current_task(&self) -> Option<String> {
            self.timer.state().current_task_id
        }

        /// The app's condition for asking before it switches tasks.
        fn is_task_locked(&self) -> bool {
            let state = self.timer.state();
            state.phase == SessionKind::Focus
                && state.status != TimerStatus::Idle
                && state.current_task_id.is_some()
        }

        fn records(&self) -> Vec<SessionRecord> {
            records(&self.events)
        }
    }

    fn records(events: &[TimerEvent]) -> Vec<SessionRecord> {
        events
            .iter()
            .filter_map(|event| match event {
                TimerEvent::SessionEnded { record } => Some(record.clone()),
                _ => None,
            })
            .collect()
    }

    fn ms(timestamp: &str) -> i64 {
        timestamp.parse::<Timestamp>().unwrap().as_millisecond()
    }

    // Ported from TimerEngineTests.swift.

    #[test]
    fn focus_completes_into_short_break() {
        let mut b = Bench::new();
        b.start();
        b.advance(25);
        b.tick();

        assert_eq!(b.phase(), SessionKind::ShortBreak);
        assert_eq!(b.status(), TimerStatus::Idle);
        let records = b.records();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].kind, SessionKind::Focus);
        assert!(records[0].completed);
        assert_eq!(b.count(), 1);
    }

    #[test]
    fn pause_freezes_remaining_time() {
        let mut b = Bench::new();
        b.start();
        b.advance(10);
        b.pause();
        b.advance(60);
        b.tick();

        assert_eq!(
            b.status(),
            TimerStatus::Paused {
                remaining_ms: 900_000
            }
        );
        b.resume();
        b.advance(15);
        b.tick();
        assert_eq!(b.phase(), SessionKind::ShortBreak);
    }

    #[test]
    fn active_duration_excludes_pauses() {
        let mut b = Bench::new();
        b.start();
        b.advance(10);
        b.pause();
        b.advance(30);
        b.resume();
        b.advance(15);
        b.tick();

        assert_eq!(b.records()[0].active_ms, 1_500_000);
    }

    #[test]
    fn abandon_does_not_count() {
        let mut b = Bench::new();
        b.start();
        b.advance(5);
        b.abandon();

        assert_eq!(b.phase(), SessionKind::Focus);
        assert_eq!(b.status(), TimerStatus::Idle);
        assert_eq!(b.count(), 0);
        let records = b.records();
        assert_eq!(records.len(), 1);
        assert!(!records[0].completed);
    }

    #[test]
    fn long_break_after_interval() {
        let mut b = Bench::new();
        b.settings.auto_start_breaks = true;
        b.settings.auto_start_focus = true;
        b.start();
        // 4 focus (25) + 3 short breaks (5) = 115 minutes.
        b.advance(115);
        b.tick();

        assert_eq!(b.phase(), SessionKind::LongBreak);
        assert_eq!(b.count(), 4);
        assert!(b.is_running());
    }

    #[test]
    fn long_break_cycle_starts_over_on_a_new_day() {
        let mut b = Bench::new();
        // Three focus sessions today: the next one would earn a long break.
        for _ in 0..3 {
            b.finish_focus();
            b.skip_break();
        }
        assert_eq!(b.count() % 4, 3);

        b.advance(24 * 60);
        b.tick();
        assert_eq!(b.count() % 4, 0);

        b.finish_focus();
        assert_eq!(b.phase(), SessionKind::ShortBreak);
        assert_eq!(b.count(), 1);
    }

    #[test]
    fn focus_finishing_after_midnight_counts_for_the_new_day() {
        let mut b = Bench::new();
        for _ in 0..3 {
            b.finish_focus();
            b.skip_break();
        }
        // The clock starts at 08:00 UTC; it is now 09:15. Start a focus at 23:50.
        b.advance(14 * 60 + 35);
        b.finish_focus();

        assert_eq!(b.phase(), SessionKind::ShortBreak);
        assert_eq!(b.count(), 1);
    }

    #[test]
    fn sleeping_through_phases_catches_up() {
        let mut b = Bench::new();
        b.settings.auto_start_breaks = true;
        b.start();
        // Laptop asleep for 40 minutes: focus (25) and short break (5) both finish.
        b.advance(40);
        b.tick();

        let records = b.records();
        let kinds: Vec<SessionKind> = records.iter().map(|record| record.kind).collect();
        assert_eq!(kinds, [SessionKind::Focus, SessionKind::ShortBreak]);
        assert_eq!(b.phase(), SessionKind::Focus);
        assert_eq!(b.status(), TimerStatus::Idle);
        assert_eq!(
            records[1].ended_at_ms,
            records[0].ended_at_ms + 5 * MINUTE_MS
        );
    }

    #[test]
    fn skip_break_returns_to_focus() {
        let mut b = Bench::new();
        b.finish_focus();
        b.start();
        b.skip_break();

        assert_eq!(b.phase(), SessionKind::Focus);
        assert_eq!(b.status(), TimerStatus::Idle);
        let records = b.records();
        let last = records.last().unwrap();
        assert_eq!(last.kind, SessionKind::ShortBreak);
        assert!(!last.completed);
    }

    #[test]
    fn picking_task_after_starting_without_one_keeps_timer() {
        let mut b = Bench::new();
        b.start();
        b.advance(5);
        assert!(!b.is_task_locked());
        b.select_task(Some("write"));

        assert_eq!(b.current_task().as_deref(), Some("write"));
        assert!(b.is_running());
        assert!(b.records().is_empty());
    }

    #[test]
    fn switching_task_mid_session_needs_confirm_and_resets() {
        let mut b = Bench::new();
        b.start_with("write");
        b.advance(5);
        b.pause();

        // Locked: the app asks first, and the timer has not changed.
        assert!(b.is_task_locked());
        assert_eq!(b.current_task().as_deref(), Some("write"));
        assert!(matches!(b.status(), TimerStatus::Paused { .. }));

        b.start_focus("review");
        assert_eq!(b.current_task().as_deref(), Some("review"));
        assert_eq!(
            b.status(),
            TimerStatus::Running {
                ends_at_ms: b.now_ms + 1_500_000
            }
        );
        let records = b.records();
        assert_eq!(records.len(), 1);
        assert!(!records[0].completed);
        assert_eq!(records[0].task_id.as_deref(), Some("write"));
    }

    #[test]
    fn switching_during_break_is_free() {
        let mut b = Bench::new();
        b.start_with("write");
        b.advance(25);
        b.tick();
        b.start();
        assert!(!b.is_task_locked());
        b.select_task(Some("review"));
        assert_eq!(b.phase(), SessionKind::ShortBreak);
        assert!(b.is_running());
    }

    // New with the core.

    #[test]
    fn events_follow_the_swift_callback_order() {
        let mut b = Bench::new();
        let started = b.now_ms;
        assert_eq!(
            b.start(),
            [TimerEvent::RunningScheduled {
                kind: SessionKind::Focus,
                ends_at_ms: started + 1_500_000
            }]
        );
        b.advance(5);
        assert_eq!(b.pause(), [TimerEvent::RunningCancelled { paused: true }]);
        assert_eq!(
            b.resume(),
            [TimerEvent::RunningScheduled {
                kind: SessionKind::Focus,
                ends_at_ms: b.now_ms + 1_200_000
            }]
        );
        b.advance(5);
        assert_eq!(
            b.abandon(),
            [
                TimerEvent::RunningCancelled { paused: false },
                TimerEvent::SessionEnded {
                    record: SessionRecord {
                        kind: SessionKind::Focus,
                        started_at_ms: started,
                        ended_at_ms: b.now_ms,
                        active_ms: 600_000,
                        completed: false,
                        task_id: None,
                    }
                }
            ]
        );

        b.settings.auto_start_breaks = true;
        let started = b.now_ms;
        let end = started + 1_500_000;
        b.start();
        b.advance(26);
        assert_eq!(
            b.tick(),
            [
                TimerEvent::SessionEnded {
                    record: SessionRecord {
                        kind: SessionKind::Focus,
                        started_at_ms: started,
                        ended_at_ms: end,
                        active_ms: 1_500_000,
                        completed: true,
                        task_id: None,
                    }
                },
                TimerEvent::RunningScheduled {
                    kind: SessionKind::ShortBreak,
                    ends_at_ms: end + 300_000
                }
            ]
        );
    }

    #[test]
    fn abandoning_a_paused_phase_cancels_nothing() {
        let mut b = Bench::new();
        b.start();
        b.advance(5);
        b.pause();
        let events = b.abandon();
        assert_eq!(events.len(), 1);
        assert_eq!(records(&events)[0].active_ms, 5 * MINUTE_MS);
    }

    #[test]
    fn nested_calls_keep_their_order() {
        // start_focus over a running session: cancel, end, schedule.
        let mut b = Bench::new();
        b.start_with("write");
        let events = b.start_focus("review");
        assert!(matches!(
            events.as_slice(),
            [
                TimerEvent::RunningCancelled { paused: false },
                TimerEvent::SessionEnded { .. },
                TimerEvent::RunningScheduled {
                    kind: SessionKind::Focus,
                    ..
                }
            ]
        ));

        // select_task over a locked session: cancel, end; the timer stays idle.
        let events = b.select_task(None);
        assert!(matches!(
            events.as_slice(),
            [
                TimerEvent::RunningCancelled { paused: false },
                TimerEvent::SessionEnded { .. }
            ]
        ));
        assert_eq!(records(&events)[0].task_id.as_deref(), Some("review"));
        assert_eq!(b.status(), TimerStatus::Idle);
        assert_eq!(b.current_task(), None);

        // skip_break over a running break, with focus starting by itself.
        b.finish_focus();
        b.start();
        b.settings.auto_start_focus = true;
        let events = b.skip_break();
        assert!(matches!(
            events.as_slice(),
            [
                TimerEvent::RunningCancelled { paused: false },
                TimerEvent::SessionEnded { .. },
                TimerEvent::RunningScheduled {
                    kind: SessionKind::Focus,
                    ..
                }
            ]
        ));

        // skip_break during focus does nothing.
        assert!(b.skip_break().is_empty());
        assert!(b.is_running());
    }

    #[test]
    fn selecting_the_same_task_keeps_the_session() {
        let mut b = Bench::new();
        b.start_with("write");
        assert!(b.select_task(Some("write")).is_empty());
        assert!(b.is_running());
    }

    #[test]
    fn starting_an_active_timer_only_changes_the_task() {
        let mut b = Bench::new();
        b.start_with("write");
        let status = b.status();
        b.advance(5);
        assert!(b.start_with("review").is_empty());
        assert_eq!(b.status(), status);
        assert_eq!(b.current_task().as_deref(), Some("review"));
        // Returning early leaves the clock reading alone too.
        assert_eq!(b.timer.state().now_ms, START_MS);
    }

    #[test]
    fn toggle_starts_pauses_and_resumes() {
        let mut b = Bench::new();
        b.toggle();
        assert!(b.is_running());
        b.toggle();
        assert!(matches!(b.status(), TimerStatus::Paused { .. }));
        b.toggle();
        assert!(b.is_running());
    }

    #[test]
    fn backdated_pause_stays_within_the_current_run() {
        let mut b = Bench::new();
        b.start();
        b.advance(10);
        // Idle since minute 6: the last four minutes do not count.
        b.pause_as_of(Some(START_MS + 6 * MINUTE_MS));
        assert_eq!(
            b.status(),
            TimerStatus::Paused {
                remaining_ms: 19 * MINUTE_MS
            }
        );

        // Before the run that resumed at minute 10: nothing of that run counts.
        b.resume();
        b.advance(5);
        b.pause_as_of(Some(START_MS));
        assert_eq!(
            b.status(),
            TimerStatus::Paused {
                remaining_ms: 19 * MINUTE_MS
            }
        );

        // In the future: the pause happens now.
        b.resume();
        b.advance(1);
        b.pause_as_of(Some(b.now_ms + MINUTE_MS));
        assert_eq!(
            b.status(),
            TimerStatus::Paused {
                remaining_ms: 18 * MINUTE_MS
            }
        );
        assert_eq!(records(&b.abandon())[0].active_ms, 7 * MINUTE_MS);
    }

    #[test]
    fn zero_interval_and_zero_minutes_do_not_crash() {
        let mut b = Bench::new();
        b.settings = TimerSettings {
            focus_minutes: 0,
            short_break_minutes: 0,
            long_break_minutes: 0,
            long_break_interval: 0,
            auto_start_breaks: false,
            auto_start_focus: false,
        };
        for kind in [
            SessionKind::Focus,
            SessionKind::ShortBreak,
            SessionKind::LongBreak,
        ] {
            assert_eq!(duration_ms(&b.settings, kind), 60_000);
        }
        for _ in 0..3 {
            b.start();
            b.advance(1);
            b.tick();
            assert_eq!(b.phase(), SessionKind::LongBreak);
            b.skip_break();
        }
    }

    /// As in Swift, a clock moved back leaves more time to run than the phase is long.
    #[test]
    fn clock_going_backwards_is_harmless() {
        let mut b = Bench::new();
        b.start();
        b.advance(-60);
        assert!(b.tick().is_empty());
        b.pause();
        assert_eq!(
            b.status(),
            TimerStatus::Paused {
                remaining_ms: 85 * MINUTE_MS
            }
        );
        b.abandon();
        assert_eq!(b.records()[0].active_ms, 0);
    }

    #[test]
    fn clock_going_back_a_day_keeps_the_count() {
        let mut b = Bench::new();
        b.finish_focus();
        b.advance(-24 * 60);
        b.tick();
        assert_eq!(b.count(), 1);
    }

    #[test]
    fn day_boundary_uses_the_time_zone() {
        // 19:00 on October 31 in New York.
        let mut b = Bench::in_zone("America/New_York", ms("2026-10-31T23:00:00Z"));
        b.finish_focus();
        b.skip_break();
        assert_eq!(b.count(), 1);

        // Across midnight UTC, still October 31 in New York.
        b.now_ms = ms("2026-10-31T23:50:00Z");
        b.finish_focus();
        b.skip_break();
        assert_eq!(b.count(), 2);

        // Across local midnight, 04:00 UTC in daylight time.
        b.now_ms = ms("2026-11-01T03:50:00Z");
        b.finish_focus();
        b.skip_break();
        assert_eq!(b.count(), 1);

        // November 1 lasts 25 hours: 04:30 UTC the next day is 23:30 in standard time.
        b.now_ms = ms("2026-11-02T04:05:00Z");
        b.finish_focus();
        b.skip_break();
        assert_eq!(b.count(), 2);

        b.now_ms = ms("2026-11-02T05:00:00Z");
        b.tick();
        assert_eq!(b.count(), 0);
    }

    #[test]
    fn unknown_time_zone_is_an_error() {
        assert_eq!(
            Timer::new("Mars/Olympus", 0).unwrap_err(),
            CoreError::UnknownTimeZone {
                id: "Mars/Olympus".to_owned()
            }
        );
    }

    #[test]
    fn deselecting_mid_session_drops_the_task() {
        let mut b = Bench::new();
        b.start_with("write");
        b.timer.set_current_task(None);
        assert!(b.is_running());
        b.advance(25);
        b.tick();
        let records = b.records();
        assert!(records[0].completed);
        assert_eq!(records[0].task_id, None);
    }

    #[test]
    fn breaks_do_not_carry_the_task() {
        let mut b = Bench::new();
        b.settings.auto_start_breaks = true;
        b.start_with("write");
        b.advance(30);
        b.tick();
        let tasks: Vec<Option<String>> = b.records().into_iter().map(|r| r.task_id).collect();
        assert_eq!(tasks, [Some("write".to_owned()), None]);
        assert_eq!(b.current_task().as_deref(), Some("write"));
    }

    #[test]
    fn a_very_long_sleep_is_caught_up_over_several_ticks() {
        let mut b = Bench::new();
        b.settings = TimerSettings {
            focus_minutes: 1,
            short_break_minutes: 1,
            long_break_minutes: 1,
            long_break_interval: 4,
            auto_start_breaks: true,
            auto_start_focus: true,
        };
        b.start();
        b.advance(25_000);
        // Two events a phase: it ended, and the next one started.
        assert_eq!(b.tick().len(), 20_000);
        assert_eq!(b.tick().len(), 20_000);
        assert_eq!(b.tick().len(), 10_000);
        assert!(b.tick().is_empty());

        assert_eq!(
            b.status(),
            TimerStatus::Running {
                ends_at_ms: b.now_ms + MINUTE_MS
            }
        );
        assert_eq!(b.count(), 12_500);
        let records = b.records();
        assert!(
            records
                .windows(2)
                .all(|pair| pair[0].ended_at_ms == pair[1].started_at_ms)
        );
    }

    #[test]
    fn extreme_values_do_not_panic() {
        let times = [i64::MIN, -1, 0, START_MS, i64::MAX];
        for minutes in [i32::MIN, i32::MAX] {
            let settings = TimerSettings {
                focus_minutes: minutes,
                short_break_minutes: minutes,
                long_break_minutes: minutes,
                long_break_interval: minutes,
                auto_start_breaks: true,
                auto_start_focus: true,
            };
            for first in times {
                for second in times {
                    let task = || Some("write".to_owned());
                    let running = || {
                        let mut timer = Timer::new("America/New_York", first).unwrap();
                        timer.start(task(), &settings, first);
                        timer
                    };
                    for as_of in times {
                        let mut timer = running();
                        timer.pause(Some(as_of), second);
                        timer.resume(first);
                        timer.abandon(second);
                    }
                    running().select_task(None, second);
                    running().start_focus("review".to_owned(), &settings, second);
                    running().toggle(&settings, second);

                    let mut timer = running();
                    timer.set_current_task(None);
                    timer.tick(&settings, second);
                    timer.skip_break(&settings, first);
                    timer.tick(&settings, first);
                    timer.toggle(&settings, second);
                    for record in records(&timer.abandon(first)) {
                        assert!(record.active_ms >= 0);
                    }
                    timer.state();
                }
            }
        }
    }
}
