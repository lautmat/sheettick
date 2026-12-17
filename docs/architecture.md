# Architecture

```mermaid
flowchart LR
  subgraph W["Windows app (Flutter)"]
    WU["UI"] --> WD[("SQLite + FTS5")]
    WD --> WS["Sync engine"]
    WN["Toast reminders, tray, global hotkey"] --- WD
  end
  subgraph A["Android app (Flutter)"]
    AU["UI, widgets, share target, QS tiles"] --> AD[("SQLite + FTS5")]
    AD --> AS["Sync engine (WorkManager)"]
    AN["Exact-alarm reminders"] --- AD
  end
  WS <-->|"Sheets API v4, batched"| G[("Google Sheet")]
  AS <-->|"Sheets API v4, batched"| G
  WS -.->|"modifiedTime check"| DR["Drive API"]
  AS -.-> DR
  G --- AT["Drive folder: attachments"]
  G -.- GS["Optional Apps Script jobs"]
  GW["Garmin watch app (Connect IQ)"] -.->|"via Garmin Connect, HTTPS"| GS
```

The Garmin watch app (`garmin/`) is not a sync client. It reads today's tasks and completes simple ones through the
Apps Script watch endpoint, which writes the Sheet under the same row rules (see `garmin/README.md`).

## Components
| Component | Responsibility |
| --- | --- |
| `core/db` | drift schema mirroring `sheet-schema.md`, plus local bookkeeping columns; FTS5 index on title/content. |
| `core/auth` | Google sign-in. Android: Google Sign-In. Windows: desktop OAuth loopback (`googleapis_auth`), refresh token in Windows Credential Manager. |
| `core/sheets` | Thin typed client over Sheets v4 + Drive v3: batchGet, batchUpdate, append, bootstrap. |
| `core/sync` | The algorithm in `sync-protocol.md`. Pure Dart, unit-tested with a fake Sheets backend. |
| `core/parse` | Quick-add parser: dates ("fri 3pm", "tomorrow", "every 2 weeks"), `#tag`, `^list`, `!priority`. English + French. |
| `core/recurrence` | RRULE expansion, next occurrence, repeat-from-completion. |
| `core/reminders` | Computes reminder instants and the daily alert, and schedules platform notifications. |
| `features/*` | UI per feature. |

## Google Cloud setup (one-time, by the user)
- One Cloud project with Sheets API and Drive API enabled.
- OAuth consent screen: **Internal** if the account is Google Workspace, otherwise **External, In production**
  (avoids the 7-day refresh-token expiry of Testing mode). Only scope: `drive.file` (non-sensitive, no verification).
- OAuth clients: one **Desktop** client (Windows), one **Android** client (package name + signing SHA-1).

## Notifications
Reminders and the daily alert are **one plan** (`planNotifications`), because the scheduler cancels whatever the plan
does not hold.
- **Daily alert**: off by default, set per device (account menu, default 08:00, stored in `device_state`). It counts the
  tasks the Today list would show (due that day, and overdue), names the first five, and is left out on a day with none.
  30 days are planned ahead from the tasks as they are, so Android shows it with the app closed. Every task change plans
  them again; with the app unopened and nothing changing for 30 days, they run out. On Windows it needs the running app.
  On a closed phone its content is only as current as the last background sync.
- **Buttons** on a reminder: Done, Tomorrow and Snooze. Android has room for three, so it offers the 1 hour snooze only;
  Windows offers 10 minutes and 1 hour. Tomorrow never moves a task that is already dated tomorrow or later. With the
  app closed, Android plans the notifications again at once, then syncs when there is a network. The daily alert has no
  buttons and its own Android channel.

## Platform notes
- **Windows**: app keeps running in the tray so reminders fire; starts with Windows; global hotkey opens quick add.
  Built in `core/desktop` over `window_manager`, `tray_manager` and `hotkey_manager` (the releases from before the
  `nativeapi` rewrite, so no native code is built for Android):
  - Closing the window hides it; the tray menu has Open, Sync now and Quit, and a click on the icon opens the window.
  - The hotkey is set in `core/desktop/hotkey_config.dart` (Ctrl+Alt+N). It shows the window, closes any page open on
    top of the list, goes back to the list the add bar belongs to (a smart list has none) and focuses the add bar.
  - "Start with Windows" (the Windows button in the app bar) writes a per-user `Run` registry value with `reg.exe`
    (`core/desktop/startup_entry.dart`), no package. Windows then starts the app with `--minimized`, so it stays in
    the tray.
- **Android**: `SCHEDULE_EXACT_ALARM`/`USE_EXACT_ALARM` + `POST_NOTIFICATIONS`; ask to ignore battery optimization;
  home-screen widgets via `home_widget`; share target and `PROCESS_TEXT` intent filter.
- **Clipboard paste into notes** (both platforms): the notes field intercepts Paste and asks the host app over
  `com.lmathieu.sheettick/clipboard` for copied files (`CF_HDROP` on Windows, content URIs copied to the cache on
  Android), text and images (PNG clipboard format or `CF_DIB`, re-encoded to PNG by `core/attachments/clipboard_bridge.dart`).
  Pasted files and images are ordinary attachments, synced to Drive like attached ones.
- **Files dropped on the window** (Windows): the runner accepts `WM_DROPFILES` (a copy: the source keeps its files) and
  pushes the paths to Dart over `com.lmathieu.sheettick/drop`; the open task page (`features/tasks/drop_target.dart`)
  attaches them and inserts their references in the notes at the caret. With no task open, a snackbar says to open one.
- **Attachment cache** (`<app support>/attachments/<id>/`): after a sync cycle the cache is pruned (`core/attachments/attachment_prune.dart`):
  folders of tombstoned attachments past a 24 h grace period (Undo lives seconds) and folders with no attachment row
  at all. Attachments of tasks in the Trash are kept, since restoring the task brings them back.
