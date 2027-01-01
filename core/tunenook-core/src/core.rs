//! `Core`: one open store, the locale its days are counted in, and the listener that hears about
//! changes.

use std::collections::BTreeSet;
use std::ops::Deref;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use rusqlite::{Connection, Transaction, TransactionBehavior};

use crate::error::CoreError;
use crate::locale::Locale;
use crate::store::{self, meta};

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
    device_id: String,
    connection: Mutex<Connection>,
    locale: Mutex<Locale>,
    listener: Mutex<Option<Arc<dyn ChangeListener>>>,
}

impl Core {
    pub fn open(config: OpenConfig) -> Result<Core, CoreError> {
        let (connection, device_id) = store::open(Path::new(&config.db_path), &config.device_id)?;
        Ok(Core {
            device_id,
            connection: Mutex::new(connection),
            locale: Mutex::new(Locale::new(
                &config.time_zone,
                config.utc_offset_seconds,
                config.first_weekday,
            )),
            listener: Mutex::new(None),
        })
    }

    /// Replaces the time zone and the first weekday; see `OpenConfig` for the values.
    pub fn set_locale(&self, time_zone: &str, utc_offset_seconds: i32, first_weekday: u8) {
        *lock(&self.locale) = Locale::new(time_zone, utc_offset_seconds, first_weekday);
    }

    /// Replaces the listener. A notice already on its way may still reach the old one.
    pub fn set_listener(&self, listener: Option<Box<dyn ChangeListener>>) {
        let old = std::mem::replace(&mut *lock(&self.listener), listener.map(Arc::from));
        // Dropped here, with the lock released: dropping it runs the host's code.
        drop(old);
    }

    /// The ID this store stamps its changes with.
    pub fn device_id(&self) -> String {
        self.device_id.clone()
    }

    /// How many transactions have changed a synced row.
    #[cfg_attr(not(test), expect(dead_code, reason = "for the sync pass to come"))]
    pub(crate) fn revision(&self) -> Result<i64, CoreError> {
        self.read(meta::revision)
    }

    /// The locale as it is now. A command takes it once, so its days agree with each other.
    #[cfg_attr(not(test), expect(dead_code, reason = "for the commands to come"))]
    pub(crate) fn locale(&self) -> Locale {
        lock(&self.locale).clone()
    }

    /// Runs `body` on the connection. `body` must not write, which would skip the revision and the
    /// listener, nor call the core: the lock is held.
    #[cfg_attr(not(test), expect(dead_code, reason = "for the queries to come"))]
    pub(crate) fn read<T>(
        &self,
        body: impl FnOnce(&Connection) -> Result<T, CoreError>,
    ) -> Result<T, CoreError> {
        body(&lock(&self.connection))
    }

    /// Runs `body` in a write transaction. If it returns `Ok` the transaction is committed, the
    /// lock released, and the listener told the areas `body` reported with `Write::changed`, if
    /// any. Reporting a synced area also bumps the revision, once per transaction, so `body` never
    /// does. If it fails or panics everything is rolled back and nobody is told. `body` must not
    /// call the core: the lock is held.
    #[cfg_attr(not(test), expect(dead_code, reason = "for the commands to come"))]
    pub(crate) fn write<T>(
        &self,
        body: impl FnOnce(&mut Write<'_>) -> Result<T, CoreError>,
    ) -> Result<T, CoreError> {
        let (value, areas) = {
            let mut connection = lock(&self.connection);
            let mut write = Write {
                tx: connection.transaction_with_behavior(TransactionBehavior::Immediate)?,
                areas: BTreeSet::new(),
            };
            let value = body(&mut write)?;
            if write.areas.iter().any(|area| area.is_synced()) {
                meta::bump_revision(&write.tx)?;
            }
            write.tx.commit()?;
            (value, write.areas)
        };
        if !areas.is_empty() {
            let listener = lock(&self.listener).clone();
            if let Some(listener) = listener {
                let notify = move || listener.changed(areas.into_iter().collect());
                // The change is saved, so a panic here must not look like a failed command.
                let _ = catch_unwind(AssertUnwindSafe(notify));
            }
        }
        Ok(value)
    }
}

/// An open write transaction. It derefs to the connection, so statements run on it directly.
pub(crate) struct Write<'c> {
    tx: Transaction<'c>,
    areas: BTreeSet<Area>,
}

impl Write<'_> {
    /// Reports that rows of `area` changed. Call it only when they did: every report reaches the
    /// listener once the transaction is committed.
    #[cfg_attr(not(test), expect(dead_code, reason = "for the commands to come"))]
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
