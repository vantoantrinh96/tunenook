//! What can go wrong in the core.

use std::fmt;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CoreError {
    /// `id` is not in the IANA time zone database.
    UnknownTimeZone { id: String },
    /// The store could not be read or written.
    Database,
    /// No live record has the given ID.
    NotFound,
    /// An argument is not acceptable.
    Invalid { reason: String },
    /// Another process is writing to the store.
    Busy,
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
            CoreError::UnknownTimeZone { id } => write!(f, "unknown time zone: {id}"),
            CoreError::Database => write!(f, "the store could not be read or written"),
            CoreError::NotFound => write!(f, "not found"),
            CoreError::Invalid { reason } => write!(f, "invalid: {reason}"),
            CoreError::Busy => write!(f, "the store is busy"),
            CoreError::Import { reason } => write!(f, "import failed: {reason}"),
            CoreError::Snapshot { reason } => write!(f, "bad snapshot: {reason}"),
            CoreError::SchemaTooNew => write!(f, "the store was written by a newer version"),
        }
    }
}

impl std::error::Error for CoreError {}

impl From<rusqlite::Error> for CoreError {
    fn from(error: rusqlite::Error) -> Self {
        match error.sqlite_error_code() {
            Some(rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked) => {
                CoreError::Busy
            }
            _ => CoreError::Database,
        }
    }
}
