//! The snapshot file: what one Mac has, as the other Macs read it.

use std::cmp::Ordering;
use std::collections::{BTreeMap, HashSet};

use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;

use super::date;
use super::json::{Document, Problem, Value, Writer};
pub use crate::core::SettingValue as SyncValue;
use crate::error::CoreError;

/// Who changed a record last, and when.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncMeta {
    pub modified_at_ms: i64,
    /// The ID of a device.
    pub modified_by: String,
    pub deleted: bool,
}

/// IDs are UUIDs in upper case, here and in the other records.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncTopic {
    pub id: String,
    pub meta: SyncMeta,
    pub name: String,
    pub color_hex: String,
    pub created_at_ms: i64,
    /// The topic a deleted one was merged into.
    pub merged_into: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncTask {
    pub id: String,
    pub meta: SyncMeta,
    pub title: String,
    pub estimated_sessions: i64,
    pub is_done: bool,
    pub created_at_ms: i64,
    pub completed_at_ms: Option<i64>,
    pub deadline_ms: Option<i64>,
    pub topic_id: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct SyncSession {
    pub id: String,
    pub meta: SyncMeta,
    pub kind: String,
    pub started_at_ms: i64,
    pub ended_at_ms: i64,
    pub active_seconds: f64,
    pub completed: bool,
    pub task_id: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncSetting {
    pub value: SyncValue,
    pub meta: SyncMeta,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncGoal {
    /// The start of the focus day it counts from.
    pub day_ms: i64,
    pub meta: SyncMeta,
    pub kind: String,
    pub target: i64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct DeviceSnapshot {
    /// `decode` takes any: see `SnapshotHeader`.
    pub format_version: i64,
    pub device_id: String,
    pub device_name: String,
    pub app_version: String,
    pub exported_at_ms: i64,
    pub topics: Vec<SyncTopic>,
    pub tasks: Vec<SyncTask>,
    pub sessions: Vec<SyncSession>,
    /// By key, including those this version does not know.
    pub settings: BTreeMap<String, SyncSetting>,
    pub goals: Vec<SyncGoal>,
    pub unlocked_icons: Vec<String>,
}

/// Just enough of a file to tell whether this version can read the rest. Read it first: a file with
/// a format above `DeviceSnapshot::CURRENT_FORMAT` is another Mac's with a newer app, whatever else
/// is in it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SnapshotHeader {
    pub format_version: i64,
    pub device_name: Option<String>,
}

impl SyncMeta {
    /// The later change wins; of two at the same time, the one by the larger device ID.
    pub fn wins_over(&self, other: &SyncMeta) -> bool {
        self.modified_at_ms
            .cmp(&other.modified_at_ms)
            .then_with(|| compare(&self.modified_by, &other.modified_by))
            .is_gt()
    }
}

/// `same_content` leaves out who changed a record and when, and where a topic was merged into.
impl SyncTopic {
    pub fn same_content(&self, other: &SyncTopic) -> bool {
        self.id == other.id
            && same(&self.name, &other.name)
            && same(&self.color_hex, &other.color_hex)
            && self.created_at_ms == other.created_at_ms
    }
}

impl SyncTask {
    pub fn same_content(&self, other: &SyncTask) -> bool {
        self.id == other.id
            && same(&self.title, &other.title)
            && self.estimated_sessions == other.estimated_sessions
            && self.is_done == other.is_done
            && self.created_at_ms == other.created_at_ms
            && self.completed_at_ms == other.completed_at_ms
            && self.deadline_ms == other.deadline_ms
            && self.topic_id == other.topic_id
    }
}

impl SyncSession {
    pub fn same_content(&self, other: &SyncSession) -> bool {
        self.id == other.id
            && same(&self.kind, &other.kind)
            && self.started_at_ms == other.started_at_ms
            && self.ended_at_ms == other.ended_at_ms
            && self.active_seconds == other.active_seconds
            && self.completed == other.completed
            && self.task_id == other.task_id
    }
}

impl SyncSetting {
    pub fn same_content(&self, other: &SyncSetting) -> bool {
        same_value(&self.value, &other.value)
    }
}

impl SyncGoal {
    pub fn same_content(&self, other: &SyncGoal) -> bool {
        self.day_ms == other.day_ms && same(&self.kind, &other.kind) && self.target == other.target
    }
}

/// Text as Swift orders it: by its canonical form, in which an accented letter is the same whether
/// it is one character or two.
pub(super) fn compare(a: &str, b: &str) -> Ordering {
    if a.is_ascii() && b.is_ascii() {
        a.cmp(b)
    } else {
        a.nfc().cmp(b.nfc())
    }
}

/// Whether two texts are equal to Swift.
pub(super) fn same(a: &str, b: &str) -> bool {
    a == b || compare(a, b).is_eq()
}

pub(crate) fn same_value(a: &SyncValue, b: &SyncValue) -> bool {
    match (a, b) {
        (SyncValue::Text(a), SyncValue::Text(b)) => same(a, b),
        (a, b) => a == b,
    }
}

/// The form that texts equal to Swift share. Its order is that of `compare`.
pub(super) fn canonical(text: &str) -> String {
    text.nfc().collect()
}

fn refused(reason: impl Into<String>) -> CoreError {
    CoreError::Snapshot {
        reason: reason.into(),
    }
}

impl SnapshotHeader {
    pub fn decode(data: &[u8]) -> Result<Self, CoreError> {
        let document = Document::read(data).map_err(refused)?;
        let [format_version, device_name] = document
            .root()
            .fields(["formatVersion", "deviceName"])
            .map_err(refused)?;
        Ok(SnapshotHeader {
            format_version: format_version.get(Value::int).map_err(refused)?,
            device_name: device_name.get_optional(text).map_err(refused)?,
        })
    }
}

impl DeviceSnapshot {
    /// The format this version writes, and the newest it can read.
    pub const CURRENT_FORMAT: i64 = 1;

    /// Reads a whole file or nothing of it. Keys this version does not know are left out, and so lost
    /// when the snapshot is written again.
    pub fn decode(data: &[u8]) -> Result<Self, CoreError> {
        Self::from_json(data).map_err(refused)
    }

    fn from_json(data: &[u8]) -> Result<Self, String> {
        let document = Document::read(data)?;
        let [
            format_version,
            device_id,
            device_name,
            app_version,
            exported_at,
            topics,
            tasks,
            sessions,
            settings,
            goals,
            unlocked_icons,
        ] = document.root().fields([
            "formatVersion",
            "deviceID",
            "deviceName",
            "appVersion",
            "exportedAt",
            "topics",
            "tasks",
            "sessions",
            "settings",
            "goals",
            "unlockedIcons",
        ])?;
        Ok(DeviceSnapshot {
            format_version: format_version.get(Value::int)?,
            device_id: device_id.get(text)?,
            device_name: device_name.get(text)?,
            app_version: app_version.get(text)?,
            exported_at_ms: exported_at.get(time)?,
            topics: records(topics.get(Value::list)?, topic)?,
            tasks: records(tasks.get(Value::list)?, task)?,
            sessions: records(sessions.get(Value::list)?, session)?,
            settings: read_settings(settings.get(|value| value.members()?.collect())?)?,
            goals: records(goals.get(Value::list)?, goal)?,
            unlocked_icons: unlocked_icons.get(|value| value.list()?.map(text).collect())?,
        })
    }

    /// Fails where `encode` would.
    pub(super) fn check(&self) -> Result<(), CoreError> {
        if self.sessions.iter().all(|s| s.active_seconds.is_finite()) {
            Ok(())
        } else {
            Err(refused("activeSeconds is not finite"))
        }
    }

    /// The bytes the version before the core writes for the same content. Fails if a session's active
    /// time is not a finite number, which JSON cannot hold.
    pub fn encode(&self) -> Result<Vec<u8>, CoreError> {
        self.check()?;
        // What a record takes, with some room for long titles.
        let records = self.topics.len() + self.tasks.len() + self.sessions.len();
        let mut writer = Writer::with_capacity(1024 + 480 * records);
        writer.object(|w| {
            w.field("appVersion").string(&self.app_version);
            w.field("deviceID").string(&self.device_id);
            w.field("deviceName").string(&self.device_name);
            write_time(w.field("exportedAt"), self.exported_at_ms);
            w.field("formatVersion").int(self.format_version);
            w.field("goals").list(
                sorted(&self.goals, |a, b| a.day_ms.cmp(&b.day_ms)),
                write_goal,
            );
            w.field("sessions").list(
                sorted(&self.sessions, |a, b| a.id.cmp(&b.id)),
                write_session,
            );
            w.field("settings").object(|w| {
                for (key, setting) in &self.settings {
                    write_setting(w.key(key), setting);
                }
            });
            w.field("tasks")
                .list(sorted(&self.tasks, |a, b| a.id.cmp(&b.id)), write_task);
            w.field("topics")
                .list(sorted(&self.topics, |a, b| a.id.cmp(&b.id)), write_topic);
            w.field("unlockedIcons").list(
                sorted(&self.unlocked_icons, |a, b| compare(a, b)),
                |w, icon| w.string(icon),
            );
        });
        Ok(writer.finish())
    }
}

/// Equal items stay in their order, as with Swift's `sort`.
fn sorted<T>(items: &[T], compare: impl Fn(&T, &T) -> Ordering) -> Vec<&T> {
    let mut items: Vec<&T> = items.iter().collect();
    items.sort_by(|a, b| compare(a, b));
    items
}

fn records<'a, T>(
    values: impl Iterator<Item = Value<'a>>,
    read: impl Fn(Value<'a>) -> Result<T, String>,
) -> Result<Vec<T>, String> {
    values.map(read).collect()
}

fn text(value: Value<'_>) -> Result<String, Problem> {
    value.string().map(Into::into)
}

fn time(value: Value<'_>) -> Result<i64, Problem> {
    date::parse(&value.string()?).ok_or("is not a date")
}

/// Swift stops reading the text at a zero character.
fn id(value: Value<'_>) -> Result<String, Problem> {
    let text = value.string()?;
    let text = text.split('\0').next().unwrap_or_default();
    // The other lengths are notations Swift does not know.
    if text.len() != 36 {
        return Err("is not a UUID");
    }
    let id = Uuid::try_parse(text).map_err(|_| "is not a UUID")?;
    Ok(id
        .hyphenated()
        .encode_upper(&mut Uuid::encode_buffer())
        .to_owned())
}

fn meta(value: Value<'_>) -> Result<SyncMeta, String> {
    let [modified_at, modified_by, deleted] =
        value.fields(["modifiedAt", "modifiedBy", "deleted"])?;
    Ok(SyncMeta {
        modified_at_ms: modified_at.get(time)?,
        modified_by: modified_by.get(text)?,
        deleted: deleted.get(Value::bool)?,
    })
}

fn topic(value: Value<'_>) -> Result<SyncTopic, String> {
    let [id_, meta_, name, color_hex, created_at, merged_into] =
        value.fields(["id", "meta", "name", "colorHex", "createdAt", "mergedInto"])?;
    Ok(SyncTopic {
        id: id_.get(id)?,
        meta: meta(meta_.get(Ok)?)?,
        name: name.get(text)?,
        color_hex: color_hex.get(text)?,
        created_at_ms: created_at.get(time)?,
        merged_into: merged_into.get_optional(id)?,
    })
}

fn task(value: Value<'_>) -> Result<SyncTask, String> {
    let [
        id_,
        meta_,
        title,
        estimated_sessions,
        is_done,
        created_at,
        completed_at,
        deadline,
        topic_id,
    ] = value.fields([
        "id",
        "meta",
        "title",
        "estimatedSessions",
        "isDone",
        "createdAt",
        "completedAt",
        "deadline",
        "topicID",
    ])?;
    Ok(SyncTask {
        id: id_.get(id)?,
        meta: meta(meta_.get(Ok)?)?,
        title: title.get(text)?,
        estimated_sessions: estimated_sessions.get(Value::int)?,
        is_done: is_done.get(Value::bool)?,
        created_at_ms: created_at.get(time)?,
        completed_at_ms: completed_at.get_optional(time)?,
        deadline_ms: deadline.get_optional(time)?,
        topic_id: topic_id.get_optional(id)?,
    })
}

fn session(value: Value<'_>) -> Result<SyncSession, String> {
    let [
        id_,
        meta_,
        kind,
        started_at,
        ended_at,
        active_seconds,
        completed,
        task_id,
    ] = value.fields([
        "id",
        "meta",
        "kind",
        "startedAt",
        "endedAt",
        "activeSeconds",
        "completed",
        "taskID",
    ])?;
    Ok(SyncSession {
        id: id_.get(id)?,
        meta: meta(meta_.get(Ok)?)?,
        kind: kind.get(text)?,
        started_at_ms: started_at.get(time)?,
        ended_at_ms: ended_at.get(time)?,
        active_seconds: active_seconds.get(Value::double)?,
        completed: completed.get(Value::bool)?,
        task_id: task_id.get_optional(id)?,
    })
}

fn goal(value: Value<'_>) -> Result<SyncGoal, String> {
    let [day, meta_, kind, target] = value.fields(["day", "meta", "kind", "target"])?;
    Ok(SyncGoal {
        day_ms: day.get(time)?,
        meta: meta(meta_.get(Ok)?)?,
        kind: kind.get(text)?,
        target: target.get(Value::int)?,
    })
}

/// Keys that are equal to Swift are one setting, the first of them.
fn read_settings(
    members: Vec<(std::borrow::Cow<'_, str>, Value<'_>)>,
) -> Result<BTreeMap<String, SyncSetting>, String> {
    let mut seen = HashSet::new();
    let mut settings = BTreeMap::new();
    for (key, value) in members {
        if seen.insert(canonical(&key)) {
            settings.insert(key.into_owned(), setting(value)?);
        }
    }
    Ok(settings)
}

fn setting(value: Value<'_>) -> Result<SyncSetting, String> {
    let [value, meta_] = value.fields(["value", "meta"])?;
    Ok(SyncSetting {
        // Null is a value here, not a missing one.
        value: value.get(|value| {
            if value.is_null() {
                return Ok(SyncValue::Null);
            }
            let as_bool = value.bool().map(SyncValue::Bool);
            as_bool
                .or_else(|_| value.int().map(SyncValue::Int))
                .or_else(|_| text(value).map(SyncValue::Text))
                .map_err(|_| "is not null, a boolean, an integer or a string")
        })?,
        meta: meta(meta_.get(Ok)?)?,
    })
}

// Fields are written in the order of their names.

fn write_time(w: &mut Writer, ms: i64) {
    w.plain(|out| date::write(ms, out));
}

fn write_meta(w: &mut Writer, meta: &SyncMeta) {
    w.field("meta").object(|w| {
        w.field("deleted").bool(meta.deleted);
        write_time(w.field("modifiedAt"), meta.modified_at_ms);
        w.field("modifiedBy").string(&meta.modified_by);
    });
}

fn write_topic(w: &mut Writer, topic: &SyncTopic) {
    w.object(|w| {
        w.field("colorHex").string(&topic.color_hex);
        write_time(w.field("createdAt"), topic.created_at_ms);
        w.field("id").string(&topic.id);
        if let Some(id) = &topic.merged_into {
            w.field("mergedInto").string(id);
        }
        write_meta(w, &topic.meta);
        w.field("name").string(&topic.name);
    });
}

fn write_task(w: &mut Writer, task: &SyncTask) {
    w.object(|w| {
        if let Some(ms) = task.completed_at_ms {
            write_time(w.field("completedAt"), ms);
        }
        write_time(w.field("createdAt"), task.created_at_ms);
        if let Some(ms) = task.deadline_ms {
            write_time(w.field("deadline"), ms);
        }
        w.field("estimatedSessions").int(task.estimated_sessions);
        w.field("id").string(&task.id);
        w.field("isDone").bool(task.is_done);
        write_meta(w, &task.meta);
        w.field("title").string(&task.title);
        if let Some(id) = &task.topic_id {
            w.field("topicID").string(id);
        }
    });
}

fn write_session(w: &mut Writer, session: &SyncSession) {
    w.object(|w| {
        w.field("activeSeconds").double(session.active_seconds);
        w.field("completed").bool(session.completed);
        write_time(w.field("endedAt"), session.ended_at_ms);
        w.field("id").string(&session.id);
        w.field("kind").string(&session.kind);
        write_meta(w, &session.meta);
        write_time(w.field("startedAt"), session.started_at_ms);
        if let Some(id) = &session.task_id {
            w.field("taskID").string(id);
        }
    });
}

fn write_goal(w: &mut Writer, goal: &SyncGoal) {
    w.object(|w| {
        write_time(w.field("day"), goal.day_ms);
        w.field("kind").string(&goal.kind);
        write_meta(w, &goal.meta);
        w.field("target").int(goal.target);
    });
}

fn write_setting(w: &mut Writer, setting: &SyncSetting) {
    w.object(|w| {
        write_meta(w, &setting.meta);
        w.field("value");
        match &setting.value {
            SyncValue::Int(n) => w.int(*n),
            SyncValue::Bool(on) => w.bool(*on),
            SyncValue::Text(text) => w.string(text),
            SyncValue::Null => w.null(),
        }
    });
}

/// The cases of `SyncSnapshotTests.swift`, under their names, and the header.
/// `fastDateParseMatchesFormatter` is in `date`.
#[cfg(test)]
mod tests {
    use std::time::{Duration, Instant};

    use super::*;
    use crate::core::{SettingKey, SyncedSettings};
    use crate::store::DISTANT_PAST_MS;
    use crate::store::testing::Place;

    const TOPIC: &str = "00000000-0000-4000-8000-00000000000A";
    const TASK: &str = "00000000-0000-4000-8000-00000000000B";
    const SESSION: &str = "00000000-0000-4000-8000-00000000000C";

    fn meta(modified_at_ms: i64, by: &str) -> SyncMeta {
        SyncMeta {
            modified_at_ms,
            modified_by: by.to_owned(),
            deleted: false,
        }
    }

    fn sample() -> DeviceSnapshot {
        let setting = |value, at| SyncSetting {
            value,
            meta: meta(at, "A"),
        };
        DeviceSnapshot {
            format_version: DeviceSnapshot::CURRENT_FORMAT,
            device_id: "dev-1".to_owned(),
            device_name: "Mac".to_owned(),
            app_version: String::new(),
            exported_at_ms: 1_700_000_000_123,
            topics: vec![SyncTopic {
                id: TOPIC.to_owned(),
                meta: meta(100_500, "A"),
                name: "Swift".to_owned(),
                color_hex: "#FF0000".to_owned(),
                created_at_ms: 50_250,
                merged_into: None,
            }],
            tasks: vec![SyncTask {
                id: TASK.to_owned(),
                meta: meta(101_000, "A"),
                title: "Read".to_owned(),
                estimated_sessions: 3,
                is_done: false,
                created_at_ms: 60_000,
                completed_at_ms: None,
                deadline_ms: Some(900_000),
                topic_id: Some(TOPIC.to_owned()),
            }],
            sessions: vec![SyncSession {
                id: SESSION.to_owned(),
                meta: meta(102_000, "A"),
                kind: "focus".to_owned(),
                started_at_ms: 70_000,
                ended_at_ms: 1_570_000,
                active_seconds: 1500.0,
                completed: true,
                task_id: Some(TASK.to_owned()),
            }],
            settings: BTreeMap::from([
                (
                    "timer.focusMinutes".to_owned(),
                    setting(SyncValue::Int(30), 103_000),
                ),
                (
                    "music.breakStationID".to_owned(),
                    setting(SyncValue::Null, 104_000),
                ),
            ]),
            goals: vec![SyncGoal {
                day_ms: 86_400_000,
                meta: meta(105_000, "A"),
                kind: "sessions".to_owned(),
                target: 4,
            }],
            unlocked_icons: vec!["note".to_owned()],
        }
    }

    fn text(snapshot: &DeviceSnapshot) -> String {
        String::from_utf8(snapshot.encode().unwrap()).unwrap()
    }

    #[test]
    fn round_trips_through_json() {
        let snapshot = sample();
        assert_eq!(
            DeviceSnapshot::decode(&snapshot.encode().unwrap()),
            Ok(snapshot)
        );
    }

    /// Writing and reading could be wrong in the same way.
    #[test]
    fn every_field_has_its_key() {
        assert_eq!(
            text(&sample()),
            concat!(
                r##"{"appVersion":"","deviceID":"dev-1","deviceName":"Mac","##,
                r##""exportedAt":"2023-11-14T22:13:20.123Z","formatVersion":1,"##,
                r##""goals":[{"day":"1970-01-02T00:00:00.000Z","kind":"sessions","##,
                r##""meta":{"deleted":false,"modifiedAt":"1970-01-01T00:01:45.000Z","modifiedBy":"A"},"##,
                r##""target":4}],"##,
                r##""sessions":[{"activeSeconds":1500,"completed":true,"##,
                r##""endedAt":"1970-01-01T00:26:10.000Z","id":"00000000-0000-4000-8000-00000000000C","##,
                r##""kind":"focus","##,
                r##""meta":{"deleted":false,"modifiedAt":"1970-01-01T00:01:42.000Z","modifiedBy":"A"},"##,
                r##""startedAt":"1970-01-01T00:01:10.000Z","taskID":"00000000-0000-4000-8000-00000000000B"}],"##,
                r##""settings":{"music.breakStationID":{"##,
                r##""meta":{"deleted":false,"modifiedAt":"1970-01-01T00:01:44.000Z","modifiedBy":"A"},"##,
                r##""value":null},"timer.focusMinutes":{"##,
                r##""meta":{"deleted":false,"modifiedAt":"1970-01-01T00:01:43.000Z","modifiedBy":"A"},"##,
                r##""value":30}},"##,
                r##""tasks":[{"createdAt":"1970-01-01T00:01:00.000Z","deadline":"1970-01-01T00:15:00.000Z","##,
                r##""estimatedSessions":3,"id":"00000000-0000-4000-8000-00000000000B","isDone":false,"##,
                r##""meta":{"deleted":false,"modifiedAt":"1970-01-01T00:01:41.000Z","modifiedBy":"A"},"##,
                r##""title":"Read","topicID":"00000000-0000-4000-8000-00000000000A"}],"##,
                r##""topics":[{"colorHex":"#FF0000","createdAt":"1970-01-01T00:00:50.250Z","##,
                r##""id":"00000000-0000-4000-8000-00000000000A","##,
                r##""meta":{"deleted":false,"modifiedAt":"1970-01-01T00:01:40.500Z","modifiedBy":"A"},"##,
                r##""name":"Swift"}],"unlockedIcons":["note"]}"##,
            )
        );
    }

    #[test]
    fn encoding_is_deterministic() {
        let mut a = sample();
        a.topics.push(SyncTopic {
            id: SESSION.to_owned(),
            ..a.topics[0].clone()
        });
        a.goals.push(SyncGoal {
            day_ms: 172_800_000,
            ..a.goals[0].clone()
        });
        let mut b = a.clone();
        b.topics.reverse();
        b.goals.reverse();
        assert_eq!(a.encode(), b.encode());
    }

    #[test]
    fn sync_value_is_bare_primitive() {
        let mut snapshot = sample();
        snapshot.settings = [
            ("a", SyncValue::Int(3)),
            ("b", SyncValue::Null),
            ("x", SyncValue::Bool(true)),
            ("y", SyncValue::Text("s".to_owned())),
        ]
        .map(|(key, value)| {
            let meta = meta(0, "A");
            (key.to_owned(), SyncSetting { value, meta })
        })
        .into();
        let json = text(&snapshot);
        for value in [
            r#""value":3}"#,
            r#""value":null}"#,
            r#""value":true}"#,
            r#""value":"s"}"#,
        ] {
            assert!(json.contains(value), "{value}");
        }
        assert_eq!(DeviceSnapshot::decode(json.as_bytes()), Ok(snapshot));
    }

    #[test]
    fn wins_uses_time_then_device() {
        assert!(meta(2, "A").wins_over(&meta(1, "A")));
        assert!(!meta(1, "A").wins_over(&meta(2, "A")));
        assert!(!meta(1, "B").wins_over(&meta(2, "A")));
        assert!(meta(1, "B").wins_over(&meta(1, "A")));
        assert!(!meta(1, "A").wins_over(&meta(1, "B")));
        assert!(!meta(1, "A").wins_over(&meta(1, "A")));
    }

    /// The settings live in the store now.
    #[test]
    fn missing_setting_reads_default() {
        let settings = Place::new().open_utc().settings().unwrap();
        assert_eq!(settings, SyncedSettings::default());
        assert_eq!(settings.focus_minutes, 25);
        assert_eq!(settings.break_station_id, None);
        assert_eq!(SettingKey::ALL.len(), 14);
    }

    #[test]
    fn read_write_round_trips_each_type() {
        let core = Place::new().open_utc();
        let set = |key, value| core.set_setting(key, value, 1).unwrap();
        set(SettingKey::FocusMinutes, SyncValue::Int(40));
        set(SettingKey::AutoStartFocus, SyncValue::Bool(true));
        set(SettingKey::BreakStationId, SyncValue::Text("st".to_owned()));
        let settings = core.settings().unwrap();
        assert_eq!(settings.focus_minutes, 40);
        assert!(settings.auto_start_focus);
        assert_eq!(settings.break_station_id.as_deref(), Some("st"));
        set(SettingKey::BreakStationId, SyncValue::Null);
        assert_eq!(core.settings().unwrap().break_station_id, None);
    }

    #[test]
    fn same_content_ignores_meta() {
        let snapshot = sample();
        let topic = &snapshot.topics[0];
        let mut other = SyncTopic {
            meta: meta(999_000, "Z"),
            merged_into: Some(TASK.to_owned()),
            ..topic.clone()
        };
        assert!(other.same_content(topic));
        other.name = "other".to_owned();
        assert!(!other.same_content(topic));

        let mut task = snapshot.tasks[0].clone();
        task.meta = meta(999_000, "Z");
        assert!(task.same_content(&snapshot.tasks[0]));
        task.deadline_ms = None;
        assert!(!task.same_content(&snapshot.tasks[0]));

        let mut session = snapshot.sessions[0].clone();
        session.meta = meta(999_000, "Z");
        assert!(session.same_content(&snapshot.sessions[0]));
        session.active_seconds += 0.001;
        assert!(!session.same_content(&snapshot.sessions[0]));

        let mut goal = snapshot.goals[0].clone();
        goal.meta = meta(999_000, "Z");
        assert!(goal.same_content(&snapshot.goals[0]));
        goal.target += 1;
        assert!(!goal.same_content(&snapshot.goals[0]));
    }

    /// Two ways to write an accented letter are one text to Swift.
    #[test]
    fn same_content_takes_equal_text_as_swift_does() {
        let setting = |text: &str| SyncSetting {
            value: SyncValue::Text(text.to_owned()),
            meta: meta(1, "A"),
        };
        assert!(setting("\u{E9}").same_content(&setting("e\u{301}")));
        assert!(!setting("\u{E9}").same_content(&setting("e")));
    }

    /// With the limits of the Swift test; the budgets of ten years of data are in `tests/budgets.rs`.
    #[test]
    fn large_snapshot_encodes_and_decodes_quickly() {
        let mut snapshot = sample();
        snapshot.sessions = (0..5_000)
            .map(|n| SyncSession {
                id: format!("{n:08X}-0000-4000-8000-000000000000"),
                started_at_ms: 1_700_000_000_000 + n * 1_800_123,
                ..snapshot.sessions[0].clone()
            })
            .collect();
        let start = Instant::now();
        let bytes = snapshot.encode().unwrap();
        let encoded = start.elapsed();
        let back = DeviceSnapshot::decode(&bytes).unwrap();
        let decoded = start.elapsed() - encoded;
        assert_eq!(back, snapshot);
        assert!(encoded < Duration::from_millis(500), "{encoded:?}");
        assert!(decoded < Duration::from_millis(500), "{decoded:?}");
    }

    #[test]
    fn dates_keep_millisecond_wire_format() {
        let json = text(&sample());
        assert!(json.contains(r#""exportedAt":"2023-11-14T22:13:20.123Z""#));
        let back = DeviceSnapshot::decode(json.as_bytes()).unwrap();
        assert_eq!(back.exported_at_ms, 1_700_000_000_123);
    }

    /// A setting nobody has chosen, as an older Mac writes it.
    const NEVER_CHOSEN: &str = concat!(
        r#""timer.focusMinutes":{"meta":{"deleted":false,"#,
        r#""modifiedAt":"0001-01-01T00:00:00.000Z","modifiedBy":"A"},"value":25}"#
    );

    fn with_never_chosen() -> DeviceSnapshot {
        let setting = SyncSetting {
            value: SyncValue::Int(25),
            meta: meta(DISTANT_PAST_MS, "A"),
        };
        DeviceSnapshot {
            settings: BTreeMap::from([("timer.focusMinutes".to_owned(), setting)]),
            ..sample()
        }
    }

    #[test]
    fn the_distant_past_is_written_as_swift_writes_it() {
        let json = text(&with_never_chosen());
        assert!(json.contains(NEVER_CHOSEN), "{json}");
    }

    #[test]
    fn the_distant_past_is_read_back_as_the_stamp_of_a_new_store() {
        let json = text(&DeviceSnapshot {
            settings: BTreeMap::new(),
            ..sample()
        })
        .replace(
            "\"settings\":{}",
            &format!("\"settings\":{{{NEVER_CHOSEN}}}"),
        );
        assert!(json.contains(NEVER_CHOSEN));
        let back = DeviceSnapshot::decode(json.as_bytes()).unwrap();
        let read = &back.settings["timer.focusMinutes"].meta;
        assert_eq!(read.modified_at_ms, DISTANT_PAST_MS);
        // So neither wins over the other on time alone.
        let ours = meta(DISTANT_PAST_MS, "A");
        assert!(!ours.wins_over(read) && !read.wins_over(&ours));
    }

    #[test]
    fn the_header_is_read_from_a_file_of_a_newer_format() {
        let header = |json: &str| SnapshotHeader::decode(json.as_bytes());
        let newer = r#"{"deviceName":"Mac","formatVersion":2,"records":[]}"#;
        assert!(DeviceSnapshot::decode(newer.as_bytes()).is_err());
        let expected = |device_name: Option<&str>| {
            Ok(SnapshotHeader {
                format_version: 2,
                device_name: device_name.map(str::to_owned),
            })
        };
        assert_eq!(header(newer), expected(Some("Mac")));
        assert_eq!(header(r#"{"formatVersion":2}"#), expected(None));
        assert_eq!(
            header(r#"{"formatVersion":2,"deviceName":null}"#),
            expected(None)
        );
        for bad in [
            r#"{"formatVersion":2,"deviceName":1}"#,
            r#"{"deviceName":"Mac"}"#,
            r#"{"formatVersion":2"#,
        ] {
            assert!(header(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn an_error_names_the_key_but_no_value() {
        let json = text(&sample()).replace("\"target\":4", "\"target\":\"secret\"");
        assert_eq!(
            DeviceSnapshot::decode(json.as_bytes()),
            Err(refused("target is not a number"))
        );
    }
}
