//! What the radio and YouTube Music should do as the timer moves between phases.

/// What the user wants music to do during a break.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BreakAction {
    KeepPlaying,
    LowerVolume,
    Stop,
    SwitchStation,
}

/// Where the timer is, as far as music is concerned.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MusicMoment {
    /// Focus started or resumed: restores the focus station and volume if music is on or was
    /// paused.
    Focus,
    /// A focus session finished, or a break started or resumed.
    BreakTime,
    /// A break was skipped; focus is next.
    FocusReady,
    /// The timer was paused.
    Paused,
    /// The timer was stopped before the session finished.
    Stopped,
}

/// What to do to the radio.
#[derive(Clone, Debug, PartialEq)]
pub enum RadioCommand {
    LeaveAlone,
    /// Play a station at a volume. Doesn't restart a station that is already playing.
    Play {
        station_id: String,
        volume: f32,
    },
    /// Turn the radio off until the timer resumes.
    Suspend,
    /// Turn the radio off. It only comes back when the user plays it.
    Stop,
}

/// What to do to YouTube Music.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum YouTubeCommand {
    LeaveAlone,
    /// Pause and go back to full volume, so the next play by hand isn't quiet.
    Pause,
    /// Pause until the timer resumes.
    Suspend,
    Resume {
        volume: f32,
    },
    /// Keep playing at this volume.
    SetVolume {
        volume: f32,
    },
}

/// The volume of a break that lowers the music.
pub const BREAK_VOLUME: f32 = 0.3;

/// What the radio should do at `moment`.
///
/// - `playing`: whether the radio is on.
/// - `suspended`: whether pausing the timer turned it off, so resuming should bring it back.
///   Rules never start music the user didn't have on.
/// - `break_station_id`: the station of a break that switches station.
/// - `focus_station_id`: the station picked in the radio panel.
pub fn radio_command(
    moment: MusicMoment,
    playing: bool,
    suspended: bool,
    break_action: BreakAction,
    break_station_id: Option<&str>,
    focus_station_id: &str,
) -> RadioCommand {
    let music_active = playing || suspended;
    let play = |station_id: &str, volume| RadioCommand::Play {
        station_id: station_id.to_owned(),
        volume,
    };
    let focus_play = || play(focus_station_id, 1.0);
    match moment {
        MusicMoment::Focus if music_active => focus_play(),
        MusicMoment::Focus => RadioCommand::LeaveAlone,
        // A paused break was skipped: the timer is idle, so the music stays off.
        MusicMoment::FocusReady if playing => focus_play(),
        MusicMoment::FocusReady if suspended => RadioCommand::Stop,
        MusicMoment::FocusReady => RadioCommand::LeaveAlone,
        MusicMoment::BreakTime if !music_active => RadioCommand::LeaveAlone,
        MusicMoment::BreakTime => match break_action {
            BreakAction::KeepPlaying => focus_play(),
            BreakAction::LowerVolume => play(focus_station_id, BREAK_VOLUME),
            BreakAction::Stop => RadioCommand::Stop,
            BreakAction::SwitchStation => play(break_station_id.unwrap_or(focus_station_id), 1.0),
        },
        MusicMoment::Paused if playing => RadioCommand::Suspend,
        MusicMoment::Paused => RadioCommand::LeaveAlone,
        MusicMoment::Stopped if music_active => RadioCommand::Stop,
        MusicMoment::Stopped => RadioCommand::LeaveAlone,
    }
}

/// What YouTube Music should do at `moment`. It follows the break setting, except that it can't
/// switch station: then it pauses. It never starts on its own.
///
/// - `playing`: whether YouTube Music is playing.
/// - `suspended`: whether the timer paused it, so resuming should bring it back.
pub fn youtube_command(
    moment: MusicMoment,
    playing: bool,
    suspended: bool,
    break_action: BreakAction,
) -> YouTubeCommand {
    let set_volume_if_playing = |volume| {
        if playing {
            YouTubeCommand::SetVolume { volume }
        } else {
            YouTubeCommand::LeaveAlone
        }
    };
    match moment {
        MusicMoment::Focus if suspended => YouTubeCommand::Resume { volume: 1.0 },
        // Back from a quieter break.
        MusicMoment::Focus => set_volume_if_playing(1.0),
        MusicMoment::BreakTime => {
            let volume = match break_action {
                BreakAction::KeepPlaying => 1.0,
                BreakAction::LowerVolume => BREAK_VOLUME,
                // A break resumed from a pause arrives suspended; a break that starts arrives
                // playing.
                BreakAction::Stop | BreakAction::SwitchStation => {
                    return if suspended {
                        YouTubeCommand::Resume { volume: 1.0 }
                    } else if playing {
                        YouTubeCommand::Pause
                    } else {
                        YouTubeCommand::LeaveAlone
                    };
                }
            };
            if suspended {
                YouTubeCommand::Resume { volume }
            } else {
                set_volume_if_playing(volume)
            }
        }
        // A paused break was skipped: the timer is idle, so the music stays off.
        MusicMoment::FocusReady if suspended => YouTubeCommand::Pause,
        MusicMoment::FocusReady => set_volume_if_playing(1.0),
        MusicMoment::Paused if playing => YouTubeCommand::Suspend,
        MusicMoment::Paused => YouTubeCommand::LeaveAlone,
        MusicMoment::Stopped if playing || suspended => YouTubeCommand::Pause,
        MusicMoment::Stopped => YouTubeCommand::LeaveAlone,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FOCUS: &str = "groovesalad";

    fn command(moment: MusicMoment, active: bool) -> RadioCommand {
        configured(moment, active, false, BreakAction::LowerVolume, None)
    }

    fn configured(
        moment: MusicMoment,
        active: bool,
        suspended: bool,
        action: BreakAction,
        break_station: Option<&str>,
    ) -> RadioCommand {
        radio_command(moment, active, suspended, action, break_station, FOCUS)
    }

    fn play(station_id: &str, volume: f32) -> RadioCommand {
        RadioCommand::Play {
            station_id: station_id.to_owned(),
            volume,
        }
    }

    #[test]
    fn focus_never_starts_music() {
        assert_eq!(command(MusicMoment::Focus, false), RadioCommand::LeaveAlone);
        // Music that is on returns to the focus station at full volume.
        assert_eq!(command(MusicMoment::Focus, true), play(FOCUS, 1.0));
    }

    #[test]
    fn break_actions() {
        let at_break =
            |action, station| configured(MusicMoment::BreakTime, true, false, action, station);
        assert_eq!(
            command(MusicMoment::BreakTime, true),
            play(FOCUS, BREAK_VOLUME)
        );
        assert_eq!(at_break(BreakAction::KeepPlaying, None), play(FOCUS, 1.0));
        assert_eq!(at_break(BreakAction::Stop, None), RadioCommand::Stop);
        assert_eq!(
            at_break(BreakAction::SwitchStation, Some("dronezone")),
            play("dronezone", 1.0)
        );
    }

    #[test]
    fn silent_radio_stays_silent() {
        for moment in [
            MusicMoment::BreakTime,
            MusicMoment::FocusReady,
            MusicMoment::Paused,
            MusicMoment::Stopped,
        ] {
            assert_eq!(command(moment, false), RadioCommand::LeaveAlone);
        }
    }

    #[test]
    fn pause_and_stop_stop_music() {
        assert_eq!(command(MusicMoment::Paused, true), RadioCommand::Suspend);
        assert_eq!(command(MusicMoment::Stopped, true), RadioCommand::Stop);
        assert_eq!(
            configured(
                MusicMoment::Stopped,
                false,
                true,
                BreakAction::LowerVolume,
                None
            ),
            RadioCommand::Stop
        );
    }

    #[test]
    fn resume_continues_paused_music() {
        let resumed = |moment| configured(moment, false, true, BreakAction::LowerVolume, None);
        assert_eq!(resumed(MusicMoment::Focus), play(FOCUS, 1.0));
        // Resuming a paused break brings music back under the break rule.
        assert_eq!(resumed(MusicMoment::BreakTime), play(FOCUS, BREAK_VOLUME));
        // Skipping a paused break leaves the timer idle, so the music stays off.
        assert_eq!(resumed(MusicMoment::FocusReady), RadioCommand::Stop);
    }

    #[test]
    fn skipped_break_restores_focus_music() {
        assert_eq!(command(MusicMoment::FocusReady, true), play(FOCUS, 1.0));
    }

    const LOW: f32 = BREAK_VOLUME;

    fn youtube(moment: MusicMoment, playing: bool) -> YouTubeCommand {
        youtube_command(moment, playing, false, BreakAction::LowerVolume)
    }

    fn set_volume(volume: f32) -> YouTubeCommand {
        YouTubeCommand::SetVolume { volume }
    }

    fn resume(volume: f32) -> YouTubeCommand {
        YouTubeCommand::Resume { volume }
    }

    #[test]
    fn break_follows_the_break_setting() {
        let at_break = |action| youtube_command(MusicMoment::BreakTime, true, false, action);
        assert_eq!(youtube(MusicMoment::BreakTime, true), set_volume(LOW));
        assert_eq!(at_break(BreakAction::KeepPlaying), set_volume(1.0));
        assert_eq!(at_break(BreakAction::Stop), YouTubeCommand::Pause);
        // YouTube Music has no break station, so it pauses.
        assert_eq!(at_break(BreakAction::SwitchStation), YouTubeCommand::Pause);
    }

    #[test]
    fn focus_restores_full_volume() {
        assert_eq!(youtube(MusicMoment::Focus, true), set_volume(1.0));
        assert_eq!(youtube(MusicMoment::FocusReady, true), set_volume(1.0));
    }

    #[test]
    fn break_resume_resumes_under_the_break_setting() {
        let resumed = |action| youtube_command(MusicMoment::BreakTime, false, true, action);
        assert_eq!(resumed(BreakAction::LowerVolume), resume(LOW));
        assert_eq!(resumed(BreakAction::KeepPlaying), resume(1.0));
        assert_eq!(resumed(BreakAction::Stop), resume(1.0));
    }

    #[test]
    fn never_starts_music() {
        for action in [
            BreakAction::KeepPlaying,
            BreakAction::LowerVolume,
            BreakAction::Stop,
            BreakAction::SwitchStation,
        ] {
            for moment in [
                MusicMoment::Focus,
                MusicMoment::BreakTime,
                MusicMoment::FocusReady,
                MusicMoment::Paused,
                MusicMoment::Stopped,
            ] {
                assert_eq!(
                    youtube_command(moment, false, false, action),
                    YouTubeCommand::LeaveAlone
                );
            }
        }
    }

    #[test]
    fn timer_pause_and_resume() {
        assert_eq!(youtube(MusicMoment::Paused, true), YouTubeCommand::Suspend);
        assert_eq!(
            youtube_command(MusicMoment::Focus, false, true, BreakAction::LowerVolume),
            resume(1.0)
        );
    }

    #[test]
    fn stop_and_skipped_paused_break_stay_off() {
        assert_eq!(youtube(MusicMoment::Stopped, true), YouTubeCommand::Pause);
        assert_eq!(
            youtube_command(
                MusicMoment::FocusReady,
                false,
                true,
                BreakAction::LowerVolume
            ),
            YouTubeCommand::Pause
        );
    }
}
