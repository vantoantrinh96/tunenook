//! What can go wrong in the core.

use std::fmt;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CoreError {
    /// `id` is not in the IANA time zone database.
    UnknownTimeZone { id: String },
}

impl fmt::Display for CoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            CoreError::UnknownTimeZone { id } => write!(f, "unknown time zone: {id}"),
        }
    }
}

impl std::error::Error for CoreError {}
