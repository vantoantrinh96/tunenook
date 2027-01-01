//! Records for the tests of merging and of the pass, as the Swift tests build them.

use rusqlite::types::Value;

use super::{
    DeviceSnapshot, SyncEffect, SyncGoal, SyncMeta, SyncPassInput, SyncPassOutcome, SyncSession,
    SyncSetting, SyncTask, SyncTopic,
};
use crate::core::Core;
use crate::store::testing::strings;
use crate::sync::SyncValue;

/// Times in the builders count from here.
pub(crate) const T0: i64 = 1_800_000_000_000;
pub(crate) const DAY: i64 = 86_400_000;

pub(crate) fn meta(ms: i64, by: &str) -> SyncMeta {
    SyncMeta {
        modified_at_ms: T0 + ms,
        modified_by: by.to_owned(),
        deleted: false,
    }
}

pub(crate) fn gone(ms: i64, by: &str) -> SyncMeta {
    SyncMeta {
        deleted: true,
        ..meta(ms, by)
    }
}

pub(crate) fn topic(id: &str, name: &str, meta: SyncMeta) -> SyncTopic {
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
pub(crate) fn merged(id: &str, into: &str) -> SyncTopic {
    SyncTopic {
        merged_into: Some(into.to_owned()),
        ..topic(id, "n", gone(0, "A"))
    }
}

pub(crate) fn task(id: &str, topic: Option<&str>, meta: SyncMeta) -> SyncTask {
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

pub(crate) fn session(id: &str, task: Option<&str>, meta: SyncMeta) -> SyncSession {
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

pub(crate) fn goal(ms: i64, kind: &str, target: i64, meta: SyncMeta) -> SyncGoal {
    SyncGoal {
        day_ms: T0 + ms,
        meta,
        kind: kind.to_owned(),
        target,
    }
}

pub(crate) fn setting(value: SyncValue, meta: SyncMeta) -> SyncSetting {
    SyncSetting { value, meta }
}

/// An empty snapshot of the device.
pub(crate) fn snapshot(device: &str) -> DeviceSnapshot {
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

/// An ID that a file can hold. Other letters than hexadecimal ones are not for here.
pub(crate) fn uuid(name: &str) -> String {
    format!("{name:0>8}-0000-4000-8000-000000000000").to_uppercase()
}

/// A pass over the files of these Macs, with the radio stopped.
pub(crate) fn input(remotes: &[&DeviceSnapshot], now_ms: i64) -> SyncPassInput {
    SyncPassInput {
        remote_files: remotes.iter().map(|r| r.encode().unwrap()).collect(),
        incomplete: false,
        first_sync_choice: None,
        radio_is_stopped: true,
        device_name: "Mac A".to_owned(),
        app_version: "1.0".to_owned(),
        now_ms,
    }
}

/// The bytes and the effects of a pass that has to get through.
pub(crate) fn run(core: &Core, input: SyncPassInput) -> (Vec<u8>, Vec<SyncEffect>) {
    match core.sync_pass(input).unwrap() {
        SyncPassOutcome::Done { file, effects, .. } => (file, effects),
        other => panic!("{other:?}"),
    }
}

/// The file of such a pass.
pub(crate) fn sync(core: &Core, remotes: &[&DeviceSnapshot], now_ms: i64) -> DeviceSnapshot {
    DeviceSnapshot::decode(&run(core, input(remotes, now_ms)).0).unwrap()
}

/// Everything in the store, table by table.
pub(crate) fn dump(core: &Core) -> Vec<(String, Vec<Vec<Value>>)> {
    core.read(|c| {
        let tables = strings(
            c,
            "SELECT name FROM sqlite_schema WHERE type = 'table' ORDER BY name",
        );
        let rows = |table: &String| {
            let mut statement = c
                .prepare(&format!("SELECT * FROM {table} ORDER BY 1"))
                .unwrap();
            let count = statement.column_count();
            let rows = statement
                .query_map([], |row| (0..count).map(|n| row.get(n)).collect())
                .unwrap();
            rows.map(Result::unwrap).collect()
        };
        Ok(tables.iter().map(|t| (t.clone(), rows(t))).collect())
    })
    .unwrap()
}
