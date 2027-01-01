//! The schema, as the numbered steps that build it.

use rusqlite::{Connection, TransactionBehavior};

use crate::error::CoreError;

/// Step `n` (from 1) takes a store from version `n - 1` to `n`. A step that has shipped never
/// changes; a new version is a new step at the end.
pub(super) const MIGRATIONS: [&str; 1] = [VERSION_1];

/// `visible_topic_id` and `visible_task_id` are derived: what the reference points to once deleted
/// and merged records are taken into account.
const VERSION_1: &str = "
CREATE TABLE topics (
    id TEXT NOT NULL PRIMARY KEY,
    name TEXT NOT NULL,
    color_hex TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    merged_into TEXT,
    modified_at INTEGER NOT NULL,
    modified_by TEXT NOT NULL,
    deleted INTEGER NOT NULL
);

CREATE TABLE tasks (
    id TEXT NOT NULL PRIMARY KEY,
    title TEXT NOT NULL,
    estimated_sessions INTEGER NOT NULL,
    is_done INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    completed_at INTEGER,
    deadline INTEGER,
    topic_id TEXT,
    visible_topic_id TEXT,
    modified_at INTEGER NOT NULL,
    modified_by TEXT NOT NULL,
    deleted INTEGER NOT NULL
);
CREATE INDEX tasks_visible_topic_id ON tasks (visible_topic_id);

CREATE TABLE sessions (
    id TEXT NOT NULL PRIMARY KEY,
    kind TEXT NOT NULL,
    started_at INTEGER NOT NULL,
    ended_at INTEGER NOT NULL,
    active_seconds REAL NOT NULL,
    completed INTEGER NOT NULL,
    task_id TEXT,
    visible_task_id TEXT,
    modified_at INTEGER NOT NULL,
    modified_by TEXT NOT NULL,
    deleted INTEGER NOT NULL
);
CREATE INDEX sessions_ended_at ON sessions (ended_at);
CREATE INDEX sessions_visible_task_id ON sessions (visible_task_id);

CREATE TABLE goals (
    day INTEGER NOT NULL PRIMARY KEY,
    kind TEXT NOT NULL,
    target INTEGER NOT NULL,
    modified_at INTEGER NOT NULL,
    modified_by TEXT NOT NULL,
    deleted INTEGER NOT NULL
);

-- value is a JSON primitive.
CREATE TABLE settings (
    key TEXT NOT NULL PRIMARY KEY,
    value TEXT NOT NULL,
    modified_at INTEGER NOT NULL,
    modified_by TEXT NOT NULL,
    deleted INTEGER NOT NULL
);

CREATE TABLE unlocked_icons (id TEXT NOT NULL PRIMARY KEY);

CREATE TABLE meta (
    key TEXT NOT NULL PRIMARY KEY,
    value TEXT NOT NULL
);
";

/// Fails if the store was written by a version with more steps than `migrations`.
pub(super) fn refuse_newer(connection: &Connection, migrations: &[&str]) -> Result<(), CoreError> {
    if version(connection)? > migrations.len() {
        return Err(CoreError::SchemaTooNew);
    }
    Ok(())
}

/// Runs the steps the store has not had, each in its own transaction, so a step that fails leaves
/// the store at the version before it.
pub(super) fn migrate(connection: &mut Connection, migrations: &[&str]) -> Result<(), CoreError> {
    refuse_newer(connection, migrations)?;
    for (index, step) in migrations.iter().enumerate() {
        if version(connection)? > index {
            continue;
        }
        let tx = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        // Again under the write lock: another process may have just run this step.
        if version(&tx)? > index {
            continue;
        }
        tx.execute_batch(step)?;
        let reached = i64::try_from(index.saturating_add(1)).map_err(|_| CoreError::Database)?;
        tx.pragma_update(None, "user_version", reached)?;
        tx.commit()?;
    }
    Ok(())
}

fn version(connection: &Connection) -> Result<usize, CoreError> {
    let version: i64 = connection.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    // The core never writes a negative version, so such a file is not one of its stores.
    usize::try_from(version).map_err(|_| CoreError::Database)
}
