//! The schema, as the numbered steps that build it.

use rusqlite::{Connection, TransactionBehavior};

use crate::error::CoreError;

/// Marks the file as TuneNook's: "TNNK" in ASCII. Step 1 writes it.
pub(super) const APPLICATION_ID: i64 = 0x544E_4E4B;

/// Step `n` (from 1) takes a store from version `n - 1` to `n`. A step that has shipped never
/// changes; a new version is a new step at the end.
pub(super) const MIGRATIONS: [&str; 1] = [VERSION_1];

/// `visible_topic_id` and `visible_task_id` are derived: what the reference points to once deleted
/// and merged records are taken into account.
const VERSION_1: &str = "
PRAGMA application_id = 1414417995;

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
-- The session list: its order, then what it filters by, so skipped sessions are not read.
CREATE INDEX sessions_started_at ON sessions (started_at, id, kind, completed) WHERE deleted = 0;
-- With what makes a session count for its task, so counting them reads no session.
CREATE INDEX sessions_visible_task_id ON sessions (visible_task_id, kind, completed);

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

-- Worked out from the sessions and goals, and never in a snapshot; see `stats::days`.
CREATE TABLE focus_days (
    day INTEGER NOT NULL PRIMARY KEY,
    seconds REAL NOT NULL,
    sessions INTEGER NOT NULL
);
CREATE TABLE streak_days (
    day INTEGER NOT NULL PRIMARY KEY,
    frozen INTEGER NOT NULL,
    current INTEGER NOT NULL,
    longest INTEGER NOT NULL,
    freezes INTEGER NOT NULL,
    met_days INTEGER NOT NULL
);

CREATE TABLE unlocked_icons (id TEXT NOT NULL PRIMARY KEY);

CREATE TABLE meta (
    key TEXT NOT NULL PRIMARY KEY,
    value TEXT NOT NULL
);

-- What this Mac's snapshot file says of the rows changed since it was made, for the next pass; see
-- `sync::capture`. Everything but the key is NULL if the file does not have the row. The triggers
-- keep the first change only, and nothing while there is no baseline.
CREATE TABLE published_topics (
    id TEXT NOT NULL PRIMARY KEY,
    name TEXT,
    color_hex TEXT,
    created_at INTEGER,
    merged_into TEXT,
    modified_at INTEGER,
    modified_by TEXT,
    deleted INTEGER
);
CREATE TABLE published_tasks (
    id TEXT NOT NULL PRIMARY KEY,
    title TEXT,
    estimated_sessions INTEGER,
    is_done INTEGER,
    created_at INTEGER,
    completed_at INTEGER,
    deadline INTEGER,
    topic_id TEXT,
    visible_topic_id TEXT,
    modified_at INTEGER,
    modified_by TEXT,
    deleted INTEGER
);
CREATE TABLE published_goals (
    day INTEGER NOT NULL PRIMARY KEY,
    kind TEXT,
    target INTEGER,
    modified_at INTEGER,
    modified_by TEXT,
    deleted INTEGER
);
CREATE TABLE published_settings (
    key TEXT NOT NULL PRIMARY KEY,
    value TEXT,
    modified_at INTEGER,
    modified_by TEXT,
    deleted INTEGER
);

CREATE TRIGGER topics_added AFTER INSERT ON topics
WHEN EXISTS (SELECT 1 FROM meta WHERE key = 'sync.has_baseline')
    AND NOT EXISTS (SELECT 1 FROM published_topics WHERE id = NEW.id)
BEGIN
    INSERT INTO published_topics (id) VALUES (NEW.id);
END;
CREATE TRIGGER topics_changed
BEFORE UPDATE OF name, color_hex, created_at, merged_into, modified_at, modified_by, deleted ON topics
WHEN EXISTS (SELECT 1 FROM meta WHERE key = 'sync.has_baseline')
    AND NOT EXISTS (SELECT 1 FROM published_topics WHERE id = OLD.id)
BEGIN
    INSERT INTO published_topics
    VALUES (OLD.id, OLD.name, OLD.color_hex, OLD.created_at, OLD.merged_into, OLD.modified_at,
            OLD.modified_by, OLD.deleted);
END;

CREATE TRIGGER tasks_added AFTER INSERT ON tasks
WHEN EXISTS (SELECT 1 FROM meta WHERE key = 'sync.has_baseline')
    AND NOT EXISTS (SELECT 1 FROM published_tasks WHERE id = NEW.id)
BEGIN
    INSERT INTO published_tasks (id) VALUES (NEW.id);
END;
CREATE TRIGGER tasks_changed
BEFORE UPDATE OF title, estimated_sessions, is_done, created_at, completed_at, deadline, topic_id,
    modified_at, modified_by, deleted ON tasks
WHEN EXISTS (SELECT 1 FROM meta WHERE key = 'sync.has_baseline')
    AND NOT EXISTS (SELECT 1 FROM published_tasks WHERE id = OLD.id)
BEGIN
    INSERT INTO published_tasks
    VALUES (OLD.id, OLD.title, OLD.estimated_sessions, OLD.is_done, OLD.created_at,
            OLD.completed_at, OLD.deadline, OLD.topic_id, OLD.visible_topic_id, OLD.modified_at,
            OLD.modified_by, OLD.deleted);
END;

CREATE TRIGGER goals_added AFTER INSERT ON goals
WHEN EXISTS (SELECT 1 FROM meta WHERE key = 'sync.has_baseline')
    AND NOT EXISTS (SELECT 1 FROM published_goals WHERE day = NEW.day)
BEGIN
    INSERT INTO published_goals (day) VALUES (NEW.day);
END;
CREATE TRIGGER goals_changed
BEFORE UPDATE OF kind, target, modified_at, modified_by, deleted ON goals
WHEN EXISTS (SELECT 1 FROM meta WHERE key = 'sync.has_baseline')
    AND NOT EXISTS (SELECT 1 FROM published_goals WHERE day = OLD.day)
BEGIN
    INSERT INTO published_goals
    VALUES (OLD.day, OLD.kind, OLD.target, OLD.modified_at, OLD.modified_by, OLD.deleted);
END;

CREATE TRIGGER settings_added AFTER INSERT ON settings
WHEN EXISTS (SELECT 1 FROM meta WHERE key = 'sync.has_baseline')
    AND NOT EXISTS (SELECT 1 FROM published_settings WHERE key = NEW.key)
BEGIN
    INSERT INTO published_settings (key) VALUES (NEW.key);
END;
CREATE TRIGGER settings_changed
BEFORE UPDATE OF value, modified_at, modified_by, deleted ON settings
WHEN EXISTS (SELECT 1 FROM meta WHERE key = 'sync.has_baseline')
    AND NOT EXISTS (SELECT 1 FROM published_settings WHERE key = OLD.key)
BEGIN
    INSERT INTO published_settings
    VALUES (OLD.key, OLD.value, OLD.modified_at, OLD.modified_by, OLD.deleted);
END;
";

/// The store's version. Fails if the file is another app's, or was written by a version with more
/// steps than `migrations`. Call it in a transaction, so its reads see the same moment.
pub(super) fn check(connection: &Connection, migrations: &[&str]) -> Result<usize, CoreError> {
    let has_schema: bool =
        connection.query_row("SELECT EXISTS (SELECT 1 FROM sqlite_schema)", [], |row| {
            row.get(0)
        })?;
    let number = |sql: &str| connection.query_row(sql, [], |row| row.get::<_, i64>(0));
    let version = number("PRAGMA user_version")?;
    let application_id = number("PRAGMA application_id")?;
    // A store has both numbers from its first step on, and a new file has neither, nor tables.
    let is_ours = if version == 0 {
        application_id == 0 && !has_schema
    } else {
        application_id == APPLICATION_ID
    };
    if !is_ours {
        return Err(CoreError::database("the file is a database of another app"));
    }
    // The core never writes a negative version either.
    let version = usize::try_from(version)
        .map_err(|_| CoreError::database("the schema version is negative"))?;
    if version > migrations.len() {
        return Err(CoreError::SchemaTooNew);
    }
    Ok(version)
}

/// Runs the steps the store has not had, each in its own transaction, so a step that fails leaves
/// the store at the version before it.
pub(super) fn migrate(connection: &mut Connection, migrations: &[&str]) -> Result<(), CoreError> {
    for (index, step) in migrations.iter().enumerate() {
        let tx = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
        // Under the write lock each time: another process may be migrating too.
        if check(&tx, migrations)? > index {
            continue;
        }
        tx.execute_batch(step)?;
        let reached = i64::try_from(index.saturating_add(1))
            .map_err(|_| CoreError::database("too many migrations"))?;
        tx.pragma_update(None, "user_version", reached)?;
        tx.commit()?;
    }
    Ok(())
}
