//! The SQLite store: opening it, its schema and its seeds.
//!
//! IDs are uppercase UUID strings and dates are milliseconds since 1970. A row is a record as a
//! snapshot holds it, with the stamp of its last change (`modified_at`, `modified_by`, `deleted`).

pub(crate) mod checkpoint;
pub(crate) mod goals;
pub(crate) mod icons;
pub(crate) mod meta;
mod resolve;
mod schema;
pub(crate) mod sessions;
pub(crate) mod settings;
pub(crate) mod tasks;
#[cfg(test)]
pub(crate) mod testing;
pub(crate) mod timer;
pub(crate) mod topics;

use std::fs;
use std::path::Path;
use std::thread;
use std::time::Duration;

use rusqlite::{Connection, OpenFlags, TransactionBehavior, params};
use uuid::Uuid;

use crate::error::CoreError;

use checkpoint::LogLength;
pub(crate) use resolve::resolve;

/// Swift's `Date.distantPast`: the stamp of a value nobody has chosen, which any real change beats.
/// It is 1 January of the year 1 in the Julian calendar, which Foundation's formatter uses for dates
/// that old, and two days before the 1 January that counting back in the Gregorian one gives.
pub(crate) const DISTANT_PAST_MS: i64 = -62_135_769_600_000;

/// How long a command waits for another connection's lock before it fails as `Busy`. It holds the core's
/// connection meanwhile, and the host's main thread may want that for a tick of the timer. So it is short
/// for every command, and who can wait longer runs the command again.
const BUSY_TIMEOUT: Duration = Duration::from_millis(250);

/// The same while the store is opened, when nobody else waits for the connection.
const OPEN_TIMEOUT: Duration = Duration::from_secs(5);

/// The tries at switching to WAL and the pause between them: half a second in all.
const WAL_TRIES: usize = 50;
const WAL_PAUSE: Duration = Duration::from_millis(10);

/// How many prepared statements are kept, where rusqlite keeps 16. The store has fewer than 50, and a
/// session list adds one for each combination of filters.
const STATEMENTS: usize = 128;

/// The menu bar icon everyone has from the start.
pub(crate) const FREE_ICON: &str = "note";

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

pub(crate) struct Opened {
    pub(crate) connection: Connection,
    pub(crate) device_id: String,
    pub(crate) log: LogLength,
}

/// Opens the store at `path`, making the file and its folder if needed, and brings its schema and
/// seeds up to date. Also returns the store's device ID: a new store takes `device_id`, an existing
/// one keeps its own.
pub(crate) fn open(path: &Path, device_id: &str) -> Result<Opened, CoreError> {
    // SQLite would take an empty path for a temporary database and lose everything on close.
    if path.as_os_str().is_empty() {
        return Err(CoreError::Invalid {
            reason: "the store's path is empty".to_owned(),
        });
    }
    if device_id.is_empty() {
        return Err(CoreError::Invalid {
            reason: "the device ID is empty".to_owned(),
        });
    }
    if let Some(folder) = path.parent() {
        fs::create_dir_all(folder).map_err(|error| {
            CoreError::database(format!("the store's folder: {}", error.kind()))
        })?;
    }
    // Not the default flags: those also read a path as a URI.
    let mut connection = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_CREATE
            | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .map_err(|error| match error.sqlite_error() {
        // Without rusqlite's message, which has the path in it.
        Some(failure) => rusqlite::Error::SqliteFailure(*failure, None).into(),
        None => CoreError::database("the store's path is not usable"),
    })?;
    connection.busy_timeout(OPEN_TIMEOUT)?;
    connection.set_prepared_statement_cache_capacity(STATEMENTS);
    // Before anything is written, so a file that is not for this version stays as it is.
    let tx = connection.transaction()?;
    schema::check(&tx, &schema::MIGRATIONS)?;
    tx.commit()?;
    use_wal(&connection)?;
    sync_safely(&connection)?;
    let log = LogLength::default();
    log.follow(&mut connection)?;
    // References are soft, as in a snapshot. The bundled SQLite enforces them by default.
    connection.pragma_update(None, "foreign_keys", false)?;
    schema::migrate(&mut connection, &schema::MIGRATIONS)?;
    let device_id = seed(&mut connection, device_id)?;
    connection.busy_timeout(BUSY_TIMEOUT)?;
    Ok(Opened {
        connection,
        device_id,
        log,
    })
}

/// Switches the file to WAL, which it then stays in. While another connection is switching it too,
/// SQLite can answer "busy" at once instead of waiting, so the waiting is done here.
fn use_wal(connection: &Connection) -> Result<(), CoreError> {
    connection.busy_timeout(Duration::ZERO)?;
    let mut tries = 1;
    let mode = loop {
        let answer = connection
            .pragma_update_and_check(None, "journal_mode", "WAL", |row| row.get::<_, String>(0));
        match answer.map_err(CoreError::from) {
            Err(CoreError::Busy) if tries < WAL_TRIES => {
                tries += 1;
                thread::sleep(WAL_PAUSE);
            }
            answer => break answer?,
        }
    };
    connection.busy_timeout(OPEN_TIMEOUT)?;
    // SQLite reports a mode it cannot switch to by answering with the one it stays in.
    if mode != "wal" {
        return Err(CoreError::database(format!(
            "the journal mode is {mode}, not wal"
        )));
    }
    Ok(())
}

/// How hard each connection makes sure of the disk.
fn sync_safely(connection: &Connection) -> Result<(), CoreError> {
    connection.pragma_update(None, "synchronous", "NORMAL")?;
    // On macOS a plain fsync leaves data in the drive's cache, and a power cut during a checkpoint
    // could then corrupt the store. Apple's SQLite turns this on by itself; the bundled one doesn't.
    connection.pragma_update(None, "checkpoint_fullfsync", true)?;
    Ok(())
}

/// Adds what every store has and this one lacks. Leaves `meta.revision` alone.
fn seed(connection: &mut Connection, device_id: &str) -> Result<String, CoreError> {
    let tx = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
    // A newer version may have migrated the store since it was opened.
    schema::check(&tx, &schema::MIGRATIONS)?;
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
    Ok(device_id)
}

/// A new random ID, as the store writes it.
pub(crate) fn new_id() -> String {
    Uuid::new_v4()
        .hyphenated()
        .encode_upper(&mut Uuid::encode_buffer())
        .to_owned()
}

/// `id` as the store writes it. Only the hyphenated form counts, as in Swift; its case does not.
pub(crate) fn parse_id(id: &str) -> Result<String, CoreError> {
    // The parser takes other forms too; they all have another length.
    if id.len() != uuid::fmt::Hyphenated::LENGTH || Uuid::try_parse(id).is_err() {
        return Err(CoreError::Invalid {
            reason: "the ID is not a UUID".to_owned(),
        });
    }
    Ok(id.to_ascii_uppercase())
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex, Weak};

    use rusqlite::Connection;

    use super::testing::{DEVICE, Place, listen, strings};
    use super::*;
    use crate::core::{Area, ChangeListener, Core, OpenConfig};
    use crate::error::CoreError;

    fn user_version(connection: &Connection) -> i64 {
        connection
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .unwrap()
    }

    fn application_id(connection: &Connection) -> i64 {
        connection
            .query_row("PRAGMA application_id", [], |row| row.get(0))
            .unwrap()
    }

    fn insert_icon(connection: &Connection, id: &str) -> Result<(), CoreError> {
        connection.execute("INSERT INTO unlocked_icons (id) VALUES (?1)", [id])?;
        Ok(())
    }

    fn icons(core: &Core) -> Vec<String> {
        core.read(|c| Ok(strings(c, "SELECT id FROM unlocked_icons ORDER BY id")))
            .unwrap()
    }

    #[test]
    fn open_creates_schema_version_1() {
        let place = Place::new();
        let core = place.open().unwrap();
        core.read(|c| {
            assert_eq!(user_version(c), 1);
            assert_eq!(application_id(c), schema::APPLICATION_ID);
            assert_eq!(
                strings(
                    c,
                    "SELECT name FROM sqlite_schema WHERE type = 'table' ORDER BY name"
                ),
                [
                    "focus_days",
                    "goals",
                    "meta",
                    "published_goals",
                    "published_settings",
                    "published_tasks",
                    "published_topics",
                    "sessions",
                    "settings",
                    "streak_days",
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
                    "sessions.completed",
                    "sessions.completed",
                    "sessions.ended_at",
                    "sessions.id",
                    "sessions.kind",
                    "sessions.kind",
                    "sessions.started_at",
                    "sessions.visible_task_id",
                    "tasks.visible_topic_id"
                ]
            );
            assert_eq!(strings(c, "PRAGMA journal_mode"), ["wal"]);
            let pragma = |sql: &str| c.query_row(sql, [], |row| row.get::<_, i64>(0)).unwrap();
            assert_eq!(pragma("PRAGMA foreign_keys"), 0);
            assert_eq!(pragma("PRAGMA synchronous"), 1, "NORMAL");
            assert_eq!(pragma("PRAGMA checkpoint_fullfsync"), 1);
            assert_eq!(pragma("PRAGMA busy_timeout"), 250);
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
        assert_eq!(
            columns("focus_days"),
            "day INTEGER, seconds REAL, sessions INTEGER"
        );
        assert_eq!(
            columns("streak_days"),
            "day INTEGER, frozen INTEGER, current INTEGER, longest INTEGER, freezes INTEGER, \
             met_days INTEGER"
        );
        assert_eq!(columns("unlocked_icons"), "id TEXT");
        // The triggers and the sync pass copy rows from the one to the other.
        for table in ["topics", "tasks", "goals", "settings"] {
            assert_eq!(columns(&format!("published_{table}")), columns(table));
        }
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
        assert_eq!(core.device_id(), DEVICE);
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
    fn open_refuses_an_empty_path_and_an_empty_device_id() {
        let place = Place::new();
        let no_path = OpenConfig {
            db_path: String::new(),
            ..place.config()
        };
        let no_device = OpenConfig {
            device_id: String::new(),
            ..place.config()
        };
        for config in [no_path, no_device] {
            assert!(matches!(
                Core::open(config).err(),
                Some(CoreError::Invalid { .. })
            ));
        }
        assert!(!place.path.exists());
    }

    /// The reason `place` cannot be opened, checked to hold no part of its path.
    fn reason_not_opened(place: &Place) -> String {
        match place.open().err() {
            Some(CoreError::Database { reason }) => {
                assert!(!reason.contains("tunenook.sqlite"), "{reason}");
                reason
            }
            other => panic!("expected a database error, got {other:?}"),
        }
    }

    #[test]
    fn database_errors_say_what_went_wrong() {
        let text = Place::new();
        std::fs::create_dir_all(text.path.parent().unwrap()).unwrap();
        let content = "not a database, just some text. ".repeat(100);
        std::fs::write(&text.path, &content).unwrap();
        assert_eq!(
            reason_not_opened(&text),
            "NotADatabase (26): file is not a database"
        );
        assert_eq!(std::fs::read_to_string(&text.path).unwrap(), content);

        let read_only = Place::new();
        drop(read_only.open().unwrap());
        let mut permissions = std::fs::metadata(&read_only.path).unwrap().permissions();
        permissions.set_readonly(true);
        std::fs::set_permissions(&read_only.path, permissions).unwrap();
        assert_eq!(
            reason_not_opened(&read_only),
            "ReadOnly (8): attempt to write a readonly database"
        );

        // The path is a folder: here rusqlite's own message has the path in it.
        let folder = Place::new();
        std::fs::create_dir_all(&folder.path).unwrap();
        let reason = reason_not_opened(&folder);
        assert!(reason.starts_with("CannotOpen (14)"), "{reason}");
    }

    #[test]
    fn open_leaves_a_file_of_another_app_alone() {
        let place = Place::new();
        std::fs::create_dir_all(place.path.parent().unwrap()).unwrap();
        place
            .raw()
            .execute_batch("CREATE TABLE theirs (n INTEGER); INSERT INTO theirs VALUES (1);")
            .unwrap();
        let before = std::fs::read(&place.path).unwrap();
        assert_eq!(
            reason_not_opened(&place),
            "the file is a database of another app"
        );
        assert!(std::fs::read(&place.path).unwrap() == before);
        assert_eq!(strings(&place.raw(), "PRAGMA journal_mode"), ["delete"]);
    }

    #[test]
    fn open_refuses_a_file_with_another_application_id() {
        // With tables and a version like ours, with nothing in it yet, and with a version but no
        // application ID at all.
        for theirs in [
            "PRAGMA application_id = 1; PRAGMA user_version = 1; CREATE TABLE theirs (n INTEGER);",
            "PRAGMA application_id = -7;",
            "PRAGMA user_version = 1; CREATE TABLE theirs (n INTEGER);",
        ] {
            let place = Place::new();
            std::fs::create_dir_all(place.path.parent().unwrap()).unwrap();
            place.raw().execute_batch(theirs).unwrap();
            let before = std::fs::read(&place.path).unwrap();
            assert_eq!(
                reason_not_opened(&place),
                "the file is a database of another app",
                "{theirs}"
            );
            assert!(std::fs::read(&place.path).unwrap() == before, "{theirs}");
        }
    }

    #[test]
    fn ids_are_hyphenated_uuids_in_any_case() {
        assert_eq!(parse_id(&DEVICE.to_lowercase()).as_deref(), Ok(DEVICE));
        assert_eq!(parse_id(DEVICE).as_deref(), Ok(DEVICE));
        let id = new_id();
        assert_eq!(parse_id(&id), Ok(id.clone()));
        assert_ne!(id, new_id());
        for bad in [
            "",
            "x",
            "6B0C2B543B0E4C539C0A2E6C5B8A0F11",
            "{6B0C2B54-3B0E-4C53-9C0A-2E6C5B8A0F11}",
            "6B0C2B54-3B0E-4C53-9C0A-2E6C5B8A0F1G",
        ] {
            assert!(
                matches!(parse_id(bad), Err(CoreError::Invalid { .. })),
                "{bad}"
            );
        }
    }

    #[test]
    fn a_store_migrated_by_a_newer_app_after_the_first_check_is_refused() {
        let place = Place::new();
        drop(place.open().unwrap());
        let mut raw = place.raw();
        raw.execute_batch("PRAGMA user_version = 2; DELETE FROM unlocked_icons;")
            .unwrap();
        assert_eq!(
            schema::migrate(&mut raw, &schema::MIGRATIONS),
            Err(CoreError::SchemaTooNew)
        );
        assert_eq!(seed(&mut raw, DEVICE), Err(CoreError::SchemaTooNew));
        assert!(strings(&raw, "SELECT id FROM unlocked_icons").is_empty());
    }

    #[test]
    fn threads_can_open_one_new_file_at_once() {
        for round in 0..20 {
            let place = Place::new();
            let start = std::sync::Barrier::new(4);
            std::thread::scope(|scope| {
                let threads: Vec<_> = (0..4)
                    .map(|_| {
                        scope.spawn(|| {
                            start.wait();
                            place.open().map(drop)
                        })
                    })
                    .collect();
                for thread in threads {
                    assert_eq!(thread.join().unwrap(), Ok(()), "round {round}");
                }
            });
            assert_eq!(icons(&place.open().unwrap()), ["note"]);
        }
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
        .map(|setting| format!("{setting} -62135769600000 {DEVICE} 0"));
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
    fn a_write_bumps_the_revision_once_if_it_changed_something_synced() {
        let place = Place::new();
        let core = place.open().unwrap();
        let report = |areas: &[Area]| {
            core.write(|tx| {
                for area in areas {
                    tx.changed(*area);
                }
                Ok(())
            })
            .unwrap();
            core.revision().unwrap()
        };
        assert_eq!(report(&[]), 0);
        assert_eq!(report(&[Area::Timer]), 0);
        assert_eq!(report(&[Area::Topics, Area::Tasks, Area::Timer]), 1);
        let synced = [
            Area::Topics,
            Area::Tasks,
            Area::Sessions,
            Area::Goals,
            Area::Settings,
            Area::Rewards,
        ];
        for (area, expected) in synced.into_iter().zip(2..) {
            assert_eq!(report(&[area]), expected, "{area:?}");
        }

        let refused: Result<(), _> = core.write(|tx| {
            tx.changed(Area::Topics);
            Err(CoreError::NotFound)
        });
        assert!(refused.is_err());
        assert_eq!(core.revision(), Ok(7));
        drop(core);
        assert_eq!(
            place.open().unwrap().revision(),
            Ok(7),
            "opening is no change"
        );
    }

    #[test]
    fn a_listener_that_panics_does_not_fail_the_write() {
        struct Bad;
        impl ChangeListener for Bad {
            fn changed(&self, _: Vec<Area>) {
                panic!("on purpose")
            }
        }
        let place = Place::new();
        let core = place.open().unwrap();
        core.set_listener(Some(Box::new(Bad)));
        let written = core.write(|tx| {
            tx.changed(Area::Rewards);
            insert_icon(tx, "vinyl")?;
            Ok(5)
        });
        assert_eq!(written, Ok(5));
        assert_eq!(icons(&core), ["note", "vinyl"]);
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
        assert!(matches!(
            schema::migrate(&mut place.raw(), &with_bad_step),
            Err(CoreError::Database { .. })
        ));

        let raw = place.raw();
        assert_eq!(user_version(&raw), 1);
        assert!(strings(&raw, "SELECT name FROM sqlite_schema WHERE name = 'extra'").is_empty());
        assert_eq!(icons(&place.open().unwrap()), ["note"]);
    }

    #[test]
    fn migrations_run_once_and_in_order() {
        let mut connection = Connection::open_in_memory().unwrap();
        let first = &format!(
            "PRAGMA application_id = {}; CREATE TABLE a (n INTEGER); INSERT INTO a VALUES (1);",
            schema::APPLICATION_ID
        );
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
