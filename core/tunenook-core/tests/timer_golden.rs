//! The core's timer against a trace of the Swift timer it replaced.
//!
//! `golden/timer_trace.json` was written by the old Swift engine (`TuneNook/Timer/TimerEngine.swift`
//! at commit 71fcf5c), driven by a generator with a fixed seed that is not part of the repository.
//! Each sequence is one timer in one time zone. Each step is a call with the clock and the settings
//! it saw, the events it raised, in order, and the state it left behind.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing
)]

use rusqlite::{Connection, params};
use serde::Deserialize;
use tunenook_core::core::{self, Core, NewTask, OpenConfig, SettingKey, SettingValue};
use tunenook_core::timer::{
    SessionKind, SessionRecord, Timer, TimerEvent, TimerSettings, TimerState, TimerStatus,
};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Sequence {
    time_zone: String,
    now_ms: i64,
    focus_minutes: i32,
    short_break_minutes: i32,
    long_break_minutes: i32,
    long_break_interval: i32,
    steps: Vec<Step>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Step {
    call: String,
    task: Option<String>,
    as_of_ms: Option<i64>,
    now_ms: i64,
    auto_start_breaks: bool,
    auto_start_focus: bool,
    events: Vec<Event>,
    state: State,
}

#[derive(Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
enum Event {
    Scheduled {
        kind: String,
        ends_at_ms: i64,
    },
    Cancelled {
        paused: bool,
    },
    Ended {
        kind: String,
        started_at_ms: i64,
        ended_at_ms: i64,
        active_ms: i64,
        completed: bool,
        task: Option<String>,
    },
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct State {
    phase: String,
    status: String,
    ends_at_ms: Option<i64>,
    remaining_ms: Option<i64>,
    completed_focus_count: u32,
    task: Option<String>,
    now_ms: i64,
}

fn kind(name: &str) -> SessionKind {
    match name {
        "focus" => SessionKind::Focus,
        "shortBreak" => SessionKind::ShortBreak,
        "longBreak" => SessionKind::LongBreak,
        other => panic!("unknown phase {other}"),
    }
}

fn event(event: Event) -> TimerEvent {
    match event {
        Event::Scheduled {
            kind: name,
            ends_at_ms,
        } => TimerEvent::RunningScheduled {
            kind: kind(&name),
            ends_at_ms,
        },
        Event::Cancelled { paused } => TimerEvent::RunningCancelled { paused },
        Event::Ended {
            kind: name,
            started_at_ms,
            ended_at_ms,
            active_ms,
            completed,
            task,
        } => TimerEvent::SessionEnded {
            record: SessionRecord {
                kind: kind(&name),
                started_at_ms,
                ended_at_ms,
                active_ms,
                completed,
                task_id: task,
            },
        },
    }
}

fn state(state: State) -> TimerState {
    TimerState {
        phase: kind(&state.phase),
        status: match state.status.as_str() {
            "idle" => TimerStatus::Idle,
            "running" => TimerStatus::Running {
                ends_at_ms: state.ends_at_ms.unwrap(),
            },
            "paused" => TimerStatus::Paused {
                remaining_ms: state.remaining_ms.unwrap(),
            },
            other => panic!("unknown status {other}"),
        },
        completed_focus_count: state.completed_focus_count,
        current_task_id: state.task,
        now_ms: state.now_ms,
    }
}

#[test]
fn replays_the_swift_trace() {
    let sequences: Vec<Sequence> =
        serde_json::from_str(include_str!("golden/timer_trace.json")).unwrap();
    let steps: usize = sequences.iter().map(|sequence| sequence.steps.len()).sum();
    assert_eq!((sequences.len(), steps), (5, 470));

    for (number, sequence) in sequences.into_iter().enumerate() {
        let mut timer = Timer::new(&sequence.time_zone, sequence.now_ms).unwrap();
        for (index, step) in sequence.steps.into_iter().enumerate() {
            let settings = TimerSettings {
                focus_minutes: sequence.focus_minutes,
                short_break_minutes: sequence.short_break_minutes,
                long_break_minutes: sequence.long_break_minutes,
                long_break_interval: sequence.long_break_interval,
                auto_start_breaks: step.auto_start_breaks,
                auto_start_focus: step.auto_start_focus,
            };
            let now_ms = step.now_ms;
            let events = match step.call.as_str() {
                "start" => timer.start(step.task, &settings, now_ms),
                "selectTask" => timer.select_task(step.task, now_ms),
                "setCurrentTask" => {
                    timer.set_current_task(step.task);
                    Vec::new()
                }
                "startFocus" => timer.start_focus(step.task.unwrap(), &settings, now_ms),
                "pause" => timer.pause(step.as_of_ms, now_ms),
                "resume" => timer.resume(now_ms),
                "toggle" => timer.toggle(&settings, now_ms),
                "abandon" => timer.abandon(now_ms),
                "skipBreak" => timer.skip_break(&settings, now_ms),
                "tick" => timer.tick(&settings, now_ms),
                other => panic!("unknown call {other}"),
            };
            let at = format!(
                "sequence {number} ({}), step {index}, {}",
                sequence.time_zone, step.call
            );
            let expected: Vec<TimerEvent> = step.events.into_iter().map(event).collect();
            assert_eq!(events, expected, "events, {at}");
            assert_eq!(timer.state(), state(step.state), "state, {at}");
        }
    }
}

fn open_core(dir: &tempfile::TempDir, number: usize, sequence: &Sequence) -> Core {
    let path = dir.path().join(format!("{number}.sqlite"));
    Core::open(OpenConfig {
        db_path: path.to_str().unwrap().to_owned(),
        device_id: "6B0C2B54-3B0E-4C53-9C0A-2E6C5B8A0F11".to_owned(),
        time_zone: sequence.time_zone.clone(),
        utc_offset_seconds: 0,
        first_weekday: 1,
        now_ms: sequence.now_ms,
    })
    .unwrap()
}

/// The same trace through the store: the settings are written there, the tasks are rows, and every
/// session that ends is saved.
#[test]
fn the_core_replays_the_swift_trace() {
    let sequences: Vec<Sequence> =
        serde_json::from_str(include_str!("golden/timer_trace.json")).unwrap();
    let dir = tempfile::tempdir().unwrap();
    for (number, sequence) in sequences.into_iter().enumerate() {
        let core = open_core(&dir, number, &sequence);
        let set = |key, value| core.set_setting(key, value, sequence.now_ms).unwrap();
        for (key, minutes) in [
            (SettingKey::FocusMinutes, sequence.focus_minutes),
            (SettingKey::ShortBreakMinutes, sequence.short_break_minutes),
            (SettingKey::LongBreakMinutes, sequence.long_break_minutes),
            (SettingKey::LongBreakInterval, sequence.long_break_interval),
        ] {
            set(key, SettingValue::Int(minutes.into()));
        }
        // The trace calls its tasks a, b and c; the store gives them IDs of their own.
        let topic_id = core.add_topic("Work", "#E5533D", 0).unwrap().id;
        let ids = ["a", "b", "c"].map(|title| {
            let task = NewTask {
                title: title.to_owned(),
                estimated_sessions: 1,
                topic_id: topic_id.clone(),
                deadline_ms: None,
            };
            (title, core.add_task(task, 0).unwrap().id)
        });
        let id_of = |name: String| {
            let (_, id) = ids.iter().find(|(title, _)| *title == name).unwrap();
            id.clone()
        };
        let mut ended: Vec<SessionRecord> = Vec::new();

        for (index, step) in sequence.steps.into_iter().enumerate() {
            set(
                SettingKey::AutoStartBreaks,
                SettingValue::Bool(step.auto_start_breaks),
            );
            set(
                SettingKey::AutoStartFocus,
                SettingValue::Bool(step.auto_start_focus),
            );
            let now_ms = step.now_ms;
            let task = step.task.map(id_of);
            let task = task.as_deref();
            let outcome = match step.call.as_str() {
                "start" => core.timer_start(task, now_ms),
                "selectTask" => core.timer_select_task(task, now_ms),
                "setCurrentTask" => core.timer_set_current_task(task),
                "startFocus" => core.timer_start_focus(task.unwrap(), now_ms),
                "pause" => core.timer_pause(step.as_of_ms, now_ms),
                "resume" => core.timer_resume(now_ms),
                "toggle" => core.timer_toggle(now_ms),
                "abandon" => core.timer_abandon(now_ms),
                "skipBreak" => core.timer_skip_break(now_ms),
                "tick" => core.timer_tick(now_ms),
                other => panic!("unknown call {other}"),
            }
            .unwrap();

            let at = format!(
                "sequence {number} ({}), step {index}, {}",
                sequence.time_zone, step.call
            );
            let mut expected = Vec::new();
            for event in step.events.into_iter().map(event) {
                expected.push(match event {
                    TimerEvent::SessionEnded { mut record } => {
                        record.task_id = record.task_id.map(id_of);
                        ended.push(record.clone());
                        core::TimerEvent::SessionEnded {
                            record,
                            follow_up: None,
                        }
                    }
                    event => event.into(),
                });
            }
            assert_eq!(without_follow_ups(outcome.events), expected, "events, {at}");
            let mut expected = state(step.state);
            expected.current_task_id = expected.current_task_id.map(id_of);
            assert_eq!(outcome.state, expected, "state, {at}");
            assert_eq!(core.timer_state(), expected, "timer_state, {at}");
        }
        drop(core);
        assert!(!ended.is_empty());
        assert_saved(
            &Connection::open(dir.path().join(format!("{number}.sqlite"))).unwrap(),
            &ended,
        );
    }
}

/// The trace has no follow-ups, so they are taken out, once it is sure that each completed focus
/// session has one and nothing else does.
fn without_follow_ups(events: Vec<core::TimerEvent>) -> Vec<core::TimerEvent> {
    let without = |event| match event {
        core::TimerEvent::SessionEnded { record, follow_up } => {
            let is_due = record.completed && record.kind == SessionKind::Focus;
            assert_eq!(follow_up.is_some(), is_due, "{record:?}");
            core::TimerEvent::SessionEnded {
                record,
                follow_up: None,
            }
        }
        event => event,
    };
    events.into_iter().map(without).collect()
}

/// Checks that the store holds exactly the sessions in `ended`.
fn assert_saved(store: &Connection, ended: &[SessionRecord]) {
    let count: i64 = store
        .query_row("SELECT count(*) FROM sessions", [], |row| row.get(0))
        .unwrap();
    assert_eq!(usize::try_from(count), Ok(ended.len()));
    // In the order they were saved in.
    for (row, record) in (1_i64..).zip(ended) {
        let is_same: bool = store
            .query_row(
                "SELECT kind = ?2 AND started_at = ?3 AND ended_at = ?4 AND active_seconds = ?5
                     AND completed = ?6 AND task_id IS ?7 AND visible_task_id IS ?7
                 FROM sessions WHERE rowid = ?1",
                params![
                    row,
                    match record.kind {
                        SessionKind::Focus => "focus",
                        SessionKind::ShortBreak => "shortBreak",
                        SessionKind::LongBreak => "longBreak",
                    },
                    record.started_at_ms,
                    record.ended_at_ms,
                    record.active_ms as f64 / 1000.0,
                    record.completed,
                    record.task_id,
                ],
                |row| row.get(0),
            )
            .unwrap();
        assert!(is_same, "{record:?}");
    }
}
