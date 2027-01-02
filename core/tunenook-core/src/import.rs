//! Taking over the data of the version before the core, once.
//!
//! What goes into the rows is the snapshot that version would have written at this moment: this is
//! its `SnapshotCapture`. Unlike a core, which stamps each change when it is made, that version
//! finds its changes by comparing what it has with its baseline, the file of its last pass:
//!
//! - a record that is as the baseline has it keeps the baseline's record, stamp and all;
//! - any other is stamped as changed now;
//! - one the baseline shows and the old store no longer has becomes a tombstone;
//! - the rest of the baseline, deleted or hidden, is carried along.
//!
//! Without a baseline everything is live, with the stamp any real change beats.
//!
//! With one, its records go in first and then, as changes to them, what differs. So the store notes
//! what the last file has of those, as for any change made here, and the next pass treats them alike:
//! it stamps the tombstones, however late it comes, and finds a change that was taken back.
//!
//! All of it is one transaction that ends with the marker. A store without the marker holds nothing,
//! and the app must neither show nor sync it.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fmt;
use std::fs;
use std::hash::Hash;

use rusqlite::types::FromSql;
use rusqlite::{Connection, ErrorCode, OpenFlags, params};

use crate::core::{Area, Core, SettingKey, SettingValue, Write};
use crate::error::CoreError;
use crate::stats::days;
use crate::store::{DISTANT_PAST_MS, icons, meta, new_id, parse_id, resolve};
use crate::sync::capture::Here;
use crate::sync::pass::save_published;
use crate::sync::rows::{self, Record};
use crate::sync::snapshot::same_value;
use crate::sync::{
    self, DeviceSnapshot, ResolvedState, SyncGoal, SyncSession, SyncSetting, SyncTask, SyncTopic,
};

/// What the version before the core has. IDs are UUIDs, each once among the records of its kind.
/// Times are cut to whole milliseconds as that version's snapshots cut them: down.
#[derive(Clone, Debug, PartialEq)]
pub struct LegacyData {
    pub topics: Vec<LegacyTopic>,
    pub tasks: Vec<LegacyTask>,
    pub sessions: Vec<LegacySession>,
    pub goals: Vec<LegacyGoal>,
    /// By key, as in a snapshot. One left out has its default. The icon is not among them.
    pub settings: Vec<(String, SettingValue)>,
    pub unlocked_icons: Vec<String>,
    /// The menu bar icon in use.
    pub selected_icon: String,
    /// Merges the sync may not have sent yet: the topic that is gone, and the one it went into.
    pub merged_topics: Vec<(String, String)>,
    /// The bytes of the baseline file, if there is one. One that cannot be read counts as none, as
    /// it did in that version.
    pub baseline: Option<Vec<u8>>,
    /// The name and color of the topic made for tasks without one, if there are any: the core shows
    /// a task only in a topic.
    pub no_topic_name: String,
    pub no_topic_color_hex: String,
    pub now_ms: i64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LegacyTopic {
    pub id: String,
    pub name: String,
    pub color_hex: String,
    pub created_at_ms: i64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LegacyTask {
    pub id: String,
    pub title: String,
    pub estimated_sessions: i64,
    pub is_done: bool,
    pub created_at_ms: i64,
    pub completed_at_ms: Option<i64>,
    pub deadline_ms: Option<i64>,
    pub topic_id: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct LegacySession {
    pub id: String,
    /// As a snapshot writes it.
    pub kind: String,
    pub started_at_ms: i64,
    pub ended_at_ms: i64,
    pub active_seconds: f64,
    pub completed: bool,
    pub task_id: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LegacyGoal {
    /// The start of the focus day it counts from.
    pub day_ms: i64,
    /// As a snapshot writes it.
    pub kind: String,
    pub target: i64,
}

/// What the views show after the import.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ImportReport {
    /// With the one made for tasks without a topic.
    pub topics: u32,
    pub tasks: u32,
    pub sessions: u32,
    pub goals: u32,
    /// How many of the tasks had no topic and are now in the one made for them.
    pub tasks_without_topic: u32,
    /// Whether there was a baseline that could be read, so that the next sync is not a first one.
    pub had_baseline: bool,
}

/// How the store began.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ImportState {
    /// Not at all yet: the store must not be used.
    Pending,
    /// With the data of the version before the core.
    Done,
    /// Empty, as there was no such data.
    Fresh,
}

/// How many rows the old store holds.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LegacyRows {
    pub topics: u32,
    pub tasks: u32,
    pub sessions: u32,
}

/// What the file of the old store is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LegacyStoreKind {
    /// A store of a released version before the core. SwiftData must find that many rows.
    Store { rows: LegacyRows },
    /// A whole database in which nothing was ever made, as SQLite takes an empty file.
    Empty,
    /// Not a database, or not a whole one. Also if it is empty beside a log with something in it, or
    /// if rows may have been lost with the log.
    Damaged,
    /// A database with other tables, or without some of the store's.
    Unknown,
    /// Written by a version after the last one before the core.
    Newer,
}

/// The tables of the old store and every column a released version gave them, beside Core Data's own
/// (`Z_...`). Topics had the deadlines before 0.10, and nothing had a `syncID` before 0.9.
const LEGACY_TABLES: [(&str, &[&str]); 3] = [
    (
        "ZTOPIC",
        &["ZSYNCID", "ZNAME", "ZCOLORHEX", "ZCREATEDAT", "ZDEADLINE"],
    ),
    (
        "ZTODOTASK",
        &[
            "ZSYNCID",
            "ZTITLE",
            "ZESTIMATEDSESSIONS",
            "ZISDONE",
            "ZCREATEDAT",
            "ZCOMPLETEDAT",
            "ZDEADLINE",
            "ZTOPIC",
        ],
    ),
    (
        "ZFOCUSSESSION",
        &[
            "ZSYNCID",
            "ZSTARTEDAT",
            "ZENDEDAT",
            "ZKINDRAW",
            "ZCOMPLETED",
            "ZACTIVESECONDS",
            "ZTASK",
        ],
    ),
];

/// Looks at a copy of the old store before SwiftData opens it, which drops columns it does not know,
/// makes a new store of an empty file and may leave out what it cannot read, all without a word.
/// Never for the original, as it may take the log into the file.
///
/// `baseline` is the last file this device wrote, if any. If that has records, while the store has
/// none beside a log that could not be read, they were lost and not deleted: an import would delete
/// them on the other Macs too.
///
/// Fails only if the copy could not be read for another reason than what is in it.
pub fn inspect_legacy_store(
    copy_path: &str,
    baseline: Option<&[u8]>,
) -> Result<LegacyStoreKind, CoreError> {
    let size = |path: &str| fs::metadata(path).map(|file| file.len());
    let length = size(copy_path).map_err(|_| CoreError::database("the file cannot be read"))?;
    // Before SQLite opens the file, which may delete the log.
    let has_log = size(&format!("{copy_path}-wal")).is_ok_and(|length| length > 0);
    // SQLite deletes the log of an empty file, and takes one byte for that as well. It never leaves
    // the two so, as a store has its first page before it has a log.
    if length <= 1 && has_log {
        return Ok(LegacyStoreKind::Damaged);
    }
    match inspect(copy_path, has_log, baseline) {
        Err(rusqlite::Error::SqliteFailure(failure, _))
            if matches!(
                failure.code,
                ErrorCode::NotADatabase | ErrorCode::DatabaseCorrupt
            ) =>
        {
            Ok(LegacyStoreKind::Damaged)
        }
        Err(rusqlite::Error::SqliteFailure(failure, _)) => {
            // Without the message, which may have the path in it.
            Err(rusqlite::Error::SqliteFailure(failure, None).into())
        }
        kind => Ok(kind?),
    }
}

fn inspect(
    copy_path: &str,
    has_log: bool,
    baseline: Option<&[u8]>,
) -> rusqlite::Result<LegacyStoreKind> {
    let flags = OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX;
    let c = Connection::open_with_flags(copy_path, flags)?;
    let health: String = c.query_row("PRAGMA quick_check(1)", [], |row| row.get(0))?;
    if health != "ok" {
        return Ok(LegacyStoreKind::Damaged);
    }
    let is_empty = "SELECT NOT EXISTS (SELECT 1 FROM sqlite_schema)";
    if c.query_row(is_empty, [], |row| row.get(0))? {
        // The log may hold all that is left.
        return Ok(if has_log {
            LegacyStoreKind::Damaged
        } else {
            LegacyStoreKind::Empty
        });
    }
    let mut counts = [0; 3];
    let mut is_newer = false;
    for ((table, known), count) in LEGACY_TABLES.into_iter().zip(&mut counts) {
        let mut columns = c.prepare("SELECT name FROM pragma_table_info(?1)")?;
        let columns: Vec<String> = columns
            .query_map([table], |row| row.get(0))?
            .collect::<Result<_, _>>()?;
        if columns.is_empty() {
            return Ok(LegacyStoreKind::Unknown);
        }
        let is_known = |name: &String| name.starts_with("Z_") || known.contains(&name.as_str());
        is_newer |= !columns.iter().all(is_known);
        let sql = format!("SELECT count(*) FROM {table}");
        *count = c.query_row(&sql, [], |row| row.get(0))?;
    }
    if is_newer {
        return Ok(LegacyStoreKind::Newer);
    }
    if counts == [0; 3] && has_log && has_records(baseline) && frames_in_log(&c)? == 0 {
        return Ok(LegacyStoreKind::Damaged);
    }
    let [topics, tasks, sessions] = counts;
    Ok(LegacyStoreKind::Store {
        rows: LegacyRows {
            topics,
            tasks,
            sessions,
        },
    })
}

/// How much of the log SQLite has read, which is what it takes for valid: up to the last transaction
/// that was finished, if the header and every frame before have the right checksum. It reads the log
/// anew for the first connection, whatever the `-shm` says. With nothing read since, a checkpoint
/// reports that number, also for what an earlier one has already taken into the file.
fn frames_in_log(c: &Connection) -> rusqlite::Result<i64> {
    // -1 if there is no log.
    let frames: i64 = c.query_row("PRAGMA wal_checkpoint(PASSIVE)", [], |row| row.get(1))?;
    Ok(frames.max(0))
}

/// Whether the baseline has any of what the store holds. Goals and settings are not kept in it.
fn has_records(baseline: Option<&[u8]>) -> bool {
    let Some(baseline) = baseline.and_then(|bytes| DeviceSnapshot::decode(bytes).ok()) else {
        return false;
    };
    baseline.topics.iter().any(|topic| !topic.meta.deleted)
        || baseline.tasks.iter().any(|task| !task.meta.deleted)
        || (baseline.sessions.iter()).any(|session| !session.meta.deleted)
}

impl Core {
    pub fn import_state(&self) -> Result<ImportState, CoreError> {
        self.read(state)
    }

    /// Notes that there is nothing to import. Only for when neither the old store's file nor old
    /// settings exist: a file that cannot be read is a failed import.
    pub fn mark_fresh_install(&self, now_ms: i64) -> Result<(), CoreError> {
        self.write(|tx| match state(tx)? {
            ImportState::Pending => meta::set(tx, meta::IMPORT, &format!("fresh:{now_ms}")),
            ImportState::Fresh => Ok(()),
            ImportState::Done => Err(refused("already imported")),
        })
    }

    /// Gives the store the ID the other Macs know this one by, if it was opened before that was known.
    /// Only for a store that still waits for its import and holds nothing stamped with the ID it has.
    pub fn adopt_device_id(&self, id: &str) -> Result<(), CoreError> {
        if id.is_empty() {
            return Err(invalid("the device ID is empty"));
        }
        self.replace_device_id(id, |tx, old| {
            if state(tx)? != ImportState::Pending {
                return Err(refused("the store is in use under another ID"));
            }
            refuse_if_used(tx)?;
            tx.execute(
                "UPDATE settings SET modified_by = ?1 WHERE modified_by = ?2",
                [id, old],
            )?;
            Ok(())
        })
    }

    /// Takes over the data as a whole or, if it fails, not at all. For a store that has neither
    /// been imported to nor used.
    pub fn import_legacy(&self, data: LegacyData) -> Result<ImportReport, CoreError> {
        let report = self.write(|tx| import(tx, data, &self.device_id()))?;
        self.checkpoint();
        Ok(report)
    }
}

fn refused(reason: impl Into<String>) -> CoreError {
    CoreError::Import {
        reason: reason.into(),
    }
}

fn state(c: &Connection) -> Result<ImportState, CoreError> {
    Ok(match meta::get(c, meta::IMPORT)? {
        None => ImportState::Pending,
        Some(marker) if marker.starts_with("fresh:") => ImportState::Fresh,
        Some(_) => ImportState::Done,
    })
}

fn import(
    tx: &mut Write<'_>,
    mut data: LegacyData,
    device_id: &str,
) -> Result<ImportReport, CoreError> {
    match state(tx)? {
        ImportState::Pending => {}
        ImportState::Done => return Err(refused("already imported")),
        ImportState::Fresh => return Err(refused("the store was started without an import")),
    }
    refuse_if_used(tx)?;

    let now_ms = data.now_ms;
    let bytes = data.baseline.take();
    let baseline = (bytes.as_deref()).and_then(|bytes| DeviceSnapshot::decode(bytes).ok());
    let had_baseline = baseline.is_some();
    let here = Here {
        device_id,
        now_ms: if had_baseline {
            now_ms
        } else {
            DISTANT_PAST_MS
        },
    };
    let local = Local::new(data, here)?;
    let handed = Handed::new(&local);
    let tasks_without_topic = local.tasks_without_topic;

    // The defaults every new store has.
    tx.execute("DELETE FROM settings", [])?;
    if let Some(baseline) = &baseline {
        write_baseline(tx, baseline)?;
    }
    let keeps_sessions = write_changes(tx, local, baseline.as_ref(), here)?;
    resolve(tx)?;
    days::forget(tx)?;
    handed.check(tx)?;

    if let Some(baseline) = baseline
        && keeps_sessions
    {
        // The next pass keeps the time of the last file if it writes the same again. It sees by what
        // is noted whether it does, and by their number for icons and sessions, so not if a session
        // differs. Nor does it see whose file it was, or if another version would write it otherwise.
        let last = DeviceSnapshot {
            format_version: DeviceSnapshot::CURRENT_FORMAT,
            device_id: device_id.to_owned(),
            ..baseline
        };
        if Some(last.encode()?) == bytes {
            save_published(tx, &last)?;
        }
    }
    meta::set(tx, meta::IMPORT, &format!("done:{now_ms}"))?;

    for area in [
        Area::Topics,
        Area::Tasks,
        Area::Sessions,
        Area::Goals,
        Area::Settings,
        Area::Rewards,
    ] {
        tx.changed(area);
    }
    let shown = Counts::shown(tx)?;
    Ok(ImportReport {
        topics: shown.topics,
        tasks: shown.tasks,
        sessions: shown.sessions,
        goals: shown.goals,
        tasks_without_topic,
        had_baseline,
    })
}

/// Rows without the marker are no import's, as that leaves both or neither.
fn refuse_if_used(c: &Connection) -> Result<(), CoreError> {
    let is_used: bool = c.query_row(
        "SELECT EXISTS (SELECT 1 FROM topics) OR EXISTS (SELECT 1 FROM tasks)
             OR EXISTS (SELECT 1 FROM sessions) OR EXISTS (SELECT 1 FROM goals)
             OR EXISTS (SELECT 1 FROM settings WHERE modified_at <> ?2)
             OR EXISTS (SELECT 1 FROM meta WHERE key = ?1)",
        params![meta::HAS_BASELINE, DISTANT_PAST_MS],
        |row| row.get(0),
    )?;
    if is_used {
        return Err(refused("the new store already has data"));
    }
    Ok(())
}

/// The data as records, all stamped as changed now.
struct Local {
    topics: Vec<SyncTopic>,
    tasks: Vec<SyncTask>,
    sessions: Vec<SyncSession>,
    goals: Vec<SyncGoal>,
    settings: BTreeMap<&'static str, SyncSetting>,
    icons: Vec<String>,
    merged_topics: HashMap<String, String>,
    tasks_without_topic: u32,
}

impl Local {
    fn new(data: LegacyData, here: Here<'_>) -> Result<Self, CoreError> {
        let meta = here.stamp(here.now_ms, false);
        let optional_id = |id: Option<String>| id.map(|id| parse_id(&id)).transpose();

        let mut topics = Vec::with_capacity(data.topics.len());
        for topic in data.topics {
            topics.push(SyncTopic {
                id: parse_id(&topic.id)?,
                meta: meta.clone(),
                name: topic.name,
                color_hex: topic.color_hex,
                created_at_ms: topic.created_at_ms,
                merged_into: None,
            });
        }

        let mut tasks_without_topic: u32 = 0;
        let no_topic = new_id();
        let mut tasks = Vec::with_capacity(data.tasks.len());
        for task in data.tasks {
            let topic_id = optional_id(task.topic_id)?.unwrap_or_else(|| {
                tasks_without_topic = tasks_without_topic.saturating_add(1);
                no_topic.clone()
            });
            tasks.push(SyncTask {
                id: parse_id(&task.id)?,
                meta: meta.clone(),
                title: task.title,
                estimated_sessions: task.estimated_sessions,
                is_done: task.is_done,
                created_at_ms: task.created_at_ms,
                completed_at_ms: task.completed_at_ms,
                deadline_ms: task.deadline_ms,
                topic_id: Some(topic_id),
            });
        }
        if tasks_without_topic > 0 {
            topics.push(SyncTopic {
                id: no_topic,
                meta: meta.clone(),
                name: data.no_topic_name,
                color_hex: data.no_topic_color_hex,
                created_at_ms: data.now_ms,
                merged_into: None,
            });
        }

        let mut sessions = Vec::with_capacity(data.sessions.len());
        for session in data.sessions {
            sessions.push(SyncSession {
                id: parse_id(&session.id)?,
                meta: meta.clone(),
                kind: session.kind,
                started_at_ms: session.started_at_ms,
                ended_at_ms: session.ended_at_ms,
                // No file can hold another, and for 0 the app takes the time from start to end.
                active_seconds: if session.active_seconds.is_finite() {
                    session.active_seconds
                } else {
                    0.0
                },
                completed: session.completed,
                task_id: optional_id(session.task_id)?,
            });
        }

        let goals: Vec<SyncGoal> = (data.goals.into_iter())
            .map(|goal| SyncGoal {
                day_ms: goal.day_ms,
                meta: meta.clone(),
                kind: goal.kind,
                target: goal.target,
            })
            .collect();

        refuse_twins(&topics)?;
        refuse_twins(&tasks)?;
        refuse_twins(&sessions)?;
        refuse_twins(&goals)?;

        let mut merged_topics = HashMap::new();
        for (source, target) in data.merged_topics {
            merged_topics.insert(parse_id(&source)?, parse_id(&target)?);
        }
        Ok(Self {
            topics,
            tasks,
            sessions,
            goals,
            settings: settings(data.settings, data.selected_icon, here)?,
            icons: data.unlocked_icons,
            merged_topics,
            tasks_without_topic,
        })
    }
}

fn invalid(reason: impl Into<String>) -> CoreError {
    CoreError::Invalid {
        reason: reason.into(),
    }
}

/// The host gives rows that share an ID new ones. Any left would be lost without a word.
fn refuse_twins<R: Record>(records: &[R]) -> Result<(), CoreError> {
    let mut keys = HashSet::with_capacity(records.len());
    if records.iter().all(|record| keys.insert(record.key())) {
        Ok(())
    } else {
        Err(invalid(format!("two {} have the same ID", R::TABLE)))
    }
}

/// Every setting this version knows, by name.
fn settings(
    given: Vec<(String, SettingValue)>,
    selected_icon: String,
    here: Here<'_>,
) -> Result<BTreeMap<&'static str, SyncSetting>, CoreError> {
    let meta = here.stamp(here.now_ms, false);
    let mut settings: BTreeMap<&'static str, SyncSetting> = SettingKey::ALL
        .into_iter()
        .map(|key| {
            let value = match key {
                SettingKey::MenuBarIcon => SettingValue::Text(selected_icon.clone()),
                key => key.default_value(),
            };
            let meta = meta.clone();
            (key.name(), SyncSetting { value, meta })
        })
        .collect();
    for (name, value) in given {
        match settings.get_mut(name.as_str()) {
            Some(setting) if name != SettingKey::MenuBarIcon.name() => setting.value = value,
            _ => return Err(invalid("a setting is not one of those to import")),
        }
    }
    Ok(settings)
}

/// The records of the last file as they are, and the note that the rows are those of a file. Changes
/// are noted from here on.
fn write_baseline(tx: &mut Write<'_>, baseline: &DeviceSnapshot) -> Result<(), CoreError> {
    put(tx, by_key(&baseline.topics).into_values())?;
    put(tx, by_key(&baseline.tasks).into_values())?;
    put(tx, by_key(&baseline.sessions).into_values())?;
    put(tx, by_key(&baseline.goals).into_values())?;
    for (key, setting) in &baseline.settings {
        // Those of a newer version too.
        rows::put_setting(tx, key, setting)?;
    }
    icons::unlock(tx, &baseline.unlocked_icons)?;
    // What is noted of a task includes the topic it shows in.
    resolve(tx)?;
    meta::set(tx, meta::HAS_BASELINE, "1")
}

/// What is not as the last file has it; all there is without one. Returns whether each session of
/// that file is as it was.
fn write_changes(
    tx: &mut Write<'_>,
    local: Local,
    baseline: Option<&DeviceSnapshot>,
    here: Here<'_>,
) -> Result<bool, CoreError> {
    let empty = DeviceSnapshot {
        format_version: DeviceSnapshot::CURRENT_FORMAT,
        device_id: String::new(),
        device_name: String::new(),
        app_version: String::new(),
        exported_at_ms: 0,
        topics: Vec::new(),
        tasks: Vec::new(),
        sessions: Vec::new(),
        settings: BTreeMap::new(),
        goals: Vec::new(),
        unlocked_icons: Vec::new(),
    };
    let raw = baseline.unwrap_or(&empty);
    let seen: ResolvedState = sync::resolve(raw);

    let merged_topics = &local.merged_topics;
    let topics = changes(
        local.topics,
        (&raw.topics, &seen.topics),
        SyncTopic::same_content,
        here,
        |topic| topic.merged_into = merged_topics.get(&topic.id).cloned(),
    );
    let tasks = changes(
        local.tasks,
        (&raw.tasks, &seen.tasks),
        SyncTask::same_content,
        here,
        |_| {},
    );
    let sessions = changes(
        local.sessions,
        (&raw.sessions, &seen.sessions),
        SyncSession::same_content,
        here,
        |_| {},
    );
    let goals = changes(
        local.goals,
        (&raw.goals, &seen.goals),
        SyncGoal::same_content,
        here,
        |_| {},
    );
    put(tx, &topics)?;
    put(tx, &tasks)?;
    put(tx, &sessions)?;
    put(tx, &goals)?;

    for (key, setting) in &local.settings {
        let is_unchanged = (raw.settings.get(*key)).is_some_and(|published| {
            !published.meta.deleted && same_value(&published.value, &setting.value)
        });
        if !is_unchanged {
            rows::put_setting(tx, key, setting)?;
        }
    }
    icons::unlock(tx, &local.icons)?;

    let published = by_key(&raw.sessions);
    Ok(!sessions
        .iter()
        .any(|session| published.contains_key(&session.id)))
}

fn put<'a, R: Record + 'a>(
    c: &Connection,
    records: impl IntoIterator<Item = &'a R>,
) -> Result<(), CoreError> {
    rows::put(c, &records.into_iter().collect::<Vec<_>>())
}

/// `SnapshotCapture.diff`, without the records that stay as the baseline has them. The baseline comes
/// as it is in its file and as the views show it: those hide some records, a task of a deleted topic,
/// and change others, the sessions of that task and the tasks of a merged topic. A record is unchanged
/// if it is as either has it.
///
/// `local` comes stamped as changed. `bury` gives a tombstone what it has beside its stamp.
fn changes<R: Record>(
    local: Vec<R>,
    (raw, seen): (&[R], &[R]),
    is_same: impl Fn(&R, &R) -> bool,
    here: Here<'_>,
    bury: impl Fn(&mut R),
) -> Vec<R> {
    let raw = by_key(raw);
    let mut gone = by_key(seen);
    let mut changes = Vec::new();
    for record in local {
        let key = record.key();
        let as_shown = gone.remove(&key);
        let as_published = raw.get(&key).filter(|record| !record.meta().deleted);
        let is_unchanged = (as_shown.into_iter())
            .chain(as_published.copied())
            .any(|previous| is_same(&record, previous));
        if !is_unchanged {
            changes.push(record);
        }
    }
    for key in gone.into_keys() {
        if let Some(record) = raw.get(&key) {
            let mut tombstone = (*record).clone();
            *tombstone.meta_mut() = here.stamp(here.now_ms, true);
            bury(&mut tombstone);
            changes.push(tombstone);
        }
    }
    changes
}

fn by_key<R: Record>(records: &[R]) -> HashMap<R::Key, &R> {
    let mut by_key = HashMap::with_capacity(records.len());
    for record in records {
        by_key.entry(record.key()).or_insert(record);
    }
    by_key
}

/// The keys of what the earlier version shows.
struct Handed {
    topics: HashSet<String>,
    tasks: HashSet<String>,
    sessions: HashSet<String>,
    goals: HashSet<i64>,
}

impl Handed {
    fn new(local: &Local) -> Self {
        fn keys<R: Record>(records: &[R]) -> HashSet<R::Key> {
            records.iter().map(Record::key).collect()
        }
        Self {
            topics: keys(&local.topics),
            tasks: keys(&local.tasks),
            sessions: keys(&local.sessions),
            goals: keys(&local.goals),
        }
    }

    /// Fails unless the views show all of it. They may show more: if the old store is older than its
    /// baseline, restored from a backup, it can have a topic the baseline had deleted, and the tasks
    /// the baseline still has in it show again.
    fn check(&self, c: &Connection) -> Result<(), CoreError> {
        let expected = Counts {
            topics: count(self.topics.len()),
            tasks: count(self.tasks.len()),
            sessions: count(self.sessions.len()),
            goals: count(self.goals.len()),
        };
        let arrived = Counts {
            topics: found(c, SHOWN_TOPICS, &self.topics)?,
            tasks: found(c, SHOWN_TASKS, &self.tasks)?,
            sessions: found(c, SHOWN_SESSIONS, &self.sessions)?,
            goals: found(c, SHOWN_GOALS, &self.goals)?,
        };
        if arrived == expected {
            return Ok(());
        }
        Err(refused(format!(
            "the earlier version shows {expected}, but {arrived} arrived"
        )))
    }
}

/// The keys of what the views show.
const SHOWN_TOPICS: &str = "SELECT id FROM topics WHERE deleted = 0";
const SHOWN_TASKS: &str = "SELECT id FROM tasks WHERE visible_topic_id IS NOT NULL";
const SHOWN_SESSIONS: &str = "SELECT id FROM sessions WHERE deleted = 0";
const SHOWN_GOALS: &str = "SELECT day FROM goals WHERE deleted = 0";

fn found<K: FromSql + Eq + Hash>(
    c: &Connection,
    shown: &str,
    keys: &HashSet<K>,
) -> Result<u32, CoreError> {
    let mut statement = c.prepare(shown)?;
    let mut number = 0;
    for key in statement.query_map([], |row| row.get::<_, K>(0))? {
        if keys.contains(&key?) {
            number += 1;
        }
    }
    Ok(number)
}

fn count(number: usize) -> u32 {
    u32::try_from(number).unwrap_or(u32::MAX)
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct Counts {
    topics: u32,
    tasks: u32,
    sessions: u32,
    goals: u32,
}

impl Counts {
    /// All the views show.
    fn shown(c: &Connection) -> Result<Self, CoreError> {
        let count = |shown: &str| {
            c.query_row(&format!("SELECT count(*) FROM ({shown})"), [], |row| {
                row.get(0)
            })
        };
        Ok(Self {
            topics: count(SHOWN_TOPICS)?,
            tasks: count(SHOWN_TASKS)?,
            sessions: count(SHOWN_SESSIONS)?,
            goals: count(SHOWN_GOALS)?,
        })
    }
}

impl fmt::Display for Counts {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "{} topics, {} tasks, {} sessions and {} goals",
            self.topics, self.tasks, self.sessions, self.goals
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::TaskPatch;
    use crate::store::testing::{DEVICE, Place, assert_resolved, listen, strings};
    use crate::sync::SyncMeta;
    use crate::sync::capture::Rows;
    use crate::sync::testing::{
        DAY, T0, dump, goal, gone, input, meta, run, session, setting, snapshot, sync, task, topic,
        uuid,
    };
    use crate::testkit::legacy_data;

    /// When the import happens.
    const NOW: i64 = T0 + 60_000;

    fn local_stamp(modified_at_ms: i64, deleted: bool) -> SyncMeta {
        SyncMeta {
            modified_at_ms,
            modified_by: DEVICE.to_owned(),
            deleted,
        }
    }

    /// An empty store of the version before, with every default.
    fn nothing() -> LegacyData {
        LegacyData {
            baseline: None,
            now_ms: NOW,
            ..legacy_data(&DeviceSnapshot {
                unlocked_icons: vec!["note".to_owned()],
                ..snapshot(DEVICE)
            })
        }
    }

    /// The old store of a Mac that has applied `file` and changed nothing since.
    fn after(file: &DeviceSnapshot) -> LegacyData {
        LegacyData {
            now_ms: NOW,
            ..legacy_data(file)
        }
    }

    /// The last file of this Mac: live, merged, deleted and hidden records, made here and elsewhere.
    fn file() -> DeviceSnapshot {
        let [work, old, dead, home] = ["a1", "a2", "a3", "a4"].map(uuid);
        let [plain, moved, hidden, buried] = ["b1", "b2", "b3", "b4"].map(uuid);
        let mut settings: BTreeMap<String, SyncSetting> = SettingKey::ALL
            .map(|key| {
                (
                    key.name().to_owned(),
                    setting(key.default_value(), meta(0, "B")),
                )
            })
            .into();
        settings.insert(
            "timer.focusMinutes".to_owned(),
            setting(SettingValue::Int(50), meta(5, DEVICE)),
        );
        settings.insert(
            "newer.setting".to_owned(),
            setting(SettingValue::Bool(true), meta(6, "B")),
        );
        DeviceSnapshot {
            device_name: "Mac A".to_owned(),
            app_version: "1.0".to_owned(),
            exported_at_ms: T0 + 1_000,
            topics: vec![
                topic(&work, "Work", meta(0, "B")),
                SyncTopic {
                    merged_into: Some(work.clone()),
                    ..topic(&old, "Old", gone(1, "B"))
                },
                topic(&dead, "Dead", gone(2, DEVICE)),
                topic(&home, "Home", local_stamp(DISTANT_PAST_MS, false)),
            ],
            tasks: vec![
                task(&plain, Some(&work), meta(3, DEVICE)),
                task(&moved, Some(&old), meta(4, "B")),
                task(&hidden, Some(&dead), meta(5, "B")),
                task(&buried, Some(&work), gone(6, "B")),
            ],
            sessions: vec![
                session(&uuid("c1"), Some(&plain), meta(7, "B")),
                session(&uuid("c2"), Some(&hidden), meta(8, "B")),
                session(&uuid("c3"), None, meta(9, "B")),
            ],
            settings,
            goals: vec![
                goal(0, "minutes", 90, meta(0, "B")),
                goal(DAY, "sessions", 4, gone(1, "B")),
            ],
            unlocked_icons: vec!["note".to_owned(), "vinyl".to_owned()],
            ..snapshot(DEVICE)
        }
    }

    fn records(core: &Core) -> DeviceSnapshot {
        let rows = core.read(Rows::read).unwrap();
        DeviceSnapshot::decode(&rows.snapshot(&snapshot(DEVICE)).encode().unwrap()).unwrap()
    }

    fn topic_in(snapshot: &DeviceSnapshot, id: &str) -> SyncTopic {
        let mut topics = snapshot.topics.iter();
        topics.find(|topic| topic.id == id).unwrap().clone()
    }

    fn task_in(snapshot: &DeviceSnapshot, id: &str) -> SyncTask {
        let mut tasks = snapshot.tasks.iter();
        tasks.find(|task| task.id == id).unwrap().clone()
    }

    fn journal(core: &Core) -> Vec<String> {
        core.read(|c| {
            Ok(strings(
                c,
                "SELECT id FROM published_topics UNION ALL SELECT id FROM published_tasks
                 UNION ALL SELECT day FROM published_goals UNION ALL SELECT key FROM published_settings",
            ))
        })
        .unwrap()
    }

    #[test]
    fn a_new_store_waits_for_an_import() {
        let place = Place::new();
        let core = place.open_utc();
        assert_eq!(core.import_state(), Ok(ImportState::Pending));
        core.mark_fresh_install(NOW).unwrap();
        core.mark_fresh_install(NOW + 1).unwrap();
        assert_eq!(core.import_state(), Ok(ImportState::Fresh));
        drop(core);
        let core = place.open_utc();
        assert_eq!(core.import_state(), Ok(ImportState::Fresh));
        assert!(matches!(
            core.import_legacy(after(&file())),
            Err(CoreError::Import { .. })
        ));
        assert!(records(&core).topics.is_empty());
    }

    /// Stops in the middle of the sessions, when most of the rows are in.
    #[test]
    fn import_writes_everything_or_nothing() {
        let place = Place::new();
        let core = place.open_utc();
        let fail = format!(
            "CREATE TRIGGER fail BEFORE INSERT ON sessions WHEN NEW.id = '{}'
             BEGIN SELECT RAISE(ABORT, 'the disk is full'); END",
            uuid("c2")
        );
        place.raw().execute_batch(&fail).unwrap();
        let (before, heard) = (dump(&core), listen(&core));
        let error = core.import_legacy(after(&file())).unwrap_err();
        assert!(matches!(error, CoreError::Database { .. }), "{error}");
        assert_eq!(dump(&core), before);
        assert_eq!(core.import_state(), Ok(ImportState::Pending));
        assert!(!core.sync_has_baseline().unwrap());
        assert!(heard.take().is_empty());

        // A retry starts clean.
        place.raw().execute_batch("DROP TRIGGER fail").unwrap();
        let report = core.import_legacy(after(&file())).unwrap();
        assert_eq!((report.topics, report.tasks, report.sessions), (2, 2, 3));
        assert_eq!(core.import_state(), Ok(ImportState::Done));
        assert_eq!(heard.take().len(), 1);
    }

    #[test]
    fn count_mismatch_refuses_the_marker() {
        let place = Place::new();
        let core = place.open_utc();
        let before = dump(&core);
        let mut data = after(&file());
        // A topic that was not handed over, so the views would not show the task.
        data.tasks[0].topic_id = Some(uuid("a9"));
        let error = core.import_legacy(data).unwrap_err();
        let reason = "the earlier version shows 2 topics, 2 tasks, 3 sessions and 1 goals, \
                      but 2 topics, 1 tasks, 3 sessions and 1 goals arrived";
        assert_eq!(error, refused(reason));
        assert_eq!(dump(&core), before);
        assert_eq!(core.import_state(), Ok(ImportState::Pending));
    }

    #[test]
    fn import_twice_is_refused() {
        let place = Place::new();
        let core = place.open_utc();
        core.import_legacy(after(&file())).unwrap();
        let before = dump(&core);
        for data in [after(&file()), nothing()] {
            assert_eq!(core.import_legacy(data), Err(refused("already imported")));
        }
        assert_eq!(
            core.mark_fresh_install(NOW),
            Err(refused("already imported"))
        );
        assert_eq!(dump(&core), before);
    }

    #[test]
    fn a_store_in_use_is_left_alone() {
        let place = Place::new();
        let core = place.open_utc();
        core.add_topic("Mine", "#fff", T0).unwrap();
        let before = dump(&core);
        let result = core.import_legacy(after(&file()));
        assert_eq!(result, Err(refused("the new store already has data")));
        assert_eq!(dump(&core), before);
    }

    #[test]
    fn records_that_share_an_id_are_refused() {
        let edits: [Edit; 4] = [
            |data| data.topics.push(data.topics[0].clone()),
            |data| {
                let twin = LegacyTask {
                    id: data.tasks[0].id.to_lowercase(),
                    ..data.tasks[0].clone()
                };
                data.tasks.push(twin);
            },
            |data| data.sessions.push(data.sessions[0].clone()),
            |data| data.goals.push(data.goals[0].clone()),
        ];
        for edit in edits {
            let place = Place::new();
            let core = place.open_utc();
            let before = dump(&core);
            let mut data = after(&file());
            edit(&mut data);
            let error = core.import_legacy(data).unwrap_err();
            assert!(matches!(error, CoreError::Invalid { .. }), "{error}");
            assert_eq!(dump(&core), before);
        }
    }

    /// It stays as it is in the store, so that it is no change to the other Macs.
    #[test]
    fn an_empty_station_is_imported_as_none() {
        let place = Place::new();
        let core = place.open_utc();
        let mut data = after(&file());
        for key in [SettingKey::BreakStationId, SettingKey::SelectedStationId] {
            data.settings.retain(|(name, _)| name != key.name());
            (data.settings).push((key.name().to_owned(), SettingValue::Text(String::new())));
        }
        core.import_legacy(data).unwrap();
        let settings = core.settings().unwrap();
        assert_eq!(settings.break_station_id, None);
        assert_eq!(settings.selected_station_id, None);
    }

    #[test]
    fn what_no_store_holds_is_refused() {
        let edits: [Edit; 3] = [
            |data| data.topics[0].id = "1".to_owned(),
            |data| data.settings.push(("other".to_owned(), SettingValue::Null)),
            |data| {
                let icon = SettingKey::MenuBarIcon.name().to_owned();
                data.settings.push((icon, SettingValue::Null));
            },
        ];
        for edit in edits {
            let place = Place::new();
            let core = place.open_utc();
            let mut data = after(&file());
            edit(&mut data);
            let error = core.import_legacy(data).unwrap_err();
            assert!(matches!(error, CoreError::Invalid { .. }), "{error}");
        }
    }

    #[test]
    fn baseline_stamps_are_kept_for_unchanged_rows() {
        let place = Place::new();
        let core = place.open_utc();
        let report = core.import_legacy(after(&file())).unwrap();
        assert_eq!(
            report,
            ImportReport {
                topics: 2,
                tasks: 2,
                sessions: 3,
                goals: 1,
                tasks_without_topic: 0,
                had_baseline: true,
            }
        );
        // The task in the merged topic, the hidden ones, the tombstones and the setting of a newer
        // version are all as the file has them.
        let file = file();
        let rows = records(&core);
        assert_eq!(rows.topics, file.topics);
        assert_eq!(rows.tasks, file.tasks);
        assert_eq!(rows.sessions, file.sessions);
        assert_eq!(rows.settings, file.settings);
        assert_eq!(rows.goals, file.goals);
        assert_eq!(rows.unlocked_icons, file.unlocked_icons);
        assert!(journal(&core).is_empty());
        assert_resolved(&core);
        // And the first pass writes the file again.
        let bytes = file.encode().unwrap();
        for now in [NOW, T0 + 1_000, T0 + DAY] {
            assert_eq!(run(&core, input(&[], now)), (bytes.clone(), vec![]));
        }
    }

    #[test]
    fn changes_since_the_baseline_are_stamped_now() {
        let place = Place::new();
        let core = place.open_utc();
        let mut data = after(&file());
        data.topics[0].name = "Office".to_owned();
        data.tasks[1].is_done = true;
        data.tasks[1].completed_at_ms = Some(NOW - 5);
        data.sessions[0].task_id = None;
        data.goals[0].target = 120;
        for (key, value) in &mut data.settings {
            if key == "away.idleMinutes" {
                *value = SettingValue::Int(5);
            }
        }
        data.unlocked_icons.push("star".to_owned());
        data.selected_icon = "star".to_owned();
        core.import_legacy(data).unwrap();

        let (rows, file) = (records(&core), file());
        let now = local_stamp(NOW, false);
        let office = SyncTopic {
            name: "Office".to_owned(),
            meta: now.clone(),
            ..file.topics[0].clone()
        };
        assert_eq!(topic_in(&rows, &uuid("a1")), office);
        // A changed task names the topic it shows in.
        let done = SyncTask {
            is_done: true,
            completed_at_ms: Some(NOW - 5),
            topic_id: Some(uuid("a1")),
            meta: now.clone(),
            ..file.tasks[1].clone()
        };
        assert_eq!(task_in(&rows, &uuid("b2")), done);
        assert_eq!(rows.sessions[0].meta, now);
        assert_eq!(rows.sessions[0].task_id, None);
        assert_eq!(rows.goals[0], goal(0, "minutes", 120, now.clone()));
        let changed = ["away.idleMinutes", "rewards.menuBarIcon"];
        for (key, setting) in &rows.settings {
            if changed.contains(&key.as_str()) {
                assert_eq!(setting.meta, now, "{key}");
            } else {
                assert_eq!(setting, &file.settings[key], "{key}");
            }
        }
        // The rest is untouched.
        assert_eq!(rows.topics[1..], file.topics[1..]);
        assert_eq!(rows.sessions[1..], file.sessions[1..]);
        assert_eq!(rows.unlocked_icons, ["note", "star", "vinyl"]);
        // The file is another one now, so it gets a new time.
        assert_eq!(sync(&core, &[], NOW).exported_at_ms, NOW);
    }

    #[test]
    fn what_was_deleted_since_the_baseline_is_a_tombstone() {
        let place = Place::new();
        let core = place.open_utc();
        let mut data = after(&file());
        data.topics.retain(|topic| topic.id != uuid("a4"));
        data.tasks.retain(|task| task.id != uuid("b1"));
        data.sessions[0].task_id = None;
        data.goals.clear();
        core.import_legacy(data).unwrap();

        let (rows, file) = (records(&core), file());
        let now = local_stamp(NOW, true);
        let home = SyncTopic {
            meta: now.clone(),
            ..file.topics[3].clone()
        };
        assert_eq!(topic_in(&rows, &uuid("a4")), home);
        let plain = SyncTask {
            meta: now.clone(),
            ..file.tasks[0].clone()
        };
        assert_eq!(task_in(&rows, &uuid("b1")), plain);
        assert_eq!(rows.goals[0], goal(0, "minutes", 90, now));
        // Those deleted before, and the hidden one, are as they were.
        assert_eq!(rows.tasks[1..], file.tasks[1..]);
        assert_eq!(rows.goals[1], file.goals[1]);
    }

    #[test]
    fn pending_merge_becomes_a_tombstone_with_merged_into() {
        let place = Place::new();
        let core = place.open_utc();
        let mut data = after(&file());
        // Work went into Home, and with it the task the file has in Old, which went into Work.
        data.topics.retain(|topic| topic.id != uuid("a1"));
        for task in &mut data.tasks {
            task.topic_id = Some(uuid("a4"));
        }
        data.merged_topics = vec![
            (uuid("a1").to_lowercase(), uuid("a4")),
            // Made and merged without any file having it.
            (uuid("a8"), uuid("a4")),
        ];
        core.import_legacy(data).unwrap();
        let rows = records(&core);
        let work = topic_in(&rows, &uuid("a1"));
        assert_eq!(work.meta, local_stamp(NOW, true));
        assert_eq!(work.merged_into, Some(uuid("a4")));
        assert_eq!(rows.topics.len(), 4);
        // A merge that was sent before stays as it was.
        assert_eq!(topic_in(&rows, &uuid("a2")), file().topics[1]);
        for id in ["b1", "b2"] {
            let task = task_in(&rows, &uuid(id));
            assert_eq!(task.topic_id, Some(uuid("a4")));
            assert_eq!(task.meta, local_stamp(NOW, false));
        }
    }

    #[test]
    fn no_baseline_gives_distant_past_stamps() {
        // One that cannot be read is none.
        for baseline in [None, Some(b"{".to_vec())] {
            let place = Place::new();
            let core = place.open_utc();
            let data = LegacyData {
                baseline,
                merged_topics: vec![(uuid("a2"), uuid("a1"))],
                ..after(&file())
            };
            let report = core.import_legacy(data).unwrap();
            assert!(!report.had_baseline);
            assert!(!core.sync_has_baseline().unwrap());
            let rows = records(&core);
            let counts = (rows.topics.len(), rows.tasks.len(), rows.sessions.len());
            assert_eq!(counts, (2, 2, 3));
            let past = local_stamp(DISTANT_PAST_MS, false);
            let stamps = (rows.topics.iter().map(|r| &r.meta))
                .chain(rows.tasks.iter().map(|r| &r.meta))
                .chain(rows.sessions.iter().map(|r| &r.meta))
                .chain(rows.goals.iter().map(|r| &r.meta))
                .chain(rows.settings.values().map(|r| &r.meta));
            assert!(stamps.into_iter().all(|meta| *meta == past));
            // The first pass sends just that.
            let first = sync(&core, &[], NOW);
            assert_eq!((first.topics, first.tasks), (rows.topics, rows.tasks));
            assert_eq!(first.settings, rows.settings);
        }
    }

    /// The reason the baseline is noted last: with it first, every row would count as one no file
    /// has, and a delete would leave no trace for the other Macs.
    #[test]
    fn a_delete_after_the_import_reaches_the_other_macs() {
        let place = Place::new();
        let core = place.open_utc();
        core.import_legacy(after(&file())).unwrap();
        core.delete_task(&uuid("b1"), NOW + 5).unwrap();
        let sent = sync(&core, &[&file_of_b()], NOW + 10);
        let deleted = task_in(&sent, &uuid("b1"));
        assert_eq!(deleted.meta, local_stamp(NOW + 10, true));
        // The one from B with the task in it does not bring it back.
        let again = sync(&core, &[&file_of_b()], NOW + 20);
        assert_eq!(task_in(&again, &uuid("b1")), deleted);
    }

    fn file_of_b() -> DeviceSnapshot {
        DeviceSnapshot {
            device_id: "B".to_owned(),
            ..file()
        }
    }

    #[test]
    fn tasks_without_a_topic_get_one() {
        for with_baseline in [true, false] {
            let place = Place::new();
            let core = place.open_utc();
            let mut file = file();
            // The file has one of them so, and the other is new.
            file.tasks[0].topic_id = None;
            let mut data = after(&file);
            assert_eq!(data.tasks.len(), 1);
            data.tasks[0].topic_id = Some(uuid("a1"));
            for id in ["b1", "b9"] {
                let loose = LegacyTask {
                    id: uuid(id),
                    topic_id: None,
                    ..data.tasks[0].clone()
                };
                data.tasks.push(loose);
            }
            data.sessions[0].task_id = Some(uuid("b1"));
            if !with_baseline {
                data.baseline = None;
            }
            let report = core.import_legacy(data).unwrap();
            assert_eq!(report.tasks_without_topic, 2);
            assert_eq!((report.topics, report.tasks), (3, 3));

            let topics = core.topics().unwrap();
            let made = topics.iter().find(|t| t.name == "No topic").unwrap();
            assert_eq!((made.open_tasks, made.color_hex.as_str()), (2, "#8A8F98"));
            let stamp = local_stamp(if with_baseline { NOW } else { DISTANT_PAST_MS }, false);
            let rows = records(&core);
            assert_eq!(topic_in(&rows, &made.id).meta, stamp);
            for id in ["b1", "b9"] {
                let task = task_in(&rows, &uuid(id));
                assert_eq!(task.topic_id.as_ref(), Some(&made.id));
                assert_eq!(task.meta, stamp);
            }
            // Their sessions are as the file has them, though it shows them without a task.
            if with_baseline {
                assert_eq!(rows.sessions, file.sessions);
            }
            let filter = crate::core::SessionFilter {
                from_ms: i64::MIN,
                to_ms: i64::MAX,
                kind: None,
                task_id: Some(uuid("b1")),
                topic_id: None,
                completed: None,
            };
            assert_eq!(core.sessions_page(filter, 0, 10).unwrap().rows.len(), 1);
        }
    }

    #[test]
    fn without_such_tasks_there_is_no_extra_topic() {
        let place = Place::new();
        let core = place.open_utc();
        let report = core.import_legacy(after(&file())).unwrap();
        assert_eq!((report.topics, report.tasks_without_topic), (2, 0));
    }

    #[test]
    fn an_empty_old_store_is_an_import_too() {
        let place = Place::new();
        let core = place.open_utc();
        let report = core.import_legacy(nothing()).unwrap();
        assert_eq!((report.topics, report.goals), (0, 0));
        assert_eq!(core.import_state(), Ok(ImportState::Done));
        assert_eq!(core.settings().unwrap(), Default::default());
    }

    #[test]
    fn the_stats_count_the_imported_sessions() {
        let place = Place::new();
        let core = place.open_utc();
        assert_eq!(core.progress(NOW).unwrap().today_sessions, 0);
        core.import_legacy(after(&file())).unwrap();
        let expected: i64 = core
            .read(|c| {
                let sql = "SELECT count(*) FROM sessions WHERE completed = ?1 AND kind = ?2";
                Ok(c.query_row(sql, params![1, "focus"], |row| row.get(0))?)
            })
            .unwrap();
        assert_eq!(expected, 3);
        let total = core.reward_state().unwrap().achievements.total_sessions;
        assert_eq!(i64::from(total), expected);
    }

    /// A file as SwiftData lays it out, as far as it matters here.
    fn old_store(sql: &str) -> (tempfile::TempDir, String) {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("default.store");
        let c = Connection::open(&path).unwrap();
        c.execute_batch(sql).unwrap();
        (dir, path.to_str().unwrap().to_owned())
    }

    const TABLES: &str = "CREATE TABLE ZTOPIC (Z_PK INTEGER, ZNAME VARCHAR, ZDEADLINE TIMESTAMP);
        CREATE TABLE ZTODOTASK (Z_PK INTEGER, Z_ENT INTEGER, ZTITLE VARCHAR);
        CREATE TABLE ZFOCUSSESSION (Z_PK INTEGER, ZKINDRAW VARCHAR);
        INSERT INTO ZTOPIC VALUES (1, 'a', 0), (2, 'b', NULL);
        INSERT INTO ZTODOTASK VALUES (1, 2, 'c');";

    #[test]
    fn the_rows_of_an_old_store_are_counted() {
        let (_dir, path) = old_store(TABLES);
        let rows = LegacyRows {
            topics: 2,
            tasks: 1,
            sessions: 0,
        };
        let kind = LegacyStoreKind::Store { rows };
        assert_eq!(inspect_legacy_store(&path, None), Ok(kind));
    }

    #[test]
    fn an_old_store_is_told_from_other_files() {
        use LegacyStoreKind::{Empty, Newer, Unknown};
        let newer = format!("{TABLES} ALTER TABLE ZTODOTASK ADD COLUMN ZNOTE;");
        // All its tables and rows gone again is a database that once had some.
        let emptied = "PRAGMA journal_mode = WAL; CREATE TABLE a (b); DROP TABLE a;";
        for (sql, kind) in [
            (newer.as_str(), Newer),
            ("", Empty),
            (emptied, Empty),
            ("CREATE TABLE ZTOPIC (Z_PK INTEGER)", Unknown),
            ("CREATE TABLE other (id INTEGER)", Unknown),
        ] {
            let (_dir, path) = old_store(sql);
            assert_eq!(inspect_legacy_store(&path, None), Ok(kind), "{sql}");
        }
    }

    #[test]
    fn a_damaged_old_store_is_told_from_an_empty_one() {
        let (_dir, path) = old_store(TABLES);
        let whole = fs::read(&path).unwrap();
        for broken in [&b"xy"[..], &[b'x'; 5_000], &[0; 4_096], &whole[..5_000]] {
            fs::write(&path, broken).unwrap();
            let kind = inspect_legacy_store(&path, None);
            assert_eq!(kind, Ok(LegacyStoreKind::Damaged), "{}", broken.len());
        }
        // Cut off to nothing, with what was saved last still in the log.
        fs::write(&path, []).unwrap();
        fs::write(format!("{path}-wal"), [1; 100]).unwrap();
        assert_eq!(
            inspect_legacy_store(&path, None),
            Ok(LegacyStoreKind::Damaged)
        );
        assert!(fs::exists(format!("{path}-wal")).unwrap());
    }

    type LogEdit = fn(&mut Vec<u8>);

    /// An old store that was open when its files were copied: `sql` is only in the log, which `edit`
    /// changes, and `checkpointed` in the file.
    fn open_store(checkpointed: &str, sql: &str, edit: LogEdit) -> (tempfile::TempDir, String) {
        let (dir, path) = old_store("PRAGMA journal_mode = WAL;");
        let c = Connection::open(&path).unwrap();
        c.execute_batch(checkpointed).unwrap();
        c.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
            .unwrap();
        c.execute_batch(sql).unwrap();
        let copy = dir.path().join("copy").to_str().unwrap().to_owned();
        fs::copy(&path, &copy).unwrap();
        fs::copy(format!("{path}-shm"), format!("{copy}-shm")).unwrap();
        let mut log = fs::read(format!("{path}-wal")).unwrap();
        edit(&mut log);
        fs::write(format!("{copy}-wal"), log).unwrap();
        (dir, copy)
    }

    /// Logs of which SQLite takes nothing, without an error.
    const UNREADABLE: [(&str, LogEdit); 4] = [
        ("garbage", |log| log.fill(0xA5)),
        ("header", |log| log[9] ^= 1),
        ("first frame", |log| log[32 + 24 + 100] ^= 1),
        ("cut in the first frame", |log| log.truncate(1_000)),
    ];

    /// The tables of a young store may be nowhere but in its log.
    #[test]
    fn an_empty_file_with_a_log_is_damaged_unless_the_log_has_the_tables() {
        for (name, edit) in UNREADABLE {
            let (_dir, path) = open_store("", TABLES, edit);
            assert!(fs::metadata(&path).unwrap().len() >= 4_096);
            let kind = inspect_legacy_store(&path, None);
            assert_eq!(kind, Ok(LegacyStoreKind::Damaged), "{name}");
        }
        let (_dir, path) = open_store("", TABLES, |_| {});
        let kind = inspect_legacy_store(&path, None);
        assert!(
            matches!(kind, Ok(LegacyStoreKind::Store { .. })),
            "{kind:?}"
        );
    }

    const NO_ROWS: LegacyStoreKind = LegacyStoreKind::Store {
        rows: LegacyRows {
            topics: 0,
            tasks: 0,
            sessions: 0,
        },
    };

    fn empty_tables() -> String {
        format!("{TABLES} DELETE FROM ZTOPIC; DELETE FROM ZTODOTASK;")
    }

    /// Else the next pass would delete all of it on every Mac.
    #[test]
    fn no_rows_beside_an_unreadable_log_are_not_taken_for_deleted() {
        const ROW: &str = "INSERT INTO ZTOPIC VALUES (1, 'a', 0)";
        let published = file().encode().unwrap();
        let mut nothing_live = file();
        for topic in &mut nothing_live.topics {
            topic.meta.deleted = true;
        }
        for task in &mut nothing_live.tasks {
            task.meta.deleted = true;
        }
        for session in &mut nothing_live.sessions {
            session.meta.deleted = true;
        }
        let nothing_live = nothing_live.encode().unwrap();
        for (name, edit) in UNREADABLE {
            for (baseline, expected) in [
                (Some(&published[..]), LegacyStoreKind::Damaged),
                (Some(&nothing_live[..]), NO_ROWS),
                (Some(&b"no snapshot"[..]), NO_ROWS),
                (None, NO_ROWS),
            ] {
                let (_dir, path) = open_store(&empty_tables(), ROW, edit);
                let kind = inspect_legacy_store(&path, baseline);
                assert_eq!(kind, Ok(expected), "{name}");
            }
            // What the file itself has shows that not all was deleted.
            let (_dir, path) = open_store(TABLES, ROW, edit);
            let kind = inspect_legacy_store(&path, Some(&published));
            assert!(matches!(kind, Ok(LegacyStoreKind::Store { .. })), "{name}");
        }
    }

    #[test]
    fn a_store_whose_rows_were_all_deleted_is_whole() {
        const DELETE: &str = "DELETE FROM ZTOPIC; DELETE FROM ZTODOTASK;";
        let published = file().encode().unwrap();
        // The deletes are in the log, or in the file with an empty log or none beside it.
        let (_dir, logged) = open_store(TABLES, DELETE, |_| {});
        let (_dir, emptied) = open_store(&empty_tables(), "", |_| {});
        let (_dir, closed) = old_store(&empty_tables());
        // Or in both, as a checkpoint leaves the log as it is.
        let sql = format!("{DELETE} PRAGMA wal_checkpoint(FULL);");
        let (_dir, kept) = open_store(TABLES, &sql, |_| {});
        assert!(fs::metadata(format!("{kept}-wal")).unwrap().len() > 0);
        for path in [logged, emptied, closed, kept] {
            let kind = inspect_legacy_store(&path, Some(&published));
            assert_eq!(kind, Ok(NO_ROWS), "{path}");
        }
    }

    #[test]
    fn a_copy_that_is_not_there_is_an_error() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("none").to_str().unwrap().to_owned();
        let error = inspect_legacy_store(&path, None).unwrap_err();
        assert!(matches!(error, CoreError::Database { .. }), "{error}");
        assert!(!error.to_string().contains(&path));
        assert!(!fs::exists(&path).unwrap());
    }

    const OTHER_ID: &str = "C4D1E0A7-9F52-4B1D-8E36-70A2B95D3C48";

    #[test]
    fn a_store_that_waits_takes_another_id() {
        let place = Place::new();
        let core = place.open_utc();
        core.adopt_device_id(OTHER_ID).unwrap();
        assert_eq!(core.device_id(), OTHER_ID);
        core.adopt_device_id(OTHER_ID).unwrap();
        let stamped = "SELECT DISTINCT modified_by FROM settings";
        let ids = core.read(|c| Ok(strings(c, stamped))).unwrap();
        assert_eq!(ids, [OTHER_ID]);
        drop(core);
        let core = place.open_utc();
        assert_eq!(core.device_id(), OTHER_ID);

        // The ID it was opened with is nowhere, and what is done later has the new one.
        core.import_legacy(after(&file())).unwrap();
        core.add_topic("New", "#fff", NOW).unwrap();
        let sent = sync(&core, &[], NOW);
        assert_eq!(sent.device_id, OTHER_ID);
        let new = sent.topics.iter().find(|topic| topic.name == "New");
        assert_eq!(new.unwrap().meta.modified_by, OTHER_ID);
    }

    #[test]
    fn a_store_in_use_keeps_its_id() {
        let uses: [fn(&Core); 5] = [
            |core| {
                core.import_legacy(after(&file())).unwrap();
            },
            |core| core.mark_fresh_install(NOW).unwrap(),
            |core| {
                core.add_topic("Mine", "#fff", NOW).unwrap();
            },
            |core| {
                core.set_setting(SettingKey::FocusMinutes, SettingValue::Int(30), NOW)
                    .unwrap();
            },
            |core| {
                sync(core, &[], NOW);
            },
        ];
        for using in uses {
            let place = Place::new();
            let core = place.open_utc();
            using(&core);
            let before = dump(&core);
            let error = core.adopt_device_id(OTHER_ID).unwrap_err();
            assert!(matches!(error, CoreError::Import { .. }), "{error}");
            assert_eq!(core.device_id(), DEVICE);
            assert_eq!(dump(&core), before);
        }
        let error = Place::new().open_utc().adopt_device_id("").unwrap_err();
        assert!(matches!(error, CoreError::Invalid { .. }), "{error}");
    }

    /// A merge or a delete whose tombstone has gone in the meantime is no longer in the file, which
    /// is then another one.
    #[test]
    fn an_old_baseline_keeps_its_rules() {
        let place = Place::new();
        let core = place.open_utc();
        let now = T0 + 91 * DAY;
        let data = LegacyData {
            now_ms: now,
            ..after(&file())
        };
        core.import_legacy(data).unwrap();
        let sent = sync(&core, &[], now);
        assert_eq!(sent.exported_at_ms, now);
        assert!(sent.topics.iter().all(|topic| !topic.meta.deleted));
    }

    /// B on the version before the core, which has all that `file` has and hears of nothing, as of
    /// `now_ms`.
    fn unaware(file: &DeviceSnapshot, now_ms: i64) -> DeviceSnapshot {
        DeviceSnapshot {
            device_id: "B".to_owned(),
            exported_at_ms: now_ms,
            ..file.clone()
        }
    }

    /// What A shows after its first two passes, `days` after the import. The first one may still send
    /// what the second has forgotten.
    fn shown_after_two_passes(data: LegacyData, days: i64) -> ResolvedState {
        let place = Place::new();
        let core = place.open_utc();
        core.import_legacy(data).unwrap();
        let now = NOW + days * DAY;
        sync(&core, &[&unaware(&file(), now)], now);
        let second = sync(&core, &[&unaware(&file(), now + 1_000)], now + 2_000);
        assert_resolved(&core);
        sync::resolve(&second)
    }

    fn ids<R: Record<Key = String>>(records: &[R]) -> Vec<String> {
        let mut ids: Vec<String> = records.iter().map(Record::key).collect();
        ids.sort();
        ids
    }

    /// A tombstone is kept for 90 days from when it is first sent, not from the import.
    #[test]
    fn what_was_deleted_before_the_import_stays_deleted() {
        for days in [1, 89, 91] {
            let mut data = after(&file());
            // Work with its two tasks, and the goal.
            data.topics.retain(|topic| topic.id != uuid("a1"));
            data.tasks.clear();
            for session in &mut data.sessions {
                session.task_id = None;
            }
            data.goals.clear();
            let shown = shown_after_two_passes(data, days);
            assert_eq!(ids(&shown.topics), [uuid("a4")], "{days} days");
            assert!(shown.tasks.is_empty(), "{days} days");
            assert!(shown.goals.is_empty(), "{days} days");
            assert_eq!(shown.sessions.len(), 3, "{days} days");
        }
    }

    #[test]
    fn what_was_merged_before_the_import_stays_merged() {
        for days in [1, 89, 91] {
            let mut data = after(&file());
            data.topics.retain(|topic| topic.id != uuid("a1"));
            for task in &mut data.tasks {
                task.topic_id = Some(uuid("a4"));
            }
            data.merged_topics = vec![(uuid("a1"), uuid("a4"))];
            let shown = shown_after_two_passes(data, days);
            assert_eq!(ids(&shown.topics), [uuid("a4")], "{days} days");
            assert_eq!(ids(&shown.tasks), [uuid("b1"), uuid("b2")], "{days} days");
            for task in &shown.tasks {
                assert_eq!(task.topic_id, Some(uuid("a4")), "{days} days");
            }
        }
    }

    /// The change was never sent, so to the others it was never made.
    #[test]
    fn a_change_undone_after_the_import_is_no_edit() {
        let place = Place::new();
        let core = place.open_utc();
        let mut data = after(&file());
        data.topics[0].name = "Office".to_owned();
        core.import_legacy(data).unwrap();
        core.update_topic(&uuid("a1"), Some("Work"), None, NOW + 5)
            .unwrap();
        // B renamed it after the last pass, but before that.
        let mut other = unaware(&file(), NOW + 6);
        other.topics[0].name = "Arbeit".to_owned();
        other.topics[0].meta = meta(30_000, "B");
        let sent = sync(&core, &[&other], NOW + 10);
        assert_eq!(topic_in(&sent, &uuid("a1")), other.topics[0]);
    }

    /// The file has the task in the topic that was merged, the store in the one it shows in.
    #[test]
    fn a_change_undone_in_a_merged_topic_is_no_edit() {
        let place = Place::new();
        let core = place.open_utc();
        let mut data = after(&file());
        let task = data.tasks.iter_mut().find(|task| task.id == uuid("b2"));
        let title = std::mem::replace(&mut task.unwrap().title, "Other".to_owned());
        core.import_legacy(data).unwrap();
        let patch = TaskPatch {
            title: Some(title),
            ..TaskPatch::default()
        };
        core.update_task(&uuid("b2"), patch, NOW + 5).unwrap();
        let (bytes, _) = run(&core, input(&[], NOW + 10));
        assert_eq!(bytes, file().encode().unwrap());
    }

    #[test]
    fn what_no_file_had_leaves_no_trace_when_deleted() {
        let place = Place::new();
        let core = place.open_utc();
        let mut data = after(&file());
        data.topics.push(LegacyTopic {
            id: uuid("a7"),
            ..data.topics[0].clone()
        });
        data.tasks.push(LegacyTask {
            id: uuid("b7"),
            topic_id: Some(uuid("a7")),
            ..data.tasks[0].clone()
        });
        core.import_legacy(data).unwrap();
        core.delete_topic(&uuid("a7"), NOW + 5).unwrap();
        let (bytes, _) = run(&core, input(&[], NOW + 10));
        assert_eq!(bytes, file().encode().unwrap());
    }

    /// Other bytes than the last file must not go out under its time. Sessions are not noted when they
    /// change, so this rests on what the import says about the file.
    #[test]
    fn a_file_that_differs_gets_a_new_time() {
        let edits: [Edit; 5] = [
            |data| data.sessions[2].active_seconds += 1.0,
            |data| {
                data.sessions.remove(2);
            },
            |data| data.unlocked_icons.push("star".to_owned()),
            // Written by another Mac, or not as this version writes it.
            |data| {
                let mut file = file();
                file.device_id = "B".to_owned();
                data.baseline = Some(file.encode().unwrap());
            },
            |data| data.baseline.as_mut().unwrap().push(b' '),
        ];
        for (index, edit) in edits.into_iter().enumerate() {
            let place = Place::new();
            let core = place.open_utc();
            let mut data = after(&file());
            edit(&mut data);
            core.import_legacy(data).unwrap();
            assert_eq!(sync(&core, &[], NOW).exported_at_ms, NOW, "edit {index}");
        }
    }

    /// The store came back from a backup and the baseline did not.
    #[test]
    fn a_store_older_than_its_baseline_is_imported() {
        let place = Place::new();
        let core = place.open_utc();
        let mut data = after(&file());
        // Still there, so the task the file has in it shows again.
        data.topics.push(LegacyTopic {
            id: uuid("a3"),
            ..data.topics[0].clone()
        });
        let report = core.import_legacy(data.clone()).unwrap();
        assert_eq!((report.topics, report.tasks), (3, 3));
        assert!(task_in(&records(&core), &uuid("b3")).meta == file().tasks[2].meta);

        // It does not make up for one that is lost.
        data.tasks[0].topic_id = Some(uuid("a9"));
        let core = Place::new();
        let error = core.open_utc().import_legacy(data).unwrap_err();
        assert!(error.to_string().contains("2 tasks"), "{error}");
        assert!(error.to_string().contains("1 tasks"), "{error}");
    }

    #[test]
    fn a_duration_that_is_no_number_becomes_0() {
        for seconds in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
            let place = Place::new();
            let core = place.open_utc();
            let mut data = after(&file());
            data.sessions[0].active_seconds = seconds;
            core.import_legacy(data).unwrap();
            let id = uuid("c1");
            let sessions = sync(&core, &[], NOW).sessions;
            let session = sessions.iter().find(|session| session.id == id).unwrap();
            assert_eq!(session.active_seconds, 0.0);
        }
    }

    type Edit = fn(&mut LegacyData);

    /// Nothing the app writes, but nothing its store or the types rule out either.
    #[test]
    fn odd_data_is_imported_as_it_is() {
        const YEAR_1: i64 = DISTANT_PAST_MS;
        const YEAR_9999: i64 = 253_402_300_799_999;
        let edits: [(&str, Edit); 11] = [
            ("as it is", |_| {}),
            ("negative time", |data| {
                data.sessions[0].active_seconds = -5.0
            }),
            ("huge time", |data| data.sessions[0].active_seconds = 1e300),
            ("ends before it starts", |data| {
                data.sessions[0].ended_at_ms = data.sessions[0].started_at_ms - 1_000_000;
            }),
            ("year 1", |data| {
                data.topics[0].created_at_ms = YEAR_1;
                data.tasks[0].deadline_ms = Some(YEAR_1);
                data.sessions[0].started_at_ms = YEAR_1;
                data.sessions[0].ended_at_ms = YEAR_1;
            }),
            ("year 9999", |data| {
                data.topics[0].created_at_ms = YEAR_9999;
                data.tasks[0].deadline_ms = Some(YEAR_9999);
                data.sessions[0].started_at_ms = YEAR_9999;
                data.sessions[0].ended_at_ms = YEAR_9999;
            }),
            ("empty texts", |data| {
                data.topics[0].name.clear();
                data.topics[0].color_hex.clear();
                data.tasks[0].title.clear();
            }),
            ("a zero character and a long text", |data| {
                data.topics[0].name = "a\0b".to_owned();
                data.tasks[0].title = "ế".repeat(500_000);
            }),
            ("unknown kind", |data| {
                data.sessions[0].kind = "nap".to_owned()
            }),
            ("session of no task", |data| {
                data.sessions[0].task_id = Some(uuid("b9"));
            }),
            ("one ID for three kinds", |data| {
                let id = data.topics[0].id.clone();
                data.tasks[0].id.clone_from(&id);
                data.sessions[0].id.clone_from(&id);
                data.sessions[0].task_id = Some(id);
            }),
        ];
        for (name, edit) in edits {
            for with_baseline in [true, false] {
                let place = Place::new();
                let core = place.open_utc();
                let mut data = after(&file());
                edit(&mut data);
                if !with_baseline {
                    data.baseline = None;
                }
                let (topic, task, session) = (&data.topics[0], &data.tasks[0], &data.sessions[0]);
                let (topic, task, session) = (topic.clone(), task.clone(), session.clone());
                let report = core.import_legacy(data).unwrap();
                let counts = (report.topics, report.tasks, report.sessions);
                assert_eq!(counts, (2, 2, 3), "{name}");

                let rows = records(&core);
                let row = topic_in(&rows, &topic.id);
                let content = (row.name, row.color_hex, row.created_at_ms);
                let expected = (topic.name, topic.color_hex, topic.created_at_ms);
                assert!(content == expected, "{name}");
                let row = task_in(&rows, &task.id);
                assert!(row.title == task.title, "{name}");
                assert_eq!(row.deadline_ms, task.deadline_ms, "{name}");
                let mut sessions = rows.sessions.iter();
                let row = sessions.find(|row| row.id == session.id).unwrap();
                let content = (&row.kind, row.started_at_ms, row.ended_at_ms);
                let expected = (&session.kind, session.started_at_ms, session.ended_at_ms);
                assert_eq!(content, expected, "{name}");
                assert_eq!(row.active_seconds, session.active_seconds, "{name}");

                ask_everything(&core);
                let first = run(&core, input(&[], NOW)).0;
                assert!(DeviceSnapshot::decode(&first).is_ok(), "{name}");
                ask_everything(&core);
                assert_resolved(&core);
            }
        }
    }

    /// What the app asks for on its screens.
    fn ask_everything(core: &Core) {
        let all = crate::core::SessionFilter {
            from_ms: i64::MIN,
            to_ms: i64::MAX,
            kind: None,
            task_id: None,
            topic_id: None,
            completed: None,
        };
        assert_eq!(core.sessions_page(all, 0, 10).unwrap().rows.len(), 3);
        assert_eq!(core.topics().unwrap().len(), 2);
        core.task_board(None, NOW).unwrap();
        core.done_tasks(None, 0, 10, NOW).unwrap();
        core.progress(NOW).unwrap();
        core.heatmap(NOW - 30 * DAY, NOW, NOW).unwrap();
        core.weekly_totals(12, NOW).unwrap();
        core.estimate_report(None, 5).unwrap();
        core.reward_state().unwrap();
        core.settings().unwrap();
        core.current_goal().unwrap();
    }
}
