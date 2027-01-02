//! The settings every Mac shares, one typed value per key.

use rusqlite::types::ValueRef;
use rusqlite::{Connection, OptionalExtension, Row, params};

use super::{FREE_ICON, goals, icons};
use crate::core::{Area, Core, Goal, Write};
use crate::error::CoreError;
use crate::music::BreakAction;
use crate::rewards::CelebrationLevel;
use crate::timer::TimerSettings;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum SettingKey {
    FocusMinutes,
    ShortBreakMinutes,
    LongBreakMinutes,
    LongBreakInterval,
    AutoStartBreaks,
    AutoStartFocus,
    PauseOnLock,
    IdleMinutes,
    BreakAction,
    BreakStationId,
    SelectedStationId,
    CelebrationLevel,
    DayStartHour,
    MenuBarIcon,
}

impl SettingKey {
    pub(crate) const ALL: [SettingKey; 14] = [
        SettingKey::FocusMinutes,
        SettingKey::ShortBreakMinutes,
        SettingKey::LongBreakMinutes,
        SettingKey::LongBreakInterval,
        SettingKey::AutoStartBreaks,
        SettingKey::AutoStartFocus,
        SettingKey::PauseOnLock,
        SettingKey::IdleMinutes,
        SettingKey::BreakAction,
        SettingKey::BreakStationId,
        SettingKey::SelectedStationId,
        SettingKey::CelebrationLevel,
        SettingKey::DayStartHour,
        SettingKey::MenuBarIcon,
    ];

    /// The key in the store and in snapshots.
    pub(crate) fn name(self) -> &'static str {
        match self {
            SettingKey::FocusMinutes => "timer.focusMinutes",
            SettingKey::ShortBreakMinutes => "timer.shortBreakMinutes",
            SettingKey::LongBreakMinutes => "timer.longBreakMinutes",
            SettingKey::LongBreakInterval => "timer.longBreakInterval",
            SettingKey::AutoStartBreaks => "timer.autoStartBreaks",
            SettingKey::AutoStartFocus => "timer.autoStartFocus",
            SettingKey::PauseOnLock => "away.pauseOnLock",
            SettingKey::IdleMinutes => "away.idleMinutes",
            SettingKey::BreakAction => "music.breakAction",
            SettingKey::BreakStationId => "music.breakStationID",
            SettingKey::SelectedStationId => "radio.selectedStationID",
            SettingKey::CelebrationLevel => "celebrations.level",
            SettingKey::DayStartHour => "goals.dayStartHour",
            SettingKey::MenuBarIcon => "rewards.menuBarIcon",
        }
    }

    /// What counts while nothing that fits is stored.
    pub(crate) fn default_value(self) -> SettingValue {
        use SettingValue::{Bool, Int, Null, Text};
        match self {
            SettingKey::FocusMinutes => Int(25),
            SettingKey::ShortBreakMinutes => Int(5),
            SettingKey::LongBreakMinutes => Int(15),
            SettingKey::LongBreakInterval => Int(4),
            SettingKey::AutoStartBreaks => Bool(true),
            SettingKey::AutoStartFocus => Bool(false),
            SettingKey::PauseOnLock => Bool(true),
            SettingKey::IdleMinutes | SettingKey::DayStartHour => Int(0),
            SettingKey::BreakAction => Text("lowerVolume".to_owned()),
            SettingKey::BreakStationId | SettingKey::SelectedStationId => Null,
            SettingKey::CelebrationLevel => Text("milestones".to_owned()),
            SettingKey::MenuBarIcon => Text(FREE_ICON.to_owned()),
        }
    }
}

/// A setting's value as a snapshot holds it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SettingValue {
    Int(i64),
    Bool(bool),
    Text(String),
    /// No station chosen.
    Null,
}

/// Every setting. A stored value that does not fit its key counts as the default. Numbers from
/// another Mac are taken as they are, even out of the range `set_setting` allows.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncedSettings {
    pub focus_minutes: i64,
    pub short_break_minutes: i64,
    pub long_break_minutes: i64,
    /// Focus sessions per long break.
    pub long_break_interval: i64,
    pub auto_start_breaks: bool,
    pub auto_start_focus: bool,
    pub pause_on_lock: bool,
    /// 0 turns idle detection off.
    pub idle_minutes: i64,
    pub break_action: BreakAction,
    pub break_station_id: Option<String>,
    pub selected_station_id: Option<String>,
    pub celebration_level: CelebrationLevel,
    /// The hour a focus day starts at.
    pub day_start_hour: i64,
    /// The icon as chosen, on this Mac or another. `RewardState::selected_id` is the one to show.
    pub menu_bar_icon: String,
}

impl Default for SyncedSettings {
    fn default() -> Self {
        SyncedSettings {
            focus_minutes: 25,
            short_break_minutes: 5,
            long_break_minutes: 15,
            long_break_interval: 4,
            auto_start_breaks: true,
            auto_start_focus: false,
            pause_on_lock: true,
            idle_minutes: 0,
            break_action: BreakAction::LowerVolume,
            break_station_id: None,
            selected_station_id: None,
            celebration_level: CelebrationLevel::Milestones,
            day_start_hour: 0,
            menu_bar_icon: FREE_ICON.to_owned(),
        }
    }
}

impl SyncedSettings {
    pub(crate) fn read(c: &Connection) -> Result<Self, CoreError> {
        let mut settings = SyncedSettings::default();
        let mut statement = c.prepare_cached(&format!(
            "SELECT {VALUE}, key FROM settings WHERE deleted = 0"
        ))?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let name: String = row.get(2)?;
            let key = SettingKey::ALL.into_iter().find(|key| key.name() == name);
            if let (Some(key), Some(value)) = (key, value(row)?) {
                settings.take(key, value);
            }
        }
        Ok(settings)
    }

    /// Sets the field of `key`, unless `value` does not fit it.
    fn take(&mut self, key: SettingKey, value: SettingValue) {
        use SettingValue::{Bool, Int, Text};
        match (key, value) {
            (SettingKey::FocusMinutes, Int(n)) => self.focus_minutes = n,
            (SettingKey::ShortBreakMinutes, Int(n)) => self.short_break_minutes = n,
            (SettingKey::LongBreakMinutes, Int(n)) => self.long_break_minutes = n,
            (SettingKey::LongBreakInterval, Int(n)) => self.long_break_interval = n,
            (SettingKey::AutoStartBreaks, Bool(on)) => self.auto_start_breaks = on,
            (SettingKey::AutoStartFocus, Bool(on)) => self.auto_start_focus = on,
            (SettingKey::PauseOnLock, Bool(on)) => self.pause_on_lock = on,
            (SettingKey::IdleMinutes, Int(n)) => self.idle_minutes = n,
            (SettingKey::BreakAction, Text(name)) => {
                self.break_action = break_action(&name).unwrap_or(self.break_action);
            }
            // The version before the core could keep an empty ID for none.
            (SettingKey::BreakStationId, Text(id)) => {
                self.break_station_id = Some(id).filter(|id| !id.is_empty());
            }
            (SettingKey::SelectedStationId, Text(id)) => {
                self.selected_station_id = Some(id).filter(|id| !id.is_empty());
            }
            (SettingKey::CelebrationLevel, Text(name)) => {
                self.celebration_level = celebration_level(&name).unwrap_or(self.celebration_level);
            }
            (SettingKey::DayStartHour, Int(n)) => self.day_start_hour = n,
            (SettingKey::MenuBarIcon, Text(id)) => self.menu_bar_icon = id,
            _ => {}
        }
    }

    /// What the timer needs of them.
    pub(crate) fn timer(&self) -> TimerSettings {
        let clamp = |n: i64| i32::try_from(n).unwrap_or(if n < 0 { i32::MIN } else { i32::MAX });
        TimerSettings {
            focus_minutes: clamp(self.focus_minutes),
            short_break_minutes: clamp(self.short_break_minutes),
            long_break_minutes: clamp(self.long_break_minutes),
            long_break_interval: clamp(self.long_break_interval),
            auto_start_breaks: self.auto_start_breaks,
            auto_start_focus: self.auto_start_focus,
        }
    }
}

impl Core {
    pub fn settings(&self) -> Result<SyncedSettings, CoreError> {
        self.read(SyncedSettings::read)
    }

    /// `Invalid` if the value has the wrong type or is not one the settings offer. Any text but
    /// an empty one is a station ID, as the core does not know the stations; `Null` is for none. An
    /// icon must be unlocked.
    pub fn set_setting(
        &self,
        key: SettingKey,
        value: SettingValue,
        now_ms: i64,
    ) -> Result<(), CoreError> {
        check(key, &value)?;
        let device_id = self.device_id();
        self.write(|tx| store(tx, key, &value, now_ms, &device_id))
    }

    /// Like `set_setting` for each and then `set_goal`, but as one change: all of it is saved or, if
    /// one is `Invalid`, nothing is. An hour the days start at among them counts for the goal.
    /// Returns all settings and the goal as they are then.
    pub fn set_settings(
        &self,
        values: Vec<(SettingKey, SettingValue)>,
        goal: Option<Goal>,
        now_ms: i64,
    ) -> Result<(SyncedSettings, Goal), CoreError> {
        for (key, value) in &values {
            check(*key, value)?;
        }
        let device_id = self.device_id();
        let locale = self.locale();
        self.write(|tx| {
            for (key, value) in &values {
                store(tx, *key, value, now_ms, &device_id)?;
            }
            if let Some(goal) = goal {
                goals::store(tx, goal, now_ms, &locale, &device_id)?;
            }
            Ok((SyncedSettings::read(tx)?, goals::current(tx)?))
        })
    }
}

/// Saves a value that fits its key, unless it is the stored one.
fn store(
    tx: &mut Write<'_>,
    key: SettingKey,
    value: &SettingValue,
    now_ms: i64,
    device_id: &str,
) -> Result<(), CoreError> {
    if let (SettingKey::MenuBarIcon, SettingValue::Text(id)) = (key, value) {
        icons::require_unlocked(tx, id)?;
    }
    if stored(tx, key)?.as_ref() == Some(value) {
        return Ok(());
    }
    let json = json(tx, value)?;
    tx.prepare_cached(
        "INSERT INTO settings (key, value, modified_at, modified_by, deleted)
         VALUES (?1, ?2, ?3, ?4, 0)
         ON CONFLICT (key) DO UPDATE SET value = excluded.value, deleted = 0,
             modified_at = excluded.modified_at, modified_by = excluded.modified_by",
    )?
    .execute(params![key.name(), json, now_ms, device_id])?;
    tx.changed(Area::Settings);
    if key == SettingKey::MenuBarIcon {
        tx.changed(Area::Rewards);
    }
    Ok(())
}

/// The value as the store keeps it.
pub(crate) fn json(c: &Connection, value: &SettingValue) -> Result<String, CoreError> {
    Ok(match value {
        SettingValue::Int(n) => n.to_string(),
        SettingValue::Bool(on) => on.to_string(),
        SettingValue::Text(text) => c
            .prepare_cached("SELECT json_quote(?1)")?
            .query_row([text], |row| row.get(0))?,
        SettingValue::Null => "null".to_owned(),
    })
}

fn stored(c: &Connection, key: SettingKey) -> Result<Option<SettingValue>, CoreError> {
    let stored = c
        .prepare_cached(&format!(
            "SELECT {VALUE} FROM settings WHERE key = ?1 AND deleted = 0"
        ))?
        .query_row([key.name()], value)
        .optional()?;
    Ok(stored.flatten())
}

/// The columns `value` reads: the JSON primitive's type and its value, NULL if it is not JSON.
pub(crate) const VALUE: &str = "CASE WHEN json_valid(value) THEN json_type(value) END,
    CASE WHEN json_valid(value) THEN json_extract(value, '$') END";

/// `None` for what no setting holds, such as a fraction or a list.
pub(crate) fn value(row: &Row<'_>) -> rusqlite::Result<Option<SettingValue>> {
    let kind: Option<String> = row.get(0)?;
    Ok(match (kind.as_deref(), row.get_ref(1)?) {
        (Some("integer"), ValueRef::Integer(n)) => Some(SettingValue::Int(n)),
        (Some("true"), _) => Some(SettingValue::Bool(true)),
        (Some("false"), _) => Some(SettingValue::Bool(false)),
        (Some("text"), _) => Some(SettingValue::Text(row.get(1)?)),
        (Some("null"), _) => Some(SettingValue::Null),
        _ => None,
    })
}

/// The values the app's settings and its MCP tool offer.
fn check(key: SettingKey, value: &SettingValue) -> Result<(), CoreError> {
    use SettingValue::{Bool, Int, Null, Text};
    let range = match (key, value) {
        (SettingKey::FocusMinutes, Int(n)) => Some((n, 5..=90)),
        (SettingKey::ShortBreakMinutes, Int(n)) => Some((n, 1..=30)),
        (SettingKey::LongBreakMinutes, Int(n)) => Some((n, 5..=60)),
        (SettingKey::LongBreakInterval, Int(n)) => Some((n, 2..=8)),
        (SettingKey::DayStartHour, Int(n)) => Some((n, 0..=6)),
        _ => None,
    };
    let invalid = |problem: String| {
        Err(CoreError::Invalid {
            reason: format!("{} {problem}", key.name()),
        })
    };
    if let Some((n, range)) = range {
        if range.contains(n) {
            return Ok(());
        }
        return invalid(format!(
            "must be between {} and {}",
            range.start(),
            range.end()
        ));
    }
    let is_offered = match (key, value) {
        (SettingKey::IdleMinutes, Int(n)) => [0, 2, 5, 10, 15].contains(n),
        (SettingKey::BreakAction, Text(name)) => break_action(name).is_some(),
        (SettingKey::CelebrationLevel, Text(name)) => celebration_level(name).is_some(),
        (
            SettingKey::AutoStartBreaks | SettingKey::AutoStartFocus | SettingKey::PauseOnLock,
            Bool(_),
        )
        | (SettingKey::BreakStationId | SettingKey::SelectedStationId, Null)
        | (SettingKey::MenuBarIcon, Text(_)) => true,
        (SettingKey::BreakStationId | SettingKey::SelectedStationId, Text(id)) => !id.is_empty(),
        _ => return invalid("has another type".to_owned()),
    };
    if is_offered {
        Ok(())
    } else {
        invalid("is not one of the choices".to_owned())
    }
}

fn break_action(name: &str) -> Option<BreakAction> {
    match name {
        "keepPlaying" => Some(BreakAction::KeepPlaying),
        "lowerVolume" => Some(BreakAction::LowerVolume),
        "stop" => Some(BreakAction::Stop),
        "switchStation" => Some(BreakAction::SwitchStation),
        _ => None,
    }
}

fn celebration_level(name: &str) -> Option<CelebrationLevel> {
    match name {
        "off" => Some(CelebrationLevel::Off),
        "milestones" => Some(CelebrationLevel::Milestones),
        "everySession" => Some(CelebrationLevel::EverySession),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::SettingValue::{Bool, Int, Null, Text};
    use super::*;
    use crate::core::GoalKind;
    use crate::store::SETTINGS;
    use crate::store::testing::{DEVICE, Place, at, listen, strings};

    fn text(text: &str) -> SettingValue {
        Text(text.to_owned())
    }

    fn records(core: &Core) -> Vec<String> {
        core.read(|c| {
            Ok(strings(
                c,
                "SELECT concat_ws(' ', key, value, modified_at, modified_by, deleted)
                 FROM settings ORDER BY key",
            ))
        })
        .unwrap()
    }

    fn put_raw(core: &Core, key: SettingKey, json: &str) {
        core.write(|tx| {
            tx.execute(
                "UPDATE settings SET value = ?2 WHERE key = ?1",
                [key.name(), json],
            )?;
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn the_keys_are_the_seeded_ones() {
        assert_eq!(
            SettingKey::ALL.map(SettingKey::name),
            SETTINGS.map(|(name, _)| name)
        );
    }

    #[test]
    fn a_new_store_has_the_defaults_and_so_has_one_without_rows() {
        let place = Place::new();
        let core = place.open_utc();
        assert_eq!(core.settings(), Ok(SyncedSettings::default()));
        for sql in ["UPDATE settings SET deleted = 1", "DELETE FROM settings"] {
            put_raw(&core, SettingKey::FocusMinutes, "50");
            core.write(|tx| Ok(tx.execute(sql, [])?)).unwrap();
            assert_eq!(core.settings(), Ok(SyncedSettings::default()), "{sql}");
        }
        // Setting the default is a choice, so it is written.
        core.set_setting(SettingKey::FocusMinutes, Int(25), 7)
            .unwrap();
        assert_eq!(
            records(&core),
            [format!("timer.focusMinutes 25 7 {DEVICE} 0")]
        );
    }

    #[test]
    fn every_setting_can_be_set() {
        let place = Place::new();
        let core = place.open_utc();
        core.write(|tx| icons::unlock(tx, &["crown".to_owned()]))
            .unwrap();
        let heard = listen(&core);
        let station = "a \"b\" \\ / ♪\n";
        let values = [
            (SettingKey::FocusMinutes, Int(50)),
            (SettingKey::ShortBreakMinutes, Int(10)),
            (SettingKey::LongBreakMinutes, Int(20)),
            (SettingKey::LongBreakInterval, Int(3)),
            (SettingKey::AutoStartBreaks, Bool(false)),
            (SettingKey::AutoStartFocus, Bool(true)),
            (SettingKey::PauseOnLock, Bool(false)),
            (SettingKey::IdleMinutes, Int(5)),
            (SettingKey::BreakAction, text("switchStation")),
            (SettingKey::BreakStationId, text(station)),
            (SettingKey::SelectedStationId, text("lofi")),
            (SettingKey::CelebrationLevel, text("everySession")),
            (SettingKey::DayStartHour, Int(4)),
            (SettingKey::MenuBarIcon, text("crown")),
        ];
        for (key, value) in &values {
            core.set_setting(*key, value.clone(), 7).unwrap();
            let expected: &[Area] = match key {
                SettingKey::MenuBarIcon => &[Area::Settings, Area::Rewards],
                _ => &[Area::Settings],
            };
            assert_eq!(heard.take(), [expected], "{key:?}");
        }
        let expected = SyncedSettings {
            focus_minutes: 50,
            short_break_minutes: 10,
            long_break_minutes: 20,
            long_break_interval: 3,
            auto_start_breaks: false,
            auto_start_focus: true,
            pause_on_lock: false,
            idle_minutes: 5,
            break_action: BreakAction::SwitchStation,
            break_station_id: Some(station.to_owned()),
            selected_station_id: Some("lofi".to_owned()),
            celebration_level: CelebrationLevel::EverySession,
            day_start_hour: 4,
            menu_bar_icon: "crown".to_owned(),
        };
        assert_eq!(core.settings(), Ok(expected.clone()));
        let before = (records(&core), core.revision());
        assert!(
            before
                .0
                .contains(&format!("timer.autoStartFocus true 7 {DEVICE} 0"))
        );
        assert!(
            before
                .0
                .iter()
                .all(|record| record.ends_with(&format!(" 7 {DEVICE} 0")))
        );

        // The same again changes nothing, however the stored text is escaped.
        for (key, value) in values {
            core.set_setting(key, value, 8).unwrap();
        }
        assert_eq!((records(&core), core.revision()), before);
        put_raw(&core, SettingKey::SelectedStationId, r#""lo\u0066i""#);
        core.set_setting(SettingKey::SelectedStationId, text("lofi"), 8)
            .unwrap();
        assert!(heard.take().is_empty());

        core.set_setting(SettingKey::BreakStationId, Null, 9)
            .unwrap();
        core.set_setting(SettingKey::SelectedStationId, Null, 9)
            .unwrap();
        let cleared = SyncedSettings {
            break_station_id: None,
            selected_station_id: None,
            ..expected
        };
        assert_eq!(core.settings(), Ok(cleared));
    }

    #[test]
    fn setting_of_wrong_type_is_refused() {
        let place = Place::new();
        let core = place.open_utc();
        let before = records(&core);
        let heard = listen(&core);
        for key in SettingKey::ALL {
            let takes: &[SettingValue] = match key {
                SettingKey::FocusMinutes
                | SettingKey::ShortBreakMinutes
                | SettingKey::LongBreakMinutes
                | SettingKey::LongBreakInterval
                | SettingKey::IdleMinutes
                | SettingKey::DayStartHour => &[Int(5)],
                SettingKey::AutoStartBreaks
                | SettingKey::AutoStartFocus
                | SettingKey::PauseOnLock => &[Bool(true)],
                SettingKey::BreakAction
                | SettingKey::CelebrationLevel
                | SettingKey::MenuBarIcon => &[Text(String::new())],
                SettingKey::BreakStationId | SettingKey::SelectedStationId => {
                    &[Text(String::new()), Null]
                }
            };
            for value in [Int(5), Bool(true), text("5"), Null] {
                let same_type = |other: &SettingValue| {
                    std::mem::discriminant(other) == std::mem::discriminant(&value)
                };
                if !takes.iter().any(same_type) {
                    assert!(
                        matches!(
                            core.set_setting(key, value.clone(), 7),
                            Err(CoreError::Invalid { .. })
                        ),
                        "{key:?} {value:?}"
                    );
                }
            }
        }
        assert_eq!(records(&core), before);
        assert!(heard.take().is_empty());
    }

    #[test]
    fn numbers_and_names_outside_the_choices_are_refused() {
        let place = Place::new();
        let core = place.open_utc();
        let takes = |key, value| match core.set_setting(key, value, 7) {
            Ok(()) => true,
            Err(CoreError::Invalid { .. }) => false,
            other => panic!("{other:?}"),
        };
        for (key, first, last) in [
            (SettingKey::FocusMinutes, 5, 90),
            (SettingKey::ShortBreakMinutes, 1, 30),
            (SettingKey::LongBreakMinutes, 5, 60),
            (SettingKey::LongBreakInterval, 2, 8),
            (SettingKey::DayStartHour, 0, 6),
        ] {
            let taken =
                [first - 1, first, last, last + 1, i64::MIN, i64::MAX].map(|n| takes(key, Int(n)));
            assert_eq!(taken, [false, true, true, false, false, false], "{key:?}");
        }
        let idle: Vec<i64> = (-1..=20)
            .filter(|n| takes(SettingKey::IdleMinutes, Int(*n)))
            .collect();
        assert_eq!(idle, [0, 2, 5, 10, 15]);
        for name in ["keepPlaying", "lowerVolume", "stop", "switchStation"] {
            assert!(takes(SettingKey::BreakAction, text(name)), "{name}");
        }
        for name in ["off", "milestones", "everySession"] {
            assert!(takes(SettingKey::CelebrationLevel, text(name)), "{name}");
        }
        for key in [SettingKey::BreakAction, SettingKey::CelebrationLevel] {
            assert!(!takes(key, text("")) && !takes(key, text("Stop")));
        }
    }

    #[test]
    fn an_empty_station_is_refused_and_counts_as_none_where_it_is_stored() {
        let place = Place::new();
        let core = place.open_utc();
        for key in [SettingKey::BreakStationId, SettingKey::SelectedStationId] {
            assert!(matches!(
                core.set_setting(key, text(""), 7),
                Err(CoreError::Invalid { .. })
            ));
            put_raw(&core, key, "\"\"");
            assert_eq!(core.settings(), Ok(SyncedSettings::default()));
        }
    }

    #[test]
    fn a_stored_value_that_does_not_fit_counts_as_the_default() {
        let place = Place::new();
        let core = place.open_utc();
        for json in [
            "\"x\"",
            "1.5",
            "null",
            "[1]",
            "{}",
            "not JSON",
            "",
            "99999999999999999999",
        ] {
            for key in SettingKey::ALL {
                put_raw(&core, key, json);
            }
            let settings = core.settings().unwrap();
            let expected = if json == "\"x\"" {
                // Any text will do for these.
                SyncedSettings {
                    break_station_id: Some("x".to_owned()),
                    selected_station_id: Some("x".to_owned()),
                    menu_bar_icon: "x".to_owned(),
                    ..SyncedSettings::default()
                }
            } else {
                SyncedSettings::default()
            };
            assert_eq!(settings, expected, "{json}");
        }
        // A number of another Mac counts even where this one would not take it.
        put_raw(&core, SettingKey::FocusMinutes, "9000000000");
        put_raw(&core, SettingKey::LongBreakInterval, "-9000000000");
        let settings = core.settings().unwrap();
        assert_eq!(settings.focus_minutes, 9_000_000_000);
        assert_eq!(settings.timer().focus_minutes, i32::MAX);
        assert_eq!(settings.timer().long_break_interval, i32::MIN);
    }

    #[test]
    fn several_settings_and_the_goal_are_one_change() {
        let place = Place::new();
        let core = place.open_utc();
        let heard = listen(&core);
        let revision = core.revision();
        let goal = Goal {
            kind: GoalKind::Sessions,
            target: 3,
        };
        let now = at("2026-11-25T03:00");
        let changes = || {
            vec![
                (SettingKey::FocusMinutes, Int(50)),
                (SettingKey::DayStartHour, Int(4)),
                (SettingKey::BreakStationId, text("lofi")),
                (SettingKey::FocusMinutes, Int(45)),
            ]
        };
        core.set_settings(changes(), Some(goal), now).unwrap();
        assert_eq!(heard.take(), [[Area::Goals, Area::Settings]]);
        assert_eq!(core.revision(), revision.map(|n| n + 1));
        let expected = SyncedSettings {
            focus_minutes: 45,
            break_station_id: Some("lofi".to_owned()),
            day_start_hour: 4,
            ..SyncedSettings::default()
        };
        assert_eq!(core.settings(), Ok(expected));
        assert_eq!(core.current_goal(), Ok(goal));
        // It counts from the focus day the new hour makes of this night.
        let day: i64 = core
            .read(|c| Ok(c.query_row("SELECT day FROM goals", [], |row| row.get(0))?))
            .unwrap();
        assert_eq!(day, at("2026-11-24T00:00"));

        // Once more, or nothing at all, is no change.
        let before = records(&core);
        core.set_settings(
            vec![(SettingKey::FocusMinutes, Int(45))],
            Some(goal),
            now + 1,
        )
        .unwrap();
        let answer = core.set_settings(vec![], None, now + 1).unwrap();
        assert_eq!(answer, (core.settings().unwrap(), goal));
        assert_eq!(records(&core), before);
        assert!(heard.take().is_empty());
        // Either alone.
        core.set_settings(vec![(SettingKey::PauseOnLock, Bool(false))], None, now)
            .unwrap();
        core.set_settings(vec![], Some(Goal::default()), now)
            .unwrap();
        assert_eq!(heard.take(), [[Area::Settings], [Area::Goals]]);
    }

    #[test]
    fn one_bad_value_among_several_keeps_them_all_out() {
        let place = Place::new();
        let core = place.open_utc();
        let before = (records(&core), core.revision());
        let heard = listen(&core);
        // The type, the range, the choices, and what only the store can tell, which comes last.
        for bad in [
            (SettingKey::AutoStartFocus, Int(1)),
            (SettingKey::LongBreakMinutes, Int(4)),
            (SettingKey::IdleMinutes, Int(3)),
            (SettingKey::MenuBarIcon, text("crown")),
        ] {
            let changes = vec![
                (SettingKey::FocusMinutes, Int(50)),
                bad.clone(),
                (SettingKey::PauseOnLock, Bool(false)),
            ];
            let goal = Some(Goal {
                kind: GoalKind::Minutes,
                target: 15,
            });
            assert!(
                matches!(
                    core.set_settings(changes, goal, 7),
                    Err(CoreError::Invalid { .. })
                ),
                "{bad:?}"
            );
            assert_eq!((records(&core), core.revision()), before, "{bad:?}");
            assert_eq!(core.current_goal(), Ok(Goal::default()), "{bad:?}");
        }
        assert!(heard.take().is_empty());
    }

    #[test]
    fn a_locked_icon_cannot_be_set_either() {
        let place = Place::new();
        let core = place.open_utc();
        assert!(matches!(
            core.set_setting(SettingKey::MenuBarIcon, text("crown"), 7),
            Err(CoreError::Invalid { .. })
        ));
        assert_eq!(core.settings(), Ok(SyncedSettings::default()));
    }
}
