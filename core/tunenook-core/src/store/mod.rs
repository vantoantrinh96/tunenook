//! The SQLite store: opening it, its schema and its seeds.
//!
//! IDs are uppercase UUID strings and dates are milliseconds since 1970. A row is a record as a
//! snapshot holds it, with the stamp of its last change (`modified_at`, `modified_by`, `deleted`).

pub(crate) mod meta;
mod schema;

use std::fs;
use std::path::Path;

use rusqlite::{Connection, OpenFlags, TransactionBehavior, params};

use crate::error::CoreError;

/// 0001-01-01T00:00:00Z, Swift's `Date.distantPast`: the stamp of a value nobody has chosen, which
/// any real change beats.
pub(crate) const DISTANT_PAST_MS: i64 = -62_135_596_800_000;

/// The menu bar icon everyone has from the start.
const FREE_ICON: &str = "note";

/// The synced settings and their defaults, as JSON primitives.
const SETTINGS: [(&str, &str); 14] = [
    ("timer.focusMinutes", "25"),
    ("timer.shortBreakMinutes", "5"),
    ("timer.longBreakMinutes", "15"),
    ("timer.longBreakInterval", "4"),
    ("timer.autoStartBreaks", "true"),
    ("timer.autoStartFocus", "false"),
    ("away.pauseOnLock", "true"),
    ("away.idleMinutes", "0"),
    ("music.breakAction", "\"lowerVolume\""),
    ("music.breakStationID", "null"),
    ("radio.selectedStationID", "null"),
    ("celebrations.level", "\"milestones\""),
    ("goals.dayStartHour", "0"),
    ("rewards.menuBarIcon", "\"note\""),
];

/// Opens the store at `path`, making the file and its folder if needed, and brings its schema and
/// seeds up to date. `device_id` names a new store; an existing one keeps its own.
pub(crate) fn open(path: &Path, device_id: &str) -> Result<Connection, CoreError> {
    // SQLite would take an empty path for a temporary database and lose everything on close.
    if path.as_os_str().is_empty() {
        return Err(CoreError::Invalid {
            reason: "the store's path is empty".to_owned(),
        });
    }
    if let Some(folder) = path.parent() {
        fs::create_dir_all(folder).map_err(|_| CoreError::Database)?;
    }
    // Not the default flags: those also read a path as a URI.
    let mut connection = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_CREATE
            | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    // Before anything is written, so the file of a newer version stays as it is.
    schema::refuse_newer(&connection, &schema::MIGRATIONS)?;
    connection.pragma_update(None, "journal_mode", "WAL")?;
    connection.pragma_update(None, "synchronous", "NORMAL")?;
    // References are soft, as in a snapshot. The bundled SQLite enforces them by default.
    connection.pragma_update(None, "foreign_keys", false)?;
    schema::migrate(&mut connection, &schema::MIGRATIONS)?;
    seed(&mut connection, device_id)?;
    Ok(connection)
}

/// Adds what every store has and this one lacks. Leaves `meta.revision` alone.
fn seed(connection: &mut Connection, device_id: &str) -> Result<(), CoreError> {
    let tx = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let device_id = match meta::get(&tx, meta::DEVICE_ID)? {
        Some(stored) => stored,
        None => {
            meta::set(&tx, meta::DEVICE_ID, device_id)?;
            device_id.to_owned()
        }
    };
    if meta::get(&tx, meta::REVISION)?.is_none() {
        meta::set(&tx, meta::REVISION, "0")?;
    }
    {
        let mut insert = tx.prepare(
            "INSERT INTO settings (key, value, modified_at, modified_by, deleted)
             VALUES (?1, ?2, ?3, ?4, 0) ON CONFLICT (key) DO NOTHING",
        )?;
        for (key, value) in SETTINGS {
            insert.execute(params![key, value, DISTANT_PAST_MS, device_id])?;
        }
    }
    tx.execute(
        "INSERT INTO unlocked_icons (id) VALUES (?1) ON CONFLICT (id) DO NOTHING",
        [FREE_ICON],
    )?;
    tx.commit()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;
    use std::sync::{Arc, Mutex, Weak};

    use rusqlite::Connection;
    use tempfile::TempDir;

    use super::*;
    use crate::core::{Area, ChangeListener, Core, OpenConfig};
    use crate::error::CoreError;

    const DEVICE: &str = "6B0C2B54-3B0E-4C53-9C0A-2E6C5B8A0F11";

    /// A store in a temporary folder, in a subfolder that does not exist yet.
    struct Place {
        _dir: TempDir,
        path: PathBuf,
    }

    impl Place {
        fn new() -> Self {
            let dir = tempfile::tempdir().unwrap();
            let path = dir
                .path()
                .join("Application Support/TuneNook/tunenook.sqlite");
            Self { _dir: dir, path }
        }

        fn config(&self) -> OpenConfig {
            OpenConfig {
                db_path: self.path.to_str().unwrap().to_owned(),
                device_id: DEVICE.to_owned(),
                time_zone: "Asia/Ho_Chi_Minh".to_owned(),
                utc_offset_seconds: 7 * 3600,
                first_weekday: 2,
                now_ms: 1_800_000_000_000,
            }
        }

        fn open(&self) -> Result<Core, CoreError> {
            Core::open(self.config())
        }

        /// A plain connection to the file, past the core.
        fn raw(&self) -> Connection {
            Connection::open(&self.path).unwrap()
        }
    }

    fn user_version(connection: &Connection) -> i64 {
        connection
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .unwrap()
    }

    fn strings(connection: &Connection, sql: &str) -> Vec<String> {
        let mut statement = connection.prepare(sql).unwrap();
        let rows = statement.query_map([], |row| row.get(0)).unwrap();
        rows.map(Result::unwrap).collect()
    }

    fn insert_icon(connection: &Connection, id: &str) -> Result<(), CoreError> {
        connection.execute("INSERT INTO unlocked_icons (id) VALUES (?1)", [id])?;
        Ok(())
    }

    fn icons(core: &Core) -> Vec<String> {
        core.read(|c| Ok(strings(c, "SELECT id FROM unlocked_icons ORDER BY id")))
            .unwrap()
    }

    #[derive(Default)]
    struct Heard(Mutex<Vec<Vec<Area>>>);

    impl Heard {
        fn take(&self) -> Vec<Vec<Area>> {
            std::mem::take(&mut self.0.lock().unwrap())
        }
    }

    struct Recorder(Arc<Heard>);

    impl ChangeListener for Recorder {
        fn changed(&self, areas: Vec<Area>) {
            self.0.0.lock().unwrap().push(areas);
        }
    }

    fn listen(core: &Core) -> Arc<Heard> {
        let heard = Arc::new(Heard::default());
        core.set_listener(Some(Box::new(Recorder(heard.clone()))));
        heard
    }

    #[test]
    fn open_creates_schema_version_1() {
        let place = Place::new();
        let core = place.open().unwrap();
        core.read(|c| {
            assert_eq!(user_version(c), 1);
            assert_eq!(
                strings(
                    c,
                    "SELECT name FROM sqlite_schema WHERE type = 'table' ORDER BY name"
                ),
                [
                    "goals",
                    "meta",
                    "sessions",
                    "settings",
                    "tasks",
                    "topics",
                    "unlocked_icons"
                ]
            );
            assert_eq!(
                strings(
                    c,
                    "SELECT tbl_name || '.' || ii.name FROM sqlite_schema s, pragma_index_info(s.name) ii
                     WHERE s.type = 'index' AND s.sql IS NOT NULL ORDER BY 1"
                ),
                [
                    "sessions.ended_at",
                    "sessions.visible_task_id",
                    "tasks.visible_topic_id"
                ]
            );
            assert_eq!(strings(c, "PRAGMA journal_mode"), ["wal"]);
            let pragma = |sql: &str| c.query_row(sql, [], |row| row.get::<_, i64>(0)).unwrap();
            assert_eq!(pragma("PRAGMA foreign_keys"), 0);
            assert_eq!(pragma("PRAGMA synchronous"), 1, "NORMAL");
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn tables_have_the_planned_columns() {
        let place = Place::new();
        let core = place.open().unwrap();
        let columns = |table: &str| {
            core.read(|c| {
                Ok(strings(
                    c,
                    &format!("SELECT name || ' ' || type FROM pragma_table_info('{table}')"),
                )
                .join(", "))
            })
            .unwrap()
        };
        const STAMP: &str = "modified_at INTEGER, modified_by TEXT, deleted INTEGER";
        assert_eq!(
            columns("topics"),
            format!(
                "id TEXT, name TEXT, color_hex TEXT, created_at INTEGER, merged_into TEXT, {STAMP}"
            )
        );
        assert_eq!(
            columns("tasks"),
            format!(
                "id TEXT, title TEXT, estimated_sessions INTEGER, is_done INTEGER, \
                 created_at INTEGER, completed_at INTEGER, deadline INTEGER, topic_id TEXT, \
                 visible_topic_id TEXT, {STAMP}"
            )
        );
        assert_eq!(
            columns("sessions"),
            format!(
                "id TEXT, kind TEXT, started_at INTEGER, ended_at INTEGER, active_seconds REAL, \
                 completed INTEGER, task_id TEXT, visible_task_id TEXT, {STAMP}"
            )
        );
        assert_eq!(
            columns("goals"),
            format!("day INTEGER, kind TEXT, target INTEGER, {STAMP}")
        );
        assert_eq!(
            columns("settings"),
            format!("key TEXT, value TEXT, {STAMP}")
        );
        assert_eq!(columns("unlocked_icons"), "id TEXT");
        assert_eq!(columns("meta"), "key TEXT, value TEXT");
    }

    #[test]
    fn open_twice_keeps_data() {
        let place = Place::new();
        {
            let core = place.open().unwrap();
            core.write(|tx| {
                insert_icon(tx, "vinyl")?;
                tx.execute(
                    "UPDATE settings SET value = '50', modified_at = 7 WHERE key = 'timer.focusMinutes'",
                    [],
                )?;
                meta::set(tx, meta::REVISION, "3")
            })
            .unwrap();
        }
        let mut config = place.config();
        config.device_id = "another device".to_owned();
        let core = Core::open(config).unwrap();
        assert_eq!(icons(&core), ["note", "vinyl"]);
        core.read(|c| {
            assert_eq!(
                strings(
                    c,
                    "SELECT value || ' ' || modified_at FROM settings WHERE key = 'timer.focusMinutes'"
                ),
                ["50 7"]
            );
            assert_eq!(meta::get(c, meta::REVISION)?.as_deref(), Some("3"));
            // The store keeps the identity it was made with.
            assert_eq!(meta::get(c, meta::DEVICE_ID)?.as_deref(), Some(DEVICE));
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn open_refuses_a_newer_schema() {
        let place = Place::new();
        drop(place.open().unwrap());
        place
            .raw()
            .execute_batch("PRAGMA user_version = 99; DELETE FROM unlocked_icons;")
            .unwrap();
        assert_eq!(place.open().err(), Some(CoreError::SchemaTooNew));
        // And leaves it alone.
        assert_eq!(user_version(&place.raw()), 99);
        assert!(strings(&place.raw(), "SELECT id FROM unlocked_icons").is_empty());
    }

    #[test]
    fn open_refuses_an_empty_path_and_a_file_that_is_not_a_store() {
        let place = Place::new();
        let mut config = place.config();
        config.db_path = String::new();
        assert!(matches!(
            Core::open(config).err(),
            Some(CoreError::Invalid { .. })
        ));

        std::fs::create_dir_all(place.path.parent().unwrap()).unwrap();
        let text = "not a database, just some text. ".repeat(100);
        std::fs::write(&place.path, &text).unwrap();
        assert_eq!(place.open().err(), Some(CoreError::Database));
        assert_eq!(std::fs::read_to_string(&place.path).unwrap(), text);
    }

    #[test]
    fn open_seeds_the_14_settings_and_the_free_icon() {
        let place = Place::new();
        let core = place.open().unwrap();
        let settings = core
            .read(|c| {
                Ok(strings(
                    c,
                    "SELECT concat_ws(' ', key, value, modified_at, modified_by, deleted)
                     FROM settings ORDER BY key",
                ))
            })
            .unwrap();
        // `SyncedSetting.all` in TuneNook/Sync/SyncSnapshot.swift, by key.
        let expected = [
            "away.idleMinutes 0",
            "away.pauseOnLock true",
            "celebrations.level \"milestones\"",
            "goals.dayStartHour 0",
            "music.breakAction \"lowerVolume\"",
            "music.breakStationID null",
            "radio.selectedStationID null",
            "rewards.menuBarIcon \"note\"",
            "timer.autoStartBreaks true",
            "timer.autoStartFocus false",
            "timer.focusMinutes 25",
            "timer.longBreakInterval 4",
            "timer.longBreakMinutes 15",
            "timer.shortBreakMinutes 5",
        ]
        .map(|setting| format!("{setting} -62135596800000 {DEVICE} 0"));
        assert_eq!(settings, expected);
        assert_eq!(icons(&core), ["note"]);
        core.read(|c| {
            assert_eq!(meta::get(c, meta::REVISION)?.as_deref(), Some("0"));
            assert_eq!(meta::get(c, meta::DEVICE_ID)?.as_deref(), Some(DEVICE));
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn open_adds_only_the_missing_seeds() {
        let place = Place::new();
        drop(place.open().unwrap());
        place
            .raw()
            .execute_batch(
                "DELETE FROM settings WHERE key = 'goals.dayStartHour';
                 UPDATE settings SET deleted = 1 WHERE key = 'celebrations.level';",
            )
            .unwrap();
        let core = place.open().unwrap();
        core.read(|c| {
            assert_eq!(
                strings(
                    c,
                    "SELECT key || deleted FROM settings
                     WHERE key IN ('goals.dayStartHour', 'celebrations.level') ORDER BY key"
                ),
                ["celebrations.level1", "goals.dayStartHour0"]
            );
            assert_eq!(strings(c, "SELECT '' || count(*) FROM settings"), ["14"]);
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn unknown_time_zone_uses_the_fixed_offset() {
        const DAY_MS: i64 = 86_400_000;
        const HOUR_MS: i64 = 3_600_000;
        // 2024-10-04T00:00:00Z.
        const MIDNIGHT_MS: i64 = 20_000 * DAY_MS;
        let place = Place::new();
        let mut config = place.config();
        config.time_zone = "Mars/Olympus_Mons".to_owned();
        config.utc_offset_seconds = -3 * 3600;
        let core = Core::open(config).unwrap();
        // Midnight at UTC-3 is 03:00 UTC.
        assert_eq!(
            core.locale().start_of_day(MIDNIGHT_MS),
            MIDNIGHT_MS - DAY_MS + 3 * HOUR_MS
        );
        assert_eq!(core.locale().first_weekday(), 2);

        core.set_locale("Asia/Ho_Chi_Minh", 0, 9);
        assert_eq!(
            core.locale().start_of_day(MIDNIGHT_MS),
            MIDNIGHT_MS - 7 * HOUR_MS,
            "a known name wins over the offset"
        );
        assert_eq!(core.locale().first_weekday(), 1);
    }

    #[test]
    fn listener_hears_committed_areas_only() {
        let place = Place::new();
        let core = place.open().unwrap();
        let heard = listen(&core);

        core.write(|tx| {
            insert_icon(tx, "vinyl")?;
            tx.changed(Area::Rewards);
            tx.changed(Area::Topics);
            tx.changed(Area::Rewards);
            Ok(())
        })
        .unwrap();
        assert_eq!(heard.take(), [[Area::Topics, Area::Rewards]]);

        let refused: Result<(), _> = core.write(|tx| {
            insert_icon(tx, "cassette")?;
            tx.changed(Area::Rewards);
            Err(CoreError::NotFound)
        });
        assert_eq!(refused, Err(CoreError::NotFound));
        assert_eq!(icons(&core), ["note", "vinyl"], "rolled back");

        core.write(|_| Ok(())).unwrap();
        assert!(heard.take().is_empty());

        core.set_listener(None);
        core.write(|tx| {
            tx.changed(Area::Tasks);
            Ok(())
        })
        .unwrap();
        assert!(heard.take().is_empty());
    }

    #[test]
    fn listener_may_call_back_into_the_core() {
        struct Nosy {
            core: Weak<Core>,
            seen: Arc<Mutex<Vec<String>>>,
        }
        impl ChangeListener for Nosy {
            fn changed(&self, _: Vec<Area>) {
                let core = self.core.upgrade().unwrap();
                core.set_listener(None);
                core.write(|tx| {
                    tx.changed(Area::Rewards);
                    insert_icon(tx, "cassette")
                })
                .unwrap();
                core.set_locale("UTC", 0, 1);
                self.seen.lock().unwrap().extend(icons(&core));
            }
        }
        let place = Place::new();
        let core = Arc::new(place.open().unwrap());
        let seen = Arc::new(Mutex::new(Vec::new()));
        core.set_listener(Some(Box::new(Nosy {
            core: Arc::downgrade(&core),
            seen: seen.clone(),
        })));
        core.write(|tx| {
            tx.changed(Area::Rewards);
            insert_icon(tx, "vinyl")
        })
        .unwrap();
        assert_eq!(*seen.lock().unwrap(), ["cassette", "note", "vinyl"]);
    }

    #[test]
    fn a_panic_in_a_transaction_rolls_back_and_leaves_the_core_usable() {
        let place = Place::new();
        let core = place.open().unwrap();
        let heard = listen(&core);
        let panicked = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            core.write(|tx| -> Result<(), CoreError> {
                insert_icon(tx, "vinyl")?;
                tx.changed(Area::Rewards);
                panic!("on purpose")
            })
        }));
        assert!(panicked.is_err());
        assert_eq!(icons(&core), ["note"]);
        assert!(heard.take().is_empty());
        core.write(|tx| insert_icon(tx, "cassette")).unwrap();
        assert_eq!(icons(&core), ["cassette", "note"]);
    }

    #[test]
    fn a_locked_file_is_busy() {
        let place = Place::new();
        let core = place.open().unwrap();
        core.read(|c| Ok(c.busy_timeout(std::time::Duration::ZERO)?))
            .unwrap();
        let other = place.raw();
        other.execute_batch("BEGIN IMMEDIATE").unwrap();
        assert_eq!(core.write(|_| Ok(())), Err(CoreError::Busy));
        other.execute_batch("ROLLBACK").unwrap();
        assert_eq!(core.write(|_| Ok(())), Ok(()));
    }

    #[test]
    fn a_failed_migration_rolls_back() {
        let place = Place::new();
        drop(place.open().unwrap());
        let with_bad_step = [
            schema::MIGRATIONS[0],
            "CREATE TABLE extra (id TEXT); INSERT INTO missing VALUES (1);",
        ];
        assert_eq!(
            schema::migrate(&mut place.raw(), &with_bad_step),
            Err(CoreError::Database)
        );

        let raw = place.raw();
        assert_eq!(user_version(&raw), 1);
        assert!(strings(&raw, "SELECT name FROM sqlite_schema WHERE name = 'extra'").is_empty());
        assert_eq!(icons(&place.open().unwrap()), ["note"]);
    }

    #[test]
    fn migrations_run_once_and_in_order() {
        let mut connection = Connection::open_in_memory().unwrap();
        let first = "CREATE TABLE a (n INTEGER); INSERT INTO a VALUES (1);";
        schema::migrate(&mut connection, &[first]).unwrap();
        schema::migrate(
            &mut connection,
            &[first, "UPDATE a SET n = n + 1;", "UPDATE a SET n = n * 10;"],
        )
        .unwrap();
        assert_eq!(strings(&connection, "SELECT '' || n FROM a"), ["20"]);
        assert_eq!(user_version(&connection), 3);
    }

    #[test]
    fn core_can_be_shared_between_threads() {
        fn shared<T: Send + Sync>() {}
        shared::<Core>();
        let place = Place::new();
        let core = place.open().unwrap();
        std::thread::scope(|scope| {
            for thread in 0..4 {
                let core = &core;
                scope.spawn(move || {
                    for n in 0..10 {
                        core.write(|tx| insert_icon(tx, &format!("{thread}-{n}")))
                            .unwrap();
                    }
                });
            }
        });
        assert_eq!(icons(&core).len(), 41);
    }
}
