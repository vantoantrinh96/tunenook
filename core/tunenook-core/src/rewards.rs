//! Which menu bar icons have been earned, and what to celebrate after a focus session.

/// Lifetime numbers that unlock rewards.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct AchievementProgress {
    pub total_sessions: u32,
    pub longest_streak: u32,
    pub goal_days: u32,
}

/// What it takes to earn an icon.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Requirement {
    Free,
    Sessions { count: u32 },
    Streak { days: u32 },
    GoalDays { days: u32 },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IconRule {
    pub id: String,
    pub requirement: Requirement,
}

/// Ordered roughly by how long each takes to earn.
const CATALOGUE: [(&str, Requirement); 10] = [
    ("note", Requirement::Free),
    ("timer", Requirement::Sessions { count: 1 }),
    ("flame", Requirement::Streak { days: 3 }),
    ("leaf", Requirement::Sessions { count: 10 }),
    ("star", Requirement::Streak { days: 7 }),
    ("headphones", Requirement::Sessions { count: 25 }),
    ("sparkles", Requirement::Streak { days: 14 }),
    ("mountain", Requirement::GoalDays { days: 20 }),
    ("trophy", Requirement::Sessions { count: 100 }),
    ("crown", Requirement::Streak { days: 30 }),
];

/// Every icon, in catalogue order.
pub fn icon_rules() -> Vec<IconRule> {
    CATALOGUE
        .iter()
        .map(|&(id, requirement)| IconRule {
            id: id.to_owned(),
            requirement,
        })
        .collect()
}

/// The progress made towards `requirement` and the amount it asks for; `None` if it is free.
fn measure(requirement: &Requirement, progress: &AchievementProgress) -> Option<(u32, u32)> {
    match *requirement {
        Requirement::Free => None,
        Requirement::Sessions { count } => Some((progress.total_sessions, count)),
        Requirement::Streak { days } => Some((progress.longest_streak, days)),
        Requirement::GoalDays { days } => Some((progress.goal_days, days)),
    }
}

pub fn is_earned(requirement: &Requirement, progress: &AchievementProgress) -> bool {
    measure(requirement, progress).is_none_or(|(have, need)| have >= need)
}

/// How far along the requirement is, from 0 to 1.
pub fn completion(requirement: &Requirement, progress: &AchievementProgress) -> f64 {
    match measure(requirement, progress) {
        None | Some((_, 0)) => 1.0,
        Some((have, need)) => (f64::from(have) / f64::from(need)).min(1.0),
    }
}

/// Icons earned by `progress` that are not in `unlocked_ids`, in catalogue order.
pub fn newly_unlocked(progress: &AchievementProgress, unlocked_ids: &[String]) -> Vec<String> {
    CATALOGUE
        .iter()
        .filter(|(id, requirement)| {
            !unlocked_ids.iter().any(|unlocked| unlocked == id) && is_earned(requirement, progress)
        })
        .map(|&(id, _)| id.to_owned())
        .collect()
}

/// Progress right before or right after a session was saved.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct RewardSnapshot {
    pub today_met: bool,
    pub current_streak: u32,
}

/// A moment worth marking on screen.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Celebration {
    SessionComplete,
    GoalReached { streak: u32 },
    StreakMilestone { days: u32 },
    IconUnlocked { icon_id: String },
}

/// Streak lengths that are celebrated on their own.
pub const STREAK_MILESTONES: [u32; 11] = [3, 7, 14, 21, 30, 50, 75, 100, 150, 200, 365];

/// What to celebrate after a completed focus session, most important first.
pub fn celebrations(
    before: &RewardSnapshot,
    after: &RewardSnapshot,
    unlocked_icon_ids: &[String],
) -> Vec<Celebration> {
    let mut events = Vec::new();
    if !before.today_met && after.today_met {
        let streak = after.current_streak;
        events.push(if STREAK_MILESTONES.contains(&streak) {
            Celebration::StreakMilestone { days: streak }
        } else {
            Celebration::GoalReached { streak }
        });
    }
    events.extend(
        unlocked_icon_ids
            .iter()
            .map(|id| Celebration::IconUnlocked {
                icon_id: id.clone(),
            }),
    );
    if events.is_empty() {
        events.push(Celebration::SessionComplete);
    }
    events
}

/// How much celebrating the user wants.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CelebrationLevel {
    Off,
    Milestones,
    EverySession,
}

pub fn level_allows(level: CelebrationLevel, celebration: &Celebration) -> bool {
    match level {
        CelebrationLevel::Off => false,
        CelebrationLevel::Milestones => !matches!(celebration, Celebration::SessionComplete),
        CelebrationLevel::EverySession => true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn progress(total_sessions: u32, longest_streak: u32, goal_days: u32) -> AchievementProgress {
        AchievementProgress {
            total_sessions,
            longest_streak,
            goal_days,
        }
    }

    fn snapshot(today_met: bool, current_streak: u32) -> RewardSnapshot {
        RewardSnapshot {
            today_met,
            current_streak,
        }
    }

    fn ids(ids: &[&str]) -> Vec<String> {
        ids.iter().map(|id| (*id).to_owned()).collect()
    }

    #[test]
    fn classic_icon_is_always_unlocked() {
        assert_eq!(newly_unlocked(&progress(0, 0, 0), &[]), ids(&["note"]));
    }

    #[test]
    fn first_session_unlocks_stopwatch() {
        assert_eq!(
            newly_unlocked(&progress(1, 0, 0), &ids(&["note"])),
            ids(&["timer"])
        );
        assert!(newly_unlocked(&progress(1, 0, 0), &ids(&["note", "timer"])).is_empty());
    }

    #[test]
    fn unlocks_survive_lower_progress() {
        assert!(newly_unlocked(&progress(0, 0, 0), &ids(&["note", "timer"])).is_empty());
    }

    #[test]
    fn locked_icon_cannot_be_selected() {
        assert!(!newly_unlocked(&progress(0, 0, 0), &ids(&["note"])).contains(&"crown".to_owned()));
    }

    #[test]
    fn plain_session_gets_toast() {
        let events = celebrations(&snapshot(false, 0), &snapshot(false, 0), &[]);
        assert_eq!(events, vec![Celebration::SessionComplete]);
        assert!(!level_allows(CelebrationLevel::Milestones, &events[0]));
        assert!(level_allows(CelebrationLevel::EverySession, &events[0]));
    }

    #[test]
    fn crossing_goal_celebrates_once() {
        let before = snapshot(false, 1);
        let after = snapshot(true, 2);
        assert_eq!(
            celebrations(&before, &after, &[]),
            vec![Celebration::GoalReached { streak: 2 }]
        );
        assert_eq!(
            celebrations(&after, &after, &[]),
            vec![Celebration::SessionComplete]
        );
    }

    #[test]
    fn streak_milestone_replaces_goal_message() {
        let events = celebrations(&snapshot(false, 6), &snapshot(true, 7), &ids(&["star"]));
        assert_eq!(
            events,
            vec![
                Celebration::StreakMilestone { days: 7 },
                Celebration::IconUnlocked {
                    icon_id: "star".to_owned()
                }
            ]
        );
        assert!(!level_allows(CelebrationLevel::Off, &events[0]));
    }

    #[test]
    fn catalogue_is_the_ten_icons_in_order() {
        let rules: Vec<(String, Requirement)> = icon_rules()
            .into_iter()
            .map(|rule| (rule.id, rule.requirement))
            .collect();
        let expected = [
            ("note", Requirement::Free),
            ("timer", Requirement::Sessions { count: 1 }),
            ("flame", Requirement::Streak { days: 3 }),
            ("leaf", Requirement::Sessions { count: 10 }),
            ("star", Requirement::Streak { days: 7 }),
            ("headphones", Requirement::Sessions { count: 25 }),
            ("sparkles", Requirement::Streak { days: 14 }),
            ("mountain", Requirement::GoalDays { days: 20 }),
            ("trophy", Requirement::Sessions { count: 100 }),
            ("crown", Requirement::Streak { days: 30 }),
        ];
        assert_eq!(
            rules,
            expected.map(|(id, requirement)| (id.to_owned(), requirement))
        );
    }

    #[test]
    fn requirements_are_met_at_their_threshold() {
        let cases = [
            (Requirement::Sessions { count: 5 }, progress(5, 0, 0)),
            (Requirement::Streak { days: 5 }, progress(0, 5, 0)),
            (Requirement::GoalDays { days: 5 }, progress(0, 0, 5)),
        ];
        for (requirement, enough) in cases {
            assert!(is_earned(&requirement, &enough));
            assert!(!is_earned(&requirement, &progress(4, 4, 4)));
        }
        assert!(is_earned(&Requirement::Free, &progress(0, 0, 0)));
    }

    #[test]
    fn completion_is_clamped() {
        assert_eq!(
            completion(&Requirement::Sessions { count: 10 }, &progress(25, 0, 0)),
            1.0
        );
        let part = completion(&Requirement::Streak { days: 7 }, &progress(0, 3, 0));
        assert!((part - 3.0 / 7.0).abs() < 1e-12);
        assert_eq!(
            completion(&Requirement::GoalDays { days: 20 }, &progress(0, 0, 5)),
            0.25
        );
        assert_eq!(completion(&Requirement::Free, &progress(0, 0, 0)), 1.0);
    }

    #[test]
    fn zero_requirement_does_not_divide_by_zero() {
        assert_eq!(
            completion(&Requirement::Sessions { count: 0 }, &progress(0, 0, 0)),
            1.0
        );
    }

    #[test]
    fn unknown_unlocked_ids_are_ignored() {
        assert_eq!(
            newly_unlocked(&progress(1, 0, 0), &ids(&["note", "future-icon"])),
            ids(&["timer"])
        );
    }

    #[test]
    fn streak_milestones_are_the_known_lengths() {
        assert_eq!(
            STREAK_MILESTONES,
            [3, 7, 14, 21, 30, 50, 75, 100, 150, 200, 365]
        );
    }

    #[test]
    fn milestone_replaces_goal_message_for_each_milestone() {
        for days in STREAK_MILESTONES {
            assert_eq!(
                celebrations(&snapshot(false, days - 1), &snapshot(true, days), &[]),
                vec![Celebration::StreakMilestone { days }]
            );
        }
    }
}
