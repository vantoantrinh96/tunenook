//! Facts about the store itself, kept as text by key. A fact not known yet has no row.

use rusqlite::{Connection, OptionalExtension, params};

use crate::error::CoreError;

/// The ID this Mac stamps its changes with.
pub(crate) const DEVICE_ID: &str = "device_id";
/// Goes up in every transaction that changes what the views show of the synced rows; `Core::write`
/// sees to it. A sync that only changes stamps leaves it alone.
pub(crate) const REVISION: &str = "revision";
/// The rules `focus_days` and `streak_days` were made by; see `stats::days`.
pub(crate) const STATS: &str = "stats";

/// How the store began: `done:<ms>` once the data of the version before the core is in it, and
/// `fresh:<ms>` if there was none. Without it the store must not be used yet; see `import`.
pub(crate) const IMPORT: &str = "import";

/// Set once a pass has made this Mac's snapshot file from the rows. The rows are then the merge of
/// every Mac so far, as `sync-baseline.json` was. The triggers of the schema look for it by name.
pub(crate) const HAS_BASELINE: &str = "sync.has_baseline";
/// The `exportedAt` of that file. Without it the next pass gives the file a new one.
pub(crate) const PUBLISHED_AT: &str = "sync.published_at";
/// The device name and app version in that file, as a JSON list.
pub(crate) const PUBLISHED_IDENTITY: &str = "sync.published_identity";
/// How many sessions and icons are in that file, as `<sessions> <icons>`. Between passes both are
/// only added to, and a session only changes along with its task, so equal numbers mean none of them
/// has changed if no task has.
pub(crate) const PUBLISHED_COUNTS: &str = "sync.published_counts";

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

pub(crate) fn remove(connection: &Connection, key: &str) -> Result<(), CoreError> {
    connection
        .prepare_cached("DELETE FROM meta WHERE key = ?1")?
        .execute([key])?;
    Ok(())
}

pub(crate) fn revision(connection: &Connection) -> Result<i64, CoreError> {
    get(connection, REVISION)?
        .and_then(|value| value.parse().ok())
        .ok_or_else(|| CoreError::database("the revision is missing or not a number"))
}

pub(crate) fn bump_revision(connection: &Connection) -> Result<(), CoreError> {
    let next = revision(connection)?.saturating_add(1);
    set(connection, REVISION, &next.to_string())
}
