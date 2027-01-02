//! How long the store's calls take on ten years of data. Run with
//! `cargo bench --features testkit --bench store -- --quick`.

#![allow(clippy::expect_used)]

#[allow(dead_code, reason = "`benches/sync.rs` uses the rest")]
mod scenarios;

use criterion::{BatchSize, Criterion, criterion_group, criterion_main};

fn store(c: &mut Criterion) {
    let (store, _) = scenarios::Store::new();
    for mut scenario in store.scenarios() {
        // The timer's benchmark has a `timer_tick` too.
        c.bench_function(&format!("store/{}", scenario.name), |b| {
            b.iter_batched(
                || (scenario.setup)(),
                |()| (scenario.run)(),
                // Each run is preceded by its own setup.
                BatchSize::PerIteration,
            );
        });
    }
}

criterion_group!(benches, store);
criterion_main!(benches);
