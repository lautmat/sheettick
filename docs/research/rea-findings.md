# REA findings: TickTick internals

Analysis done on 2026-10-19 with [REA](https://rea.tools/) (`rea-agents` 6.7.0), static only (nothing was executed).

## Windows: TickTick.exe 4.0.8.0 (Dec 2021)
- .NET Framework 4.5.2 WPF, x64. SHA-256 `140a6937a04a2d08af9d3917a962e8619c23a3d1ece56f45222bb2eec3ffc19d`.
- 6,295 types, 32,922 methods, 187 XAML views, 52 DAOs (SQLite tables), 122 API endpoints in 25 groups, 17 themes.
- Modules (types): Calendar 41, Habit 30, Config 28, Time pickers 22, Task list 22, Pomodoro 17, Search 17, Tag 15,
  Widget 14, Print 14, Markdown editor 14, Filter 13, Detail 13, Quick add 11, Kanban 10, Lock 4, Eisenhower 3.
- Libraries: Ical.Net (RRULE), SmartDateDLL (natural-language dates), CommonMark + AvalonEdit (Markdown),
  NHunspell (spell check), NHotkey (global hotkeys), WebSocket4Net (push), sqlite3, KotlinMultiplatformAll.dll
  (business logic shared with Android via Kotlin Multiplatform).
- **Sync design**: local SQLite; each row has `etag` + `syncStatus`; `SyncService` commits dirty rows in batches
  (`/api/v2/batch/task`, `/project`, `/tag`, `/filter`, `/pomodoro`…), then pulls from a saved checkpoint;
  WebSocket `wss://wss.ticktick.com/pc` only signals "need sync".
- Model fields (REA `inspect-managed-members --type`): `TaskModel` 54 fields (projectId, parentId, priority, title,
  content, isAllDay, repeatFlag, reminders, startDate, dueDate, timeZone, isFloating, tags, sortOrder, columnId,
  exDates, repeatFrom, pinnedTime, kind, status, completedTime, etag…), `HabitModel` 27, `ProjectModel` 25,
  `PomodoroModel` 12, `HabitCheckInModel` 9, `TaskDetailItemModel` (checklist) 11, `FilterModel` 11.

## Android: com.ticktick.task 8.2.2.0 (build 8220, 26 Sep 2026)
- From the APKMirror bundle (SHA-256 `0ec607a486c29e50f0f575d6d98665875c35a3739fae720ef9ef383771e5a19d`), `base.apk` analyzed
  with REA's JADX provider (jadx-headless-mcp 0.7.1, JDK 21). Min SDK 26, target SDK 37.
- 23,285 classes (6,450 TickTick), 253 activities, 55 services, 53 receivers. Kotlin, classic Views, greenDAO, obfuscated.
- **27 widget providers**: list 4×4, scrollable, undone count, quick add, completion, today calendar, 3-day, week, grid,
  grid-week, habit (single/week/month/progress 2×2, 4×2), Pomodoro, single timer, daily focus, focus distribution
  (2×2, 4×2, 4×4), Eisenhower matrix, countdown list, single countdown, class timetable, Google Tasks large.
- Capture: 2 Quick Settings tiles (quick add, voice add), Quick Ball overlay service, share target (`SEND`,
  `SEND_MULTIPLE`), `PROCESS_TEXT` action, voice recorder + AI transcription, ML Kit document scanner.
- Reminders: exact alarms, full-screen intents, "annoying alert" (constant reminder), geofence location reminders.
- Focus: Pomodoro/stopwatch foreground services, floating timer window, full-screen timer, flip-to-focus, named timers.
- Watches: Wear OS, Huawei, Honor, Xiaomi, Vivo. AI assistant in a WebView with a JS bridge (115 classes).
- New entities vs 2021: `Countdown` (types countdown/anniversary/birthday/holiday, count-up, lunar calendar, 8 styles,
  ignoreYear, showAge, daysOption), `Timer` (name, type, objType task/habit, objId, pomodoroTime),
  `Location` (lat, lng, radius, transitionType), `Habit` adds `currentStreak`, `maxStreak`, `exDates`.

## Note
TickTick's own APK link (`download.ticktick.app/download/apk/gnotes.apk`) serves GNotes (`org.dayup.gnotes` 1.8.4.5),
not TickTick.

---

## Android targeted pass: settings, preference keys, and recurrence (#80)

Follow-up pass run on `com.ticktick.task` 8.2.2.0 (`base.apk` from the APKMirror bundle) using `rea-agents` `7.0.0` + `jadx-headless-mcp` `0.8.0` (`JDK 21.0.13.1`, `Node 22.23.5`, static only).

### 1. Android settings screens (`com.ticktick.task.activity.preference.*`)

Main settings entry (`TickTickPreferenceCompat`) splits top-level items across seven groups (`Navigation Bar`, `Appearance`, `Date & Time`, `Sounds & Notifications`, `Widgets`, `AI Features`, `More Settings`) and hosts sub-fragments:

- **Date & Time (`DateAndTimePreferenceFragment`):** Start of week (`prefkey_start_week`), first week of year rule (`first_start_week`), time format (`time_format`: system / 12h / 24h), automatic time zone (`prefkey_auto_timezone`), week numbers, holiday calendar (`prefkey_holiday`), lunar / alternative calendars (`prefkey_lunar`, `prefkey_lunar_show`, `alternativeCalendar`).
- **Sounds, Reminders & Notifications (`SoundReminderAndNotificationPreferencesFragment`, `AdvanceReminderSettingFragment`, `NotificationAndStatusBarPreferences`, `DailyReminderTimeActivity` / `DailyReminderTimeFragment`):** Ringtone & per-priority ringtone (`prefkey_set_priority_reminder_ringtone`, `prefkey_notification_custom_ringtone`), vibration (`prefkey_notification_vibrate`, `vibrate_config`, `prefkey_short_vibrate_enable`), completion sound chooser (`prefkey_completion_task_sound`), persistent status bar & lock-screen status bar (`prefkey_notification_ongoing`, `prefkey_show_status_bar_on_lock_screen`), Do Not Disturb override (`prefkey_override_not_disturb_priority`), continuous/"annoying" alert & draw-over-apps (`reminder`, `reminder_annoying_alert`, `prefkey_android_6_alert_mode`), daily summary time (`prefkey_notification_daily_summary`, `daily_reminder_time`, default `09:00` via `SettingsPreferencesHelper.getAllDayReminder`), calendar/email/WeChat reminder gates (`prefkey_calendar_reminder_enabled`, `general_conf`, `prefkey_wechat_reminder`).
- **Task Defaults & Quick Add (`TaskDefaultsPreferenceFragment`, `TaskDefaultTimeDurationFragment`, `TaskDefaultTimeDurationCustomFragment`, `TaskDefaultReminderSetFragment`, `TaskQuickAddPreferenceFragment`, `SmartRecognitionPreferenceFragment`):** Default list, default due date (`defaultStartDate`), default priority (`defaultPriority`), default reminders for timed & all-day tasks (`defaultReminders`, `defaultADReminders`), default duration (`defaultTimeDuration`) & time mode (`defaultTimeMode`), default position when adding (`defaultToAdd`), overdue task position, smart date recognition (`prefkey_enable_date_parsing`) and removing parsed date tokens (`remove_date_text_in_tasks`), URL parsing (`prefkey_url_parsing`), quick-add bar / floating Quick Ball / clipboard capture (`prefkey_quick_add_show`, `prefkey_quick_ball`, `prefkey_add_via_clipboard`, `prefkey_process_text`).
- **Gestures, Detail View & Templates (`MoreSettingsPreferencesFragment`, `CustomSwipePreferenceFragment`, `TaskDetailPagePreference`, `TaskTemplatePreferenceFragment`, `ShortcutPreferences`, `WidgetsActivity`):** Four directional swipe slots (`prefkey_short_swipe_left_to_right`, `prefkey_long_swipe_left_to_right`, `prefkey_short_swipe_right_to_left`, `prefkey_middle_swipe_right_to_left`, `prefkey_long_swipe_right_to_left`), task detail customization (`taskDetailConfig`), task templates, launcher shortcuts (`prefkey_shortcuts`), quick-add FAB position (`prefkey_quick_add_btn_position`).
- **Appearance, Privacy, Attachments & Modules (`ChooseAppearanceActivity`, `CustomThemeActivity`, `ThemePreviewActivity`, `LockPatternPreferencesFragment`, `UploadDownloadAttachmentPreferencesFragment`, `MoreAdvanceSettingsPreferenceFragment`, `DataImportPreferencesFragment`, `PomodoroPreference`, `PomodoroFocusPreference`, `HabitPreference`, `AiFeaturePreference`):** Light/dark & auto dark switch (`prefkey_theme`, `auto_switch_dark_mode`, `dark_mode_theme`), OLED `anti_burn_in`, custom card alpha / image blur & `appIcon`, pattern/fingerprint app lock (`sublock_enable`, `sublock_patternlock`, `prekey_fingerprint`), mobile-data upload/download confirmation (`prefkey_use_mobile_data_upload_attachment`, `prefkey_use_mobile_data_download_attachment`), app icon badge count (`prefkey_app_badge_count`), back-button exit confirmation (`prefkey_warn_quit`), Pomodoro focus & habit settings, watch sync toggles (`send_data_to_{huawei,vivo,xiaomi}_wear`).

### 2. Preference key stores

Keys live in three stores inside the APK:

- **`SharedPreferences` keys (`com.ticktick.task.constant.Constants$PK`, 361 constants; backed by `SettingsPreferencesHelper` & `OldSettingsPreferenceHelper`):** Device/local UI switches, swipe slots, notification channels, ringtones, badges, quick-add bar/ball, time zone tracking (`app_last_time_zone`), swipe/detail/widget flags, and wearable bridges.
- **Synced preference documents (`com.ticktick.kernel.preference.impl.PreferenceKey`, 29 constants + `MMKVStore`):** Cross-device synced preference objects (`general_conf`, `reminder`, `reminder_details_visibility`, `quickAddConfig`, `taskDetailConfig`, `task_notification_buttons`, `mobileTabBars`, `smartProjectsOption`, `summaryTemplates`, `focusConf`, `matrix`, `timeline`, `timetable`, `countdownConf`, `alternativeCalendar`, `calendarConfig`, `anti_burn_in`).
- **App config flags (`com.ticktick.kernel.appconfig.impl.AppConfigKey`, 123 constants):** Client-wide toggles & caches (`time_format`, `overdue_by_time`, `completed_style`, `copy_task_keep_subtask_status`, `show_project_color`, `task_focus_chip_enabled`, `smart_list_sort_options_1`, `vibrate_config`).

### 3. Settings items vs `docs/roadmap.md`

Already shipped or tracked on `docs/roadmap.md`:
- **Already implemented in SheetTick:** Daily alert time & toggle (`#67`), swipe actions (`#69`), task defaults (`#70`), dark/light theme (`#37`), quick-add smart date parsing (`#30`) & Android `SEND`/`PROCESS_TEXT` (`#120`), Android widgets / Quick Settings tile / voice input (`#121`), Drive attachments (`P3`).
- **On roadmap (`P2` / `P3` / `Later`):** App badge / icon polish & custom themes / app lock / continuous & full-screen reminders (`P3`); habits, Pomodoro focus settings, countdowns, calendar overlay, Quick Ball overlay, Wear OS (`Later`).
- **Not on `docs/roadmap.md`:**
  - 12h vs 24h explicit time-format override (`time_format`) and configurable first-week-of-year (`first_start_week`, first day of week `prefkey_start_week`).
  - Completion sound picker (`prefkey_completion_task_sound`), per-priority custom ringtones, lock-screen / persistent status bar notification toggles (`prefkey_show_status_bar_on_lock_screen`, `prefkey_notification_ongoing`), DND override (`prefkey_override_not_disturb_priority`).
  - Toggle to keep or strip parsed date tokens (`remove_date_text_in_tasks`) and URL parsing toggle (`prefkey_url_parsing`), mobile-data attachment upload/download warnings, confirm-on-exit (`prefkey_warn_quit`), clipboard task capture prompt (`prefkey_add_via_clipboard`).
  - OLED `anti_burn_in`, custom background transparency/blur, custom app launcher icon (`appIcon`).
  - Third-party regional ecosystem hooks (WeChat reminder, Huawei/Honor/Vivo/Xiaomi watch bridges, Gugu print).

### 4. Next-occurrence & all-day dates (`inspect-android-method`) vs `app/lib/core/tasks/recurrence.dart`

Inspected via `rea inspect-android-method` on `g8.b` (`RecurrenceGenerator`: `k#0`, `m#0`, `d#0`, `b#0`, `c#0`, `a#0`, `e#0`, `h#0`), `g7.j` (`b#0`, `c#0`), `g8.d` (`f#0`, `d#0`, `j#0`, `l#0`), `TaskRepeatAdapterModel` (`getCompletedTime#0`, `getStartDate#0`), `RepeatInstanceDataService.generateRepeatInstances#0`, `RRuleUtils.switchRepeatFrom#0`, `TaskHelper` (`getTaskEndTime#0`, `hasFutureRepeatTask#0`, `decreaseRepeatCount#0`, `calculateRepeatReminders#0`, `generateRRuleWhenDateChanged#0`), and `TaskEditFromCurrentHandler.reCalculateRepeatCount#0`.

Key differences from SheetTick (`app/lib/core/tasks/recurrence.dart` and `app/lib/core/tasks/task_dates.dart`):

1. **All-day storage convention (end-exclusive timestamp vs inclusive wall date):** TickTick Android stores an all-day `dueDate` at next-day `00:00` (`TaskHelper.getTaskEndTime` subtracts `86_400_000` ms when `isAllDay == true`), and computes RRULE expansion in `g8.b` through timezone-normalized calendar objects (`com.ticktick.task.b`, `Etc/GMT`). SheetTick stores all-day `due_at` as an inclusive `YYYY-MM-DD` string with `tz = null`, interpreted in the device's local zone at read time (`TaskDates.fromRow`).
2. **`repeatFrom == "1"` (`COMPLETION`) strips `BYDAY` / `BYMONTHDAY` / `BYMONTH`:** Both `g8.b.k#0` (at expansion time) and `RRuleUtils.switchRepeatFrom#0` (when toggling repeat mode) clear `BYDAY`, `BYMONTHDAY`, and `BYMONTH` (and `YEARLY` resets sub-selectors) when `repeatFrom == "1"`. SheetTick now matches this in `nextOccurrence` (`app/lib/core/tasks/recurrence.dart`), stripping pinned schedule selectors (`BYDAY`, `BYMONTHDAY`, `BYMONTH`, `BYSETPOS`, `BYYEARDAY`, `BYWEEKNO`) when `RepeatFrom.completion` is used while preserving `due`'s time-of-day (matching `g8.b.d#0`).
3. **`repeatFrom == "2"` & missed-due advance vs strict forward advance:** `g8.b.k#0` distinguishes `"0"` (`DUE`), `"1"` (`COMPLETION`, with `TaskRepeatAdapterModel.getCompletedTime#0` defaulting `null` to `now` and `RepeatInstanceDataService` skipping future virtual instances), and `"2"` (time-zone-resolved anchor via `repeatFrom == "2"`). For `DUE` completion (`RepeatFrom.due`), SheetTick always advances after `max(due, completedWall)` so finishing an overdue repeating task never spawns already-overdue occurrences.
4. **`COUNT` interaction with skipped `ex_dates` and iteration cap:** `g8.b.k#0` decrements remaining `COUNT` for dates earlier than `limitBegin` and for excluded `exDates` when `ignoreExDates == false`, capping at `3000` iterations (`g8.b.k#0` vs SheetTick's `_maxLooked = 2000`). SheetTick keeps `COUNT` tied strictly to completed occurrences (`COUNT - 1`) while skipping `ex_dates` without burning `COUNT`.
5. **Non-Gregorian `ERULE` and regional workday/holiday skips:** `g8.b.k#0` delegates non-Gregorian rules (`ERULE` Chinese Lunar, Hebrew, Islamic variants) and workday/holiday filters to dedicated iterators (`g7.*`). SheetTick handles standard RFC 5545 `RRULE` only; unparseable/custom `ERULE` strings return `null` from `parseRrule` cleanly.
