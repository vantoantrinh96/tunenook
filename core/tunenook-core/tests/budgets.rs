//! The time budgets of the store's calls. Ignored by default, as they hold in release only:
//! `cargo test --release --features testkit --test budgets -- --ignored --nocapture`.

#![allow(clippy::expect_used, clippy::indexing_slicing)]

#[path = "../benches/scenarios/mod.rs"]
mod scenarios;

use std::time::{Duration, Instant};

/// The runs the median is taken from, and the time after which fewer will do, so that a call gone
/// slow fails the test soon.
const RUNS: usize = 101;
const ENOUGH: Duration = Duration::from_secs(2);
/// The budgets are for an Apple silicon Mac; the shared machines of CI are slower and noisy.
const MARGIN: u32 = 5;
/// For `testkit::fill`, without the margin, so the tests and benchmarks on this data stay quick to
/// start on any machine.
const FILL: Duration = Duration::from_secs(2);

#[test]
#[ignore = "for a release build"]
fn budgets_hold_on_ten_years() {
    let (store, filled_in) = scenarios::Store::new();
    println!("filling the store: {filled_in:.1?}");
    println!(
        "{:36} {:>10} {:>10} {:>10}",
        "", "median", "slowest", "budget"
    );
    let mut missed = Vec::new();
    if filled_in > FILL {
        missed.push("fill");
    }
    let file = scenarios::SnapshotFile::new();
    let synced = scenarios::SyncedStore::new();
    let all = (store.scenarios().into_iter())
        .chain(file.scenarios())
        .chain(synced.scenarios());
    for mut scenario in all {
        let mut times: Vec<Duration> = Vec::new();
        while times.len() < RUNS && (times.len() < 5 || times.iter().sum::<Duration>() < ENOUGH) {
            (scenario.setup)();
            let start = Instant::now();
            (scenario.run)();
            times.push(start.elapsed());
        }
        times.sort_unstable();
        let (median, slowest) = (times[times.len() / 2], times[times.len() - 1]);
        let budget = scenario.budget.map_or("-".to_owned(), |b| format!("{b:?}"));
        println!(
            "{:36} {:>10} {:>10} {budget:>10}",
            scenario.name,
            format!("{median:.1?}"),
            format!("{slowest:.1?}")
        );
        if scenario.budget.is_some_and(|b| median > b * MARGIN) {
            missed.push(scenario.name);
        }
    }
    assert!(
        missed.is_empty(),
        "over the limit ({MARGIN} times the budget; 2 s for fill): {missed:?}"
    );
}
