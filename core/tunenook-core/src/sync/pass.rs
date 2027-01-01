//! One sync pass: the other Macs' files in, this Mac's out. The host lists, reads and writes the
//! files; what is in them and what becomes of it here is decided in this module, as
//! `SyncController.pass` decided it in the version before the core.

use std::thread;

use rusqlite::{Connection, OptionalExtension};

use super::apply::{self, Applied};
use super::capture::{self, Here, Journal, Rows, has_baseline};
use super::first_sync::{self, Difference};
use super::merge::{is_past_window, merge};
use super::{DeviceSnapshot, SnapshotHeader, rows};
use crate::core::{Core, Write};
use crate::error::CoreError;
use crate::store::meta;
use crate::timer::TimerStatus;

/// How long an unchanged file keeps its `exportedAt`. Writing a new one now and then tells the other
/// Macs that this one is still there.
const REFRESH_MS: i64 = 24 * 3_600_000;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncPassInput {
    /// The other Macs' files in the order of their names, which decides between records with the
    /// same stamp.
    pub remote_files: Vec<Vec<u8>>,
    /// Whether a Mac's file is known to be there but could not be read yet.
    pub incomplete: bool,
    /// The answer to `AwaitingChoice`: whether to keep this Mac's settings and goals where they
    /// differ. Applied to what differs now, and not at all on a Mac that has synced before.
    pub first_sync_choice: Option<bool>,
    /// Whether a new station can be taken; otherwise a later pass does it.
    pub radio_is_stopped: bool,
    pub device_name: String,
    pub app_version: String,
    pub now_ms: i64,
}

/// Places are those in `remote_files`.
#[derive(Clone, Debug, PartialEq)]
pub enum SyncPassOutcome {
    /// This Mac has not synced before and cannot read every file, so it does not know yet what
    /// there is to choose between. Nothing was changed; try again later.
    WaitingForDownload {
        unreadable: Vec<u32>,
        devices: Vec<RemoteDevice>,
        newer: Vec<NewerFile>,
    },
    /// This Mac has not synced before and the user has to choose. Nothing was changed; run the pass
    /// again with the choice.
    AwaitingChoice {
        differences: Vec<Difference>,
        devices: Vec<RemoteDevice>,
        newer: Vec<NewerFile>,
    },
    Done {
        /// This Mac's file, which need not be written if it is there with these bytes.
        file: Vec<u8>,
        /// Files that are not snapshots, or not whole. They were left out.
        unreadable: Vec<u32>,
        effects: Vec<SyncEffect>,
        devices: Vec<RemoteDevice>,
        newer: Vec<NewerFile>,
    },
}

/// Another Mac whose file could be read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RemoteDevice {
    pub device_id: String,
    pub device_name: String,
    pub exported_at_ms: i64,
    /// Not heard of for more than 90 days. Its file was left out: it may hold records whose deletes
    /// everyone has forgotten by now.
    pub is_stale: bool,
}

/// A file in a format only a newer version reads. It was left out.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NewerFile {
    pub index: u32,
    pub device_name: Option<String>,
}

/// What the host has to do after a pass.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SyncEffect {
    /// Tune the stopped radio to a station chosen on another Mac. The setting is saved already.
    SetRadioStation { id: String },
    /// Tell the user that the task of the timer in progress was deleted on another Mac. The timer
    /// goes on without one.
    RunningTaskDeleted { title: String },
}

enum File {
    Snapshot(Box<DeviceSnapshot>),
    Newer { device_name: Option<String> },
    Unreadable,
}

/// The files that could be read, by what becomes of them.
#[derive(Default)]
struct Remotes {
    snapshots: Vec<DeviceSnapshot>,
    devices: Vec<RemoteDevice>,
    newer: Vec<NewerFile>,
    unreadable: Vec<u32>,
}

/// What the transaction comes to.
enum Step {
    Wait,
    Choose(Vec<Difference>),
    Done {
        published: Box<DeviceSnapshot>,
        effects: Vec<SyncEffect>,
        /// Whether the merge changed rows.
        is_applied: bool,
    },
}

impl Core {
    /// Merges the other Macs' files with the store and returns this Mac's file. It happens as a
    /// whole or, if it fails, not at all. The files are decoded and encoded before and after the
    /// transaction, so commands wait only for what is between.
    pub fn sync_pass(&self, input: SyncPassInput) -> Result<SyncPassOutcome, CoreError> {
        let remotes = Remotes::read(&input.remote_files, &self.device_id(), input.now_ms);
        let identity = DeviceSnapshot {
            format_version: DeviceSnapshot::CURRENT_FORMAT,
            device_id: self.device_id(),
            device_name: input.device_name.clone(),
            app_version: input.app_version.clone(),
            exported_at_ms: input.now_ms,
            topics: Vec::new(),
            tasks: Vec::new(),
            sessions: Vec::new(),
            settings: Default::default(),
            goals: Vec::new(),
            unlocked_icons: Vec::new(),
        };
        let step = self.write(|tx| run(tx, &input, &identity, &remotes))?;
        let Remotes {
            devices,
            newer,
            unreadable,
            ..
        } = remotes;
        Ok(match step {
            Step::Wait => SyncPassOutcome::WaitingForDownload {
                unreadable,
                devices,
                newer,
            },
            Step::Choose(differences) => SyncPassOutcome::AwaitingChoice {
                differences,
                devices,
                newer,
            },
            Step::Done {
                published,
                effects,
                is_applied,
            } => {
                let file = published.encode()?;
                if is_applied {
                    self.checkpoint();
                }
                SyncPassOutcome::Done {
                    file,
                    unreadable,
                    effects,
                    devices,
                    newer,
                }
            }
        })
    }

    /// Whether this Mac has synced before, and so knows which of its records the others have seen.
    pub fn sync_has_baseline(&self) -> Result<bool, CoreError> {
        self.read(has_baseline)
    }

    /// Has the next pass be a first one again, as when the version before the core lost its baseline
    /// file. Turning sync off is no reason to call this, nor is removing a device.
    ///
    /// No row changes now. The next pass sends what the views show with stamps that lose to any
    /// other, and asks the user if settings or goals differ. What was deleted here is no longer
    /// sent as deleted, so it comes back from a Mac that still has it.
    pub fn sync_forget_baseline(&self) -> Result<(), CoreError> {
        self.write(|tx| {
            for key in [
                meta::HAS_BASELINE,
                meta::PUBLISHED_AT,
                meta::PUBLISHED_IDENTITY,
                meta::PUBLISHED_COUNTS,
            ] {
                meta::remove(tx, key)?;
            }
            rows::forget_published(tx)
        })
    }
}

impl Remotes {
    fn read(files: &[Vec<u8>], device_id: &str, now_ms: i64) -> Self {
        let mut remotes = Remotes::default();
        for (index, file) in (0..).zip(read_all(files)) {
            match file {
                File::Snapshot(snapshot) if snapshot.device_id == device_id => {}
                File::Snapshot(snapshot) => {
                    let is_stale = is_past_window(snapshot.exported_at_ms, now_ms);
                    remotes.devices.push(RemoteDevice {
                        device_id: snapshot.device_id.clone(),
                        device_name: snapshot.device_name.clone(),
                        exported_at_ms: snapshot.exported_at_ms,
                        is_stale,
                    });
                    if !is_stale {
                        remotes.snapshots.push(*snapshot);
                    }
                }
                File::Newer { device_name } => remotes.newer.push(NewerFile { index, device_name }),
                File::Unreadable => remotes.unreadable.push(index),
            }
        }
        remotes
    }
}

/// Each file on a thread of its own: a full one takes a while.
fn read_all(files: &[Vec<u8>]) -> Vec<File> {
    if let [file] = files {
        return vec![read_file(file)];
    }
    thread::scope(|scope| {
        let threads: Vec<_> = (files.iter())
            .map(|file| {
                let thread = thread::Builder::new().spawn_scoped(scope, || read_file(file));
                (file, thread)
            })
            .collect();
        (threads.into_iter())
            .map(|(file, thread)| match thread {
                Ok(thread) => thread.join().unwrap_or(File::Unreadable),
                // The system has no thread to spare.
                Err(_) => read_file(file),
            })
            .collect()
    })
}

fn read_file(data: &[u8]) -> File {
    let Ok(header) = SnapshotHeader::decode(data) else {
        return File::Unreadable;
    };
    if header.format_version > DeviceSnapshot::CURRENT_FORMAT {
        return File::Newer {
            device_name: header.device_name,
        };
    }
    DeviceSnapshot::decode(data).map_or(File::Unreadable, |snapshot| {
        File::Snapshot(Box::new(snapshot))
    })
}

fn run(
    tx: &mut Write<'_>,
    input: &SyncPassInput,
    identity: &DeviceSnapshot,
    remotes: &Remotes,
) -> Result<Step, CoreError> {
    let now_ms = input.now_ms;
    let had_baseline = has_baseline(tx)?;
    if !had_baseline && (input.incomplete || !remotes.unreadable.is_empty()) {
        return Ok(Step::Wait);
    }
    let here = Here {
        device_id: &identity.device_id,
        now_ms,
    };
    let (rows, journal, local) = if had_baseline {
        let journal = capture::settle(tx, here)?;
        let rows = Rows::read(tx)?;
        let local = rows.snapshot(identity);
        (rows, journal, local)
    } else {
        let rows = Rows::read(tx)?;
        let mut local = capture::first_snapshot(tx, &rows, identity)?;
        if !remotes.snapshots.is_empty() {
            let all: Vec<&DeviceSnapshot> = remotes.snapshots.iter().collect();
            let remote = merge(&all, identity, now_ms);
            if let Some(use_this_device) = input.first_sync_choice {
                local = first_sync::choose(use_this_device, &local, &remote, now_ms);
            } else {
                let differences = first_sync::differences(&local, &remote);
                if !differences.is_empty() {
                    return Ok(Step::Choose(differences));
                }
            }
        }
        (rows, Journal::default(), local)
    };

    let all: Vec<&DeviceSnapshot> = std::iter::once(&local).chain(&remotes.snapshots).collect();
    let mut published = merge(&all, identity, now_ms);
    // Before anything is written: the file is encoded only once this is committed.
    published.check()?;
    let settings = apply::settle_settings(&mut published, &local, &rows, input.radio_is_stopped);

    let current_task = shown_current_task(tx)?;
    let applied = apply::apply(tx, &rows, &published, &settings)?;
    let mut effects = Vec::new();
    if let Some(id) = settings.station.clone() {
        effects.push(SyncEffect::SetRadioStation { id });
    }
    if let Some(title) = current_task
        && shown_current_task(tx)?.is_none()
    {
        tx.timer.set_current_task(None);
        if tx.timer.state().status != TimerStatus::Idle {
            effects.push(SyncEffect::RunningTaskDeleted { title });
        }
    }

    match kept_time(tx, &rows, &journal, &published, &applied)? {
        Some(exported_at_ms) => published.exported_at_ms = exported_at_ms,
        None => save_published(tx, &published)?,
    }
    if applied.anything || !had_baseline {
        meta::set(tx, meta::HAS_BASELINE, "1")?;
    }
    if !journal.is_empty() {
        rows::forget_published(tx)?;
    }
    apply::publish_unapplied(tx, &published, &settings)?;
    Ok(Step::Done {
        published: Box::new(published),
        effects,
        is_applied: applied.anything,
    })
}

/// The title of the timer's task, unless the views show no such task.
fn shown_current_task(tx: &Write<'_>) -> Result<Option<String>, CoreError> {
    let Some(id) = tx.timer.state().current_task_id else {
        return Ok(None);
    };
    let title = tx
        .prepare_cached("SELECT title FROM tasks WHERE id = ?1 AND visible_topic_id IS NOT NULL")?
        .query_row([id], |row| row.get(0))
        .optional()?;
    Ok(title)
}

/// The `exportedAt` of the last file if it is less than a day old and this one is the same in all
/// else. `published` has the time of the pass.
fn kept_time(
    c: &Connection,
    rows: &Rows,
    journal: &Journal,
    published: &DeviceSnapshot,
    applied: &Applied,
) -> Result<Option<i64>, CoreError> {
    let last = meta::get(c, meta::PUBLISHED_AT)?.and_then(|at| at.parse::<i64>().ok());
    let Some(last) =
        last.filter(|last| published.exported_at_ms.saturating_sub(*last) < REFRESH_MS)
    else {
        return Ok(None);
    };
    let is_same = !applied.sessions
        && !applied.icons
        && meta::get(c, meta::PUBLISHED_COUNTS)? == Some(counts(published))
        && meta::get(c, meta::PUBLISHED_IDENTITY)? == Some(identity_text(c, published)?)
        && ((!applied.anything && journal.is_empty())
            || apply::is_as_last_file(rows, journal, published));
    Ok(is_same.then_some(last))
}

fn save_published(c: &Connection, published: &DeviceSnapshot) -> Result<(), CoreError> {
    let at = published.exported_at_ms.to_string();
    meta::set(c, meta::PUBLISHED_AT, &at)?;
    meta::set(c, meta::PUBLISHED_IDENTITY, &identity_text(c, published)?)?;
    meta::set(c, meta::PUBLISHED_COUNTS, &counts(published))
}

fn counts(published: &DeviceSnapshot) -> String {
    format!(
        "{} {}",
        published.sessions.len(),
        published.unlocked_icons.len()
    )
}

fn identity_text(c: &Connection, published: &DeviceSnapshot) -> Result<String, CoreError> {
    let text = c
        .prepare_cached("SELECT json_array(?1, ?2)")?
        .query_row([&published.device_name, &published.app_version], |row| {
            row.get(0)
        })?;
    Ok(text)
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::time::{Duration, Instant};

    use super::*;
    use crate::core::{GoalKind, SettingKey, SettingValue};
    use crate::stats::days;
    use crate::store::testing::{DEVICE, Place, add_task, insert_session, listen};
    use crate::sync::testing::{
        DAY, T0, dump, goal, input, meta, run, session, setting, snapshot, sync, task, topic, uuid,
    };
    use crate::sync::{SyncMeta, SyncSession, SyncTopic};

    /// Another Mac with one topic, one task and one session.
    fn other() -> DeviceSnapshot {
        let (in_topic, of_task) = (uuid("a"), uuid("b"));
        DeviceSnapshot {
            device_name: "Mac B".to_owned(),
            exported_at_ms: T0,
            topics: vec![topic(&in_topic, "Work", meta(0, "B"))],
            tasks: vec![task(&of_task, Some(&in_topic), meta(0, "B"))],
            sessions: vec![session(&uuid("c"), Some(&of_task), meta(0, "B"))],
            ..snapshot("B")
        }
    }

    fn with_focus_minutes(minutes: i64) -> DeviceSnapshot {
        let value = setting(SettingValue::Int(minutes), meta(0, "B"));
        DeviceSnapshot {
            settings: [("timer.focusMinutes".to_owned(), value)].into(),
            ..other()
        }
    }

    #[test]
    fn a_second_pass_with_nothing_new_returns_identical_bytes() {
        let place = Place::new();
        let core = place.open_utc();
        core.add_topic("Mine", "#fff", T0).unwrap();
        let other = other();
        let (first, _) = run(&core, input(&[&other], T0 + 1));
        let (stored, revision) = (dump(&core), core.revision().unwrap());
        let heard = listen(&core);
        for now in [T0 + 2, T0 + DAY, T0 - DAY] {
            assert_eq!(run(&core, input(&[&other], now)), (first.clone(), vec![]));
        }
        // A Mac out of reach changes nothing either.
        assert_eq!(run(&core, input(&[], T0 + 3)).0, first);
        assert_eq!(dump(&core), stored);
        assert_eq!(core.revision().unwrap(), revision);
        assert!(heard.take().is_empty());
    }

    #[test]
    fn after_24_hours_the_file_gets_a_new_exported_at() {
        let place = Place::new();
        let core = place.open_utc();
        let first = sync(&core, &[&other()], T0);
        let revision = core.revision().unwrap();
        let heard = listen(&core);
        assert_eq!(sync(&core, &[&other()], T0 + DAY - 1), first);
        let second = sync(&core, &[&other()], T0 + DAY);
        assert_eq!(second.exported_at_ms, T0 + DAY);
        assert_eq!(second.topics, first.topics);
        // And keeps that one for the next day.
        assert_eq!(sync(&core, &[&other()], T0 + 2 * DAY - 1), second);
        assert_eq!(core.revision().unwrap(), revision);
        assert!(heard.take().is_empty());
    }

    #[test]
    fn any_change_gives_the_file_a_new_exported_at() {
        let place = Place::new();
        let core = place.open_utc();
        let first = sync(&core, &[], T0);
        let id = core.add_topic("Mine", "#fff", T0 + 1).unwrap().id;
        assert_eq!(sync(&core, &[], T0 + 2).exported_at_ms, T0 + 2);
        // A change taken back is none.
        for name in ["Yours", "Mine"] {
            core.update_topic(&id, Some(name), None, T0 + 3).unwrap();
        }
        assert_eq!(sync(&core, &[], T0 + 4).exported_at_ms, T0 + 2);
        assert_ne!(sync(&core, &[], T0 + 4), first);
        // A session changes no other row.
        insert_session(&core, &uuid("d"), None, "focus", true);
        assert_eq!(sync(&core, &[], T0 + 5).exported_at_ms, T0 + 5);
        // Another Mac's changes are in this Mac's file too.
        assert_eq!(sync(&core, &[&other()], T0 + 6).exported_at_ms, T0 + 6);
        let icons = DeviceSnapshot {
            unlocked_icons: vec!["vinyl".to_owned()],
            ..other()
        };
        assert_eq!(sync(&core, &[&icons], T0 + 7).exported_at_ms, T0 + 7);
        let mut renamed = input(&[], T0 + 8);
        renamed.device_name = "Mac \"Z\"".to_owned();
        let (file, _) = run(&core, renamed.clone());
        let file = DeviceSnapshot::decode(&file).unwrap();
        assert_eq!(file.exported_at_ms, T0 + 8);
        renamed.now_ms += 1;
        assert_eq!(run(&core, renamed).0, file.encode().unwrap());
    }

    #[test]
    fn a_failing_apply_changes_nothing() {
        let place = Place::new();
        let core = place.open_utc();
        let in_topic = core.add_topic("Mine", "#fff", T0).unwrap().id;
        let id = add_task(&core, &in_topic, "Scales", None, T0).id;
        sync(&core, &[], T0);
        core.update_topic(&in_topic, Some("Changed"), None, T0 + 1)
            .unwrap();
        core.timer_start_focus(&id, T0 + 1).unwrap();
        core.progress(T0 + 1).unwrap();
        let file = DeviceSnapshot {
            topics: vec![topic(
                &in_topic,
                "Mine",
                SyncMeta {
                    deleted: true,
                    ..meta(5, "B")
                },
            )],
            goals: vec![goal(0, "sessions", 3, meta(5, "B"))],
            unlocked_icons: vec!["vinyl".to_owned()],
            sessions: other().sessions,
            ..with_focus_minutes(40)
        };
        let before = (dump(&core), core.timer_state());
        let revision = core.revision().unwrap();
        let heard = listen(&core);

        // The last thing a pass writes cannot be written.
        place
            .raw()
            .execute_batch(
                "CREATE TRIGGER fail BEFORE DELETE ON published_topics
                 BEGIN SELECT RAISE(ABORT, 'no'); END;",
            )
            .unwrap();
        let failed = core.sync_pass(input(&[&file], T0 + 10));
        assert!(
            matches!(failed, Err(CoreError::Database { .. })),
            "{failed:?}"
        );
        assert_eq!((dump(&core), core.timer_state()), before);
        assert!(heard.take().is_empty());

        place.raw().execute_batch("DROP TRIGGER fail").unwrap();
        let (_, effects) = run(&core, input(&[&file], T0 + 10));
        assert_eq!(effects.len(), 1);
        assert_ne!(dump(&core), before.0);
        assert_eq!(core.revision().unwrap(), revision + 1);
    }

    #[test]
    fn a_file_that_cannot_be_written_fails_the_pass() {
        let place = Place::new();
        let core = place.open_utc();
        insert_session(&core, &uuid("d"), None, "focus", true);
        let endless = "UPDATE sessions SET active_seconds = 9e999";
        place.raw().execute(endless, []).unwrap();
        let before = dump(&core);
        let failed = core.sync_pass(input(&[&other()], T0));
        assert!(
            matches!(failed, Err(CoreError::Snapshot { .. })),
            "{failed:?}"
        );
        assert_eq!(dump(&core), before);
    }

    #[test]
    fn a_first_pass_waits_and_asks_without_a_trace() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_setting(SettingKey::FocusMinutes, SettingValue::Int(50), T0)
            .unwrap();
        let before = dump(&core);
        let file = with_focus_minutes(40);

        let mut incomplete = input(&[&file], T0);
        incomplete.incomplete = true;
        let waiting = core.sync_pass(incomplete).unwrap();
        let SyncPassOutcome::WaitingForDownload { devices, .. } = waiting else {
            panic!("{waiting:?}");
        };
        assert_eq!(devices.len(), 1);

        let mut broken = input(&[&file, &file], T0);
        broken.remote_files[0].truncate(100);
        let waiting = core.sync_pass(broken).unwrap();
        let SyncPassOutcome::WaitingForDownload { unreadable, .. } = waiting else {
            panic!("{waiting:?}");
        };
        assert_eq!(unreadable, [0]);

        let asking = core.sync_pass(input(&[&file], T0)).unwrap();
        let SyncPassOutcome::AwaitingChoice { differences, .. } = asking else {
            panic!("{asking:?}");
        };
        assert_eq!(differences.len(), 1);
        assert_eq!(dump(&core), before);
        assert!(!core.sync_has_baseline().unwrap());

        let mut chosen = input(&[&file], T0 + 1);
        chosen.first_sync_choice = Some(false);
        run(&core, chosen);
        assert!(core.sync_has_baseline().unwrap());
        assert_eq!(core.settings().unwrap().focus_minutes, 40);
        // With a baseline a choice means nothing, and the last change wins.
        core.set_setting(SettingKey::FocusMinutes, SettingValue::Int(25), T0 + 2)
            .unwrap();
        let mut again = input(&[&file], T0 + 3);
        again.first_sync_choice = Some(false);
        run(&core, again);
        assert_eq!(core.settings().unwrap().focus_minutes, 25);
    }

    #[test]
    fn files_that_are_of_no_use_are_told_apart() {
        let place = Place::new();
        let core = place.open_utc();
        sync(&core, &[], T0);
        let stale = DeviceSnapshot {
            exported_at_ms: T0 - 90 * DAY - 1,
            ..other()
        };
        let own = DeviceSnapshot {
            device_id: DEVICE.to_owned(),
            ..other()
        };
        let mut files = input(&[&stale, &own], T0);
        files.remote_files.extend([
            b"{\"formatVersion\":2,\"deviceName\":\"Mac N\"}".to_vec(),
            b"{\"formatVersion\":2}".to_vec(),
            b"{\"formatVersion\":1}".to_vec(),
            Vec::new(),
        ]);
        let done = core.sync_pass(files).unwrap();
        let SyncPassOutcome::Done {
            unreadable,
            devices,
            newer,
            ..
        } = done
        else {
            panic!("{done:?}");
        };
        assert_eq!(unreadable, [4, 5]);
        let newer: Vec<_> = (newer.iter())
            .map(|file| (file.index, file.device_name.as_deref()))
            .collect();
        assert_eq!(newer, [(2, Some("Mac N")), (3, None)]);
        assert_eq!(devices.len(), 1);
        assert!(devices[0].is_stale);
        assert_eq!(devices[0].device_name, "Mac B");
        assert!(core.topics().unwrap().is_empty());
        // At 90 days sharp it still counts.
        let old = DeviceSnapshot {
            exported_at_ms: T0 - 90 * DAY,
            ..other()
        };
        sync(&core, &[&old], T0);
        assert_eq!(core.topics().unwrap().len(), 1);
    }

    #[test]
    fn forgetting_the_baseline_makes_the_next_pass_a_first_one() {
        let place = Place::new();
        let core = place.open_utc();
        let other = other();
        sync(&core, &[&other], T0);
        core.delete_task(&uuid("b"), T0 + 1).unwrap();
        core.update_topic(&uuid("a"), Some("Mine"), None, T0 + 1)
            .unwrap();
        let shown = core.topics().unwrap();
        core.sync_forget_baseline().unwrap();
        core.sync_forget_baseline().unwrap();
        assert!(!core.sync_has_baseline().unwrap());
        assert_eq!(core.topics().unwrap(), shown);
        // The delete is forgotten and the new name loses, as both would without a baseline file.
        let file = sync(&core, &[&other], T0 + 2);
        assert_eq!(file.topics, other.topics);
        assert_eq!(file.tasks, other.tasks);
        assert_eq!(file.sessions, other.sessions);
        assert_eq!(file.exported_at_ms, T0 + 2);
    }

    #[test]
    fn the_stats_are_those_of_a_store_made_anew() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_goal(GoalKind::Sessions, 1, T0 - 3 * DAY).unwrap();
        sync(&core, &[], T0);
        assert_eq!(core.progress(T0).unwrap().streak_current, 0);
        let at = |id: &str, day: i64| SyncSession {
            started_at_ms: T0 - day * DAY - 100_000,
            ended_at_ms: T0 - day * DAY,
            ..session(&uuid(id), None, meta(0, "B"))
        };
        let file = DeviceSnapshot {
            sessions: vec![at("1", 0), at("2", 1), at("3", 2)],
            ..other()
        };
        sync(&core, &[&file], T0 + 1);
        let progress = core.progress(T0 + 1).unwrap();
        assert_eq!(progress.streak_current, 3);
        core.write(|tx| days::forget(tx)).unwrap();
        assert_eq!(core.progress(T0 + 1).unwrap(), progress);
    }

    /// A date can be any that Swift reads. None may stop the stats from being made, or take long.
    #[test]
    fn dates_out_of_any_range_do_no_harm() {
        let place = Place::new();
        let core = place.open_utc();
        let (early, late) = (-62_000_000_000_000, 180_000_000_000_000_000);
        let far = |id: &str, ms: i64| SyncSession {
            started_at_ms: ms,
            ended_at_ms: ms,
            ..session(&uuid(id), None, meta(0, "B"))
        };
        let file = DeviceSnapshot {
            topics: vec![SyncTopic {
                created_at_ms: late,
                ..topic(&uuid("a"), "Late", meta(0, "B"))
            }],
            sessions: vec![far("1", early), far("2", late)],
            goals: vec![goal(late - T0, "minutes", -5, meta(0, "B"))],
            ..other()
        };
        let sent = sync(&core, &[&file], T0);
        assert_eq!(sent.sessions, file.sessions);
        assert_eq!(sent.goals, file.goals);
        let start = Instant::now();
        core.progress(T0).unwrap();
        assert!(start.elapsed() < Duration::from_secs(10));
        core.reward_state().unwrap();
        core.task_board(None, T0).unwrap();
        assert_eq!(sync(&core, &[&file], T0 + 1), sent);
    }

    /// The price of stamping a change when it is made: where the version before the core would have
    /// stamped this one in its next pass and won, the change made later on another Mac does.
    #[test]
    fn the_later_change_wins_whichever_mac_syncs_first() {
        let place = Place::new();
        let core = place.open_utc();
        sync(&core, &[&other()], T0);
        core.update_topic(&uuid("a"), Some("Earlier"), None, T0 + 10)
            .unwrap();
        let file = DeviceSnapshot {
            topics: vec![topic(&uuid("a"), "Later", meta(20, "B"))],
            ..other()
        };
        assert_eq!(sync(&core, &[&file], T0 + 30).topics, file.topics);
    }

    #[test]
    fn what_a_pass_changed_is_in_the_file_of_the_store() {
        let place = Place::new();
        let core = place.open_utc();
        sync(&core, &[&other()], T0);
        let copy = place.path.with_extension("copy");
        fs::copy(&place.path, &copy).unwrap();
        let names = crate::store::testing::strings(
            &Connection::open(copy).unwrap(),
            "SELECT name FROM topics",
        );
        assert_eq!(names, ["Work"]);
    }
}
