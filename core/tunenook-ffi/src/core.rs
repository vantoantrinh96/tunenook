//! The open store across the bridge. What it does is in `store`, `stats` and `sync`, by domain.

use std::fmt;
use std::sync::Arc;

use tunenook_core::core;
use tunenook_core::error;

/// What can go wrong in the store: the core's `CoreError`, every variant of it.
#[derive(Debug, PartialEq, uniffi::Error)]
pub enum CoreError {
    /// `id` is not in the IANA time zone database.
    UnknownTimeZone { id: String },
    /// The store could not be read or written. `reason` is for logs: it holds neither stored
    /// values nor file paths.
    Database { reason: String },
    /// No live record has the given ID.
    NotFound,
    /// An argument is not acceptable.
    Invalid { reason: String },
    /// The store is in use: by another process that writes, or by the checkpoint of this one.
    Busy,
    /// A focus session on the task, or on a task of the topic, is in progress. Stop it first.
    TaskInUse,
    /// The data of the version before the core could not be taken over.
    Import { reason: String },
    /// A snapshot file could not be read.
    Snapshot { reason: String },
    /// The store was written by a newer version of the app.
    SchemaTooNew,
}

impl fmt::Display for CoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnknownTimeZone { id } => write!(f, "unknown time zone: {id}"),
            Self::Database { reason } => write!(f, "the store could not be used: {reason}"),
            Self::NotFound => write!(f, "not found"),
            Self::Invalid { reason } => write!(f, "invalid: {reason}"),
            Self::Busy => write!(f, "the store is busy"),
            Self::TaskInUse => write!(f, "a focus session on the task is in progress"),
            Self::Import { reason } => write!(f, "import failed: {reason}"),
            Self::Snapshot { reason } => write!(f, "bad snapshot: {reason}"),
            Self::SchemaTooNew => write!(f, "the store was written by a newer version"),
        }
    }
}

impl std::error::Error for CoreError {}

impl From<error::CoreError> for CoreError {
    fn from(error: error::CoreError) -> Self {
        match error {
            error::CoreError::UnknownTimeZone { id } => Self::UnknownTimeZone { id },
            error::CoreError::Database { reason } => Self::Database { reason },
            error::CoreError::NotFound => Self::NotFound,
            error::CoreError::Invalid { reason } => Self::Invalid { reason },
            error::CoreError::Busy => Self::Busy,
            error::CoreError::TaskInUse => Self::TaskInUse,
            error::CoreError::Import { reason } => Self::Import { reason },
            error::CoreError::Snapshot { reason } => Self::Snapshot { reason },
            error::CoreError::SchemaTooNew => Self::SchemaTooNew,
        }
    }
}

/// What `Core.open` needs to know about the host.
#[derive(uniffi::Record)]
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

impl From<OpenConfig> for core::OpenConfig {
    fn from(config: OpenConfig) -> Self {
        Self {
            db_path: config.db_path,
            device_id: config.device_id,
            time_zone: config.time_zone,
            utc_offset_seconds: config.utc_offset_seconds,
            first_weekday: config.first_weekday,
            now_ms: config.now_ms,
        }
    }
}

/// A part of the data that views follow.
#[derive(Clone, Copy, Debug, PartialEq, uniffi::Enum)]
pub enum Area {
    Topics,
    Tasks,
    Sessions,
    Goals,
    Settings,
    Rewards,
    Timer,
}

impl From<core::Area> for Area {
    fn from(area: core::Area) -> Self {
        match area {
            core::Area::Topics => Self::Topics,
            core::Area::Tasks => Self::Tasks,
            core::Area::Sessions => Self::Sessions,
            core::Area::Goals => Self::Goals,
            core::Area::Settings => Self::Settings,
            core::Area::Rewards => Self::Rewards,
            core::Area::Timer => Self::Timer,
        }
    }
}

/// Hears which areas a command changed.
#[uniffi::export(with_foreign)]
pub trait ChangeListener: Send + Sync {
    /// Called on the thread that ran the command, after its changes are saved and with no lock
    /// held, so it may call the core. Each area appears once. It means "read these again", no more:
    /// notices from different threads may arrive in another order than their changes were saved in.
    fn changed(&self, areas: Vec<Area>);
}

struct Listener(Arc<dyn ChangeListener>);

impl core::ChangeListener for Listener {
    fn changed(&self, areas: Vec<core::Area>) {
        self.0.changed(areas.into_iter().map(Into::into).collect());
    }
}

/// One open store and the focus timer. Any thread may call it. A call waits while another thread
/// writes. While another process does, a command that writes fails as `Busy` after a quarter of a second
/// and has changed nothing. Who can wait longer, which the main thread can't, calls it again after a
/// pause: that lets other threads in, where a longer wait in here would keep them out.
#[derive(uniffi::Object)]
pub struct Core {
    pub(crate) inner: core::Core,
}

#[uniffi::export]
impl Core {
    #[uniffi::constructor]
    pub fn open(config: OpenConfig) -> Result<Arc<Self>, CoreError> {
        let inner = core::Core::open(config.into())?;
        Ok(Arc::new(Self { inner }))
    }

    /// The ID this store stamps its changes with.
    pub fn device_id(&self) -> String {
        self.inner.device_id()
    }

    /// Replaces the time zone, the timer's too, and the first weekday; see `OpenConfig` for the
    /// values. It waits for another thread's write.
    pub fn set_locale(&self, time_zone: String, utc_offset_seconds: i32, first_weekday: u8) {
        self.inner
            .set_locale(&time_zone, utc_offset_seconds, first_weekday);
    }

    /// Replaces the listener. A notice already on its way may still reach the old one.
    pub fn set_listener(&self, listener: Option<Arc<dyn ChangeListener>>) {
        self.inner.set_listener(
            listener.map(|listener| Box::new(Listener(listener)) as Box<dyn core::ChangeListener>),
        );
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use std::sync::Mutex;
    use std::sync::mpsc;
    use std::time::Duration;

    use tempfile::TempDir;

    use super::*;

    pub(crate) const NOW_MS: i64 = 1_800_000_000_000;

    /// An open store in a folder that goes away with it.
    pub(crate) struct Place {
        pub(crate) core: Arc<Core>,
        _dir: TempDir,
    }

    pub(crate) fn open() -> Place {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("store/tunenook.sqlite");
        let core = Core::open(OpenConfig {
            db_path: path.to_str().unwrap().to_owned(),
            device_id: "this-mac".to_owned(),
            time_zone: "UTC".to_owned(),
            utc_offset_seconds: 0,
            first_weekday: 2,
            now_ms: NOW_MS,
        })
        .unwrap();
        Place { core, _dir: dir }
    }

    #[test]
    fn every_core_error_keeps_its_kind_and_text() {
        let reason = || "why".to_owned();
        let pairs = [
            (
                error::CoreError::UnknownTimeZone { id: reason() },
                CoreError::UnknownTimeZone { id: reason() },
            ),
            (
                error::CoreError::Database { reason: reason() },
                CoreError::Database { reason: reason() },
            ),
            (error::CoreError::NotFound, CoreError::NotFound),
            (
                error::CoreError::Invalid { reason: reason() },
                CoreError::Invalid { reason: reason() },
            ),
            (error::CoreError::Busy, CoreError::Busy),
            (error::CoreError::TaskInUse, CoreError::TaskInUse),
            (
                error::CoreError::Import { reason: reason() },
                CoreError::Import { reason: reason() },
            ),
            (
                error::CoreError::Snapshot { reason: reason() },
                CoreError::Snapshot { reason: reason() },
            ),
            (error::CoreError::SchemaTooNew, CoreError::SchemaTooNew),
        ];
        for (core, exported) in pairs {
            let text = core.to_string();
            assert_eq!(CoreError::from(core), exported);
            assert_eq!(exported.to_string(), text);
        }
    }

    #[test]
    fn a_store_that_cannot_be_opened_is_an_error() {
        let error = Core::open(OpenConfig {
            db_path: String::new(),
            device_id: "this-mac".to_owned(),
            time_zone: "UTC".to_owned(),
            utc_offset_seconds: 0,
            first_weekday: 1,
            now_ms: NOW_MS,
        })
        .err();
        assert!(matches!(error, Some(CoreError::Invalid { .. })));
    }

    /// Reads and writes the store from inside the notice, which would hang if a lock were held.
    struct CallsBack {
        core: Arc<Core>,
        seen: Mutex<Vec<(Vec<Area>, usize)>>,
    }

    impl ChangeListener for CallsBack {
        fn changed(&self, areas: Vec<Area>) {
            let topics = self.core.topics().unwrap().len();
            let is_first = {
                let mut seen = self.seen.lock().unwrap();
                seen.push((areas, topics));
                seen.len() == 1
            };
            if is_first {
                (self.core)
                    .add_topic("From the notice".to_owned(), "#FFFFFF".to_owned(), NOW_MS)
                    .unwrap();
            }
        }
    }

    #[test]
    fn the_listener_may_call_the_core() {
        let (done, finished) = mpsc::channel();
        // On a thread of its own, so that a deadlock fails the test instead of hanging it.
        std::thread::spawn(move || {
            let place = open();
            let listener = Arc::new(CallsBack {
                core: place.core.clone(),
                seen: Mutex::default(),
            });
            place.core.set_listener(Some(listener.clone()));
            place
                .core
                .add_topic("Work".to_owned(), "#000000".to_owned(), NOW_MS)
                .unwrap();
            place.core.set_listener(None);
            place
                .core
                .add_topic("Unheard".to_owned(), "#000000".to_owned(), NOW_MS)
                .unwrap();
            done.send(std::mem::take(&mut *listener.seen.lock().unwrap()))
                .unwrap();
        });
        let seen = finished.recv_timeout(Duration::from_secs(20)).unwrap();
        assert_eq!(seen, [(vec![Area::Topics], 1), (vec![Area::Topics], 2)]);
    }
}
