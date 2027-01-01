//! Facts about the store itself, kept as text by key. A fact not known yet has no row.

use rusqlite::{Connection, OptionalExtension, params};

use crate::error::CoreError;

/// The ID this Mac stamps its changes with.
pub(crate) const DEVICE_ID: &str = "device_id";
/// Goes up in every transaction that changes a synced row.
pub(crate) const REVISION: &str = "revision";

pub(crate) fn get(connection: &Connection, key: &str) -> Result<Option<String>, CoreError> {
    let value = connection
        .prepare_cached("SELECT value FROM meta WHERE key = ?1")?
        .query_row([key], |row| row.get(0))
        .optional()?;
    Ok(value)
}

pub(crate) fn set(connection: &Connection, key: &str, value: &str) -> Result<(), CoreError> {
    connection
        .prepare_cached(
            "INSERT INTO meta (key, value) VALUES (?1, ?2)
             ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        )?
        .execute(params![key, value])?;
    Ok(())
}
