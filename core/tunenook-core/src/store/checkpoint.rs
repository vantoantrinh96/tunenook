//! Moving what was saved from SQLite's log (the WAL) into the store's file.
//!
//! SQLite does this by itself in the command that makes the log long enough, which then waits for
//! the disk while it holds the core's connection. So that is turned off, and it is done here: over a
//! connection of its own, on a thread of its own. A checkpoint of the kind used (`PASSIVE`) takes no
//! lock that a reader or a writer needs, so commands go on while it runs.
//!
//! One wait remains in a command, of some 4 ms: the first to write after a checkpoint has moved
//! everything starts the log over, and SQLite makes sure of the new log's header before it goes on.
//! That is what `checkpoint_fullfsync` asks for, and without it a power cut could corrupt the store.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex, PoisonError, TryLockError};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use rusqlite::{Connection, OpenFlags};

use crate::error::CoreError;

/// How many pages of 4 KiB the log may have before a checkpoint is due.
const DUE: u32 = 1_000;

/// And before a command waits for the checkpoint, after it let go of the core's connection. Without
/// this, commands that follow each other without a pause could keep the log growing: it only starts
/// over when a command finds all of it in the store's file.
const TOO_LONG: u32 = 4 * DUE;

/// The pages in the log as of the last commit.
#[derive(Clone, Default)]
pub(crate) struct LogLength(Arc<AtomicU32>);

impl LogLength {
    /// Has SQLite tell the length after each commit, in place of its own checkpoints.
    pub(super) fn follow(&self, connection: &mut Connection) -> Result<(), CoreError> {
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
}

/// Waits for a checkpoint in progress when it is dropped. Drop it before the core's connection, so
/// that one is the last and removes the log.
pub(crate) struct Checkpoints {
    path: PathBuf,
    log: LogLength,
    running: Mutex<Option<JoinHandle<()>>>,
}

impl Checkpoints {
    pub(crate) fn new(path: PathBuf, log: LogLength) -> Self {
        Self {
            path,
            log,
            running: Mutex::new(None),
        }
    }

    /// Starts a checkpoint if one is due. Call it after every commit, without the core's connection.
    pub(crate) fn after_write(&self) {
        let pages = self.log.get();
        if pages >= TOO_LONG {
            self.run();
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
        let path = self.path.clone();
        // Nothing is lost if it fails or finds no thread: the next write tries again.
        *running = thread::Builder::new()
            .spawn(move || drop(checkpoint(&path)))
            .ok();
    }

    /// Does one now, and waits for it.
    pub(crate) fn run(&self) {
        let mut running = self.running.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(thread) = running.take() {
            let _ = thread.join();
        }
        let _ = checkpoint(&self.path);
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

/// Gives up at once on what others are using.
fn checkpoint(path: &Path) -> Result<(), CoreError> {
    let connection = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    connection.busy_timeout(Duration::ZERO)?;
    super::sync_safely(&connection)?;
    connection.query_row("PRAGMA wal_checkpoint(PASSIVE)", [], |_| Ok(()))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::fs;

    use rusqlite::Connection;

    use super::*;
    use crate::core::Core;
    use crate::store::testing::{DEVICE, Place, strings};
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
