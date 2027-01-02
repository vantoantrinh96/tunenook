//! Taking over the data of the version before the core, across the bridge.

use tunenook_core::import;

use crate::core::{Core, StoreError};
use crate::store::SettingValue;

/// What the version before the core has. IDs are UUIDs, each once among the records of its kind.
/// Times are cut to whole milliseconds as that version's snapshots cut them: down.
#[derive(uniffi::Record)]
pub struct LegacyData {
    pub topics: Vec<LegacyTopic>,
    pub tasks: Vec<LegacyTask>,
    pub sessions: Vec<LegacySession>,
    pub goals: Vec<LegacyGoal>,
    /// One left out has its default. The icon is not among them.
    pub settings: Vec<LegacySetting>,
    pub unlocked_icons: Vec<String>,
    /// The menu bar icon in use.
    pub selected_icon: String,
    /// Merges the sync may not have sent yet.
    pub merged_topics: Vec<LegacyMerge>,
    /// The bytes of the baseline file, if there is one. One that cannot be read counts as none, as
    /// it did in that version.
    pub baseline: Option<Vec<u8>>,
    /// The name and color of the topic made for tasks without one, if there are any.
    pub no_topic_name: String,
    pub no_topic_color_hex: String,
    pub now_ms: i64,
}

#[derive(uniffi::Record)]
pub struct LegacyTopic {
    pub id: String,
    pub name: String,
    pub color_hex: String,
    pub created_at_ms: i64,
}

#[derive(uniffi::Record)]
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

#[derive(uniffi::Record)]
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

#[derive(uniffi::Record)]
pub struct LegacyGoal {
    /// The start of the focus day it counts from.
    pub day_ms: i64,
    /// As a snapshot writes it.
    pub kind: String,
    pub target: i64,
}

#[derive(uniffi::Record)]
pub struct LegacySetting {
    /// As a snapshot writes it.
    pub key: String,
    pub value: SettingValue,
}

/// A topic that is gone, and the one it went into.
#[derive(uniffi::Record)]
pub struct LegacyMerge {
    pub source_id: String,
    pub target_id: String,
}

/// What the views show after the import.
#[derive(Debug, PartialEq, uniffi::Record)]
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
#[derive(Debug, PartialEq, uniffi::Enum)]
pub enum ImportState {
    /// Not at all yet: the store must not be used.
    Pending,
    /// With the data of the version before the core.
    Done,
    /// Empty, as there was no such data.
    Fresh,
}

/// How many rows the old store holds.
#[derive(Debug, PartialEq, uniffi::Record)]
pub struct LegacyRows {
    pub topics: u32,
    pub tasks: u32,
    pub sessions: u32,
}

/// What the file of the old store is.
#[derive(Debug, PartialEq, uniffi::Enum)]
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

impl From<LegacyData> for import::LegacyData {
    fn from(data: LegacyData) -> Self {
        Self {
            topics: data.topics.into_iter().map(Into::into).collect(),
            tasks: data.tasks.into_iter().map(Into::into).collect(),
            sessions: data.sessions.into_iter().map(Into::into).collect(),
            goals: data.goals.into_iter().map(Into::into).collect(),
            settings: (data.settings.into_iter())
                .map(|setting| (setting.key, setting.value.into()))
                .collect(),
            unlocked_icons: data.unlocked_icons,
            selected_icon: data.selected_icon,
            merged_topics: (data.merged_topics.into_iter())
                .map(|merge| (merge.source_id, merge.target_id))
                .collect(),
            baseline: data.baseline,
            no_topic_name: data.no_topic_name,
            no_topic_color_hex: data.no_topic_color_hex,
            now_ms: data.now_ms,
        }
    }
}

impl From<LegacyTopic> for import::LegacyTopic {
    fn from(topic: LegacyTopic) -> Self {
        Self {
            id: topic.id,
            name: topic.name,
            color_hex: topic.color_hex,
            created_at_ms: topic.created_at_ms,
        }
    }
}

impl From<LegacyTask> for import::LegacyTask {
    fn from(task: LegacyTask) -> Self {
        Self {
            id: task.id,
            title: task.title,
            estimated_sessions: task.estimated_sessions,
            is_done: task.is_done,
            created_at_ms: task.created_at_ms,
            completed_at_ms: task.completed_at_ms,
            deadline_ms: task.deadline_ms,
            topic_id: task.topic_id,
        }
    }
}

impl From<LegacySession> for import::LegacySession {
    fn from(session: LegacySession) -> Self {
        Self {
            id: session.id,
            kind: session.kind,
            started_at_ms: session.started_at_ms,
            ended_at_ms: session.ended_at_ms,
            active_seconds: session.active_seconds,
            completed: session.completed,
            task_id: session.task_id,
        }
    }
}

impl From<LegacyGoal> for import::LegacyGoal {
    fn from(goal: LegacyGoal) -> Self {
        Self {
            day_ms: goal.day_ms,
            kind: goal.kind,
            target: goal.target,
        }
    }
}

impl From<import::ImportReport> for ImportReport {
    fn from(report: import::ImportReport) -> Self {
        Self {
            topics: report.topics,
            tasks: report.tasks,
            sessions: report.sessions,
            goals: report.goals,
            tasks_without_topic: report.tasks_without_topic,
            had_baseline: report.had_baseline,
        }
    }
}

impl From<import::ImportState> for ImportState {
    fn from(state: import::ImportState) -> Self {
        match state {
            import::ImportState::Pending => Self::Pending,
            import::ImportState::Done => Self::Done,
            import::ImportState::Fresh => Self::Fresh,
        }
    }
}

impl From<import::LegacyRows> for LegacyRows {
    fn from(rows: import::LegacyRows) -> Self {
        Self {
            topics: rows.topics,
            tasks: rows.tasks,
            sessions: rows.sessions,
        }
    }
}

impl From<import::LegacyStoreKind> for LegacyStoreKind {
    fn from(kind: import::LegacyStoreKind) -> Self {
        match kind {
            import::LegacyStoreKind::Store { rows } => Self::Store { rows: rows.into() },
            import::LegacyStoreKind::Empty => Self::Empty,
            import::LegacyStoreKind::Damaged => Self::Damaged,
            import::LegacyStoreKind::Unknown => Self::Unknown,
            import::LegacyStoreKind::Newer => Self::Newer,
        }
    }
}

/// Looks at a copy of the old store before SwiftData opens it. Never for the original, as it may take
/// the log into the file.
///
/// `baseline` is the last file this device wrote, if any. If that has records, while the store has
/// none beside a log that could not be read, they were lost and not deleted: an import would delete
/// them on the other Macs too.
///
/// Fails only if the copy could not be read for another reason than what is in it.
#[uniffi::export]
pub fn inspect_legacy_store(
    copy_path: String,
    baseline: Option<Vec<u8>>,
) -> Result<LegacyStoreKind, StoreError> {
    Ok(import::inspect_legacy_store(&copy_path, baseline.as_deref())?.into())
}

#[uniffi::export]
impl Core {
    pub fn import_state(&self) -> Result<ImportState, StoreError> {
        Ok(self.inner.import_state()?.into())
    }

    /// Notes that there is nothing to import. Only for when the old store's file does not exist: one
    /// that cannot be read is a failed import.
    pub fn mark_fresh_install(&self, now_ms: i64) -> Result<(), StoreError> {
        Ok(self.inner.mark_fresh_install(now_ms)?)
    }

    /// Gives the store the ID the other Macs know this one by, if it was opened before that was known.
    /// Only for a store that still waits for its import and holds nothing stamped with the ID it has.
    pub fn adopt_device_id(&self, id: String) -> Result<(), StoreError> {
        Ok(self.inner.adopt_device_id(&id)?)
    }

    /// Takes over the data as a whole or, if it fails, not at all. For a store that has neither
    /// been imported to nor used.
    pub fn import_legacy(&self, data: LegacyData) -> Result<ImportReport, StoreError> {
        Ok(self.inner.import_legacy(data.into())?.into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::tests::{NOW_MS, open};
    use crate::store::SettingKey;

    const TOPIC: &str = "00000000-0000-4000-8000-0000000000A1";
    const TASK: &str = "00000000-0000-4000-8000-0000000000B1";

    fn data() -> LegacyData {
        LegacyData {
            topics: vec![LegacyTopic {
                id: TOPIC.to_owned(),
                name: "Work".to_owned(),
                color_hex: "#123456".to_owned(),
                created_at_ms: 1,
            }],
            tasks: vec![LegacyTask {
                id: TASK.to_owned(),
                title: "Write".to_owned(),
                estimated_sessions: 3,
                is_done: true,
                created_at_ms: 2,
                completed_at_ms: Some(3),
                deadline_ms: Some(4),
                topic_id: Some(TOPIC.to_owned()),
            }],
            sessions: vec![LegacySession {
                id: "00000000-0000-4000-8000-0000000000C1".to_owned(),
                kind: "focus".to_owned(),
                started_at_ms: 5,
                ended_at_ms: 6,
                active_seconds: 0.5,
                completed: true,
                task_id: Some(TASK.to_owned()),
            }],
            goals: vec![LegacyGoal {
                day_ms: 0,
                kind: "sessions".to_owned(),
                target: 7,
            }],
            settings: vec![LegacySetting {
                key: "timer.focusMinutes".to_owned(),
                value: SettingValue::Int { value: 50 },
            }],
            unlocked_icons: vec!["flame".to_owned()],
            selected_icon: "flame".to_owned(),
            merged_topics: vec![LegacyMerge {
                source_id: TASK.to_owned(),
                target_id: TOPIC.to_owned(),
            }],
            baseline: None,
            no_topic_name: "No topic".to_owned(),
            no_topic_color_hex: "#8A8F98".to_owned(),
            now_ms: NOW_MS,
        }
    }

    #[test]
    fn every_field_arrives() {
        let place = open();
        let core = &place.core;
        assert_eq!(core.import_state().unwrap(), ImportState::Pending);
        let report = core.import_legacy(data()).unwrap();
        let expected = ImportReport {
            topics: 1,
            tasks: 1,
            sessions: 1,
            goals: 1,
            tasks_without_topic: 0,
            had_baseline: false,
        };
        assert_eq!(report, expected);
        assert_eq!(core.import_state().unwrap(), ImportState::Done);

        let topic = core.topics().unwrap().remove(0);
        assert_eq!((topic.name.as_str(), topic.created_at_ms), ("Work", 1));
        assert_eq!(topic.color_hex, "#123456");
        let task = core.task(TASK.to_owned(), NOW_MS).unwrap().unwrap();
        assert_eq!((task.title.as_str(), task.estimated_sessions), ("Write", 3));
        assert!(task.is_done);
        let times = (task.created_at_ms, task.completed_at_ms, task.deadline_ms);
        assert_eq!(times, (2, Some(3), Some(4)));
        assert_eq!(task.actual_sessions, 1);
        assert_eq!(core.current_goal().unwrap().target, 7);
        assert_eq!(core.settings().unwrap().focus_minutes, 50);
        assert_eq!(core.reward_state().unwrap().selected_id, "flame");
    }

    #[test]
    fn a_second_import_is_an_import_error() {
        let place = open();
        place.core.import_legacy(data()).unwrap();
        let error = place.core.import_legacy(data()).unwrap_err();
        let reason = "already imported".to_owned();
        assert_eq!(error, StoreError::Import { reason });
    }

    #[test]
    fn a_fresh_store_says_so() {
        let place = open();
        place.core.mark_fresh_install(NOW_MS).unwrap();
        assert_eq!(place.core.import_state().unwrap(), ImportState::Fresh);
        let minutes = SettingValue::Int { value: 30 };
        (place.core)
            .set_setting(SettingKey::FocusMinutes, minutes, NOW_MS)
            .unwrap();
    }

    #[test]
    fn the_id_changes_only_before_the_import() {
        let place = open();
        place.core.adopt_device_id("first".to_owned()).unwrap();
        assert_eq!(place.core.device_id(), "first");
        place.core.import_legacy(data()).unwrap();
        let error = place.core.adopt_device_id("second".to_owned()).unwrap_err();
        assert!(matches!(error, StoreError::Import { .. }));
        assert_eq!(place.core.device_id(), "first");
    }

    #[test]
    fn a_file_that_is_not_there_is_an_error() {
        let error = inspect_legacy_store("/nowhere/default.store".to_owned(), None).unwrap_err();
        assert!(matches!(error, StoreError::Database { .. }));
    }
}
