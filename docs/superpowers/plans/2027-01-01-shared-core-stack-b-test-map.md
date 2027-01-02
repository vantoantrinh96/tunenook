# Stack B: where each deleted Swift test went

Every Swift test on `main` that this stack deleted, with the test that covers the same behavior now. Each row was checked by reading both tests. Rust paths are under `core/tunenook-core/src/` and name the test inside that file's `tests` module; Swift paths are under `TuneNookTests/`.

No row rests on the replays of whole histories (`sync_scenarios.json`, `Fixtures/sync-golden`). They cover much of this again, but only for the inputs they hold. Two rows rest on data recorded from the Swift version, `subMillisecondDatesDoNotRestamp` and `fastDateParseMatchesFormatter`, and say what that data contains.

"Ported" marks a test written for this table because nothing covered the case, or not all of it.

## Sync

### `SnapshotCaptureTests`

The core has no capture that compares rows with a file. An edit is stamped when it is made, so "now" of a pass became "the time of the edit" where a row says so; a delete, or a record new to an old file, is stamped by the pass. That is a ruled change (see "As built" in the spec), not a gap.

| Swift case | Covered by |
|---|---|
| `firstCaptureStampsDistantPast` | `sync/capture.rs::first_capture_stamps_distant_past` |
| `unchangedRowsKeepBaselineMeta` | `sync/capture.rs::unchanged_rows_keep_baseline_meta` |
| `editedRowIsStampedNow` | `sync/capture.rs::edited_row_is_stamped_when_it_is_edited` (the time of the edit) |
| `deletedRowBecomesTombstone` | `sync/capture.rs::deleted_row_becomes_tombstone` |
| `mergedTopicTombstoneCarriesTarget` | `sync/capture.rs::merged_topic_tombstone_carries_target` |
| `changedSettingIsStamped` | `sync/capture.rs::changed_setting_is_stamped` (the time of the edit) |
| `storeBackedSettingsComeFromTheirStores` | `sync/capture.rs::first_capture_stamps_distant_past` (day start hour and icon; they are settings like the others now) |
| `settingNewToAnExistingBaselineIsStampedNow` | `sync/capture.rs::setting_new_to_an_existing_baseline_is_stamped_now` |
| `removedGoalEntryBecomesTombstone` | `sync/capture.rs::removed_goal_entry_becomes_tombstone` |
| `heldBackTaskIsCarried` | `sync/capture.rs::what_the_views_do_not_show_is_carried` (the task in an unknown topic) |
| `tombstonesInBaselineAreCarried` | `sync/capture.rs::what_the_views_do_not_show_is_carried` (topics X and Z) |
| `captureAfterApplyIsUnchanged` | topics, tasks and sessions: `sync/capture.rs::what_the_views_do_not_show_is_carried`; settings, goals, icons, a done task with a deadline: `sync/capture.rs::capture_after_apply_is_unchanged` (ported) |
| `topiclessTaskSessionIsNotRestamped` | `sync/capture.rs::capture_after_apply_is_unchanged` (ported; such a task can only come from another Mac's file, as the import puts this Mac's own into "No topic") |
| `subMillisecondDatesDoNotRestamp` | `LegacyImportTests.firstPassAfterImportWritesTheBaselineBytes`. The core keeps whole milliseconds, so the fraction can only come in with the import. In the `legacy` fixture 23 of 26 sessions and 8 of 10 tasks have one, and the first pass has to write the earlier version's file to the byte, stamps included |
| `syncMillisIsIdempotent` | kept: `LegacyDefaultsTests.syncMillisIsIdempotent` |

### `SnapshotApplierTests`

| Swift case | Covered by |
|---|---|
| `insertsUpdatesAndDeletes` | `sync/apply.rs::inserts_updates_and_deletes`; the color: `sync/capture.rs::what_the_views_do_not_show_is_carried` compares whole records |
| `insertsTasksAndSessionsWithRelationships` | `sync/apply.rs::inserts_tasks_and_sessions_with_relationships` (a short break of its own length, read back field by field) |
| `movesTaskBeforeDeletingTopic` | `sync/apply.rs::moves_task_before_deleting_topic` |
| `runningTaskDeletedKeepsTimer` | `sync/apply.rs::running_task_deleted_keeps_timer`; the earlier session that stays without its task: `sync/merge.rs::session_of_dropped_task_loses_task` and, for the store, `sync/merge.rs::the_resolver_of_the_store_agrees_on_random_snapshots`; the notification: `SyncControllerTests.aTaskDeletedUnderTheTimerIsNotified` |
| `idleTaskDeletedClearsSelectionQuietly` | `sync/apply.rs::idle_task_deleted_clears_selection_quietly` |
| `settingsWrittenOnlyWhenDifferent` | `sync/apply.rs::settings_written_only_when_different` |
| `nullSettingRemovesValue` | `sync/apply.rs::null_setting_removes_value` |
| `goalHistoryReplaced` | `sync/apply.rs::goal_history_replaced` |
| `iconsUnionedAndSelected` | `sync/apply.rs::icons_unioned_and_selected` |
| `radioStationNotChangedWhilePlaying` | `sync/apply.rs::radio_station_not_changed_while_playing`; in the app: `SyncControllerTests.theRadioEffectIsSkippedWhilePlaying` |
| `radioStationAlreadySelectedIsNotReapplied` | `sync/apply.rs::radio_station_not_changed_while_playing` (its last step) |

### `SyncMergeTests` and `SyncResolveTests`

| Swift case | Covered by |
|---|---|
| `newerEditWins` | `sync/merge.rs::newer_edit_wins` |
| `newerDeleteBeatsOlderEdit` | `sync/merge.rs::newer_delete_beats_older_edit` |
| `newerEditBeatsOlderDelete` | `sync/merge.rs::newer_edit_beats_older_delete` |
| `tieBreaksOnDeviceID` | `sync/merge.rs::tie_breaks_on_device_id` |
| `recordsFromOneSideAreKept` | `sync/merge.rs::records_from_one_side_are_kept` |
| `settingsMergePerKey` | `sync/merge.rs::settings_merge_per_key` |
| `goalsMergePerDay` | `sync/merge.rs::goals_merge_per_day` |
| `iconsAreUnioned` | `sync/merge.rs::icons_are_unioned` |
| `oldTombstonesArePruned` | `sync/merge.rs::old_tombstones_are_pruned` |
| `resultCarriesIdentity` | `sync/merge.rs::result_carries_identity` |
| `taskInMergedTopicFollowsTarget` | `sync/merge.rs::task_in_merged_topic_follows_target` |
| `taskAddedOfflineToMergedTopicFollowsTarget` | `sync/merge.rs::task_added_offline_to_merged_topic_follows_target` |
| `mergeChainIsFollowed` | `sync/merge.rs::merge_chain_is_followed` |
| `mergeCycleCountsAsDeleted` | `sync/merge.rs::merge_cycle_counts_as_deleted` |
| `taskInDeletedTopicIsDropped` | `sync/merge.rs::task_in_deleted_topic_is_dropped` |
| `taskWithUnknownTopicIsHeldBack` | `sync/merge.rs::task_with_unknown_topic_is_held_back` |
| `taskWithoutTopicIsDropped` | `sync/merge.rs::task_without_topic_is_dropped` |
| `sessionOfDroppedTaskLosesTask` | `sync/merge.rs::session_of_dropped_task_loses_task` |
| `sessionKeepsLiveTask` | `sync/merge.rs::session_keeps_live_task` |
| `tombstonesAreNotResolved` | `sync/merge.rs::tombstones_are_not_resolved` |

### `SyncSnapshotTests`

The app no longer encodes or decodes a snapshot. The Swift codec lives on in `TuneNookTests/Support` for other tests.

| Swift case | Covered by |
|---|---|
| `roundTripsThroughJSON` | `sync/snapshot.rs::round_trips_through_json` and `every_field_has_its_key` |
| `encodingIsDeterministic` | `sync/snapshot.rs::encoding_is_deterministic` |
| `syncValueIsBarePrimitive` | `sync/snapshot.rs::sync_value_is_bare_primitive` |
| `winsUsesTimeThenDevice` | `sync/snapshot.rs::wins_uses_time_then_device` |
| `sameContentIgnoresMeta` | `sync/snapshot.rs::same_content_ignores_meta` |
| `largeSnapshotEncodesAndDecodesQuickly` | `sync/snapshot.rs::large_snapshot_encodes_and_decodes_quickly` (the same limits) |
| `datesKeepMillisecondWireFormat` | `sync/snapshot.rs::dates_keep_millisecond_wire_format` |
| `fastDateParseMatchesFormatter` | `sync/date.rs::fast_date_parse_matches_formatter`. The dates are spread evenly instead of at random, and the fast path is checked against the slow one. That both agree with Foundation rests on `tests/snapshot_golden.rs::dates_match_swift`: its data holds the five dates the Swift case named as Foundation writes them, and 814 texts as it reads them, but not the random ones |
| `missingSettingReadsDefault` | kept: `LegacyDefaultsTests.missingSettingReadsDefault`; for the store, `sync/snapshot.rs::missing_setting_reads_default` |
| `readWriteRoundTripsEachType` | reading, kept: `LegacyDefaultsTests.eachTypeIsReadAsItWasStored`; writing, `sync/snapshot.rs::read_write_round_trips_each_type` |

### `TopicMergerTests` and `SyncIDBackfillTests`

| Swift case | Covered by |
|---|---|
| `movesTasksAndSessions` | `store/topics.rs::moves_tasks_and_sessions` |
| `recordsMergeForSync` | `store/topics.rs::records_merge_for_sync`; in the file: `sync/capture.rs::merged_topic_tombstone_carries_target` |
| `runningTaskKeepsRunning` | `store/timer.rs::running_task_keeps_running` |
| `mergeIntoSelfThrows` | `store/topics.rs::merge_into_self_throws`; the Swift error: `CoreStoreTests.realFailuresAreStoreErrors` |
| `summaryCountsTasks` | kept: `MergeTopicSheetTests.summaryCountsTasks` |
| `newRowsGetDistinctIDs` | `store/mod.rs::ids_are_hyphenated_uuids_in_any_case` (two new IDs differ). Every new row takes its ID from `new_id`, and it is the primary key. SwiftData rows are no longer made |
| `backfillGivesDuplicatesFreshIDs` | kept: `LegacyTwinsTests.backfillGivesDuplicatesFreshIDs` |
| `backfillIsNoOpWhenUnique` | kept: `LegacyTwinsTests.backfillIsNoOpWhenUnique` |

`FirstSyncTests` keeps its cases. They run on the core through the app's own code and check the labels, which are Swift's.

## Stats

### `FocusStatsTests`

| Swift case | Covered by |
|---|---|
| `consecutiveDaysBuildStreak` | `stats/progress.rs::focus_stats::consecutive_days_build_streak` |
| `unfinishedTodayDoesNotBreakStreak` | `stats/progress.rs::focus_stats::unfinished_today_does_not_break_streak` |
| `missedDayResetsWithoutFreeze` | `stats/progress.rs::focus_stats::missed_day_resets_without_freeze` |
| `belowGoalCountsAsMissed` | `stats/progress.rs::focus_stats::below_goal_counts_as_missed` |
| `sevenDayStreakEarnsFreezeThatCoversMiss` | `stats/progress.rs::focus_stats::seven_day_streak_earns_freeze_that_covers_miss` |
| `freezesAreCapped` | `stats/progress.rs::focus_stats::freezes_are_capped` |
| `goalChangeDoesNotRewritePast` | `stats/progress.rs::focus_stats::goal_change_does_not_rewrite_past` |
| `heatmapLevels` | `stats/progress.rs::focus_stats::heatmap_levels` |
| `dayStartHourShiftsLateNightWork` | `stats/progress.rs::focus_stats::day_start_hour_shifts_late_night_work`, and kept for the calendar that stays in Swift: `FocusCalendarTests` |

### `EstimateStatsTests`

| Swift case | Covered by |
|---|---|
| `outcomeComparesActualWithEstimate` | `stats/estimates.rs::estimate_stats::outcome_compares_actual_with_estimate` |
| `eligibleSkipsUntimedTasksAndOlderOnes` | `stats/estimates.rs::estimate_stats::eligible_skips_untimed_tasks_and_older_ones` |
| `summaryAddsUpTasksAndOutcomes` | `stats/estimates.rs::estimate_stats::summary_adds_up_tasks_and_outcomes` |
| `emptySummaryHasNoRatio` | `stats/estimates.rs::estimate_stats::empty_summary_has_no_ratio` (the app shows the core's ratio) |
| `byGroupSplitsPerTopicAndSkipsTasksWithoutOne` | `stats/estimates.rs::estimate_stats::by_group_splits_per_topic_and_skips_tasks_without_one` |
| `biggestMissesAreWorstFirstAndSkipExactOnes` | `stats/estimates.rs::estimate_stats::biggest_misses_are_worst_first_and_skip_exact_ones` |
| `weeklyBucketsByWeekWithEmptyWeeks` | `stats/estimates.rs::estimate_stats::weekly_buckets_by_week_with_empty_weeks` |
| `weeklyUsesFocusDayForLateNightWork` | `stats/estimates.rs::estimate_stats::weekly_uses_focus_day_for_late_night_work` |
| `verdictDescribesTheRatio` | kept |

## Rewards, tasks, tools and launch

| Swift case | Covered by |
|---|---|
| `RewardsTests.unlocksSurviveLowerProgress` | `store/icons.rs::unlocks_survive_lower_progress` (ported, with the same 12 sessions and 3-day streak; the one of that name in `rewards.rs` has no store to lose icons from) |
| `RewardsTests.plainSessionGetsToast` | `rewards.rs::plain_session_gets_toast`; the task's title: `CoreStoreTests.aFollowUpLeavesOutAnUnknownIcon` |
| `RewardsTests.crossingGoalCelebratesOnce` | `rewards.rs::crossing_goal_celebrates_once` |
| `RewardsTests.streakMilestoneReplacesGoalMessage` | `rewards.rs::streak_milestone_replaces_goal_message` |
| `RewardsTests.unlockedIconIsCelebratedAsGiven` | an icon alone takes the place of the plain toast: `stats/progress.rs::each_session_of_one_tick_has_its_own_follow_up`. An icon the app doesn't know is now left out instead: `CoreStoreTests.aFollowUpLeavesOutAnUnknownIcon` |
| `TaskGroupsTests` (4 cases) | kept under their names in `TaskBoardTests`, on the core |
| `HistoryToolsTests.progressMatchesFocusProgress` | renamed: `HistoryToolsTests.progressCountsTodayAgainstItsGoal` |
| `SettingsToolsTests.updateWritesTheSameKeysTheUIReads` | renamed: `SettingsToolsTests.updateReachesTheSettingsWindow` |
| `SettingsToolsTests.goalGoesThroughGoalStore` | renamed: `SettingsToolsTests.goalReachesTheSettingsWindow` |
| `SettingsToolsTests.oneBadFieldChangesNothing` | kept, with more fields |
| `TopicTaskToolsTests.listTasksOrderMatchesTopicOrdering` | renamed: `TopicTaskToolsTests.listTasksSortsOpenByCreationAndDoneByCompletion` |
| `TopicTaskToolsTests.wrongKindIdsNeverHitCollidingRows` | renamed: `TopicTaskToolsTests.wrongKindIdsAreNotFound` |
| `TimerEngineTests.unknownTimeZoneFallsBackToUTC` | changed on purpose: an unknown zone uses its fixed offset, `locale.rs::unknown_names_use_the_fixed_offset` and `store/timer.rs::the_cycle_follows_the_days_of_the_locale` |

One more case was added and deleted within the stack: `AppLaunchTests.aSwiftDataStoreThatCannotOpenShowsTheErrorScreen`. The app no longer opens such a store at launch. For the store it does open there is `AppLaunchTests.theStoreThatCannotOpenShowsTheErrorScreen`, and for the old one `importFailureShowsOnlyTheErrorScreen` and the failures in `LegacyImportTests`.
