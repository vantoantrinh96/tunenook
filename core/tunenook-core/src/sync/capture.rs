//! What this Mac has, as the snapshot that goes into the merge. Macs on the version before the core
//! find their changes by comparing with the last file they wrote, and a core must write what they
//! would, so this holds the rows to the same rules:
//!
//! - a record that never was in a file and is gone again leaves no trace;
//! - one that is as the file has it again keeps the stamp it has there;
//! - a deleted one is deleted as the file has it, without the edits made before;
//! - a goal of a kind this version does not know is deleted once it has been here.
//!
//! What differs is when a change is stamped: those Macs do it in the pass, a core when it is made. A
//! delete is the exception, as it is only kept for 90 days from its stamp: a core too stamps it in
//! the pass that first sends it.
//!
//! Sessions are not among the rows looked at, as the schema notes no changes of them. Only deleting
//! its task changes a session, and if the session's stamp is ahead of this Mac's clock, that change
//! loses to what the file has: the session gets back the ID of a task that is deleted. Those Macs
//! send it without one. The views show no task in either case.

use std::collections::hash_map::Entry;
use std::collections::{BTreeMap, HashMap};

use rusqlite::Connection;

use super::rows::{
    self, Published, PublishedSettings, Record, read_published, read_published_settings,
};
use super::{DeviceSnapshot, SyncGoal, SyncMeta, SyncSession, SyncSetting, SyncTask, SyncTopic};
use crate::core::{GoalKind, SettingKey, SettingValue};
use crate::error::CoreError;
use crate::store::icons::unlocked;
use crate::store::{DISTANT_PAST_MS, meta};

/// Every synced row, deleted and hidden ones too.
pub(crate) struct Rows {
    pub(super) topics: Vec<SyncTopic>,
    pub(super) tasks: Vec<SyncTask>,
    pub(super) sessions: Vec<SyncSession>,
    pub(super) settings: BTreeMap<String, SyncSetting>,
    pub(super) goals: Vec<SyncGoal>,
    pub(super) icons: Vec<String>,
}

impl Rows {
    pub(crate) fn read(c: &Connection) -> Result<Self, CoreError> {
        Ok(Self {
            topics: rows::read_all(c)?,
            tasks: rows::read_all(c)?,
            sessions: rows::read_all(c)?,
            settings: rows::read_settings(c)?,
            goals: rows::read_all(c)?,
            icons: unlocked(c)?,
        })
    }

    /// The rows as they are.
    pub(crate) fn snapshot(&self, identity: &DeviceSnapshot) -> DeviceSnapshot {
        DeviceSnapshot {
            topics: self.topics.clone(),
            tasks: self.tasks.clone(),
            sessions: self.sessions.clone(),
            settings: self.settings.clone(),
            goals: self.goals.clone(),
            unlocked_icons: self.icons.clone(),
            ..identity.clone()
        }
    }
}

/// What the file has of the rows changed since it was made. Empty if there is no baseline.
#[derive(Default)]
pub(super) struct Journal {
    pub(super) topics: Published<SyncTopic>,
    pub(super) tasks: Published<SyncTask>,
    pub(super) goals: Published<SyncGoal>,
    pub(super) settings: PublishedSettings,
    /// How many of `goals` the store has no note of: those of unknown kinds.
    unnoted_goals: usize,
}

impl Journal {
    /// Whether all the store has noted are these settings.
    pub(super) fn is_stored_as(&self, settings: &PublishedSettings) -> bool {
        self.topics.is_empty()
            && self.tasks.is_empty()
            && self.goals.len() == self.unnoted_goals
            && self.settings == *settings
    }

    pub(super) fn is_empty(&self) -> bool {
        self.topics.is_empty()
            && self.tasks.is_empty()
            && self.goals.is_empty()
            && self.settings.is_empty()
    }
}

/// This Mac, at the time of the pass.
#[derive(Clone, Copy)]
pub(crate) struct Here<'a> {
    pub(crate) device_id: &'a str,
    pub(crate) now_ms: i64,
}

impl Here<'_> {
    pub(crate) fn stamp(&self, modified_at_ms: i64, deleted: bool) -> SyncMeta {
        SyncMeta {
            modified_at_ms,
            modified_by: self.device_id.to_owned(),
            deleted,
        }
    }

    /// The stamp of a change made here: when it was made, unless the file's would win over that.
    fn changed(&self, row: &SyncMeta, published: Option<&SyncMeta>) -> SyncMeta {
        let is_stamped = row.modified_at_ms != DISTANT_PAST_MS;
        if is_stamped && published.is_none_or(|published| row.wins_over(published)) {
            row.clone()
        } else {
            self.stamp(self.now_ms, row.deleted)
        }
    }
}

/// Brings the rows changed since the last file, in `local`, to what a pass sends. Returns what that
/// file has of them. Only for a store with a baseline. Nothing is written: most of these rows end
/// the pass as they are in the store, and then it leaves them alone.
pub(super) fn settle(
    c: &Connection,
    here: Here<'_>,
    local: &mut DeviceSnapshot,
) -> Result<Journal, CoreError> {
    let mut journal = Journal {
        topics: read_published(c)?,
        tasks: read_published(c)?,
        goals: read_published(c)?,
        settings: read_published_settings(c)?,
        unnoted_goals: 0,
    };
    tombstone_unknown_goals(here, &mut local.goals, &mut journal);
    if journal.is_empty() {
        return Ok(journal);
    }
    settle_rows(
        here,
        &mut local.topics,
        &journal.topics,
        SyncTopic::same_content,
        |row, tombstone| tombstone.merged_into.clone_from(&row.merged_into),
    );
    let shown_in = topics_shown_in(c)?;
    // A task shows in the topic its own was merged into, which is no change of the task.
    let is_same_task = |row: &SyncTask, published: &SyncTask| {
        let moved = || SyncTask {
            topic_id: shown_in.get(&row.id).cloned(),
            ..published.clone()
        };
        row.same_content(published) || row.same_content(&moved())
    };
    settle_rows(
        here,
        &mut local.tasks,
        &journal.tasks,
        is_same_task,
        |_, _| {},
    );
    settle_rows(
        here,
        &mut local.goals,
        &journal.goals,
        SyncGoal::same_content,
        |_, _| {},
    );
    settle_settings(here, &mut local.settings, &journal.settings);
    Ok(journal)
}

/// `is_same` tells whether a row has the content the file has, and `carry` adds to the file's record
/// what its tombstone takes from the row.
fn settle_rows<R: Record>(
    here: Here<'_>,
    rows: &mut Vec<R>,
    published: &Published<R>,
    is_same: impl Fn(&R, &R) -> bool,
    carry: impl Fn(&R, &mut R),
) {
    if published.is_empty() {
        return;
    }
    rows.retain_mut(|row| {
        let Some(published) = published.get(&row.key()) else {
            return true;
        };
        match published {
            // No file ever had it.
            None if row.meta().deleted => return false,
            Some(published) if published.meta().deleted && row.meta().deleted => {
                *row = published.clone();
            }
            // Stamped as of this pass, not of the delete: a tombstone is kept for 90 days, and the
            // other Macs only hear of it now.
            Some(published) if row.meta().deleted => {
                let mut tombstone = published.clone();
                carry(row, &mut tombstone);
                *tombstone.meta_mut() = here.stamp(here.now_ms, true);
                *row = tombstone;
            }
            Some(published) if !published.meta().deleted && is_same(row, published) => {
                *row = published.clone();
            }
            published => {
                let meta = here.changed(row.meta(), published.as_ref().map(Record::meta));
                *row.meta_mut() = meta;
            }
        }
        true
    });
}

/// A setting is never deleted here.
fn settle_settings(
    here: Here<'_>,
    rows: &mut BTreeMap<String, SyncSetting>,
    published: &PublishedSettings,
) {
    for (key, published) in published {
        let Some(row) = rows.get_mut(key) else {
            continue;
        };
        match published {
            Some(published) if !published.meta.deleted && row.same_content(published) => {
                *row = published.clone();
            }
            published => row.meta = here.changed(&row.meta, published.as_ref().map(|p| &p.meta)),
        }
    }
}

/// The version before the core cannot hold such a goal, so to it the goal was deleted here as soon
/// as it had arrived. The Macs of today agree on that; a core must not bring it back. No command
/// changes such a goal, so the row is what the file has.
fn tombstone_unknown_goals(here: Here<'_>, goals: &mut [SyncGoal], journal: &mut Journal) {
    for goal in goals {
        if !goal.meta.deleted && GoalKind::from_name(&goal.kind).is_none() {
            if let Entry::Vacant(place) = journal.goals.entry(goal.day_ms) {
                place.insert(Some(goal.clone()));
                journal.unnoted_goals += 1;
            }
            goal.meta = here.stamp(here.now_ms, true);
        }
    }
}

/// The topic each changed task showed in when the file was made.
fn topics_shown_in(c: &Connection) -> Result<HashMap<String, String>, CoreError> {
    let sql = "SELECT id, visible_topic_id FROM published_tasks WHERE visible_topic_id IS NOT NULL";
    pairs(c, sql)
}

fn pairs(c: &Connection, sql: &str) -> Result<HashMap<String, String>, CoreError> {
    let mut statement = c.prepare_cached(sql)?;
    let rows = statement.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// What a store without a baseline sends: what the views show, stamped so that any change made on
/// another Mac wins, and nothing of what was deleted or is hidden.
pub(super) fn first_snapshot(
    c: &Connection,
    rows: &Rows,
    identity: &DeviceSnapshot,
) -> Result<DeviceSnapshot, CoreError> {
    let here = Here {
        device_id: &identity.device_id,
        now_ms: DISTANT_PAST_MS,
    };
    let meta = here.stamp(DISTANT_PAST_MS, false);
    let topic_of = pairs(
        c,
        "SELECT id, visible_topic_id FROM tasks WHERE visible_topic_id IS NOT NULL",
    )?;
    let task_of = pairs(
        c,
        "SELECT id, visible_task_id FROM sessions WHERE visible_task_id IS NOT NULL",
    )?;
    let settings = SettingKey::ALL.map(|key| {
        let setting = SyncSetting {
            value: shown_value(&rows.settings, key),
            meta: meta.clone(),
        };
        (key.name().to_owned(), setting)
    });
    Ok(DeviceSnapshot {
        topics: (rows.topics.iter())
            .filter(|topic| !topic.meta.deleted)
            .map(|topic| SyncTopic {
                meta: meta.clone(),
                merged_into: None,
                ..topic.clone()
            })
            .collect(),
        tasks: (rows.tasks.iter())
            .filter_map(|task| {
                Some(SyncTask {
                    topic_id: Some(topic_of.get(&task.id)?.clone()),
                    meta: meta.clone(),
                    ..task.clone()
                })
            })
            .collect(),
        sessions: (rows.sessions.iter())
            .filter(|session| !session.meta.deleted)
            .map(|session| SyncSession {
                task_id: task_of.get(&session.id).cloned(),
                meta: meta.clone(),
                ..session.clone()
            })
            .collect(),
        settings: settings.into(),
        goals: (rows.goals.iter())
            .filter(|goal| !goal.meta.deleted && GoalKind::from_name(&goal.kind).is_some())
            .map(|goal| SyncGoal {
                meta: meta.clone(),
                ..goal.clone()
            })
            .collect(),
        unlocked_icons: rows.icons.clone(),
        ..identity.clone()
    })
}

/// The value of a setting here: that of its row, or the default.
pub(super) fn shown_value(rows: &BTreeMap<String, SyncSetting>, key: SettingKey) -> SettingValue {
    (rows.get(key.name()))
        .filter(|setting| !setting.meta.deleted)
        .map_or_else(|| key.default_value(), |setting| setting.value.clone())
}

pub(super) fn has_baseline(c: &Connection) -> Result<bool, CoreError> {
    Ok(meta::get(c, meta::HAS_BASELINE)?.is_some())
}

/// The cases of `SnapshotCaptureTests.swift` that a store can still be in, under their names, and
/// what a core has to do for its rows to say the same.
#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::{Core, NewTask, TaskPatch};
    use crate::store::testing::{DEVICE, Place, add_task, visible};
    use crate::sync::testing::{
        DAY, T0, goal, gone, meta, session, setting, snapshot, sync, task, topic, uuid,
    };

    const T1: i64 = T0 + 60_000;
    const T2: i64 = T0 + 120_000;

    fn stamps(snapshot: &DeviceSnapshot) -> Vec<&SyncMeta> {
        (snapshot.topics.iter().map(|r| &r.meta))
            .chain(snapshot.tasks.iter().map(|r| &r.meta))
            .chain(snapshot.sessions.iter().map(|r| &r.meta))
            .chain(snapshot.goals.iter().map(|r| &r.meta))
            .chain(snapshot.settings.values().map(|r| &r.meta))
            .collect()
    }

    fn stamp(modified_at_ms: i64, deleted: bool) -> SyncMeta {
        SyncMeta {
            modified_at_ms,
            modified_by: DEVICE.to_owned(),
            deleted,
        }
    }

    /// One topic with one task and one session on that task. Returns the IDs of the first two.
    fn seed(core: &Core) -> (String, String) {
        let topic = core.add_topic("Guitar", "#fff", T0 - 500_000).unwrap().id;
        let task = add_task(core, &topic, "Scales", None, T0 - 400_000).id;
        core.timer_start_focus(&task, T0 - 300_000).unwrap();
        core.timer_abandon(T0 - 200_000).unwrap();
        (topic, task)
    }

    #[test]
    fn first_capture_stamps_distant_past() {
        let place = Place::new();
        let core = place.open_utc();
        let (topic, task) = seed(&core);
        core.set_goal(GoalKind::Sessions, 6, T0).unwrap();
        core.set_setting(SettingKey::FocusMinutes, SettingValue::Int(50), T0)
            .unwrap();
        core.set_setting(SettingKey::DayStartHour, SettingValue::Int(4), T0)
            .unwrap();

        let file = sync(&core, &[], T1);

        assert_eq!(file.topics[0].id, topic);
        assert_eq!(file.tasks[0].topic_id, Some(topic));
        assert_eq!(file.sessions[0].task_id, Some(task));
        assert_eq!((file.goals.len(), file.goals[0].target), (1, 6));
        let value = |key: &str| file.settings[key].value.clone();
        assert_eq!(value("timer.focusMinutes"), SettingValue::Int(50));
        // store_backed_settings_come_from_their_stores: here they are settings like any other.
        assert_eq!(value("goals.dayStartHour"), SettingValue::Int(4));
        let free = SettingValue::Text("note".to_owned());
        assert_eq!(value("rewards.menuBarIcon"), free);
        assert_eq!(file.settings.len(), SettingKey::ALL.len());
        assert_eq!((file.device_id.as_str(), file.exported_at_ms), (DEVICE, T1));
        assert_eq!(file.unlocked_icons, ["note"]);
        let past = stamp(DISTANT_PAST_MS, false);
        assert!(stamps(&file).iter().all(|meta| **meta == past));
        // The rows take the stamps of the file.
        assert_eq!(core.read(Rows::read).unwrap().topics, file.topics);
    }

    #[test]
    fn unchanged_rows_keep_baseline_meta() {
        let place = Place::new();
        let core = place.open_utc();
        seed(&core);
        core.set_goal(GoalKind::Minutes, 90, T0).unwrap();
        let first = sync(&core, &[], T1);
        let second = sync(&core, &[], T1 + DAY);
        assert_eq!(second.exported_at_ms, T1 + DAY);
        let exported_at_ms = T1;
        assert_eq!(
            DeviceSnapshot {
                exported_at_ms,
                ..second
            },
            first
        );
    }

    #[test]
    fn edited_row_is_stamped_when_it_is_edited() {
        let place = Place::new();
        let core = place.open_utc();
        let (topic, _) = seed(&core);
        sync(&core, &[], T1);
        core.update_topic(&topic, Some("Bass"), None, T1 + 5)
            .unwrap();
        let mut file = sync(&core, &[], T2);
        assert_eq!(file.topics[0].name, "Bass");
        assert_eq!(file.topics[0].meta, stamp(T1 + 5, false));
        file.topics.clear();
        let past = stamp(DISTANT_PAST_MS, false);
        assert!(stamps(&file).iter().all(|meta| **meta == past));
    }

    #[test]
    fn deleted_row_becomes_tombstone() {
        let place = Place::new();
        let core = place.open_utc();
        let (_, task) = seed(&core);
        sync(&core, &[], T1);
        core.delete_task(&task, T1 + 5).unwrap();
        let file = sync(&core, &[], T2);
        assert_eq!(file.tasks[0].meta, stamp(T2, true));
        assert_eq!(file.tasks[0].title, "Scales");
        // The session lost its task here, so that is a change too.
        assert_eq!(file.sessions[0].task_id, None);
        assert_eq!(file.sessions[0].meta, stamp(T1 + 5, false));
    }

    #[test]
    fn merged_topic_tombstone_carries_target() {
        let place = Place::new();
        let core = place.open_utc();
        let x = core.add_topic("X", "#fff", T0).unwrap().id;
        let y = core.add_topic("Y", "#fff", T0).unwrap().id;
        sync(&core, &[], T1);
        core.merge_topic(&x, &y, T1 + 5).unwrap();
        let file = sync(&core, &[], T2);
        let find = |id: &str| file.topics.iter().find(|topic| topic.id == id).unwrap();
        assert_eq!(find(&x).meta, stamp(T2, true));
        assert_eq!(find(&x).merged_into.as_ref(), Some(&y));
        assert_eq!(find(&y).meta, stamp(DISTANT_PAST_MS, false));
    }

    #[test]
    fn changed_setting_is_stamped() {
        let place = Place::new();
        let core = place.open_utc();
        sync(&core, &[], T1);
        core.set_setting(SettingKey::FocusMinutes, SettingValue::Int(50), T1 + 5)
            .unwrap();
        for (key, setting) in sync(&core, &[], T2).settings {
            if key == "timer.focusMinutes" {
                assert_eq!(setting.value, SettingValue::Int(50));
                assert_eq!(setting.meta, stamp(T1 + 5, false));
            } else {
                assert_eq!(setting.meta, stamp(DISTANT_PAST_MS, false), "{key}");
            }
        }
    }

    #[test]
    fn setting_new_to_an_existing_baseline_is_stamped_now() {
        let place = Place::new();
        let core = place.open_utc();
        sync(&core, &[], T1);
        drop(core);
        // As if this version were the first to know it.
        let sql = "DELETE FROM settings WHERE key = 'away.idleMinutes'";
        place.raw().execute(sql, []).unwrap();
        let file = sync(&place.open_utc(), &[], T2);
        assert_eq!(file.settings["away.idleMinutes"].meta, stamp(T2, false));
        let past = stamp(DISTANT_PAST_MS, false);
        assert_eq!(file.settings["timer.focusMinutes"].meta, past);
    }

    #[test]
    fn removed_goal_entry_becomes_tombstone() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_goal(GoalKind::Minutes, 60, T0 + 10 * DAY).unwrap();
        core.set_goal(GoalKind::Minutes, 90, T0 + 12 * DAY).unwrap();
        let first = sync(&core, &[], T1);
        assert_eq!(first.goals.len(), 2);
        core.set_goal(GoalKind::Sessions, 3, T0 + 10 * DAY).unwrap();
        let file = sync(&core, &[], T2);
        assert_eq!(file.goals[0].day_ms, first.goals[0].day_ms);
        assert_eq!(file.goals[0].kind, "sessions");
        assert_eq!(file.goals[0].meta, stamp(T0 + 10 * DAY, false));
        // As the file had it.
        let tombstone = SyncGoal {
            meta: stamp(T2, true),
            ..first.goals[1].clone()
        };
        assert_eq!(file.goals[1], tombstone);
    }

    /// held_back_task_is_carried, tombstones_in_baseline_are_carried and, for topics, tasks and
    /// sessions, capture_after_apply_is_unchanged.
    #[test]
    fn what_the_views_do_not_show_is_carried() {
        let place = Place::new();
        let core = place.open_utc();
        let [x, y, z] = ["a1", "a2", "a3"].map(uuid);
        let [moved, dropped, held] = ["b1", "b2", "b3"].map(uuid);
        let other = DeviceSnapshot {
            topics: vec![
                SyncTopic {
                    merged_into: Some(y.clone()),
                    ..topic(&x, "X", gone(0, "B"))
                },
                topic(&y, "Y", meta(0, "B")),
                topic(&z, "Z", gone(0, "B")),
            ],
            tasks: vec![
                task(&moved, Some(&x), meta(0, "B")),
                task(&dropped, Some(&z), meta(0, "B")),
                task(&held, Some(&uuid("a9")), meta(0, "B")),
            ],
            sessions: vec![
                session(&uuid("c1"), Some(&moved), meta(0, "B")),
                session(&uuid("c2"), Some(&dropped), meta(0, "B")),
            ],
            exported_at_ms: T0,
            ..snapshot("B")
        };
        let first = sync(&core, &[&other], T1);
        assert_eq!(first.topics, other.topics);
        assert_eq!(first.tasks, other.tasks);
        assert_eq!(first.sessions, other.sessions);
        assert_eq!(visible(&core)[0], format!("{moved} {y}"));
        // Without the other Mac's file, all of it is still there.
        assert_eq!(sync(&core, &[], T2), first);

        // An edit that is taken back leaves the task in the topic it had in the file.
        let rename = |title: &str| {
            let title = Some(title.to_owned());
            let patch = TaskPatch {
                title,
                ..TaskPatch::default()
            };
            core.update_task(&moved, patch, T2).unwrap();
        };
        rename("u");
        rename("t");
        assert_eq!(sync(&core, &[], T2), first);
    }

    /// The case of that name in `SnapshotCaptureTests.swift`, for what the test above leaves out:
    /// settings, goals, icons, a finished task with a deadline, and a task that never had a topic
    /// (`topicless_task_session_is_not_restamped`).
    #[test]
    fn capture_after_apply_is_unchanged() {
        let place = Place::new();
        let core = place.open_utc();
        let [topic_id, done, loose] = ["a1", "b1", "b2"].map(uuid);
        let text = |value: &str| SettingValue::Text(value.to_owned());
        let chosen = [
            (SettingKey::FocusMinutes, SettingValue::Int(50)),
            (SettingKey::DayStartHour, SettingValue::Int(4)),
            (SettingKey::MenuBarIcon, text("timer")),
            (SettingKey::BreakStationId, text("jazz")),
        ];
        let other = DeviceSnapshot {
            topics: vec![topic(&topic_id, "Y", meta(0, "B"))],
            tasks: vec![
                SyncTask {
                    is_done: true,
                    completed_at_ms: Some(T1),
                    deadline_ms: Some(T2),
                    ..task(&done, Some(&topic_id), meta(0, "B"))
                },
                task(&loose, None, meta(0, "B")),
            ],
            sessions: vec![
                session(&uuid("c1"), Some(&done), meta(0, "B")),
                SyncSession {
                    active_seconds: 1_400.5,
                    completed: false,
                    ..session(&uuid("c2"), Some(&loose), meta(0, "B"))
                },
            ],
            settings: chosen
                .map(|(key, value)| (key.name().to_owned(), setting(value, meta(0, "B"))))
                .into(),
            goals: vec![goal(0, "sessions", 6, meta(0, "B"))],
            unlocked_icons: vec!["note".to_owned(), "timer".to_owned()],
            exported_at_ms: T0,
            ..snapshot("B")
        };
        // The first pass has a question if settings differ, so that one is without the other Mac.
        sync(&core, &[], T0);
        sync(&core, &[&other], T1);
        // Without the other Mac's file, all of it is as that Mac wrote it.
        let file = sync(&core, &[], T2);
        assert_eq!(file.topics, other.topics);
        assert_eq!(file.tasks, other.tasks);
        assert_eq!(file.sessions, other.sessions);
        assert_eq!(file.goals, other.goals);
        assert_eq!(file.unlocked_icons, other.unlocked_icons);
        for (key, setting) in &other.settings {
            assert_eq!(&file.settings[key], setting, "{key}");
        }
    }

    #[test]
    fn what_no_file_ever_had_leaves_no_trace() {
        let place = Place::new();
        let core = place.open_utc();
        let (kept, _) = seed(&core);
        let first = sync(&core, &[], T1);
        let topic = core.add_topic("Short", "#fff", T1).unwrap().id;
        let task = add_task(&core, &topic, "Lived", None, T1).id;
        core.delete_task(&task, T1).unwrap();
        core.merge_topic(&topic, &kept, T1).unwrap();
        assert_eq!(sync(&core, &[], T2), first);
        let rows = core.read(Rows::read).unwrap();
        assert_eq!((rows.topics.len(), rows.tasks.len()), (1, 1));
    }

    #[test]
    fn a_tombstone_has_the_content_the_others_know() {
        let place = Place::new();
        let core = place.open_utc();
        let (_, task) = seed(&core);
        let first = sync(&core, &[], T1);
        let patch = TaskPatch {
            title: Some("Arpeggios".to_owned()),
            estimated_sessions: Some(9),
            ..TaskPatch::default()
        };
        core.update_task(&task, patch, T1 + 5).unwrap();
        core.delete_task(&task, T1 + 6).unwrap();
        let tombstone = SyncTask {
            meta: stamp(T2, true),
            ..first.tasks[0].clone()
        };
        assert_eq!(sync(&core, &[], T2).tasks, [tombstone]);
    }

    /// The clock of the Mac that made the record is ahead.
    #[test]
    fn a_change_beats_what_it_was_made_on_if_time_allows() {
        let place = Place::new();
        let core = place.open_utc();
        let id = uuid("a1");
        let other = DeviceSnapshot {
            topics: vec![topic(&id, "X", meta(90_000, "B"))],
            exported_at_ms: T0,
            ..snapshot("B")
        };
        sync(&core, &[&other], T1);
        core.update_topic(&id, Some("Y"), None, T1 + 5).unwrap();
        // Made before the record's stamp, sent after it.
        let file = sync(&core, &[&other], T2);
        assert_eq!(file.topics[0].name, "Y");
        assert_eq!(file.topics[0].meta, stamp(T2, false));
    }

    #[test]
    fn rows_are_noted_only_with_a_baseline_and_once() {
        let place = Place::new();
        let core = place.open_utc();
        let noted = |core: &Core| {
            core.read(|c| {
                let count = "SELECT (SELECT count(*) FROM published_topics)
                    + (SELECT count(*) FROM published_tasks)
                    + (SELECT count(*) FROM published_goals)
                    + (SELECT count(*) FROM published_settings)";
                Ok(c.query_row(count, [], |row| row.get::<_, i64>(0))?)
            })
            .unwrap()
        };
        let (topic, task) = seed(&core);
        assert_eq!(noted(&core), 0);
        sync(&core, &[], T1);
        for name in ["A", "B"] {
            core.update_topic(&topic, Some(name), None, T1).unwrap();
        }
        core.set_task_done(&task, true, T1).unwrap();
        let new = NewTask {
            title: "New".to_owned(),
            estimated_sessions: 1,
            topic_id: topic.clone(),
            deadline_ms: None,
        };
        core.add_task(new, T1).unwrap();
        assert_eq!(noted(&core), 3);
        let published = core.read(read_published::<SyncTopic>).unwrap();
        assert_eq!(published[&topic].as_ref().unwrap().name, "Guitar");
        sync(&core, &[], T2);
        assert_eq!(noted(&core), 0);
    }
}
