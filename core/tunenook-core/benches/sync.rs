//! How long writing, reading and merging snapshots of ten years of data takes. Run with
//! `cargo bench --features testkit --bench sync -- --quick`.

#![allow(clippy::expect_used)]

#[allow(dead_code, reason = "`benches/store.rs` uses the rest")]
mod scenarios;

use criterion::{Criterion, criterion_group, criterion_main};

fn sync(c: &mut Criterion) {
    let file = scenarios::SnapshotFile::new();
    for mut scenario in file.scenarios() {
        c.bench_function(&format!("sync/{}", scenario.name), |b| {
            b.iter(|| (scenario.run)());
        });
    }
}

criterion_group!(benches, sync);
criterion_main!(benches);
