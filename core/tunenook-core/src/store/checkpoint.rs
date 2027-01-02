//! Moving what was saved from SQLite's log (the WAL) into the store's file.
//!
//! SQLite does this by itself in the command that makes the log long enough, which then waits for
//! the disk while it holds the core's connection. So that is turned off, and it is done here: over a
//! connection of its own, on a thread of its own. A checkpoint of the usual kind (`PASSIVE`) takes no
//! lock that a reader or a writer needs, so commands go on while it runs. It misses what they commit
//! meanwhile, though, so if the log is far too long one that keeps writers out (`FULL`) follows.
//!
//! The first write after a checkpoint has moved everything starts the log over, and SQLite makes sure
//! of the new log's header before it goes on, which takes some 4 ms. That is what
//! `checkpoint_fullfsync` asks for, and without it a power cut could corrupt the store. So the
//! checkpoint makes that write itself, unless a command comes first.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, TryLockError};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use rusqlite::{Connection, OpenFlags, TransactionBehavior};

use crate::error::CoreError;

/// How many pages of 4 KiB the log may have before a checkpoint is due.
const DUE: u32 = 1_000;

/// And before a command waits for the checkpoint, after it let go of the core's connection. Without
/// this, commands that follow each other without a pause could keep the log growing: it only starts
/// over when a command finds all of it in the store's file.
const TOO_LONG: u32 = 4 * DUE;

/// How long the checkpoint that keeps writers out waits for the ones at work. If that is not enough,
/// the next write tries again.
const PATIENCE: Duration = Duration::from_millis(100);

/// The pages in the log as of the last commit, or 0 once all of them are in the store's file.
#[derive(Clone, Default)]
pub(crate) struct LogLength(Arc<AtomicU32>);

impl LogLength {
    /// Has SQLite tell the length after each commit, in place of its own checkpoints.
    pub(super) fn follow(&self, connection: &mut Connection) -> Result<(), CoreError> {
        // The hook takes the place of SQLite's own checkpoints, so this only says it once more.
        connection.pragma_update(None, "wal_autocheckpoint", 0)?;
        let pages = self.0.clone();
        connection.wal_hook(Some(move |_: &mut _, length| {
            pages.store(u32::try_from(length).unwrap_or(u32::MAX), Ordering::Relaxed);
            Ok(())
        }))?;
        Ok(())
    }

    fn get(&self) -> u32 {
        self.0.load(Ordering::Relaxed)
    }

    /// Notes that the first `pages` are in the store's file. If there was a commit since, its length
    /// stays.
    fn is_moved(&self, pages: u32) {
        let _ = (self.0).compare_exchange(pages, 0, Ordering::Relaxed, Ordering::Relaxed);
    }
}

/// Waits for a checkpoint in progress when it is dropped. Drop it before the core's connection, so
/// that one is the last and removes the log.
pub(crate) struct Checkpoints {
    path: PathBuf,
    log: LogLength,
    running: Mutex<Option<JoinHandle<()>>>,
}

impl Checkpoints {
    #[cfg(test)]
    pub(crate) fn log_length(&self) -> u32 {
        self.log.get()
    }

    pub(crate) fn new(path: PathBuf, log: LogLength) -> Self {
        Self {
            path,
            log,
            running: Mutex::new(None),
        }
    }

    /// Starts a checkpoint if one is due. Call it after every commit, without the core's connection,
    /// and only then: who has not written should not wait for it.
    pub(crate) fn after_write(&self) {
        let pages = self.log.get();
        if pages >= TOO_LONG {
            let _running = self.wait();
            // Unless the one it waited for was enough.
            if self.log.get() >= TOO_LONG {
                let _ = checkpoint(&self.path, &self.log);
            }
        } else if pages >= DUE {
            self.start();
        }
    }

    fn start(&self) {
        let mut running = match self.running.try_lock() {
            Ok(running) => running,
            Err(TryLockError::Poisoned(poisoned)) => poisoned.into_inner(),
            // Another thread is at it.
            Err(TryLockError::WouldBlock) => return,
        };
        if running.as_ref().is_some_and(|thread| !thread.is_finished()) {
            return;
        }
        let (path, log) = (self.path.clone(), self.log.clone());
        // Nothing is lost if it fails or finds no thread: the next write tries again.
        *running = thread::Builder::new()
            .spawn(move || drop(checkpoint(&path, &log)))
            .ok();
    }

    /// Does one now, and waits for it.
    pub(crate) fn run(&self) {
        let _running = self.wait();
        let _ = checkpoint(&self.path, &self.log);
    }

    /// Waits for the one in progress. There is no other while the guard is held.
    fn wait(&self) -> MutexGuard<'_, Option<JoinHandle<()>>> {
        let mut running = self.running.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(thread) = running.take() {
            let _ = thread.join();
        }
        running
    }
}

impl Drop for Checkpoints {
    fn drop(&mut self) {
        let running = self
            .running
            .get_mut()
            .unwrap_or_else(PoisonError::into_inner);
        if let Some(thread) = running.take() {
            let _ = thread.join();
        }
    }
}

/// Gives up at once on what others are using, unless the log is far too long.
fn checkpoint(path: &Path, log: &LogLength) -> Result<(), CoreError> {
    let mut connection = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    connection.busy_timeout(Duration::ZERO)?;
    super::sync_safely(&connection)?;
    move_log(&connection, "PASSIVE", log)?;
    if log.get() >= TOO_LONG {
        // Little is left to move, so commands are not kept out for long.
        connection.busy_timeout(PATIENCE)?;
        move_log(&connection, "FULL", log)?;
        connection.busy_timeout(Duration::ZERO)?;
    }
    start_over(&mut connection, log)
}

/// Both numbers in SQLite's answer are as of its start: what was committed meanwhile shows only in
/// the length the hook noted.
fn move_log(connection: &Connection, kind: &str, log: &LogLength) -> Result<(), CoreError> {
    let sql = format!("PRAGMA wal_checkpoint({kind})");
    let (pages, moved): (u32, u32) =
        connection.query_row(&sql, [], |row| Ok((row.get(1)?, row.get(2)?)))?;
    if pages == moved {
        log.is_moved(pages);
    }
    Ok(())
}

/// Makes the write that starts the log over, if all of it was moved. It sets the schema version to
/// what it is: SQLite writes that page even so, and no table, trigger or revision has a part in it.
fn start_over(connection: &mut Connection, log: &LogLength) -> Result<(), CoreError> {
    if log.get() > 0 {
        return Ok(());
    }
    let tx = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
    // A command may have come first; nobody else writes from here on.
    if log.get() == 0 {
        let version: i32 = tx.query_row("PRAGMA user_version", [], |row| row.get(0))?;
        tx.pragma_update(None, "user_version", version)?;
    }
    tx.commit()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::fs;

    use rusqlite::Connection;

    use super::*;
    use crate::core::Core;
    use crate::store::testing::{DEVICE, Place, listen, strings};
    use crate::store::{self, Opened, meta};

    const PAGE: u64 = 4_096;

    fn log_size(place: &Place) -> u64 {
        fs::metadata(place.path.with_extension("sqlite-wal")).map_or(0, |file| file.len())
    }

    /// Text of about `pages` pages.
    fn text(pages: u32) -> String {
        "x".repeat(pages as usize * PAGE as usize)
    }

    /// What the store's file has without its log.
    fn is_in_the_file(place: &Place, key: &str) -> bool {
        let copy = place.path.with_extension("copy");
        fs::copy(&place.path, &copy).unwrap();
        strings(&Connection::open(copy).unwrap(), "SELECT key FROM meta").contains(&key.to_owned())
    }

    #[test]
    fn a_checkpoint_starts_when_the_log_is_long() {
        let place = Place::new();
        let Opened {
            connection, log, ..
        } = store::open(&place.path, DEVICE).unwrap();
        let checkpoints = Checkpoints::new(place.path.clone(), log.clone());
        checkpoints.run();
        meta::set(&connection, "short", &text(DUE / 2)).unwrap();
        assert!((DUE / 2..DUE).contains(&log.get()));
        checkpoints.after_write();
        assert!(checkpoints.running.lock().unwrap().is_none());
        assert!(!is_in_the_file(&place, "short"));

        meta::set(&connection, "long", &text(DUE)).unwrap();
        assert!((DUE..TOO_LONG).contains(&log.get()));
        // While another thread sees to it, nobody waits.
        let running = checkpoints.running.lock().unwrap();
        checkpoints.after_write();
        drop(running);
        assert!(!is_in_the_file(&place, "long"));
        checkpoints.after_write();
        let running = checkpoints.running.lock().unwrap().take().unwrap();
        running.join().unwrap();
        assert!(is_in_the_file(&place, "long"));
        // The log starts over.
        meta::set(&connection, "next", "1").unwrap();
        assert!(log.get() < 10);

        // Far too long: the caller waits.
        meta::set(&connection, "longest", &text(TOO_LONG)).unwrap();
        checkpoints.after_write();
        assert!(is_in_the_file(&place, "longest"));
    }

    #[test]
    fn the_log_does_not_grow_without_end() {
        let place = Place::new();
        let core = place.open().unwrap();
        let mut longest = 0;
        for n in 0..50_000 {
            core.write(|tx| meta::set(tx, "test", &n.to_string()))
                .unwrap();
            if n % 500 == 0 {
                longest = longest.max(log_size(&place));
            }
        }
        // At least a page each, and 24 bytes around it.
        let limit = u64::from(TOO_LONG + 10) * (PAGE + 24);
        assert!(longest.max(log_size(&place)) < limit, "{longest}");
    }

    /// A checkpoint that leaves writers alone misses what they commit meanwhile, so with two of them
    /// it may never find the log at rest.
    #[test]
    fn the_log_does_not_grow_without_end_under_two_writers() {
        let place = Place::new();
        let core = place.open().unwrap();
        thread::scope(|scope| {
            for key in ["one", "two"] {
                let core = &core;
                scope.spawn(move || {
                    // Writing what is there already would write no page.
                    let texts = [text(4), text(4).replace('x', "y")];
                    for text in texts.iter().cycle().take(3_000) {
                        core.write(|tx| meta::set(tx, key, text)).unwrap();
                        thread::sleep(Duration::from_millis(1));
                    }
                });
            }
        });
        // Over 24,000 pages were written. The file never shrinks while the store is open, so its
        // size is that of the longest log.
        let pages = log_size(&place) / (PAGE + 24);
        assert!(pages < u64::from(2 * TOO_LONG), "{pages}");
    }

    /// What the usual checkpoint cannot move, here for a reader that still needs the log as it was,
    /// the next one waits for.
    #[test]
    fn a_log_far_too_long_is_moved_whole() {
        // Again if the machine is so busy that the reader takes longer than the checkpoint waits.
        let is_moved = (0..3).any(|_| {
            let place = Place::new();
            let core = place.open().unwrap();
            let reader = place.raw();
            reader.execute_batch("BEGIN").unwrap();
            strings(&reader, "SELECT key FROM meta");
            thread::scope(|scope| {
                let core = &core;
                scope.spawn(move || {
                    // Until the write is saved and its checkpoint has begun.
                    while core.log_length() < TOO_LONG {
                        thread::yield_now();
                    }
                    thread::sleep(PATIENCE / 2);
                    drop(reader);
                });
                core.write(|tx| meta::set(tx, "long", &text(TOO_LONG)))
                    .unwrap();
            });
            core.log_length() == 0 && is_in_the_file(&place, "long")
        });
        assert!(is_moved);
    }

    /// SQLite's answer does not say that there was a commit since the checkpoint began.
    #[test]
    fn a_commit_during_a_checkpoint_keeps_its_length() {
        let log = LogLength::default();
        log.0.store(TOO_LONG + 1, Ordering::Relaxed);
        log.is_moved(TOO_LONG);
        assert_eq!(log.get(), TOO_LONG + 1);
        log.is_moved(TOO_LONG + 1);
        assert_eq!(log.get(), 0);
    }

    /// The log's salt, which changes when it starts over.
    fn salt(place: &Place) -> Vec<u8> {
        fs::read(place.path.with_extension("sqlite-wal")).unwrap()[16..24].to_vec()
    }

    #[test]
    fn a_checkpoint_starts_the_log_over_and_changes_nothing() {
        let place = Place::new();
        let core = place.open().unwrap();
        core.write(|tx| meta::set(tx, "some", &text(10))).unwrap();
        let heard = listen(&core);
        let everything = || {
            let meta = "SELECT key || ' ' || value FROM meta ORDER BY key";
            let version = "SELECT CAST(user_version AS TEXT) FROM pragma_user_version";
            core.read(|c| Ok((strings(c, meta), strings(c, version))))
                .unwrap()
        };
        let (salt_before, before) = (salt(&place), everything());
        core.checkpoint();
        assert_ne!(salt(&place), salt_before);
        assert_eq!(everything(), before);
        assert!(heard.take().is_empty());
    }

    #[test]
    fn a_complete_checkpoint_resets_the_length() {
        let place = Place::new();
        let core = place.open().unwrap();
        core.write(|tx| meta::set(tx, "long", &text(TOO_LONG + DUE)))
            .unwrap();
        assert!(is_in_the_file(&place, "long"));
        assert_eq!(core.log_length(), 0);
    }

    /// Without the core's own checkpoints there are none: SQLite does not do one in a command.
    #[test]
    fn sqlite_does_no_checkpoint_by_itself() {
        let place = Place::new();
        let Opened {
            connection, log, ..
        } = store::open(&place.path, DEVICE).unwrap();
        // The tables, so the copy of the file has them.
        Checkpoints::new(place.path.clone(), log.clone()).run();
        meta::set(&connection, "long", &text(2 * DUE)).unwrap();
        meta::set(&connection, "next", "1").unwrap();
        assert!(log.get() > 2 * DUE);
        assert!(!is_in_the_file(&place, "long"));
    }

    #[test]
    fn closing_the_store_waits_for_its_checkpoint() {
        let place = Place::new();
        for _ in 0..5 {
            let core: Core = place.open().unwrap();
            core.write(|tx| meta::set(tx, "long", &text(DUE))).unwrap();
            drop(core);
            // The last connection to close removes it.
            assert!(!place.path.with_extension("sqlite-wal").exists());
        }
    }
}
