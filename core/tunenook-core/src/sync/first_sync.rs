//! The choice made the first time a Mac joins a folder other Macs already use: whose settings and
//! goals to keep where they differ. Topics, tasks and sessions always combine, so they are never
//! part of it.

use std::collections::{BTreeMap, HashMap};

use super::snapshot::{canonical, compare};
use super::{DeviceSnapshot, SyncGoal, SyncMeta, SyncSetting, SyncValue};
use crate::core::SettingKey;

/// A setting or goal that is not the same here and on the other Macs, as the records have it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Difference {
    Setting {
        /// May be one this version does not know.
        key: String,
        here: SyncValue,
        there: SyncValue,
    },
    Goal {
        /// The start of the focus day both count from.
        day_ms: i64,
        here: Goal,
        there: Goal,
    },
}

/// A goal as a record has it, which `core::Goal` may have no room for: a newer version may have sent
/// another kind.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Goal {
    pub kind: String,
    pub target: i64,
}

impl From<&SyncGoal> for Goal {
    fn from(goal: &SyncGoal) -> Self {
        Goal {
            kind: goal.kind.clone(),
            target: goal.target,
        }
    }
}

/// What the user has to choose between: the settings this version knows, in their usual order, then
/// the others by key, then the goals by day. What only one side has, or has deleted, is no
/// difference.
pub fn differences(local: &DeviceSnapshot, remote: &DeviceSnapshot) -> Vec<Difference> {
    let settings = differing_settings(local, remote).into_iter();
    let goals = differing_goals(local, remote).into_iter();
    settings
        .map(|(key, here, there)| Difference::Setting {
            key: key.to_owned(),
            here: here.value.clone(),
            there: there.value.clone(),
        })
        .chain(goals.map(|(here, there)| Difference::Goal {
            day_ms: here.day_ms,
            here: here.into(),
            there: there.into(),
        }))
        .collect()
}

/// `local` with the chosen side's value for each difference, all stamped as changed here at `now_ms`.
/// So they win the merge that follows, unless the other side's stamp is later than `now_ms`, from a
/// clock that is ahead, or is the same and from a larger device ID. Then its value wins, whatever
/// was chosen, as in Swift.
pub fn choose(
    use_this_device: bool,
    local: &DeviceSnapshot,
    remote: &DeviceSnapshot,
    now_ms: i64,
) -> DeviceSnapshot {
    let meta = SyncMeta {
        modified_at_ms: now_ms,
        modified_by: local.device_id.clone(),
        deleted: false,
    };
    let mut result = local.clone();
    for (key, here, there) in differing_settings(local, remote) {
        let chosen = if use_this_device { here } else { there };
        let setting = SyncSetting {
            value: chosen.value.clone(),
            meta: meta.clone(),
        };
        result.settings.insert(key.to_owned(), setting);
    }
    // The first record of the day, as in Swift, even if it is a deleted one.
    let mut places: HashMap<i64, usize> = HashMap::new();
    for (place, goal) in local.goals.iter().enumerate() {
        places.entry(goal.day_ms).or_insert(place);
    }
    for (here, there) in differing_goals(local, remote) {
        let chosen = if use_this_device { here } else { there };
        let place = places.get(&here.day_ms).copied();
        if let Some(goal) = place.and_then(|place| result.goals.get_mut(place)) {
            *goal = SyncGoal {
                meta: meta.clone(),
                ..chosen.clone()
            };
        }
    }
    result
}

/// The key as `local` has it, and both records.
fn differing_settings<'a>(
    local: &'a DeviceSnapshot,
    remote: &'a DeviceSnapshot,
) -> Vec<(&'a str, &'a SyncSetting, &'a SyncSetting)> {
    let known = SettingKey::ALL.map(SettingKey::name);
    let mut others: Vec<&str> = (local.settings.keys().map(String::as_str))
        .filter(|key| !known.contains(key))
        .collect();
    others.sort_by(|a, b| compare(a, b));
    let (local, remote) = (Keys::new(&local.settings), Keys::new(&remote.settings));
    (known.into_iter().chain(others))
        .filter_map(|key| {
            let (key, here) = local.find(key)?;
            let (_, there) = remote.find(key)?;
            let differ = !here.meta.deleted && !there.meta.deleted && !here.same_content(there);
            differ.then_some((key, here, there))
        })
        .collect()
}

/// Settings to look up by keys that are equal for Swift.
struct Keys<'a> {
    settings: &'a BTreeMap<String, SyncSetting>,
    /// The first of those that are equal.
    by_canonical: HashMap<String, (&'a str, &'a SyncSetting)>,
}

impl<'a> Keys<'a> {
    fn new(settings: &'a BTreeMap<String, SyncSetting>) -> Self {
        let mut by_canonical = HashMap::with_capacity(settings.len());
        for (key, setting) in settings {
            (by_canonical.entry(canonical(key))).or_insert((key.as_str(), setting));
        }
        Self {
            settings,
            by_canonical,
        }
    }

    /// The very key comes before one that is only equal to it.
    fn find(&self, key: &str) -> Option<(&'a str, &'a SyncSetting)> {
        match self.settings.get_key_value(key) {
            Some((key, setting)) => Some((key, setting)),
            None => self.by_canonical.get(&canonical(key)).copied(),
        }
    }
}

/// Both goals of each day, by day.
fn differing_goals<'a>(
    local: &'a DeviceSnapshot,
    remote: &'a DeviceSnapshot,
) -> Vec<(&'a SyncGoal, &'a SyncGoal)> {
    let mut there: HashMap<i64, &SyncGoal> = HashMap::new();
    for goal in remote.goals.iter().filter(|goal| !goal.meta.deleted) {
        there.entry(goal.day_ms).or_insert(goal);
    }
    let mut here: Vec<&SyncGoal> = (local.goals.iter())
        .filter(|goal| !goal.meta.deleted)
        .collect();
    here.sort_by_key(|goal| goal.day_ms);
    here.into_iter()
        .filter_map(|here| Some((here, *there.get(&here.day_ms)?)))
        .filter(|(here, there)| !here.same_content(there))
        .collect()
}

/// The cases of `FirstSyncTests.swift`, under their names. Where those check a label or a
/// description, these check the key and the values behind it.
#[cfg(test)]
mod tests {
    use std::time::{Duration, Instant};

    use super::*;
    use crate::store::DISTANT_PAST_MS;
    use crate::sync::merge;
    use crate::sync::testing::{DAY, T0, goal, setting, snapshot};
    use SyncValue::{Bool, Int, Null, Text};

    const FOCUS: &str = "timer.focusMinutes";
    const NOW: i64 = T0 + 3_600_000;

    fn untouched(by: &str) -> SyncMeta {
        SyncMeta {
            modified_at_ms: DISTANT_PAST_MS,
            modified_by: by.to_owned(),
            deleted: false,
        }
    }

    /// A Mac with every default setting but those given, and with goals as (day, kind, target).
    fn mac(id: &str, settings: &[(&str, SyncValue)], goals: &[(i64, &str, i64)]) -> DeviceSnapshot {
        let defaults = [
            (FOCUS, Int(25)),
            ("timer.shortBreakMinutes", Int(5)),
            ("timer.longBreakMinutes", Int(15)),
            ("timer.longBreakInterval", Int(4)),
            ("timer.autoStartBreaks", Bool(true)),
            ("timer.autoStartFocus", Bool(false)),
            ("away.pauseOnLock", Bool(true)),
            ("away.idleMinutes", Int(0)),
            ("music.breakAction", Text("lowerVolume".to_owned())),
            ("music.breakStationID", Null),
            ("radio.selectedStationID", Null),
            ("celebrations.level", Text("milestones".to_owned())),
            ("goals.dayStartHour", Int(0)),
            ("rewards.menuBarIcon", Text("note".to_owned())),
        ];
        let settings = defaults.iter().chain(settings);
        DeviceSnapshot {
            settings: settings
                .map(|(key, value)| ((*key).to_owned(), setting(value.clone(), untouched(id))))
                .collect(),
            goals: (goals.iter())
                .map(|(day, kind, target)| goal(day * DAY, kind, *target, untouched(id)))
                .collect(),
            ..snapshot(id)
        }
    }

    fn a_goal(kind: &str, target: i64) -> Goal {
        Goal {
            kind: kind.to_owned(),
            target,
        }
    }

    #[test]
    fn no_differences_when_equal() {
        let of = |id| mac(id, &[(FOCUS, Int(50))], &[(0, "minutes", 90)]);
        assert_eq!(differences(&of("mac-A"), &of("mac-B")), []);
    }

    #[test]
    fn differences_list_settings_and_same_day_goals() {
        let local = mac(
            "mac-A",
            &[(FOCUS, Int(50)), ("timer.autoStartFocus", Bool(true))],
            &[(0, "minutes", 90), (1, "sessions", 4)],
        );
        let remote = mac(
            "mac-B",
            &[(FOCUS, Int(25))],
            &[(0, "sessions", 6), (2, "minutes", 60)],
        );
        let setting = |key: &str, here, there| Difference::Setting {
            key: key.to_owned(),
            here,
            there,
        };
        assert_eq!(
            differences(&local, &remote),
            [
                setting(FOCUS, Int(50), Int(25)),
                setting("timer.autoStartFocus", Bool(true), Bool(false)),
                Difference::Goal {
                    day_ms: T0,
                    here: a_goal("minutes", 90),
                    there: a_goal("sessions", 6),
                },
            ]
        );
    }

    #[test]
    fn goals_are_listed_by_day() {
        let local = mac("A", &[], &[(2, "minutes", 1), (0, "minutes", 1)]);
        let remote = mac("B", &[], &[(0, "minutes", 2), (2, "minutes", 2)]);
        let days: Vec<i64> = (differences(&local, &remote).iter())
            .map(|difference| match difference {
                Difference::Goal { day_ms, .. } => *day_ms,
                Difference::Setting { key, .. } => panic!("{key}"),
            })
            .collect();
        assert_eq!(days, [T0, T0 + 2 * DAY]);
    }

    fn two_macs() -> (DeviceSnapshot, DeviceSnapshot) {
        (
            mac("mac-A", &[(FOCUS, Int(50))], &[(0, "minutes", 90)]),
            mac("mac-B", &[(FOCUS, Int(25))], &[(0, "sessions", 6)]),
        )
    }

    #[test]
    fn choose_this_mac_stamps_local_values() {
        let (local, remote) = two_macs();
        let chosen = choose(true, &local, &remote, NOW);
        let stamp = SyncMeta {
            modified_at_ms: NOW,
            modified_by: "mac-A".to_owned(),
            deleted: false,
        };
        assert_eq!(chosen.settings[FOCUS], setting(Int(50), stamp.clone()));
        assert_eq!(chosen.goals, [goal(0, "minutes", 90, stamp)]);
        // Settings that did not differ keep their stamp.
        let other = &chosen.settings["timer.shortBreakMinutes"];
        assert_eq!(other.meta.modified_at_ms, DISTANT_PAST_MS);
        // The chosen values win a merge against the remote.
        let merged = merge(&[&chosen, &remote], &chosen, NOW);
        assert_eq!(merged.settings[FOCUS].value, Int(50));
    }

    #[test]
    fn choose_other_mac_takes_remote_values() {
        let (local, remote) = two_macs();
        let chosen = choose(false, &local, &remote, NOW);
        assert_eq!(chosen.device_id, "mac-A");
        assert_eq!(chosen.settings[FOCUS].value, Int(25));
        assert_eq!(chosen.settings[FOCUS].meta.modified_by, "mac-A");
        assert_eq!(Goal::from(&chosen.goals[0]), a_goal("sessions", 6));
        let merged = merge(&[&chosen, &remote], &chosen, NOW);
        assert_eq!(merged.settings[FOCUS].value, Int(25));
    }

    /// Of two keys equal to Swift the very one counts, then the first.
    #[test]
    fn keys_are_looked_up_as_swift_compares_them() {
        let (composed, decomposed) = ("caf\u{E9}", "cafe\u{301}");
        let with = |id: &str, settings: &[(&str, i64)]| DeviceSnapshot {
            settings: (settings.iter())
                .map(|(key, value)| ((*key).to_owned(), setting(Int(*value), untouched(id))))
                .collect(),
            ..snapshot(id)
        };
        let there = |here: &[(&str, i64)], there: &[(&str, i64)]| -> Vec<SyncValue> {
            (differences(&with("A", here), &with("B", there)).into_iter())
                .map(|difference| match difference {
                    Difference::Setting { there, .. } => there,
                    Difference::Goal { .. } => panic!("{difference:?}"),
                })
                .collect()
        };
        let both = [(decomposed, 2), (composed, 3)];
        assert_eq!(there(&[(composed, 1)], &both), [Int(3)]);
        assert_eq!(there(&[(decomposed, 1)], &both), [Int(2)]);
        assert_eq!(there(&[(composed, 1)], &[(decomposed, 2)]), [Int(2)]);
    }

    /// Time that grew with the square of the number would be minutes here.
    #[test]
    fn many_settings_and_goals_are_compared_quickly() {
        let many = |id: &str, prefix: &str, target: i64| DeviceSnapshot {
            settings: (0..50_000)
                .map(|n| (format!("{prefix}{n}"), setting(Int(n), untouched(id))))
                .collect(),
            goals: (0..50_000)
                .map(|n| goal(n * DAY, "minutes", target, untouched(id)))
                .collect(),
            ..snapshot(id)
        };
        let (here, there) = (many("A", "a", 1), many("B", "b", 2));
        let start = Instant::now();
        assert_eq!(differences(&here, &there).len(), 50_000);
        assert_eq!(choose(false, &here, &there, NOW).goals[49_999].target, 2);
        assert!(start.elapsed() < Duration::from_secs(5));
    }
}
