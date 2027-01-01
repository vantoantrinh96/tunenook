//! How long the timer's calls take. Run with `cargo bench --bench timer -- --quick`.

#![allow(clippy::expect_used)]

use std::hint::black_box;

use criterion::{BatchSize, Criterion, criterion_group, criterion_main};
use tunenook_core::timer::{Timer, TimerSettings};

const START_MS: i64 = 1_800_000_000_000;
const MINUTE_MS: i64 = 60_000;

const SETTINGS: TimerSettings = TimerSettings {
    focus_minutes: 25,
    short_break_minutes: 5,
    long_break_minutes: 15,
    long_break_interval: 4,
    auto_start_breaks: false,
    auto_start_focus: false,
};

fn timer() -> Timer {
    Timer::new("America/New_York", START_MS).expect("a known time zone")
}

fn timer_tick(c: &mut Criterion) {
    let mut timer = timer();
    timer.start(None, &SETTINGS, START_MS);
    c.bench_function("timer_tick", |b| {
        b.iter(|| timer.tick(&SETTINGS, black_box(START_MS + MINUTE_MS)));
    });
}

fn timer_full_cycle(c: &mut Criterion) {
    let idle = timer();
    c.bench_function("timer_full_cycle", |b| {
        b.iter_batched_ref(
            || idle.clone(),
            |timer| {
                let focus_end = black_box(START_MS) + 25 * MINUTE_MS;
                black_box(timer.start(None, &SETTINGS, START_MS));
                black_box(timer.tick(&SETTINGS, focus_end));
                black_box(timer.start(None, &SETTINGS, focus_end));
                black_box(timer.tick(&SETTINGS, focus_end + 5 * MINUTE_MS));
            },
            BatchSize::SmallInput,
        );
    });
}

criterion_group!(benches, timer_tick, timer_full_cycle);
criterion_main!(benches);
