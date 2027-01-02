//! Making the rows what the merge came to. They then hold what the file of this pass does, so the
//! next pass has only the rows changed since to look at. The one exception are settings this Mac
//! cannot take as they are: their rows keep the value in use, and what the file says goes to the
//! published ones.

use std::collections::{BTreeMap, HashMap, HashSet};

use rusqlite::Connection;

use super::capture::{Journal, Rows, shown_value};
use super::rows::{self, Published, PublishedSettings, Record, delete_setting, put_setting};
use super::snapshot::same_value;
use super::{DeviceSnapshot, SyncMeta, SyncSetting, SyncTask, SyncValue};
use crate::core::{Area, SettingKey, Write};
use crate::error::CoreError;
use crate::rewards;
use crate::stats::days;
use crate::store::{DISTANT_PAST_MS, icons, meta, resolve};
use SettingKey::{DayStartHour, MenuBarIcon, SelectedStationId};

/// What a setting's row should be, where that is not what the file says.
struct Unapplied {
    key: SettingKey,
    value: SyncValue,
}

/// How this Mac takes the merged settings.
pub(super) struct Settings {
    unapplied: Vec<Unapplied>,
    /// A station to switch to.
    pub(super) station: Option<String>,
}

impl Settings {
    /// Whether the row of every setting is what the file says.
    pub(super) fn are_all_taken(&self) -> bool {
        self.unapplied.is_empty()
    }
}

/// Decides which merged settings this Mac takes, by the rules of the version before the core. It
/// puts `local`'s record back in `merged` for a station that has to wait until the radio stops and
/// for an icon not unlocked here, so the other Mac's still wins the next merge and is tried again.
pub(super) fn settle_settings(
    merged: &mut DeviceSnapshot,
    local: &DeviceSnapshot,
    rows: &Rows,
    radio_is_stopped: bool,
) -> Settings {
    let mut settings = Settings {
        unapplied: Vec::new(),
        station: None,
    };
    for key in SettingKey::ALL {
        let current = shown_value(&rows.settings, key);
        let wanted = (merged.settings.get(key.name()))
            .filter(|setting| !setting.meta.deleted)
            .map(|setting| setting.value.clone());
        let value = match &wanted {
            Some(wanted) if takes(key, wanted, merged, radio_is_stopped) => match wanted {
                SyncValue::Null => key.default_value(),
                wanted => wanted.clone(),
            },
            _ => current.clone(),
        };
        if key == SelectedStationId
            && !same_value(&value, &current)
            && let SyncValue::Text(id) = &value
        {
            settings.station = Some(id.clone());
        }
        if matches!(key, SelectedStationId | MenuBarIcon)
            && wanted.is_some_and(|wanted| !same_value(&wanted, &value))
            && let Some(record) = local.settings.get(key.name())
        {
            (merged.settings).insert(key.name().to_owned(), record.clone());
        }
        let is_in_file = (merged.settings.get(key.name()))
            .is_some_and(|setting| !setting.meta.deleted && same_value(&setting.value, &value));
        if !is_in_file {
            settings.unapplied.push(Unapplied { key, value });
        }
    }
    settings
}

fn takes(
    key: SettingKey,
    wanted: &SyncValue,
    merged: &DeviceSnapshot,
    radio_is_stopped: bool,
) -> bool {
    use SyncValue::{Bool, Int, Null, Text};
    match (key, wanted) {
        (DayStartHour | MenuBarIcon | SelectedStationId, Null) => false,
        (SelectedStationId, Text(_)) => radio_is_stopped,
        (MenuBarIcon, Text(id)) => {
            merged.unlocked_icons.contains(id)
                && rewards::icon_rules().iter().any(|rule| rule.id == *id)
        }
        (_, Null) => true,
        (key, wanted) => matches!(
            (key.default_value(), wanted),
            (Int(_), Int(_)) | (Bool(_), Bool(_)) | (Text(_) | Null, Text(_))
        ),
    }
}

/// The rows of one table to write, each with what is there now, and those to remove.
struct Changes<'a, R: Record> {
    put: Vec<(Option<&'a R>, &'a R)>,
    gone: Vec<&'a R>,
}

impl<'a, R: Record> Changes<'a, R> {
    fn new(rows: &'a [R], published: &'a [R]) -> Self {
        let mut old: HashMap<R::Key, &R> = rows.iter().map(|row| (row.key(), row)).collect();
        let put = (published.iter())
            .map(|record| (old.remove(&record.key()), record))
            .filter(|(row, record)| *row != Some(*record))
            .collect();
        Changes {
            put,
            gone: old.into_values().collect(),
        }
    }

    fn is_empty(&self) -> bool {
        self.put.is_empty() && self.gone.is_empty()
    }

    fn write(&self, tx: &Write<'_>) -> Result<(), CoreError> {
        let gone: Vec<_> = self.gone.iter().map(|row| row.key()).collect();
        rows::delete::<R>(tx, &gone)?;
        let put: Vec<_> = self.put.iter().map(|(_, record)| *record).collect();
        rows::put(tx, &put)
    }

    /// The records that look different to the user after this. Most changes of a record are in its
    /// stamp only.
    fn seen(&self) -> impl Iterator<Item = &'a R> {
        let put = (self.put.iter()).filter(|(row, record)| {
            let row = row.filter(|row| row.is_shown());
            match row {
                Some(row) => !record.is_shown() || !record.looks_like(row),
                None => record.is_shown(),
            }
        });
        let gone = self.gone.iter().copied().filter(|row| row.is_shown());
        put.map(|(_, record)| *record).chain(gone)
    }
}

/// What the merge changed here.
#[derive(Default)]
pub(super) struct Applied {
    pub(super) anything: bool,
    pub(super) sessions: bool,
    pub(super) icons: bool,
}

/// Makes `rows` what `published` holds, writing only those that differ, and tells `tx` which areas
/// look different now. A host may start a pass when it hears of a change, so a pass must not report
/// what nobody can see.
pub(super) fn apply(
    tx: &mut Write<'_>,
    rows: &Rows,
    published: &DeviceSnapshot,
    settings: &Settings,
) -> Result<Applied, CoreError> {
    let topics = Changes::new(&rows.topics, &published.topics);
    let tasks = Changes::new(&rows.tasks, &published.tasks);
    let sessions = Changes::new(&rows.sessions, &published.sessions);
    let goals = Changes::new(&rows.goals, &published.goals);

    let wanted = setting_rows(published, settings);
    let put: Vec<_> = (wanted.iter())
        .filter(|(key, setting)| rows.settings.get(*key) != Some(*setting))
        .collect();
    let gone: Vec<_> = (rows.settings.keys())
        .filter(|key| !wanted.contains_key(*key))
        .collect();
    let known: HashSet<&String> = rows.icons.iter().collect();
    let icons: Vec<String> = (published.unlocked_icons.iter())
        .filter(|icon| !known.contains(icon))
        .cloned()
        .collect();

    let records_differ = !topics.is_empty() || !tasks.is_empty() || !sessions.is_empty();
    let settings_differ = !put.is_empty() || !gone.is_empty();
    if !records_differ && goals.is_empty() && !settings_differ && icons.is_empty() {
        return Ok(Applied::default());
    }

    // A deleted task's row is gone at once if everybody else has forgotten it already.
    let mut tasks_seen = any_task_is_visible(tx, tasks.gone.iter().copied())?;
    // Without it the schema's triggers do not note these changes, which the file has.
    meta::remove(tx, meta::HAS_BASELINE)?;
    topics.write(tx)?;
    tasks.write(tx)?;
    sessions.write(tx)?;
    goals.write(tx)?;
    for (key, setting) in &put {
        put_setting(tx, key, setting)?;
    }
    for key in gone {
        delete_setting(tx, key)?;
    }
    icons::unlock(tx, &icons)?;

    let mut sessions_seen = sessions.seen().next().is_some();
    let goals_seen = goals.seen().next().is_some();
    if sessions_seen || goals_seen {
        days::forget(tx)?;
    }
    if records_differ {
        let resolved = resolve(tx)?;
        tasks_seen |= resolved.tasks > 0 || any_task_is_visible(tx, tasks.seen())?;
        sessions_seen |= resolved.sessions > 0;
    }
    let setting_seen = |key: SettingKey| {
        !same_value(
            &shown_value(&rows.settings, key),
            &shown_value(&wanted, key),
        )
    };
    let seen = [
        (Area::Topics, topics.seen().next().is_some()),
        (Area::Tasks, tasks_seen),
        (Area::Sessions, sessions_seen),
        (Area::Goals, goals_seen),
        (
            Area::Settings,
            SettingKey::ALL.into_iter().any(setting_seen),
        ),
        (Area::Rewards, setting_seen(MenuBarIcon)),
    ];
    for (area, is_seen) in seen {
        if is_seen {
            tx.changed(area);
        }
    }
    Ok(Applied {
        anything: true,
        sessions: !sessions.is_empty(),
        icons: !icons.is_empty(),
    })
}

fn any_task_is_visible<'a>(
    c: &Connection,
    tasks: impl Iterator<Item = &'a SyncTask>,
) -> Result<bool, CoreError> {
    let mut statement =
        c.prepare_cached("SELECT 1 FROM tasks WHERE id = ?1 AND visible_topic_id IS NOT NULL")?;
    for task in tasks {
        if statement.exists([&task.id])? {
            return Ok(true);
        }
    }
    Ok(false)
}

/// A value not taken has a stamp that any loses to: the next pass stamps it as changed here, as the
/// version before the core does.
fn setting_rows(published: &DeviceSnapshot, settings: &Settings) -> BTreeMap<String, SyncSetting> {
    let mut rows = published.settings.clone();
    for Unapplied { key, value } in &settings.unapplied {
        let setting = SyncSetting {
            value: value.clone(),
            meta: SyncMeta {
                modified_at_ms: DISTANT_PAST_MS,
                modified_by: published.device_id.clone(),
                deleted: false,
            },
        };
        rows.insert(key.name().to_owned(), setting);
    }
    rows
}

/// Notes what the file says of the settings not taken, in place of what was noted for the last one.
pub(super) fn publish_unapplied(
    tx: &Write<'_>,
    journal: &Journal,
    published: &DeviceSnapshot,
    settings: &Settings,
) -> Result<(), CoreError> {
    let unapplied: PublishedSettings = (settings.unapplied.iter())
        .map(|Unapplied { key, .. }| {
            let key = key.name();
            (key.to_owned(), published.settings.get(key).cloned())
        })
        .collect();
    if journal.is_stored_as(&unapplied) {
        return Ok(());
    }
    rows::forget_published(tx)?;
    for (key, setting) in &unapplied {
        rows::publish_setting(tx, key, setting.as_ref())?;
    }
    Ok(())
}

/// Whether the topics, tasks, goals and settings of `published` are those of the last file.
pub(super) fn is_as_last_file(rows: &Rows, journal: &Journal, published: &DeviceSnapshot) -> bool {
    let mut settings: BTreeMap<&String, &SyncSetting> = rows.settings.iter().collect();
    for (key, setting) in &journal.settings {
        match setting {
            Some(setting) => settings.insert(key, setting),
            None => settings.remove(key),
        };
    }
    settings.into_iter().eq(&published.settings)
        && are_as_last_file(&rows.topics, &journal.topics, &published.topics)
        && are_as_last_file(&rows.tasks, &journal.tasks, &published.tasks)
        && are_as_last_file(&rows.goals, &journal.goals, &published.goals)
}

fn are_as_last_file<R: Record>(rows: &[R], journal: &Published<R>, published: &[R]) -> bool {
    let mut last: HashMap<R::Key, &R> = rows.iter().map(|row| (row.key(), row)).collect();
    for (key, record) in journal {
        match record {
            Some(record) => last.insert(key.clone(), record),
            None => last.remove(key),
        };
    }
    last.len() == published.len()
        && (published.iter()).all(|record| last.get(&record.key()) == Some(&record))
}

/// The cases of `SnapshotApplierTests.swift`, under their names. The state to apply is the other
/// Mac's file here, so what is missing from it is deleted only if that file says so.
#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::{Core, Goal, GoalKind, SessionFilter, SessionRow};
    use crate::store::testing::{Place, add_task, assert_resolved, listen};
    use crate::sync::testing::{
        DAY, T0, dump, goal, gone, input, meta, run, session, setting, snapshot, sync, task, topic,
        uuid,
    };
    use crate::sync::{SyncEffect, SyncGoal, SyncSession, SyncTask, SyncTopic};
    use crate::timer::{SessionKind, TimerStatus};
    use SyncValue::{Int, Null, Text};

    /// The other Mac's file `ms` after `T0`.
    fn other(ms: i64) -> DeviceSnapshot {
        DeviceSnapshot {
            exported_at_ms: T0 + ms,
            ..snapshot("B")
        }
    }

    fn with_setting(ms: i64, key: SettingKey, value: SyncValue) -> DeviceSnapshot {
        DeviceSnapshot {
            settings: [(key.name().to_owned(), setting(value, meta(ms, "B")))].into(),
            ..other(ms)
        }
    }

    fn lofi() -> SyncValue {
        Text("lofi".to_owned())
    }

    fn station(core: &Core) -> Option<String> {
        core.settings().unwrap().selected_station_id
    }

    #[test]
    fn inserts_updates_and_deletes() {
        let place = Place::new();
        let core = place.open_utc();
        let a = core.add_topic("A", "#fff", T0).unwrap().id;
        let b = core.add_topic("B", "#fff", T0).unwrap().id;
        sync(&core, &[], T0);
        let c = uuid("c");
        let file = DeviceSnapshot {
            topics: vec![
                topic(&a, "A renamed", meta(1, "B")),
                topic(&b, "B", gone(1, "B")),
                topic(&c, "C", meta(1, "B")),
            ],
            ..other(1)
        };
        let heard = listen(&core);
        sync(&core, &[&file], T0 + 2);
        assert_eq!(heard.take(), [[Area::Topics]]);
        let topics = core.topics().unwrap();
        let shown: Vec<_> = topics.iter().map(|t| (&t.id, t.name.as_str())).collect();
        assert_eq!(shown, [(&c, "C"), (&a, "A renamed")]);
    }

    #[test]
    fn inserts_tasks_and_sessions_with_relationships() {
        let place = Place::new();
        let core = place.open_utc();
        let (topic_id, task_id) = (uuid("a"), uuid("b"));
        let file = DeviceSnapshot {
            topics: vec![topic(&topic_id, "T", meta(0, "B"))],
            tasks: vec![SyncTask {
                estimated_sessions: 3,
                is_done: true,
                completed_at_ms: Some(T0 + 60_000),
                deadline_ms: Some(T0 + DAY),
                ..task(&task_id, Some(&topic_id), meta(0, "B"))
            }],
            sessions: vec![SyncSession {
                kind: "shortBreak".to_owned(),
                started_at_ms: T0,
                ended_at_ms: T0 + 300_000,
                active_seconds: 290.5,
                ..session(&uuid("c"), Some(&task_id), meta(0, "B"))
            }],
            ..other(0)
        };
        let heard = listen(&core);
        sync(&core, &[&file], T0);
        assert_eq!(heard.take(), [[Area::Topics, Area::Tasks, Area::Sessions]]);
        let all = SessionFilter {
            from_ms: i64::MIN,
            to_ms: i64::MAX,
            kind: None,
            task_id: None,
            topic_id: None,
            completed: None,
        };
        let page = core.sessions_page(all, 0, 10).unwrap();
        let expected = SessionRow {
            id: uuid("c"),
            kind: SessionKind::ShortBreak,
            started_at_ms: T0,
            ended_at_ms: T0 + 300_000,
            active_seconds: 290.5,
            completed: true,
            task_id: Some(task_id.clone()),
            task_title: Some(file.tasks[0].title.clone()),
            topic_id: Some(topic_id.clone()),
            topic_name: Some("T".to_owned()),
        };
        assert_eq!(page.rows, [expected]);
        let task = core.task(&task_id, T0).unwrap().unwrap();
        // A break is none of the task's sessions.
        assert_eq!((&task.topic_id, task.actual_sessions), (&topic_id, 0));
        assert!(task.is_done && task.estimated_sessions == 3);
        assert_eq!(task.completed_at_ms, Some(T0 + 60_000));
        assert_eq!(task.deadline_ms, Some(T0 + DAY));
        assert_resolved(&core);
    }

    #[test]
    fn moves_task_before_deleting_topic() {
        let place = Place::new();
        let core = place.open_utc();
        let x = core.add_topic("X", "#fff", T0).unwrap().id;
        let y = core.add_topic("Y", "#fff", T0).unwrap().id;
        let moved = add_task(&core, &x, "t", None, T0).id;
        sync(&core, &[], T0);
        let file = DeviceSnapshot {
            topics: vec![topic(&x, "X", gone(1, "B"))],
            tasks: vec![task(&moved, Some(&y), meta(1, "B"))],
            ..other(1)
        };
        sync(&core, &[&file], T0 + 2);
        assert_eq!(core.topics().unwrap().len(), 1);
        assert_eq!(core.task(&moved, T0).unwrap().unwrap().topic_id, y);
    }

    /// The task is deleted, or its topic is, which only hides it.
    #[test]
    fn running_task_deleted_keeps_timer() {
        for is_hidden in [false, true] {
            let place = Place::new();
            let core = place.open_utc();
            let in_topic = core.add_topic("Guitar", "#fff", T0).unwrap().id;
            let id = add_task(&core, &in_topic, "Scales", None, T0).id;
            sync(&core, &[], T0);
            core.timer_start_focus(&id, T0).unwrap();
            let mut file = other(1);
            if is_hidden {
                file.topics = vec![topic(&in_topic, "Guitar", gone(1, "B"))];
            } else {
                file.tasks = vec![task(&id, Some(&in_topic), gone(1, "B"))];
            }
            let heard = listen(&core);
            let (_, effects) = run(&core, input(&[&file], T0 + 2));
            let title = "Scales".to_owned();
            assert_eq!(effects, [SyncEffect::RunningTaskDeleted { title }]);
            let state = core.timer_state();
            assert!(matches!(state.status, TimerStatus::Running { .. }));
            assert_eq!(state.current_task_id, None);
            assert!(heard.take()[0].ends_with(&[Area::Timer]));
            // The session goes on and is saved without a task.
            core.timer_abandon(T0 + 600_000).unwrap();
            let file = sync(&core, &[&file], T0 + 600_000);
            assert_eq!(file.sessions[0].active_seconds, 600.0);
            assert_eq!(file.sessions[0].task_id, None);
        }
    }

    #[test]
    fn idle_task_deleted_clears_selection_quietly() {
        let place = Place::new();
        let core = place.open_utc();
        let in_topic = core.add_topic("Guitar", "#fff", T0).unwrap().id;
        let id = add_task(&core, &in_topic, "Scales", None, T0).id;
        sync(&core, &[], T0);
        core.timer_set_current_task(Some(&id)).unwrap();
        let file = DeviceSnapshot {
            tasks: vec![task(&id, Some(&in_topic), gone(1, "B"))],
            ..other(1)
        };
        let (_, effects) = run(&core, input(&[&file], T0 + 2));
        assert_eq!(effects, []);
        assert_eq!(core.timer_state().current_task_id, None);
    }

    #[test]
    fn settings_written_only_when_different() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_setting(SettingKey::FocusMinutes, Int(50), T0)
            .unwrap();
        core.set_goal(GoalKind::Sessions, 4, T0).unwrap();
        let same = DeviceSnapshot {
            device_id: "B".to_owned(),
            ..sync(&core, &[], T0)
        };
        let before = dump(&core);
        let heard = listen(&core);
        sync(&core, &[&same], T0 + 1);
        assert!(heard.take().is_empty());
        assert_eq!(dump(&core), before);

        sync(
            &core,
            &[&with_setting(2, SettingKey::DayStartHour, Int(4))],
            T0 + 3,
        );
        assert_eq!(heard.take(), [[Area::Settings]]);
        assert_eq!(core.settings().unwrap().day_start_hour, 4);
        // One that only a newer version offers is kept, and counts as the default.
        let pause = Text("pause".to_owned());
        let file = with_setting(4, SettingKey::BreakAction, pause.clone());
        let file = sync(&core, &[&file], T0 + 5);
        assert_eq!(file.settings["music.breakAction"].value, pause);
    }

    #[test]
    fn null_setting_removes_value() {
        let place = Place::new();
        let core = place.open_utc();
        let jazz = Text("jazz".to_owned());
        core.set_setting(SettingKey::BreakStationId, jazz, T0)
            .unwrap();
        sync(&core, &[], T0);
        sync(
            &core,
            &[&with_setting(1, SettingKey::BreakStationId, Null)],
            T0 + 2,
        );
        assert_eq!(core.settings().unwrap().break_station_id, None);
    }

    #[test]
    fn goal_history_replaced() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_goal(GoalKind::Minutes, 60, T0).unwrap();
        let first = sync(&core, &[], T0);
        let file = DeviceSnapshot {
            goals: vec![
                SyncGoal {
                    meta: gone(1, "B"),
                    ..first.goals[0].clone()
                },
                goal(DAY, "sessions", 5, meta(1, "B")),
                goal(3 * DAY, "minutes", 150, meta(1, "B")),
            ],
            ..other(1)
        };
        let heard = listen(&core);
        let after = sync(&core, &[&file], T0 + 2);
        assert_eq!(heard.take(), [[Area::Goals]]);
        assert_eq!(after.goals, file.goals);
        let current = Goal {
            kind: GoalKind::Minutes,
            target: 150,
        };
        assert_eq!(core.current_goal().unwrap(), current);
    }

    #[test]
    fn icons_unioned_and_selected() {
        let place = Place::new();
        let core = place.open_utc();
        sync(&core, &[], T0);
        let mut file = with_setting(1, SettingKey::MenuBarIcon, Text("timer".to_owned()));
        file.unlocked_icons = vec!["note".to_owned(), "timer".to_owned()];
        let heard = listen(&core);
        sync(&core, &[&file], T0 + 2);
        assert_eq!(heard.take(), [[Area::Settings, Area::Rewards]]);
        let icons = || {
            let state = core.reward_state().unwrap();
            (state.unlocked_ids, state.selected_id)
        };
        let both = (file.unlocked_icons.clone(), "timer".to_owned());
        assert_eq!(icons(), both);

        // Not unlocked anywhere: this Mac's record stays in the file.
        let crown = with_setting(3, SettingKey::MenuBarIcon, Text("crown".to_owned()));
        let after = sync(&core, &[&crown], T0 + 4);
        assert_eq!(icons(), both);
        assert_eq!(after.settings, sync(&core, &[], T0 + 5).settings);
        let chosen = &after.settings["rewards.menuBarIcon"];
        assert_eq!(chosen, &file.settings["rewards.menuBarIcon"]);
    }

    /// And radio_station_already_selected_is_not_reapplied.
    #[test]
    fn radio_station_not_changed_while_playing() {
        let place = Place::new();
        let core = place.open_utc();
        sync(&core, &[], T0);
        let file = with_setting(1, SettingKey::SelectedStationId, lofi());
        let mut playing = input(&[&file], T0 + 2);
        playing.radio_is_stopped = false;
        let heard = listen(&core);
        assert_eq!(run(&core, playing).1, []);
        assert!(heard.take().is_empty());
        assert_eq!(station(&core), None);

        let (_, effects) = run(&core, input(&[&file], T0 + 3));
        let id = "lofi".to_owned();
        assert_eq!(effects, [SyncEffect::SetRadioStation { id: id.clone() }]);
        assert_eq!(station(&core), Some(id));
        assert_eq!(run(&core, input(&[&file], T0 + 4)).1, []);
    }

    /// A merge that only now leads somewhere moves tasks whose own rows stay as they are.
    #[test]
    fn areas_follow_what_the_views_show() {
        let place = Place::new();
        let core = place.open_utc();
        let [x, y, id] = ["a", "b", "c"].map(uuid);
        let file = DeviceSnapshot {
            topics: vec![topic(&x, "X", meta(0, "B")), topic(&y, "Y", meta(0, "B"))],
            tasks: vec![task(&id, Some(&x), meta(0, "B"))],
            sessions: vec![session(&uuid("d"), Some(&id), meta(0, "B"))],
            ..other(0)
        };
        sync(&core, &[&file], T0);
        let heard = listen(&core);
        let mut changed = file.clone();
        changed.topics[0] = SyncTopic {
            merged_into: Some(y.clone()),
            ..topic(&x, "X", gone(1, "B"))
        };
        sync(&core, &[&changed], T0 + 2);
        assert_eq!(heard.take(), [[Area::Topics, Area::Tasks]]);
        assert_eq!(core.task(&id, T0).unwrap().unwrap().topic_id, y);
        changed.topics[1].meta = gone(3, "B");
        sync(&core, &[&changed], T0 + 4);
        assert_eq!(heard.take(), [[Area::Topics, Area::Tasks, Area::Sessions]]);
        assert_resolved(&core);
    }
}
