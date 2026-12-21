// Pure helpers for tracking task `due_at` changes in a `due_history` tab.
// No Apps Script services in here, so `node --test apps-script/test/*.test.js` can run them.
// All private helpers use a `due` prefix to avoid colliding with `Today.js` / `Retention.js`
// in Apps Script's shared global scope.

var DUE_HISTORY_TAB = 'due_history';
var DUE_HISTORY_HEADER = ['recorded_at', 'task_id', 'title', 'old_due_at', 'new_due_at', 'delta_days', 'kind'];
var DUE_STATE_COUNT_KEY = 'due_history_chunks';
var DUE_STATE_CHUNK_PREFIX = 'due_history_chunk_';
var DUE_STATE_CHUNK_SIZE = 7000;

var DUE_DAY_MS_ = 24 * 3600 * 1000;
var DUE_DATE_ONLY_RE_ = /^(\d{4})-(\d{2})-(\d{2})$/;
var DUE_DATE_TIME_RE_ = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?\s*(Z|[+-]\d{2}(?::?\d{2})?)?$/;

function dueText_(value) {
  return typeof value === 'string' ? value.trim() : '';
}

function dueIsTrue_(value) {
  return value === true || String(value).trim().toUpperCase() === 'TRUE';
}

function dueFormatUtc_(ms) {
  return new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

function dueOffsetMinutes_(text) {
  if (!text) return null;
  if (text === 'Z') return 0;
  var sign = text[0] === '-' ? -1 : 1;
  var digits = text.slice(1).replace(':', '');
  return sign * (+digits.slice(0, 2) * 60 + (digits.length >= 4 ? +digits.slice(2, 4) : 0));
}

function dueParse_(value) {
  var text = dueText_(value);
  if (!text) return null;
  var m = DUE_DATE_ONLY_RE_.exec(text);
  if (m) {
    var year = +m[1], month = +m[2], day = +m[3];
    var dayMs = Date.UTC(year, month - 1, day);
    var check = new Date(dayMs);
    if (check.getUTCFullYear() !== year || check.getUTCMonth() !== month - 1 || check.getUTCDate() !== day) {
      return null;
    }
    return { dayMs: dayMs, wallMs: dayMs, offset: null, dateOnly: true };
  }
  m = DUE_DATE_TIME_RE_.exec(text);
  if (!m) return null;
  var y = +m[1], mo = +m[2], d = +m[3], h = +m[4], mi = +m[5], s = +(m[6] || 0);
  if (h > 23 || mi > 59 || s > 59) return null;
  var wallMs = Date.UTC(y, mo - 1, d, h, mi, s);
  var back = new Date(wallMs);
  if (back.getUTCFullYear() !== y || back.getUTCMonth() !== mo - 1 || back.getUTCDate() !== d) {
    return null;
  }
  return {
    dayMs: Date.UTC(y, mo - 1, d),
    wallMs: wallMs,
    offset: dueOffsetMinutes_(m[7]),
    dateOnly: false,
  };
}

/**
 * Classifies a change between two `due_at` strings (trimmed).
 * Returns `{ kind, deltaDays }` where `kind` is one of:
 *   'scheduled', 'cleared', 'postponed', 'pulled_in', 'changed'
 * and `deltaDays` is an integer day difference (new - old) or '' when not applicable.
 */
function classifyDueChange(oldDue, newDue) {
  var prev = dueText_(oldDue);
  var next = dueText_(newDue);
  if (prev === '' && next !== '') return { kind: 'scheduled', deltaDays: '' };
  if (prev !== '' && next === '') return { kind: 'cleared', deltaDays: '' };

  var a = dueParse_(prev);
  var b = dueParse_(next);
  if (!a || !b) return { kind: 'changed', deltaDays: '' };

  var deltaDays = Math.round((b.dayMs - a.dayMs) / DUE_DAY_MS_);
  if (deltaDays > 0) return { kind: 'postponed', deltaDays: deltaDays };
  if (deltaDays < 0) return { kind: 'pulled_in', deltaDays: deltaDays };

  // Same calendar day.
  if (!a.dateOnly && !b.dateOnly) {
    var bothHaveOffset = a.offset !== null && b.offset !== null;
    var aCmp = bothHaveOffset ? a.wallMs - a.offset * 60000 : a.wallMs;
    var bCmp = bothHaveOffset ? b.wallMs - b.offset * 60000 : b.wallMs;
    if (bCmp > aCmp) return { kind: 'postponed', deltaDays: 0 };
    if (bCmp < aCmp) return { kind: 'pulled_in', deltaDays: 0 };
  }
  return { kind: 'changed', deltaDays: 0 };
}

/**
 * Diffs currently open, undeleted tasks against the previously saved `{ taskId: dueAt }` map.
 * When `initialized` is false, seeds `nextState` and emits no events.
 */
function diffDueDates(taskRows, prevState, initialized, nowMs) {
  var prev = prevState || {};
  var recordedAt = dueFormatUtc_(nowMs);
  var nextState = {};
  var events = [];

  for (var i = 0; i < (taskRows || []).length; i++) {
    var row = taskRows[i];
    if (!row) continue;
    var id = row.id === null || row.id === undefined ? '' : String(row.id).trim();
    if (!id) continue;
    if (dueIsTrue_(row.deleted)) continue;
    if (row.status === '' || row.status === null || row.status === undefined) continue;
    if (Number(row.status) !== 0) continue;

    var currentDue = dueText_(row.due_at);
    nextState[id] = currentDue;

    if (!initialized) continue;
    if (!Object.prototype.hasOwnProperty.call(prev, id)) continue;

    var oldDue = dueText_(prev[id]);
    if (oldDue === currentDue) continue;

    var change = classifyDueChange(oldDue, currentDue);
    var title = String(row.title === null || row.title === undefined ? '' : row.title)
      .replace(/\s+/g, ' ')
      .trim();

    events.push([recordedAt, id, title, oldDue, currentDue, change.deltaDays, change.kind]);
  }

  return { events: events, nextState: nextState };
}

/**
 * Serializes the `{ taskId: dueAt }` map into chunked ScriptProperties entries.
 * Always writes at least 1 chunk so `DUE_STATE_COUNT_KEY` unambiguously marks initialized state.
 */
function packDueState(state, chunkSize) {
  var size = chunkSize || DUE_STATE_CHUNK_SIZE;
  var json = JSON.stringify(state || {});
  var count = Math.max(1, Math.ceil(json.length / size));
  var entries = {};
  entries[DUE_STATE_COUNT_KEY] = String(count);
  for (var i = 0; i < count; i++) {
    entries[DUE_STATE_CHUNK_PREFIX + i] = json.slice(i * size, (i + 1) * size);
  }
  return { count: count, entries: entries };
}

/**
 * Reconstructs `{ initialized, state }` from ScriptProperties.
 */
function unpackDueState(props) {
  if (!props || !Object.prototype.hasOwnProperty.call(props, DUE_STATE_COUNT_KEY)) {
    return { initialized: false, state: {} };
  }
  var count = Number(props[DUE_STATE_COUNT_KEY]);
  if (!isFinite(count) || count < 1) {
    return { initialized: false, state: {} };
  }
  var json = '';
  for (var i = 0; i < count; i++) {
    var chunk = props[DUE_STATE_CHUNK_PREFIX + i];
    if (typeof chunk !== 'string') return { initialized: false, state: {} };
    json += chunk;
  }
  return { initialized: true, state: JSON.parse(json) };
}

if (typeof module !== 'undefined') {
  module.exports = {
    DUE_HISTORY_TAB,
    DUE_HISTORY_HEADER,
    DUE_STATE_COUNT_KEY,
    DUE_STATE_CHUNK_PREFIX,
    DUE_STATE_CHUNK_SIZE,
    classifyDueChange,
    diffDueDates,
    packDueState,
    unpackDueState,
  };
}
