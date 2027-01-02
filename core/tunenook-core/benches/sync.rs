//! How long writing, reading and merging snapshots of ten years of data takes, and a whole pass. Run with
//! `cargo bench --features testkit --bench sync -- --quick`.

#![allow(clippy::expect_used)]

#[allow(dead_code, reason = "`benches/store.rs` uses the rest")]
mod scenarios;

use std::cell::RefCell;

use criterion::{BatchSize, Criterion, criterion_group, criterion_main};
use scenarios::Scenario;

fn sync(c: &mut Criterion) {
    let file = scenarios::SnapshotFile::new();
    for mut scenario in file.scenarios() {
        c.bench_function(&format!("sync/{}", scenario.name), |b| {
            b.iter(|| (scenario.run)());
        });
    }
    let synced = scenarios::SyncedStore::new();
    for Scenario {
        name, setup, run, ..
    } in synced.scenarios()
    {
        let (setup, run) = (RefCell::new(setup), RefCell::new(run));
        c.bench_function(&format!("sync/{name}"), |b| {
            b.iter_batched(
                || (setup.borrow_mut())(),
                |()| (run.borrow_mut())(),
                BatchSize::PerIteration,
            );
        });
    }
}

criterion_group!(benches, sync);
criterion_main!(benches);
