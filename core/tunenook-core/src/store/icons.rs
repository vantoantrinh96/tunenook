//! The menu bar icons: which are unlocked, and the one in use. Unlocks are only ever added, here
//! and in a sync, so they carry no stamp. The choice is a setting like any other.

use rusqlite::Connection;

use super::FREE_ICON;
use super::settings::{SettingKey, SettingValue, SyncedSettings};
use crate::core::{Area, Core, Write};
use crate::error::CoreError;
use crate::rewards::{self, AchievementProgress};
use crate::stats::days::{self, Rules};
use crate::stats::progress;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RewardState {
    /// In alphabetical order. May hold icons only a newer version knows.
    pub unlocked_ids: Vec<String>,
    /// The chosen icon, or the free one while the choice is not unlocked here. Like the unlocked
    /// ones it may be an icon only a newer version knows, with no image here: what to show then is
    /// the caller's decision.
    pub selected_id: String,
    /// As of the last time the timer was given: these do not change by themselves.
    pub achievements: AchievementProgress,
}

impl Core {
    /// Changes with `Area::Rewards`, and `achievements` with `Area::Sessions`, `Area::Goals` and
    /// `Area::Settings` too, as the hour days start at decides which goals were met.
    pub fn reward_state(&self) -> Result<RewardState, CoreError> {
        let now_ms = self.timer_state().now_ms;
        self.read_stats(now_ms, |c, rules| {
            let unlocked_ids = unlocked(c)?;
            let chosen = SyncedSettings::read(c)?.menu_bar_icon;
            Ok(RewardState {
                selected_id: if unlocked_ids.contains(&chosen) {
                    chosen
                } else {
                    FREE_ICON.to_owned()
                },
                unlocked_ids,
                achievements: progress::achievements(c, rules, now_ms)?,
            })
        })
    }

    /// Puts an icon in the menu bar. `Invalid` unless it is unlocked.
    pub fn select_icon(&self, id: &str, now_ms: i64) -> Result<(), CoreError> {
        let value = SettingValue::Text(id.to_owned());
        self.set_setting(SettingKey::MenuBarIcon, value, now_ms)
    }

    /// Unlocks what the sessions and goals so far have earned, as of `now_ms`, and returns what was
    /// not unlocked before, in the order of `rewards::icon_rules`. To be called at launch, for
    /// icons earned before this version or on another Mac, which are no reason to celebrate.
    pub fn unlock_earned(&self, now_ms: i64) -> Result<Vec<String>, CoreError> {
        self.write(|tx| {
            let rules = Rules::read(tx, self.locale())?;
            if !days::are_current(tx, &rules)? {
                days::rebuild(tx, &rules, now_ms)?;
            }
            let achievements = progress::achievements(tx, &rules, now_ms)?;
            let earned = rewards::newly_unlocked(&achievements, &unlocked(tx)?);
            unlock(tx, &earned)?;
            Ok(earned)
        })
    }
}

/// In alphabetical order.
pub(crate) fn unlocked(c: &Connection) -> Result<Vec<String>, CoreError> {
    let ids = c
        .prepare_cached("SELECT id FROM unlocked_icons ORDER BY id")?
        .query_map([], |row| row.get(0))?
        .collect::<Result<_, _>>()?;
    Ok(ids)
}

pub(super) fn require_unlocked(c: &Connection, id: &str) -> Result<(), CoreError> {
    let is_unlocked = c
        .prepare_cached("SELECT 1 FROM unlocked_icons WHERE id = ?1")?
        .exists([id])?;
    if is_unlocked {
        Ok(())
    } else {
        Err(CoreError::Invalid {
            reason: "the icon is not unlocked".to_owned(),
        })
    }
}

/// Records icons as unlocked, for good. IDs this version does not know are kept, so a newer one's
/// icons survive here.
pub(crate) fn unlock(tx: &mut Write<'_>, ids: &[String]) -> Result<(), CoreError> {
    let mut added = 0;
    for id in ids {
        added += tx
            .prepare_cached("INSERT INTO unlocked_icons (id) VALUES (?1) ON CONFLICT DO NOTHING")?
            .execute([id])?;
    }
    if added > 0 {
        tx.changed(Area::Rewards);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::testing::{Place, insert_session, listen};

    const NOW: i64 = 1_800_000_000_000;

    fn unlock(core: &Core, ids: &[&str]) {
        let ids: Vec<String> = ids.iter().map(|id| (*id).to_owned()).collect();
        core.write(|tx| super::unlock(tx, &ids)).unwrap();
    }

    #[test]
    fn a_new_store_has_the_free_icon_in_use() {
        let place = Place::new();
        assert_eq!(
            place.open_utc().reward_state(),
            Ok(RewardState {
                unlocked_ids: vec!["note".to_owned()],
                selected_id: "note".to_owned(),
                achievements: AchievementProgress::default(),
            })
        );
    }

    #[test]
    fn select_locked_icon_is_refused() {
        let place = Place::new();
        let core = place.open_utc();
        let heard = listen(&core);
        for id in ["crown", "", "Note"] {
            assert!(
                matches!(core.select_icon(id, 7), Err(CoreError::Invalid { .. })),
                "{id}"
            );
        }
        assert_eq!(core.reward_state().unwrap().selected_id, "note");
        assert!(heard.take().is_empty());

        unlock(&core, &["crown"]);
        core.select_icon("crown", 7).unwrap();
        core.select_icon("crown", 8).unwrap();
        assert_eq!(core.reward_state().unwrap().selected_id, "crown");
        assert_eq!(
            heard.take(),
            [vec![Area::Rewards], vec![Area::Settings, Area::Rewards]]
        );
    }

    #[test]
    fn unlocks_add_up_and_are_reported_once() {
        let place = Place::new();
        let core = place.open_utc();
        let heard = listen(&core);
        unlock(&core, &["timer", "from-the-future", "flame"]);
        unlock(&core, &["flame", "note"]);
        unlock(&core, &[]);
        assert_eq!(
            core.reward_state().unwrap().unlocked_ids,
            ["flame", "from-the-future", "note", "timer"]
        );
        assert_eq!(heard.take(), [[Area::Rewards]]);
        assert_eq!(core.revision(), Ok(1));
    }

    #[test]
    fn a_choice_not_unlocked_here_shows_the_free_icon() {
        let place = Place::new();
        let core = place.open_utc();
        // As another Mac may have chosen.
        core.write(|tx| {
            tx.execute(
                "UPDATE settings SET value = '\"crown\"' WHERE key = 'rewards.menuBarIcon'",
                [],
            )?;
            Ok(())
        })
        .unwrap();
        assert_eq!(core.reward_state().unwrap().selected_id, "note");
        assert_eq!(core.settings().unwrap().menu_bar_icon, "crown");
        unlock(&core, &["crown"]);
        assert_eq!(core.reward_state().unwrap().selected_id, "crown");
    }

    #[test]
    fn achievements_count_completed_focus_sessions() {
        let place = Place::new();
        let core = place.open_utc();
        insert_session(&core, "s1", None, "focus", true);
        insert_session(&core, "s2", None, "focus", true);
        insert_session(&core, "s3", None, "focus", false);
        insert_session(&core, "s4", None, "shortBreak", true);
        insert_session(&core, "s5", None, "focus", true);
        core.write(|tx| {
            tx.execute("UPDATE sessions SET deleted = 1 WHERE id = 's5'", [])?;
            days::forget(tx)
        })
        .unwrap();
        let achievements = core.reward_state().unwrap().achievements;
        assert_eq!(achievements.total_sessions, 2);
    }

    #[test]
    fn achievements_know_the_longest_streak_and_the_days_met() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_goal(crate::core::GoalKind::Sessions, 1, 0)
            .unwrap();
        insert_session(&core, "s1", None, "focus", true);
        assert_eq!(
            core.reward_state().unwrap().achievements,
            AchievementProgress {
                total_sessions: 1,
                longest_streak: 1,
                goal_days: 1,
            }
        );
    }

    #[test]
    fn nothing_earned_unlocks_nothing() {
        let place = Place::new();
        let core = place.open_utc();
        let heard = listen(&core);
        assert_eq!(core.unlock_earned(NOW), Ok(Vec::new()));
        insert_session(&core, "s1", None, "focus", false);
        assert_eq!(core.unlock_earned(NOW), Ok(Vec::new()));
        assert!(heard.take().is_empty());
        assert_eq!(core.revision(), Ok(0));
    }

    #[test]
    fn earned_icons_are_unlocked_once() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_goal(crate::core::GoalKind::Sessions, 1, 0)
            .unwrap();
        for n in 0..10 {
            insert_session(&core, &n.to_string(), None, "focus", true);
        }
        // The longest streak counts, however long ago, not the current one.
        core.write(|tx| {
            tx.execute(
                "UPDATE sessions SET ended_at = ended_at + id % 3 * 86400000",
                [],
            )?;
            days::forget(tx)
        })
        .unwrap();
        let before = core.revision().unwrap();
        let heard = listen(&core);
        // In the order of the catalogue.
        assert_eq!(
            core.unlock_earned(NOW).unwrap(),
            ["timer", "flame", "leaf"].map(str::to_owned)
        );
        assert_eq!(heard.take(), [[Area::Rewards]]);
        assert_eq!(core.revision(), Ok(before + 1));
        assert_eq!(core.unlock_earned(NOW), Ok(Vec::new()));
        assert!(heard.take().is_empty());
        assert_eq!(
            core.reward_state().unwrap().unlocked_ids,
            ["flame", "leaf", "note", "timer"]
        );
    }

    /// The case of that name in `RewardsTests.swift`.
    #[test]
    fn unlocks_survive_lower_progress() {
        let place = Place::new();
        let core = place.open_utc();
        core.set_goal(crate::core::GoalKind::Sessions, 1, 0)
            .unwrap();
        for n in 0..12 {
            insert_session(&core, &n.to_string(), None, "focus", true);
        }
        // On three days in a row.
        core.write(|tx| {
            tx.execute(
                "UPDATE sessions SET ended_at = ended_at + id % 3 * 86400000",
                [],
            )?;
            days::forget(tx)
        })
        .unwrap();
        core.unlock_earned(NOW).unwrap();
        let earned = core.reward_state().unwrap();
        assert_eq!(earned.achievements.longest_streak, 3);
        assert_eq!(earned.unlocked_ids, ["flame", "leaf", "note", "timer"]);
        core.select_icon("leaf", NOW).unwrap();

        // As a sync that deletes them all.
        core.write(|tx| {
            tx.execute("UPDATE sessions SET deleted = 1", [])?;
            days::forget(tx)
        })
        .unwrap();
        assert_eq!(core.unlock_earned(NOW), Ok(Vec::new()));
        let after = core.reward_state().unwrap();
        assert_eq!(after.achievements, AchievementProgress::default());
        assert_eq!(after.unlocked_ids, earned.unlocked_ids);
        assert_eq!(after.selected_id, "leaf");
    }
}
