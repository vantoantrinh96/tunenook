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

use serde::Deserialize;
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
