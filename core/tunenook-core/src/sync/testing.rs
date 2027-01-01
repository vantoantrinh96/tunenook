//! Records for the tests of merging, as the Swift tests build them.

use super::{DeviceSnapshot, SyncGoal, SyncMeta, SyncSession, SyncSetting, SyncTask, SyncTopic};
use crate::sync::SyncValue;

/// Times in the builders count from here.
pub(super) const T0: i64 = 1_800_000_000_000;
pub(super) const DAY: i64 = 86_400_000;

pub(super) fn meta(ms: i64, by: &str) -> SyncMeta {
    SyncMeta {
        modified_at_ms: T0 + ms,
        modified_by: by.to_owned(),
        deleted: false,
    }
}

pub(super) fn gone(ms: i64, by: &str) -> SyncMeta {
    SyncMeta {
        deleted: true,
        ..meta(ms, by)
    }
}

pub(super) fn topic(id: &str, name: &str, meta: SyncMeta) -> SyncTopic {
    SyncTopic {
        id: id.to_owned(),
        meta,
        name: name.to_owned(),
        color_hex: "#fff".to_owned(),
        created_at_ms: T0 - 1_000_000,
        merged_into: None,
    }
}

/// A deleted topic.
pub(super) fn merged(id: &str, into: &str) -> SyncTopic {
    SyncTopic {
        merged_into: Some(into.to_owned()),
        ..topic(id, "n", gone(0, "A"))
    }
}

pub(super) fn task(id: &str, topic: Option<&str>, meta: SyncMeta) -> SyncTask {
    SyncTask {
        id: id.to_owned(),
        meta,
        title: "t".to_owned(),
        estimated_sessions: 1,
        is_done: false,
        created_at_ms: T0 - 1_000_000,
        completed_at_ms: None,
        deadline_ms: None,
        topic_id: topic.map(str::to_owned),
    }
}

pub(super) fn session(id: &str, task: Option<&str>, meta: SyncMeta) -> SyncSession {
    SyncSession {
        id: id.to_owned(),
        meta,
        kind: "focus".to_owned(),
        started_at_ms: T0 - 500_000,
        ended_at_ms: T0 - 400_000,
        active_seconds: 100.0,
        completed: true,
        task_id: task.map(str::to_owned),
    }
}

pub(super) fn goal(ms: i64, kind: &str, target: i64, meta: SyncMeta) -> SyncGoal {
    SyncGoal {
        day_ms: T0 + ms,
        meta,
        kind: kind.to_owned(),
        target,
    }
}

pub(super) fn setting(value: SyncValue, meta: SyncMeta) -> SyncSetting {
    SyncSetting { value, meta }
}

/// An empty snapshot of the device.
pub(super) fn snapshot(device: &str) -> DeviceSnapshot {
    DeviceSnapshot {
        format_version: DeviceSnapshot::CURRENT_FORMAT,
        device_id: device.to_owned(),
        device_name: device.to_owned(),
        app_version: String::new(),
        exported_at_ms: 0,
        topics: vec![],
        tasks: vec![],
        sessions: vec![],
        settings: Default::default(),
        goals: vec![],
        unlocked_icons: vec![],
    }
}
