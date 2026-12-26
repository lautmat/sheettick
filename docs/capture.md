# Capture tab writer contract (`capture`)

The `capture` tab lets external tools create SheetTick tasks by **appending a single row** without generating UUIDs, tracking sync versions, or touching the `tasks` tab directly.

## Layout

Header row (`capture!A1:E1`, schema version `4`):

| Column | Name | Type | Required | Description |
| --- | --- | --- | --- | --- |
| `A` | `text` | text | Yes | Task text in SheetTick quick-add syntax (English or French dates, `^list`, `#tag`, `!priority`, repeats). Rows with empty `text` are ignored. |
| `B` | `source` | text | No | Free-form identifier of the writer (e.g., `gmail`, `homeassistant`, `form`, `claude`). Kept on the `capture` row for auditability. |
| `C` | `created_at` | timestamp | No | UTC ISO 8601 timestamp (`2026-12-07T08:15:00Z`) when captured. Relative dates like `tomorrow` are evaluated against this moment in the pulling device's timezone (or the sync clock if blank). |
| `D` | `taken` | boolean | No | Leave blank or `FALSE` when appending. Do not write to it from external tools. |
| `E` | `note` | markdown | No | Optional Markdown note copied into the created task's `content` field. Four-column writers appending to `capture!A:D` remain compatible. |

## Rules for writers

1. **Append only.** Always append new rows after the last row (`values.append` with `INSERT_ROWS` or `sheet.appendRow([...])`).
2. **Never edit, sort, or delete existing rows.** Row numbers must remain stable while rows are claimed and processed.
3. **Leave `taken` empty or `FALSE`.** Setting `taken` yourself prevents the row from being imported.
4. **No task defaults override.** Dates are only set if present in `text`; otherwise the task stays undated in the Inbox (or `^list` if `text` names an existing list). Unrecognized `#tag` names create the tag automatically.

## How SheetTick processes rows (and handles concurrent devices)

When any SheetTick device runs a sync cycle:
1. It reads untaken rows whose `text` is non-empty.
2. It derives a deterministic UUID v5 task ID from `(row_number, text, source, created_at)` and checks the `tasks` tab so an already-created task is never duplicated.
3. To prevent two devices pulling at the exact same moment from both creating a task, each claiming device writes a short-lived claim (`claim:<deviceId>|<utcTimestamp>`) to the row's `taken` cell and re-reads it:
   - Only the device whose claim won creates and pushes the task (parsing `text` via `parseQuickAdd` + `createQuickAddTask`), then overwrites `taken` with `TRUE`.
   - The other device sees the active claim (or `TRUE`) and backs off cleanly.
   - If a device crashes mid-claim, a claim older than 2 minutes is automatically retried on the next sync.
4. Processed rows are marked `taken = TRUE` and are **never deleted** by the app.

## Example writers

### 1. Google Apps Script (e.g., starred Gmail or webhook)
```javascript
function appendCapture(text, source) {
  var sheet = SpreadsheetApp.getActive().getSheetByName('capture');
  sheet.appendRow([text, source, new Date().toISOString(), false]);
}
```

### 2. Sheets API v4 / Home Assistant / MCP connector
Append to range `capture!A:D` with `valueInputOption=USER_ENTERED` (or `RAW`):
```json
{
  "values": [
    ["Replace furnace filter in 3 days #home !medium", "homeassistant", "2026-12-07T09:00:00Z", false]
  ]
}
```

### 3. Quick-add examples
- `"Pay electricity bill fri 10am #bills !high"` → Inbox, Friday 10:00, `#bills`, high priority
- `"Buy milk ^Groceries"` → `Groceries` list (falls back to Inbox if no such list exists)
- `"Backup server every sunday"` → weekly repeating task on Sunday
