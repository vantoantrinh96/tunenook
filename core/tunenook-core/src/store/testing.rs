//! What the store's tests share.

use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use rusqlite::Connection;
use tempfile::TempDir;

use crate::core::{Area, ChangeListener, Core, OpenConfig};
use crate::error::CoreError;
use crate::stats::days;
use crate::store::resolve::resolve;
use crate::store::tasks::{NewTask, TaskRow};

pub(crate) const DEVICE: &str = "6B0C2B54-3B0E-4C53-9C0A-2E6C5B8A0F11";

/// A store in a temporary folder, in a subfolder that does not exist yet.
pub(crate) struct Place {
    _dir: TempDir,
    pub(crate) path: PathBuf,
}

impl Place {
    pub(crate) fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir
            .path()
            .join("Application Support/TuneNook/tunenook.sqlite");
        Self { _dir: dir, path }
    }

    pub(crate) fn config(&self) -> OpenConfig {
        OpenConfig {
            db_path: self.path.to_str().unwrap().to_owned(),
            device_id: DEVICE.to_owned(),
            time_zone: "Asia/Ho_Chi_Minh".to_owned(),
            utc_offset_seconds: 7 * 3600,
            first_weekday: 2,
            now_ms: 1_800_000_000_000,
        }
    }

    pub(crate) fn open(&self) -> Result<Core, CoreError> {
        Core::open(self.config())
    }

    /// A store whose days are those of UTC, as in the Swift tests.
    pub(crate) fn open_utc(&self) -> Core {
        let mut config = self.config();
        config.time_zone = "UTC".to_owned();
        Core::open(config).unwrap()
    }

    /// A plain connection to the file, past the core.
    pub(crate) fn raw(&self) -> Connection {
        Connection::open(&self.path).unwrap()
    }
}

pub(crate) fn strings(connection: &Connection, sql: &str) -> Vec<String> {
    let mut statement = connection.prepare(sql).unwrap();
    let rows = statement.query_map([], |row| row.get(0)).unwrap();
    rows.map(Result::unwrap).collect()
}

#[derive(Default)]
pub(crate) struct Heard(Mutex<Vec<Vec<Area>>>);

impl Heard {
    pub(crate) fn take(&self) -> Vec<Vec<Area>> {
        std::mem::take(&mut self.0.lock().unwrap())
    }
}

struct Recorder(Arc<Heard>);

impl ChangeListener for Recorder {
    fn changed(&self, areas: Vec<Area>) {
        self.0.0.lock().unwrap().push(areas);
    }
}

pub(crate) fn listen(core: &Core) -> Arc<Heard> {
    let heard = Arc::new(Heard::default());
    core.set_listener(Some(Box::new(Recorder(heard.clone()))));
    heard
}

/// Milliseconds of a UTC time such as `2026-11-25T15:00`.
pub(crate) fn at(time: &str) -> i64 {
    let time: jiff::Timestamp = format!("{time}:00Z").parse().unwrap();
    time.as_millisecond()
}

/// Adds a task of one estimated session, created at `now_ms`.
pub(crate) fn add_task(
    core: &Core,
    topic_id: &str,
    title: &str,
    deadline_ms: Option<i64>,
    now_ms: i64,
) -> TaskRow {
    let task = NewTask {
        title: title.to_owned(),
        estimated_sessions: 1,
        topic_id: topic_id.to_owned(),
        deadline_ms,
    };
    core.add_task(task, now_ms).unwrap()
}

/// Adds a session with the stamp `1 other`. No command does this yet.
pub(crate) fn insert_session(
    core: &Core,
    id: &str,
    task_id: Option<&str>,
    kind: &str,
    completed: bool,
) {
    core.write(|tx| {
        tx.execute(
            "INSERT INTO sessions (id, kind, started_at, ended_at, active_seconds, completed,
                                   task_id, modified_at, modified_by, deleted)
             VALUES (?1, ?2, 0, 1500000, 1500, ?3, ?4, 1, 'other', 0)",
            rusqlite::params![id, kind, completed, task_id],
        )?;
        days::forget(tx)?;
        resolve(tx)
    })
    .unwrap();
}

/// What each task and session points to for the views.
pub(crate) fn visible(core: &Core) -> Vec<String> {
    core.read(|c| {
        Ok(strings(
            c,
            "SELECT id || ' ' || coalesce(visible_topic_id, '-') FROM tasks
             UNION ALL SELECT id || ' ' || coalesce(visible_task_id, '-') FROM sessions
             ORDER BY 1",
        ))
    })
    .unwrap()
}

/// Checks that the derived columns are what a full `resolve` gives.
pub(crate) fn assert_resolved(core: &Core) {
    let before = visible(core);
    core.write(|tx| resolve(tx)).unwrap();
    assert_eq!(before, visible(core));
}
