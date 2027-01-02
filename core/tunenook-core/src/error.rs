//! What can go wrong in the core.

use std::fmt;

#[derive(Clone, Debug, PartialEq, Eq)]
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
            CoreError::UnknownTimeZone { id } => write!(f, "unknown time zone: {id}"),
            CoreError::Database { reason } => write!(f, "the store could not be used: {reason}"),
            CoreError::NotFound => write!(f, "not found"),
            CoreError::Invalid { reason } => write!(f, "invalid: {reason}"),
            CoreError::Busy => write!(f, "the store is busy"),
            CoreError::TaskInUse => write!(f, "a focus session on the task is in progress"),
            CoreError::Import { reason } => write!(f, "import failed: {reason}"),
            CoreError::Snapshot { reason } => write!(f, "bad snapshot: {reason}"),
            CoreError::SchemaTooNew => write!(f, "the store was written by a newer version"),
        }
    }
}

impl std::error::Error for CoreError {}

impl CoreError {
    pub(crate) fn database(reason: impl Into<String>) -> Self {
        CoreError::Database {
            reason: reason.into(),
        }
    }
}

impl From<rusqlite::Error> for CoreError {
    fn from(error: rusqlite::Error) -> Self {
        use rusqlite::{Error, ErrorCode};
        let (failure, message) = match error {
            Error::SqliteFailure(failure, message) => (failure, message),
            Error::SqlInputError { error, msg, .. } => (error, Some(msg)),
            Error::InvalidColumnType(index, name, kind) => {
                return Self::database(format!("column {index} ({name}) holds {kind}"));
            }
            Error::QueryReturnedNoRows => return Self::database("a query returned no rows"),
            // The text of the others may quote a value or a path.
            _ => return Self::database("a value or statement did not fit"),
        };
        if matches!(
            failure.code,
            ErrorCode::DatabaseBusy | ErrorCode::DatabaseLocked
        ) {
            return CoreError::Busy;
        }
        let message = message.unwrap_or_else(|| failure.to_string());
        Self::database(format!(
            "{:?} ({}): {message}",
            failure.code, failure.extended_code
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The app looks for this name to tell the user.
    #[test]
    fn a_full_disk_is_named() {
        let full = rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_FULL);
        let error = CoreError::from(rusqlite::Error::SqliteFailure(full, None));
        assert!(matches!(error, CoreError::Database { reason } if reason.starts_with("DiskFull ")));
    }
}
