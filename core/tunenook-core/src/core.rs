//! `Core`: one open store, the locale its days are counted in, and the listener that hears about
//! changes.

use std::collections::BTreeSet;
use std::ops::Deref;
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use rusqlite::{Connection, Transaction, TransactionBehavior};

use crate::error::CoreError;
use crate::locale::Locale;
use crate::store;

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

/// Hears which areas a command changed.
pub trait ChangeListener: Send + Sync {
    /// Called on the thread that ran the command, after its changes are saved and with no lock
    /// held, so it may call the core. Each area appears once.
    fn changed(&self, areas: Vec<Area>);
}

pub struct Core {
    connection: Mutex<Connection>,
    locale: Mutex<Locale>,
    listener: Mutex<Option<Arc<dyn ChangeListener>>>,
}

impl Core {
    pub fn open(config: OpenConfig) -> Result<Core, CoreError> {
        let connection = store::open(Path::new(&config.db_path), &config.device_id)?;
        Ok(Core {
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

    /// The locale as it is now. A command takes it once, so its days agree with each other.
    #[cfg_attr(not(test), expect(dead_code, reason = "for the commands to come"))]
    pub(crate) fn locale(&self) -> Locale {
        lock(&self.locale).clone()
    }

    /// Runs `body` on the connection. `body` must not call the core: the lock is held.
    #[cfg_attr(not(test), expect(dead_code, reason = "for the queries to come"))]
    pub(crate) fn read<T>(
        &self,
        body: impl FnOnce(&Connection) -> Result<T, CoreError>,
    ) -> Result<T, CoreError> {
        body(&lock(&self.connection))
    }

    /// Runs `body` in a write transaction. If it returns `Ok` the transaction is committed, the
    /// lock released, and the listener told the areas `body` reported with `Write::changed`, if
    /// any. If it fails or panics everything is rolled back and nobody is told. `body` must not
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
            write.tx.commit()?;
            (value, write.areas)
        };
        if !areas.is_empty() {
            let listener = lock(&self.listener).clone();
            if let Some(listener) = listener {
                listener.changed(areas.into_iter().collect());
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
