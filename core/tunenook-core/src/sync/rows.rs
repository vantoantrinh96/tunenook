//! The synced rows of the store as snapshot records, and the published rows kept beside them: what
//! this Mac's snapshot file says of the rows changed since it was made.

use std::collections::{BTreeMap, HashMap};
use std::hash::Hash;

use rusqlite::types::FromSql;
use rusqlite::{Connection, Row, ToSql, params};

use super::{SyncGoal, SyncMeta, SyncSession, SyncSetting, SyncTask, SyncTopic, SyncValue};
use crate::error::CoreError;
use crate::store::settings::{VALUE, json, value};

/// A record that is a row of its own table. Settings are not among them: their values are JSON.
pub(super) trait Record: Clone + PartialEq {
    type Key: Clone + Eq + Hash + ToSql + FromSql;
    const TABLE: &'static str;
    /// The key first and the stamp last.
    const COLUMNS: &'static [&'static str];

    fn key(&self) -> Self::Key;
    fn meta(&self) -> &SyncMeta;
    fn meta_mut(&mut self) -> &mut SyncMeta;
    /// Reads `COLUMNS`.
    fn read(row: &Row<'_>) -> rusqlite::Result<Self>;
    /// In the order of `COLUMNS`.
    fn values(&self) -> Vec<&dyn ToSql>;
}

/// Reads the stamp, whose three columns start at `first`.
fn stamp(row: &Row<'_>, first: usize) -> rusqlite::Result<SyncMeta> {
    Ok(SyncMeta {
        modified_at_ms: row.get(first)?,
        modified_by: row.get(first + 1)?,
        deleted: row.get(first + 2)?,
    })
}

impl Record for SyncTopic {
    type Key = String;
    const TABLE: &'static str = "topics";
    const COLUMNS: &'static [&'static str] = &[
        "id",
        "name",
        "color_hex",
        "created_at",
        "merged_into",
        "modified_at",
        "modified_by",
        "deleted",
    ];

    fn key(&self) -> String {
        self.id.clone()
    }

    fn meta(&self) -> &SyncMeta {
        &self.meta
    }

    fn meta_mut(&mut self) -> &mut SyncMeta {
        &mut self.meta
    }

    fn read(row: &Row<'_>) -> rusqlite::Result<Self> {
        Ok(SyncTopic {
            id: row.get(0)?,
            name: row.get(1)?,
            color_hex: row.get(2)?,
            created_at_ms: row.get(3)?,
            merged_into: row.get(4)?,
            meta: stamp(row, 5)?,
        })
    }

    fn values(&self) -> Vec<&dyn ToSql> {
        vec![
            &self.id,
            &self.name,
            &self.color_hex,
            &self.created_at_ms,
            &self.merged_into,
            &self.meta.modified_at_ms,
            &self.meta.modified_by,
            &self.meta.deleted,
        ]
    }
}

impl Record for SyncTask {
    type Key = String;
    const TABLE: &'static str = "tasks";
    const COLUMNS: &'static [&'static str] = &[
        "id",
        "title",
        "estimated_sessions",
        "is_done",
        "created_at",
        "completed_at",
        "deadline",
        "topic_id",
        "modified_at",
        "modified_by",
        "deleted",
    ];

    fn key(&self) -> String {
        self.id.clone()
    }

    fn meta(&self) -> &SyncMeta {
        &self.meta
    }

    fn meta_mut(&mut self) -> &mut SyncMeta {
        &mut self.meta
    }

    fn read(row: &Row<'_>) -> rusqlite::Result<Self> {
        Ok(SyncTask {
            id: row.get(0)?,
            title: row.get(1)?,
            estimated_sessions: row.get(2)?,
            is_done: row.get(3)?,
            created_at_ms: row.get(4)?,
            completed_at_ms: row.get(5)?,
            deadline_ms: row.get(6)?,
            topic_id: row.get(7)?,
            meta: stamp(row, 8)?,
        })
    }

    fn values(&self) -> Vec<&dyn ToSql> {
        vec![
            &self.id,
            &self.title,
            &self.estimated_sessions,
            &self.is_done,
            &self.created_at_ms,
            &self.completed_at_ms,
            &self.deadline_ms,
            &self.topic_id,
            &self.meta.modified_at_ms,
            &self.meta.modified_by,
            &self.meta.deleted,
        ]
    }
}

impl Record for SyncSession {
    type Key = String;
    const TABLE: &'static str = "sessions";
    const COLUMNS: &'static [&'static str] = &[
        "id",
        "kind",
        "started_at",
        "ended_at",
        "active_seconds",
        "completed",
        "task_id",
        "modified_at",
        "modified_by",
        "deleted",
    ];

    fn key(&self) -> String {
        self.id.clone()
    }

    fn meta(&self) -> &SyncMeta {
        &self.meta
    }

    fn meta_mut(&mut self) -> &mut SyncMeta {
        &mut self.meta
    }

    fn read(row: &Row<'_>) -> rusqlite::Result<Self> {
        Ok(SyncSession {
            id: row.get(0)?,
            kind: row.get(1)?,
            started_at_ms: row.get(2)?,
            ended_at_ms: row.get(3)?,
            active_seconds: row.get(4)?,
            completed: row.get(5)?,
            task_id: row.get(6)?,
            meta: stamp(row, 7)?,
        })
    }

    fn values(&self) -> Vec<&dyn ToSql> {
        vec![
            &self.id,
            &self.kind,
            &self.started_at_ms,
            &self.ended_at_ms,
            &self.active_seconds,
            &self.completed,
            &self.task_id,
            &self.meta.modified_at_ms,
            &self.meta.modified_by,
            &self.meta.deleted,
        ]
    }
}

impl Record for SyncGoal {
    type Key = i64;
    const TABLE: &'static str = "goals";
    const COLUMNS: &'static [&'static str] = &[
        "day",
        "kind",
        "target",
        "modified_at",
        "modified_by",
        "deleted",
    ];

    fn key(&self) -> i64 {
        self.day_ms
    }

    fn meta(&self) -> &SyncMeta {
        &self.meta
    }

    fn meta_mut(&mut self) -> &mut SyncMeta {
        &mut self.meta
    }

    fn read(row: &Row<'_>) -> rusqlite::Result<Self> {
        Ok(SyncGoal {
            day_ms: row.get(0)?,
            kind: row.get(1)?,
            target: row.get(2)?,
            meta: stamp(row, 3)?,
        })
    }

    fn values(&self) -> Vec<&dyn ToSql> {
        vec![
            &self.day_ms,
            &self.kind,
            &self.target,
            &self.meta.modified_at_ms,
            &self.meta.modified_by,
            &self.meta.deleted,
        ]
    }
}

fn key_column<R: Record>() -> &'static str {
    R::COLUMNS.first().copied().unwrap_or_default()
}

pub(super) fn read_all<R: Record>(c: &Connection) -> Result<Vec<R>, CoreError> {
    let sql = format!("SELECT {} FROM {}", R::COLUMNS.join(", "), R::TABLE);
    let mut statement = c.prepare_cached(&sql)?;
    let rows = statement.query_map([], R::read)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// The row of `key` if there is one.
pub(super) fn find<R: Record>(c: &Connection, key: &R::Key) -> Result<Option<R>, CoreError> {
    let sql = format!(
        "SELECT {} FROM {} WHERE {} = ?1",
        R::COLUMNS.join(", "),
        R::TABLE,
        key_column::<R>()
    );
    let mut statement = c.prepare_cached(&sql)?;
    let row = statement.query_map([key], R::read)?.next().transpose()?;
    Ok(row)
}

/// Writes whole rows, over those with the same key. The derived columns stay as they are, or empty.
pub(super) fn put<R: Record>(c: &Connection, records: &[&R]) -> Result<(), CoreError> {
    if records.is_empty() {
        return Ok(());
    }
    let places: Vec<String> = (1..=R::COLUMNS.len()).map(|n| format!("?{n}")).collect();
    let updates: Vec<String> = (R::COLUMNS.iter().skip(1))
        .map(|column| format!("{column} = excluded.{column}"))
        .collect();
    let mut statement = c.prepare_cached(&format!(
        "INSERT INTO {} ({}) VALUES ({}) ON CONFLICT ({}) DO UPDATE SET {}",
        R::TABLE,
        R::COLUMNS.join(", "),
        places.join(", "),
        key_column::<R>(),
        updates.join(", ")
    ))?;
    for record in records {
        statement.execute(record.values().as_slice())?;
    }
    Ok(())
}

pub(super) fn delete<R: Record>(c: &Connection, keys: &[R::Key]) -> Result<(), CoreError> {
    let mut statement = c.prepare_cached(&format!(
        "DELETE FROM {} WHERE {} = ?1",
        R::TABLE,
        key_column::<R>()
    ))?;
    for key in keys {
        statement.execute([key])?;
    }
    Ok(())
}

/// What the file says of the rows changed since; `None` if it does not have the record.
pub(super) type Published<R> = HashMap<<R as Record>::Key, Option<R>>;

pub(super) fn read_published<R: Record>(c: &Connection) -> Result<Published<R>, CoreError> {
    let sql = format!(
        "SELECT {} FROM published_{}",
        R::COLUMNS.join(", "),
        R::TABLE
    );
    let mut statement = c.prepare_cached(&sql)?;
    let rows = statement.query_map([], |row| {
        let is_missing = row.get::<_, Option<bool>>("deleted")?.is_none();
        let record = (!is_missing).then(|| R::read(row)).transpose()?;
        Ok((row.get(0)?, record))
    })?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Settings by key. A value that is no setting's, which no version writes, counts as null.
pub(super) fn read_settings(c: &Connection) -> Result<BTreeMap<String, SyncSetting>, CoreError> {
    let sql = format!("SELECT {VALUE}, modified_at, modified_by, deleted, key FROM settings");
    let mut statement = c.prepare_cached(&sql)?;
    let rows = statement.query_map([], |row| Ok((row.get(5)?, setting(row)?)))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

pub(super) type PublishedSettings = BTreeMap<String, Option<SyncSetting>>;

pub(super) fn read_published_settings(c: &Connection) -> Result<PublishedSettings, CoreError> {
    let sql =
        format!("SELECT {VALUE}, modified_at, modified_by, deleted, key FROM published_settings");
    let mut statement = c.prepare_cached(&sql)?;
    let rows = statement.query_map([], |row| {
        let is_missing = row.get::<_, Option<bool>>(4)?.is_none();
        let setting = (!is_missing).then(|| setting(row)).transpose()?;
        Ok((row.get(5)?, setting))
    })?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// Reads `VALUE` and the stamp after it.
fn setting(row: &Row<'_>) -> rusqlite::Result<SyncSetting> {
    Ok(SyncSetting {
        value: value(row)?.unwrap_or(SyncValue::Null),
        meta: stamp(row, 2)?,
    })
}

pub(super) fn put_setting(
    c: &Connection,
    key: &str,
    setting: &SyncSetting,
) -> Result<(), CoreError> {
    c.prepare_cached(
        "INSERT INTO settings (key, value, modified_at, modified_by, deleted)
         VALUES (?1, ?2, ?3, ?4, ?5)
         ON CONFLICT (key) DO UPDATE SET value = excluded.value, deleted = excluded.deleted,
             modified_at = excluded.modified_at, modified_by = excluded.modified_by",
    )?
    .execute(params![
        key,
        json(c, &setting.value)?,
        setting.meta.modified_at_ms,
        setting.meta.modified_by,
        setting.meta.deleted
    ])?;
    Ok(())
}

pub(super) fn delete_setting(c: &Connection, key: &str) -> Result<(), CoreError> {
    c.prepare_cached("DELETE FROM settings WHERE key = ?1")?
        .execute([key])?;
    Ok(())
}

/// Notes what the file says of a setting whose row says something else.
pub(super) fn publish_setting(
    c: &Connection,
    key: &str,
    setting: Option<&SyncSetting>,
) -> Result<(), CoreError> {
    c.prepare_cached("INSERT INTO published_settings VALUES (?1, ?2, ?3, ?4, ?5)")?
        .execute(params![
            key,
            setting.map(|s| json(c, &s.value)).transpose()?,
            setting.map(|s| s.meta.modified_at_ms),
            setting.map(|s| &s.meta.modified_by),
            setting.map(|s| s.meta.deleted),
        ])?;
    Ok(())
}

/// Empties the published rows: from now on the rows are what the file says.
pub(super) fn forget_published(c: &Connection) -> Result<(), CoreError> {
    c.execute_batch(
        "DELETE FROM published_topics; DELETE FROM published_tasks;
         DELETE FROM published_goals; DELETE FROM published_settings;",
    )?;
    Ok(())
}
