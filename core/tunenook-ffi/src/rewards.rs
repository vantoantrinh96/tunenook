//! The reward rules across the bridge: mirrors of the core's types, converted both ways.

use tunenook_core::rewards;

#[derive(Clone, Copy, uniffi::Record)]
pub struct AchievementProgress {
    pub total_sessions: u32,
    pub longest_streak: u32,
    pub goal_days: u32,
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum Requirement {
    Free,
    Sessions { count: u32 },
    Streak { days: u32 },
    GoalDays { days: u32 },
}

#[derive(uniffi::Record)]
pub struct IconRule {
    pub id: String,
    pub requirement: Requirement,
}

#[derive(Clone, Copy, uniffi::Record)]
pub struct RewardSnapshot {
    pub today_met: bool,
    pub current_streak: u32,
}

#[derive(uniffi::Enum)]
pub enum Celebration {
    SessionComplete,
    GoalReached { streak: u32 },
    StreakMilestone { days: u32 },
    IconUnlocked { icon_id: String },
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum CelebrationLevel {
    Off,
    Milestones,
    EverySession,
}

impl From<AchievementProgress> for rewards::AchievementProgress {
    fn from(progress: AchievementProgress) -> Self {
        Self {
            total_sessions: progress.total_sessions,
            longest_streak: progress.longest_streak,
            goal_days: progress.goal_days,
        }
    }
}

impl From<rewards::AchievementProgress> for AchievementProgress {
    fn from(progress: rewards::AchievementProgress) -> Self {
        Self {
            total_sessions: progress.total_sessions,
            longest_streak: progress.longest_streak,
            goal_days: progress.goal_days,
        }
    }
}

impl From<Requirement> for rewards::Requirement {
    fn from(requirement: Requirement) -> Self {
        match requirement {
            Requirement::Free => Self::Free,
            Requirement::Sessions { count } => Self::Sessions { count },
            Requirement::Streak { days } => Self::Streak { days },
            Requirement::GoalDays { days } => Self::GoalDays { days },
        }
    }
}

impl From<rewards::Requirement> for Requirement {
    fn from(requirement: rewards::Requirement) -> Self {
        match requirement {
            rewards::Requirement::Free => Self::Free,
            rewards::Requirement::Sessions { count } => Self::Sessions { count },
            rewards::Requirement::Streak { days } => Self::Streak { days },
            rewards::Requirement::GoalDays { days } => Self::GoalDays { days },
        }
    }
}

impl From<rewards::IconRule> for IconRule {
    fn from(rule: rewards::IconRule) -> Self {
        Self {
            id: rule.id,
            requirement: rule.requirement.into(),
        }
    }
}

impl From<RewardSnapshot> for rewards::RewardSnapshot {
    fn from(snapshot: RewardSnapshot) -> Self {
        Self {
            today_met: snapshot.today_met,
            current_streak: snapshot.current_streak,
        }
    }
}

impl From<Celebration> for rewards::Celebration {
    fn from(celebration: Celebration) -> Self {
        match celebration {
            Celebration::SessionComplete => Self::SessionComplete,
            Celebration::GoalReached { streak } => Self::GoalReached { streak },
            Celebration::StreakMilestone { days } => Self::StreakMilestone { days },
            Celebration::IconUnlocked { icon_id } => Self::IconUnlocked { icon_id },
        }
    }
}

impl From<rewards::Celebration> for Celebration {
    fn from(celebration: rewards::Celebration) -> Self {
        match celebration {
            rewards::Celebration::SessionComplete => Self::SessionComplete,
            rewards::Celebration::GoalReached { streak } => Self::GoalReached { streak },
            rewards::Celebration::StreakMilestone { days } => Self::StreakMilestone { days },
            rewards::Celebration::IconUnlocked { icon_id } => Self::IconUnlocked { icon_id },
        }
    }
}

impl From<CelebrationLevel> for rewards::CelebrationLevel {
    fn from(level: CelebrationLevel) -> Self {
        match level {
            CelebrationLevel::Off => Self::Off,
            CelebrationLevel::Milestones => Self::Milestones,
            CelebrationLevel::EverySession => Self::EverySession,
        }
    }
}

impl From<rewards::CelebrationLevel> for CelebrationLevel {
    fn from(level: rewards::CelebrationLevel) -> Self {
        match level {
            rewards::CelebrationLevel::Off => Self::Off,
            rewards::CelebrationLevel::Milestones => Self::Milestones,
            rewards::CelebrationLevel::EverySession => Self::EverySession,
        }
    }
}

/// Every menu bar icon and what earns it, in catalogue order.
#[uniffi::export]
pub fn icon_rules() -> Vec<IconRule> {
    rewards::icon_rules().into_iter().map(Into::into).collect()
}

/// Whether `progress` meets `requirement`.
#[uniffi::export]
pub fn is_earned(requirement: Requirement, progress: AchievementProgress) -> bool {
    rewards::is_earned(&requirement.into(), &progress.into())
}

/// How far along `requirement` is, from 0 to 1.
#[uniffi::export]
pub fn completion(requirement: Requirement, progress: AchievementProgress) -> f64 {
    rewards::completion(&requirement.into(), &progress.into())
}

/// Icons earned by `progress` that are not unlocked yet, in catalogue order.
#[uniffi::export]
pub fn newly_unlocked(progress: AchievementProgress, unlocked_ids: Vec<String>) -> Vec<String> {
    rewards::newly_unlocked(&progress.into(), &unlocked_ids)
}

/// Streak lengths that are celebrated on their own.
#[uniffi::export]
pub fn streak_milestones() -> Vec<u32> {
    rewards::STREAK_MILESTONES.to_vec()
}

/// What to celebrate after a completed focus session, most important first.
#[uniffi::export]
pub fn celebrations(
    before: RewardSnapshot,
    after: RewardSnapshot,
    unlocked_icon_ids: Vec<String>,
) -> Vec<Celebration> {
    rewards::celebrations(&before.into(), &after.into(), &unlocked_icon_ids)
        .into_iter()
        .map(Into::into)
        .collect()
}

/// Whether the user's chosen level shows `celebration`.
#[uniffi::export]
pub fn level_allows(level: CelebrationLevel, celebration: Celebration) -> bool {
    rewards::level_allows(level.into(), &celebration.into())
}
