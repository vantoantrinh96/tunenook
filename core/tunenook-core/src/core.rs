//! `Core`: one open store, the focus timer, the locale its days are counted in, and the listener
//! that hears about changes.
//!
//! Lock order: `connection`, then `locale`, then `timer`. Whoever needs several takes them in that
//! order; taking a later one alone is fine. `listener` is taken alone, and the listener is called
//! with no lock held.
//!
//! The timer and the locale are replaced only while `connection` is held, so a command can work on
//! a copy of the timer and put it back once its transaction is committed. Until then others read
//! the timer as it was, and a command that fails leaves no trace in it. Reading the timer waits for
//! no transaction.

use std::collections::BTreeSet;
use std::ops::Deref;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use rusqlite::{Connection, Transaction, TransactionBehavior};

use crate::error::CoreError;
use crate::locale::Locale;
use crate::stats::days::{self, Rules};
use crate::store::checkpoint::Checkpoints;
use crate::store::{self, meta};
use crate::timer::{self, Timer, TimerSettings, TimerState};

pub use crate::rewards::Celebration as CelebrationEvent;
pub use crate::stats::estimates::{
    EstimateMiss, EstimateReport, EstimateSummary, TopicEstimate, WeekTotal,
};
pub use crate::stats::progress::{DayCell, FREEZE_EVERY, MAX_FREEZES, Progress};
pub use crate::store::goals::{Goal, GoalKind};
pub use crate::store::icons::RewardState;
pub use crate::store::sessions::{SessionFilter, SessionPage, SessionRow};
pub use crate::store::settings::{SettingKey, SettingValue, SyncedSettings};
pub use crate::store::tasks::{NewTask, TaskBoard, TaskBucket, TaskList, TaskPatch, TaskRow};
pub use crate::store::timer::{FollowUp, TimerEvent, TimerOutcome};
pub use crate::store::topics::TopicRow;

/// What `Core::open` needs to know about the host.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OpenConfig {
    /// The store's file. It and its folder are made if missing.
    pub db_path: String,
    /// The ID a new store stamps its changes with. An existing store keeps the one it has.
    pub device_id: String,
    /// An IANA name.
    pub time_zone: String,
    /// Used when `time_zone` is not a known name.
    pub utc_offset_seconds: i32,
    /// 1 is Sunday and 7 is Saturday; anything else counts as 1.
    pub first_weekday: u8,
    /// The timer's first reading of the clock.
    pub now_ms: i64,
}

/// A part of the data that views follow.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Area {
    Topics,
    Tasks,
    Sessions,
    Goals,
    Settings,
    Rewards,
    Timer,
}

impl Area {
    /// Whether the area's rows travel in snapshots.
    fn is_synced(self) -> bool {
        match self {
            Area::Topics
            | Area::Tasks
            | Area::Sessions
            | Area::Goals
            | Area::Settings
            | Area::Rewards => true,
            Area::Timer => false,
        }
    }
}

/// Hears which areas a command changed.
pub trait ChangeListener: Send + Sync {
    /// Called on the thread that ran the command, after its changes are saved and with no lock
    /// held, so it may call the core. Each area appears once.
    ///
    /// A notice means "read these again", no more: notices from different threads may arrive in
    /// another order than their changes were saved in. It must not panic; if it does, the panic is
    /// swallowed, since the command itself succeeded.
    fn changed(&self, areas: Vec<Area>);
}

pub struct Core {
    /// Before the connection, as fields are dropped in order.
    checkpoints: Checkpoints,
    /// Only ever replaced before the store is used; see `adopt_device_id`.
    device_id: Mutex<String>,
    connection: Mutex<Connection>,
    locale: Mutex<Locale>,
    timer: Mutex<Timer>,
    listener: Mutex<Option<Arc<dyn ChangeListener>>>,
}

impl Core {
    pub fn open(config: OpenConfig) -> Result<Core, CoreError> {
        let opened = store::open(Path::new(&config.db_path), &config.device_id)?;
        let locale = Locale::new(
            &config.time_zone,
            config.utc_offset_seconds,
            config.first_weekday,
        );
        let timer = Timer::in_zone(locale.time_zone().clone(), config.now_ms);
        Ok(Core {
            checkpoints: Checkpoints::new(config.db_path.into(), opened.log),
            device_id: Mutex::new(opened.device_id),
            connection: Mutex::new(opened.connection),
            locale: Mutex::new(locale),
            timer: Mutex::new(timer),
            listener: Mutex::new(None),
        })
    }

    /// Replaces the time zone, the timer's too, and the first weekday; see `OpenConfig` for the
    /// values. It waits for the connection, so it can take as long as another thread's write.
    pub fn set_locale(&self, time_zone: &str, utc_offset_seconds: i32, first_weekday: u8) {
        let new = Locale::new(time_zone, utc_offset_seconds, first_weekday);
        let areas = {
            let _connection = lock(&self.connection);
            // Held to the end, so the timer and the stats change zones together.
            let mut locale = lock(&self.locale);
            let mut timer = self.timer();
            timer.set_time_zone(new.time_zone().clone());
            *locale = new;
            self.replace_timer(timer)
        };
        self.notify(areas);
    }

    /// Replaces the listener. A notice already on its way may still reach the old one.
    pub fn set_listener(&self, listener: Option<Box<dyn ChangeListener>>) {
        let old = std::mem::replace(&mut *lock(&self.listener), listener.map(Arc::from));
        // Dropped here, with the lock released: dropping it runs the host's code.
        drop(old);
    }

    /// The ID this store stamps its changes with.
    pub fn device_id(&self) -> String {
        lock(&self.device_id).clone()
    }

    /// Replaces the ID of the store if `allow`, which gets the one it has, does not fail.
    pub(crate) fn replace_device_id(
        &self,
        id: &str,
        allow: impl FnOnce(&mut Write<'_>, &str) -> Result<(), CoreError>,
    ) -> Result<(), CoreError> {
        // A command takes the ID before this lock, so one that runs meanwhile could still stamp its
        // change with the old one. None does: this is part of the import, before the store is used.
        let mut connection = lock(&self.connection);
        let old = self.device_id();
        if old == id {
            return Ok(());
        }
        self.transact(&mut connection, |tx| {
            allow(tx, &old)?;
            meta::set(tx, meta::DEVICE_ID, id)
        })?;
        id.clone_into(&mut lock(&self.device_id));
        Ok(())
    }

    /// Moves what was saved from SQLite's log into the store's file, for after a large write. It
    /// takes a while, but holds none of the core's locks.
    pub(crate) fn checkpoint(&self) {
        self.checkpoints.run();
    }

    /// How many transactions have changed a synced row.
    #[cfg(test)]
    pub(crate) fn revision(&self) -> Result<i64, CoreError> {
        self.read(meta::revision)
    }

    /// The pages in SQLite's log as of the last commit, or 0 if all of them are in the store's file.
    #[cfg(test)]
    pub(crate) fn log_length(&self) -> u32 {
        self.checkpoints.log_length()
    }

    /// The locale as it is now. A command takes it once, so its days agree with each other.
    pub(crate) fn locale(&self) -> Locale {
        lock(&self.locale).clone()
    }

    /// Runs `body` on the connection. `body` must not write, which would skip the revision and the
    /// listener, nor call the core: the lock is held.
    pub(crate) fn read<T>(
        &self,
        body: impl FnOnce(&Connection) -> Result<T, CoreError>,
    ) -> Result<T, CoreError> {
        body(&lock(&self.connection))
    }

    /// Runs `body` like `read`, with the day tables up to date. If they are not, they are rebuilt
    /// first, in a transaction of their own that nobody is told of.
    pub(crate) fn read_stats<T>(
        &self,
        now_ms: i64,
        body: impl FnOnce(&Connection, &Rules) -> Result<T, CoreError>,
    ) -> Result<T, CoreError> {
        let mut connection = lock(&self.connection);
        let locale = self.locale();
        let mut rules = Rules::read(&connection, locale.clone())?;
        let is_stale = !days::are_current(&connection, &rules)?;
        if is_stale {
            (rules, _) = self.transact(&mut connection, |tx| {
                // Read again: another connection may have changed the goal or the hour since.
                let rules = Rules::read(tx, locale)?;
                days::rebuild(tx, &rules, now_ms)?;
                Ok(rules)
            })?;
        }
        let value = body(&connection, &rules);
        drop(connection);
        if is_stale {
            self.checkpoints.after_write();
        }
        value
    }

    /// A copy of the timer as the last command left it.
    pub(crate) fn timer(&self) -> Timer {
        lock(&self.timer).clone()
    }

    /// Puts a changed copy of the timer in place and returns the areas to report. Only for a caller
    /// that has held `connection` since it took the copy.
    fn replace_timer(&self, new: Timer) -> BTreeSet<Area> {
        // The clock moves on with every tick, which is no news.
        let shown = |timer: &Timer| TimerState {
            now_ms: 0,
            ..timer.state()
        };
        let mut timer = lock(&self.timer);
        let changed = shown(&timer) != shown(&new);
        *timer = new;
        changed.then_some(Area::Timer).into_iter().collect()
    }

    /// Runs `command` on a copy of the timer, with the settings as they are now. If sessions ended
    /// they are saved, and the copy takes the timer's place only once that is committed: a session
    /// that could not be saved has not ended. Otherwise there is no transaction at all, as a tick a
    /// second should not take the store's write lock. `command` must not write nor call the core.
    pub(crate) fn run_timer(
        &self,
        now_ms: i64,
        command: impl FnOnce(
            &Connection,
            &mut Timer,
            &TimerSettings,
        ) -> Result<Vec<timer::TimerEvent>, CoreError>,
    ) -> Result<TimerOutcome, CoreError> {
        let (outcome, areas, is_saved) = {
            let mut connection = lock(&self.connection);
            let mut timer = self.timer();
            let settings = SyncedSettings::read(&connection)?.timer();
            let events = command(&connection, &mut timer, &settings)?;
            let state = timer.state();
            let ended =
                |event: &timer::TimerEvent| matches!(event, timer::TimerEvent::SessionEnded { .. });
            let is_saved = events.iter().any(ended);
            let (events, areas) = if is_saved {
                self.transact(&mut connection, |tx| {
                    tx.timer = timer;
                    store::timer::save_ended(tx, events, now_ms, &self.device_id(), self.locale())
                })?
            } else {
                let events = events.into_iter().map(Into::into).collect();
                (events, self.replace_timer(timer))
            };
            (TimerOutcome { state, events }, areas, is_saved)
        };
        if is_saved {
            self.checkpoints.after_write();
        }
        self.notify(areas);
        Ok(outcome)
    }

    /// Runs `command` on a copy of the timer and puts it in place without touching the store, so this
    /// works when the store does not.
    pub(crate) fn run_timer_unsaved<T>(&self, command: impl FnOnce(&mut Timer) -> T) -> T {
        let (value, areas) = {
            let _connection = lock(&self.connection);
            let mut timer = self.timer();
            let value = command(&mut timer);
            (value, self.replace_timer(timer))
        };
        self.notify(areas);
        value
    }

    /// Runs `body` in a write transaction. If it returns `Ok` the transaction is committed, the
    /// lock released, and the listener told the areas `body` reported with `Write::changed`, if
    /// any. Reporting a synced area also bumps the revision, once per transaction, so `body` never
    /// does. What `body` does to `Write::timer` counts from the commit on and is reported by itself.
    /// If it fails or panics everything is rolled back and nobody is told. `body` must not call the
    /// core: the lock is held.
    ///
    /// While another process writes this fails as `Busy` after a short wait, before `body` runs.
    pub(crate) fn write<T>(
        &self,
        body: impl FnOnce(&mut Write<'_>) -> Result<T, CoreError>,
    ) -> Result<T, CoreError> {
        let (value, areas) = self.transact(&mut lock(&self.connection), body)?;
        self.checkpoints.after_write();
        self.notify(areas);
        Ok(value)
    }

    /// The part of `write` that needs the connection. Returns the areas to report once it is
    /// released.
    fn transact<T>(
        &self,
        connection: &mut Connection,
        body: impl FnOnce(&mut Write<'_>) -> Result<T, CoreError>,
    ) -> Result<(T, BTreeSet<Area>), CoreError> {
        let mut write = Write {
            tx: connection.transaction_with_behavior(TransactionBehavior::Immediate)?,
            areas: BTreeSet::new(),
            timer: self.timer(),
        };
        let value = body(&mut write)?;
        if write.areas.iter().any(|area| area.is_synced()) {
            meta::bump_revision(&write.tx)?;
        }
        let Write {
            tx,
            mut areas,
            timer,
        } = write;
        tx.commit()?;
        areas.extend(self.replace_timer(timer));
        Ok((value, areas))
    }

    /// Tells the listener, if there is anything to tell. Call it with no lock held.
    fn notify(&self, areas: BTreeSet<Area>) {
        if areas.is_empty() {
            return;
        }
        let listener = lock(&self.listener).clone();
        if let Some(listener) = listener {
            let notify = move || listener.changed(areas.into_iter().collect());
            // The change is saved, so a panic here must not look like a failed command.
            let _ = catch_unwind(AssertUnwindSafe(notify));
        }
    }
}

/// Runs `body`, which only reads, in a transaction, so that all it reads is as of one moment. Without one,
/// another process may write between two statements.
pub(crate) fn together<T>(
    connection: &Connection,
    body: impl FnOnce(&Connection) -> Result<T, CoreError>,
) -> Result<T, CoreError> {
    // Unchecked only in that it does not see to it that there is none open yet.
    let tx = connection.unchecked_transaction()?;
    body(&tx)
}

/// An open write transaction. It derefs to the connection, so statements run on it directly.
pub(crate) struct Write<'c> {
    tx: Transaction<'c>,
    areas: BTreeSet<Area>,
    /// A copy of the timer, which takes its place when the transaction is committed.
    pub(crate) timer: Timer,
}

impl Write<'_> {
    /// Reports that rows of `area` changed. Call it only when they did: every report reaches the
    /// listener once the transaction is committed.
    pub(crate) fn changed(&mut self, area: Area) {
        self.areas.insert(area);
    }
}

impl Deref for Write<'_> {
    type Target = Connection;

    fn deref(&self) -> &Connection {
        &self.tx
    }
}

/// A panic elsewhere must not take the core down with it. What the locks guard stays sound: an
/// unfinished transaction rolls back as the panic passes, and the rest is replaced whole.
fn lock<T: ?Sized>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::thread;
    use std::time::{Duration, Instant};

    use super::*;
    use crate::store::testing::{Place, at};

    const DAY: i64 = 24 * 3_600_000;

    /// Who can wait for another process runs its command again, as `CoreStore.waiting` does in the app.
    /// The others get at the connection in between.
    #[test]
    fn who_waits_for_another_process_does_not_hold_the_others_up() {
        let place = Place::new();
        let core = place.open_utc();
        let now = at("2026-11-25T12:00");
        core.timer_start(None, now).unwrap();
        let other = place.raw();
        other.execute_batch("BEGIN IMMEDIATE").unwrap();
        let tries = AtomicUsize::new(0);
        thread::scope(|scope| {
            let waiting = scope.spawn(|| {
                let start = Instant::now();
                loop {
                    tries.fetch_add(1, Ordering::Relaxed);
                    match core.set_goal(GoalKind::Sessions, 3, now) {
                        Err(CoreError::Busy) if start.elapsed() < Duration::from_secs(20) => {
                            thread::sleep(Duration::from_millis(100));
                        }
                        result => break result,
                    }
                }
            });
            let mut longest = Duration::ZERO;
            for n in 0..20 {
                let start = Instant::now();
                core.timer_tick(now + n).unwrap();
                core.topics().unwrap();
                longest = longest.max(start.elapsed());
                thread::sleep(Duration::from_millis(70));
            }
            println!("the longest wait: {longest:?}");
            // One short wait, with room for a slow machine.
            assert!(longest < Duration::from_millis(600), "{longest:?}");
            assert!(tries.load(Ordering::Relaxed) > 1);
            assert!(!waiting.is_finished());
            other.execute_batch("ROLLBACK").unwrap();
            assert_eq!(waiting.join().unwrap(), Ok(()));
        });
        assert_eq!(core.current_goal().unwrap().target, 3);
    }

    /// In WAL mode no lock another process can take keeps a read out while the store is open.
    #[test]
    fn a_read_waits_for_no_other_process() {
        let place = Place::new();
        let core = place.open_utc();
        let now = at("2026-11-25T12:00");
        core.progress(now).unwrap();
        // Any wait would be an error at once.
        let impatient = |c: &Connection| c.busy_timeout(Duration::ZERO).unwrap();
        impatient(&lock(&core.connection));
        let reads = || {
            core.topics().unwrap();
            core.task_list(None, true, now).unwrap();
            core.progress_with_days(7, now).unwrap();
            core.timer_tick(now).unwrap();
        };
        for begin in ["BEGIN IMMEDIATE", "BEGIN EXCLUSIVE"] {
            let other = place.raw();
            other.execute_batch(begin).unwrap();
            meta::set(&other, "test", begin).unwrap();
            reads();
            assert_eq!(core.write(|_| Ok(())), Err(CoreError::Busy), "{begin}");
        }
        // Nor can it have the file for itself.
        let other = place.raw();
        impatient(&other);
        let alone = "PRAGMA locking_mode = EXCLUSIVE; BEGIN EXCLUSIVE; COMMIT;";
        assert!(other.execute_batch(alone).is_err());
        reads();
        drop(other);

        // A checkpoint that keeps writers out, while it waits for a reader of the log as it was.
        core.write(|tx| meta::set(tx, "test", "before")).unwrap();
        let reader = place.raw();
        reader
            .execute_batch("BEGIN; SELECT count(*) FROM meta;")
            .unwrap();
        core.write(|tx| meta::set(tx, "test", "after")).unwrap();
        let other = place.raw();
        other.busy_timeout(Duration::from_secs(20)).unwrap();
        thread::scope(|scope| {
            let checkpoint = scope.spawn(move || {
                other.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |row| {
                    row.get::<_, i64>(0)
                })
            });
            while core.write(|_| Ok(())).is_ok() {
                thread::yield_now();
            }
            reads();
            assert!(!checkpoint.is_finished());
            drop(reader);
            assert_eq!(checkpoint.join().unwrap(), Ok(0));
        });
        reads();
    }

    /// Another process writes between two statements.
    #[test]
    fn reads_together_are_as_of_one_moment() {
        let place = Place::new();
        let core = place.open_utc();
        let other = place.raw();
        let value = |c: &Connection| meta::get(c, "test").unwrap();
        core.read(|c| {
            together(c, |c| {
                assert_eq!(value(c), None);
                meta::set(&other, "test", "1").unwrap();
                assert_eq!(value(c), None);
                Ok(())
            })?;
            assert_eq!(value(c).as_deref(), Some("1"));
            Ok(())
        })
        .unwrap();
        // It is over, so a write can follow.
        assert_eq!(core.write(|_| Ok(())), Ok(()));
    }

    thread_local! {
        /// The connection that holds the write lock until the core waits for it.
        static OTHER: RefCell<Option<Connection>> = const { RefCell::new(None) };
    }

    /// The goal changes while the rebuild waits for the store's write lock: SQLite calls the busy
    /// handler, on this very thread, when it finds the lock taken.
    #[test]
    fn a_rebuild_goes_by_the_goal_of_its_own_transaction() {
        let place = Place::new();
        let core = place.open_utc();
        let now = at("2026-11-25T12:00");
        core.set_goal(GoalKind::Sessions, 5, now - 9 * DAY).unwrap();
        core.write(|tx| {
            for n in 0..3 {
                tx.execute(
                    "INSERT INTO sessions VALUES (?1, 'focus', ?2, ?2, 600, 1, NULL, NULL, 1,
                                                  'other', 0)",
                    (n.to_string(), now - n * DAY),
                )?;
            }
            days::forget(tx)
        })
        .unwrap();
        let other = place.raw();
        other
            .execute_batch("BEGIN IMMEDIATE; UPDATE goals SET target = 1;")
            .unwrap();
        OTHER.set(Some(other));
        lock(&core.connection)
            .busy_handler(Some(|_| {
                let other = OTHER.take();
                other.is_some_and(|other| other.execute_batch("COMMIT").is_ok())
            }))
            .unwrap();

        assert_eq!(core.progress(now).unwrap().streak_current, 3);
        assert!(OTHER.take().is_none(), "the rebuild did not wait");
        // And what it saved is right for the next one.
        assert_eq!(core.progress(now).unwrap().streak_current, 3);
    }

    /// A tick or a view must not pay for what another command wrote.
    #[test]
    fn only_a_command_that_wrote_does_a_checkpoint() {
        let place = Place::new();
        let core = place.open_utc();
        let now = at("2026-11-25T12:00");
        core.progress(now).unwrap();
        // Past `write`, as if its command had not come to its checkpoint yet.
        let text = "x".repeat(6_000 * 4_096);
        meta::set(&lock(&core.connection), "long", &text).unwrap();
        let long = core.log_length();
        assert!(long >= 6_000);

        core.timer_tick(now).unwrap();
        core.timer_start(None, now).unwrap();
        core.timer_tick(now + 1_000).unwrap();
        core.progress(now).unwrap();
        assert_eq!(core.log_length(), long);

        // This one saves a session.
        core.timer_tick(now + DAY).unwrap();
        assert_eq!(core.log_length(), 0);
    }

    #[test]
    fn a_view_that_rebuilds_its_days_does_a_checkpoint() {
        let place = Place::new();
        let core = place.open_utc();
        let text = "x".repeat(6_000 * 4_096);
        {
            let connection = lock(&core.connection);
            meta::set(&connection, "long", &text).unwrap();
            days::forget(&connection).unwrap();
        }
        core.progress(at("2026-11-25T12:00")).unwrap();
        assert_eq!(core.log_length(), 0);
    }
}
