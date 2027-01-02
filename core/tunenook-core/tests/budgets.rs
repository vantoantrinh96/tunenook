//! The time budgets of the store's calls. Ignored by default, as they hold in release only:
//! `cargo test --release --features testkit --test budgets -- --ignored --nocapture`.
//! With `STRICT_BUDGETS=1` they are held to the budgets themselves, for a quiet Mac before a release.

#![allow(clippy::expect_used, clippy::indexing_slicing, clippy::panic)]

#[path = "../benches/scenarios/mod.rs"]
mod scenarios;

use std::sync::Mutex;
use std::time::{Duration, Instant};

use tunenook_core::import::LegacyData;
use tunenook_core::testkit;

/// The runs the median is taken from, and the time after which fewer will do, so that a call gone
/// slow fails the test soon.
const RUNS: usize = 101;
const ENOUGH: Duration = Duration::from_secs(2);
/// The budgets are for an Apple silicon Mac; the shared machines of CI are slower and noisy.
fn margin() -> u32 {
    match std::env::var("STRICT_BUDGETS").as_deref() {
        Ok("1") => 1,
        Ok(other) => panic!("STRICT_BUDGETS is 1 or not set, not {other:?}"),
        Err(_) => 5,
    }
}

/// For `testkit::fill`, without the margin, so the tests and benchmarks on this data stay quick to
/// start on any machine.
const FILL: Duration = Duration::from_secs(2);

/// For taking over ten years from the version before the core, baseline and all. Once in the life of a
/// store, while the app starts.
const IMPORT: Duration = Duration::from_millis(1_500);

/// Held by each test, so that none is timed while another one works.
static ALONE: Mutex<()> = Mutex::new(());

#[test]
#[ignore = "for a release build"]
fn budgets_hold_on_ten_years() {
    let _alone = ALONE.lock();
    let margin = margin();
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
        if scenario.budget.is_some_and(|b| median > b * margin) {
            missed.push(scenario.name);
        }
    }
    assert!(
        missed.is_empty(),
        "over the limit ({margin} times the budget; 2 s for fill): {missed:?}"
    );
}

#[test]
#[ignore = "for a release build"]
fn the_import_holds_its_budget_on_ten_years() {
    let _alone = ALONE.lock();
    let data = testkit::legacy_data(&testkit::snapshot(&testkit::ten_years(1)));
    let without_baseline = LegacyData {
        baseline: None,
        ..data.clone()
    };
    for (name, data) in [("import", data), ("import, no baseline", without_baseline)] {
        let (topics, tasks, sessions) = (data.topics.len(), data.tasks.len(), data.sessions.len());
        let mut times: Vec<Duration> = (0..5)
            .map(|_| {
                let (_dir, core) = scenarios::empty_store(data.now_ms);
                let data = data.clone();
                let start = Instant::now();
                core.import_legacy(data).expect("an import");
                start.elapsed()
            })
            .collect();
        times.sort_unstable();
        println!(
            "{name}: {topics} topics, {tasks} tasks, {sessions} sessions: median {:.1?}, slowest {:.1?}",
            times[2], times[4]
        );
        assert!(
            times[2] <= IMPORT * margin(),
            "{name} took {:.1?}",
            times[2]
        );
    }
}
