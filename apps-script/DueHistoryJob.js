// Scheduled job that records task `due_at` changes into the `due_history` tab.
// Runs every 6 hours (4 times a day max). Logic lives in `DueHistory.js` (tested from Node).

/** Run by the 6-hour time-based trigger. */
function trackDueHistory() {
  var lock = LockService.getScriptLock();
  if (!lock.tryLock(30000)) throw new Error('Another due_history job is running');
  try {
    var tasks = readTasks_();
    var store = PropertiesService.getScriptProperties();
    var props = store.getProperties();
    var loaded = unpackDueState(props);
    var diff = diffDueDates(tasks.rows, loaded.state, loaded.initialized, Date.now());

    if (diff.events.length > 0) {
      var sheet = ensureDueHistorySheet_(SpreadsheetApp.getActive());
      var startRow = sheet.getLastRow() + 1;
      var numRows = diff.events.length;
      // Keep date/timestamp/text columns as plain text so Sheets never turns them into date serials.
      sheet.getRange(startRow, 1, numRows, 5).setNumberFormat('@');
      sheet.getRange(startRow, 7, numRows, 1).setNumberFormat('@');
      sheet.getRange(startRow, 1, numRows, DUE_HISTORY_HEADER.length).setValues(diff.events);
      SpreadsheetApp.flush();
    }

    var packed = packDueState(diff.nextState);
    store.setProperties(packed.entries, false);
    Object.keys(props).forEach(function (key) {
      if (key.indexOf(DUE_STATE_CHUNK_PREFIX) === 0) {
        var idx = Number(key.slice(DUE_STATE_CHUNK_PREFIX.length));
        if (isFinite(idx) && idx >= packed.count) store.deleteProperty(key);
      }
    });

    console.log(
      'due_history: initialized=' + loaded.initialized +
      ', tracked=' + Object.keys(diff.nextState).length +
      ', logged=' + diff.events.length
    );
  } finally {
    lock.releaseLock();
  }
}

/**
 * Run once by hand from the script editor (Extensions -> Apps Script):
 * installs a 6-hour trigger (4 times a day max), creates the `due_history` tab if missing,
 * and seeds the baseline state immediately.
 */
function installDueHistoryTrigger() {
  ScriptApp.getProjectTriggers()
    .filter(function (t) { return t.getHandlerFunction() === 'trackDueHistory'; })
    .forEach(function (t) { ScriptApp.deleteTrigger(t); });
  ScriptApp.newTrigger('trackDueHistory').timeBased().everyHours(6).create();
  ensureDueHistorySheet_(SpreadsheetApp.getActive());
  trackDueHistory();
}

function ensureDueHistorySheet_(ss) {
  var sheet = ss.getSheetByName(DUE_HISTORY_TAB);
  var created = false;
  if (!sheet) {
    sheet = ss.insertSheet(DUE_HISTORY_TAB);
    created = true;
  }
  if (sheet.getLastRow() === 0) {
    var headerRange = sheet.getRange(1, 1, 1, DUE_HISTORY_HEADER.length);
    headerRange.setValues([DUE_HISTORY_HEADER]);
    if (created) {
      headerRange.setFontWeight('bold');
      sheet.setFrozenRows(1);
    }
  }
  return sheet;
}
