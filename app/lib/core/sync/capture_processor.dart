import 'package:uuid/uuid.dart';

import '../parse/quick_add.dart';
import '../sheets/bootstrap.dart' show SchemaMismatchException;
import '../sheets/sheet_schema.dart';
import '../sheets/sheets_backend.dart';
import '../tasks/quick_add_create.dart';
import '../tasks/task_dates.dart';
import '../time.dart';
import 'local_store.dart';
import 'local_writer.dart';
import 'record.dart';

const _captureNamespace = '2c7b1e4a-8c3e-4b7b-9a21-6e0e7f3a41d2';
const _uuid = Uuid();
const _claimPrefix = 'claim:';
const _claimTimeout = Duration(minutes: 2);

/// Deterministic UUID v5 task id for a row in the `capture` tab, so a retry or a racing device never creates a second task.
String captureTaskId({
  required int sheetRow,
  required String text,
  required String source,
  required String createdAt,
}) => _uuid.v5(_captureNamespace, '$sheetRow\x00$text\x00$source\x00$createdAt');

class CaptureRow {
  const CaptureRow({
    required this.sheetRow,
    required this.text,
    required this.source,
    required this.createdAt,
    required this.rawTaken,
    required this.taskId,
    this.note = '',
  });

  final int sheetRow;
  final String text;
  final String source;
  final String createdAt;
  final Object? rawTaken;
  final String taskId;
  final String note;
}

class ParsedCapture {
  const ParsedCapture({required this.takenColIndex, required this.rows});

  final int takenColIndex;
  final List<CaptureRow> rows;
}

bool _isTakenDone(Object? cell) =>
    cell == true || (cell is String && cell.trim().toUpperCase() == 'TRUE');

bool _isActiveClaim(Object? cell, DateTime now) {
  if (cell is! String || !cell.startsWith(_claimPrefix)) return false;
  final sep = cell.indexOf('|');
  if (sep < 0) return false;
  final at = DateTime.tryParse(cell.substring(sep + 1));
  if (at == null) return false;
  return now.toUtc().difference(at.toUtc()) < _claimTimeout;
}

/// Validates and parses the `capture` tab rows returned by `batchGet`.
ParsedCapture parseCaptureTab(List<List<Object?>> rawRows) {
  final spec = tabSpec('capture');
  if (rawRows.isEmpty) throw SchemaMismatchException('capture', spec.columnNames);
  final header = [for (final c in rawRows.first) '$c'];
  const requiredCols = ['text', 'source', 'created_at', 'taken'];
  final lacking = [for (final c in requiredCols) if (!header.contains(c)) c];
  if (lacking.isNotEmpty) throw SchemaMismatchException('capture', lacking);

  final textIdx = header.indexOf('text');
  final sourceIdx = header.indexOf('source');
  final createdIdx = header.indexOf('created_at');
  final takenIdx = header.indexOf('taken');
  final noteIdx = header.indexOf('note');

  final rows = <CaptureRow>[];
  for (var i = 1; i < rawRows.length; i++) {
    final cells = rawRows[i];
    final text = textIdx < cells.length ? (decodeCell(ColumnType.text, cells[textIdx]) as String?) ?? '' : '';
    final source = sourceIdx < cells.length ? (decodeCell(ColumnType.text, cells[sourceIdx]) as String?) ?? '' : '';
    final createdAt =
        createdIdx < cells.length ? (decodeCell(ColumnType.timestamp, cells[createdIdx]) as String?) ?? '' : '';
    final rawTaken = takenIdx < cells.length ? cells[takenIdx] : null;
    final note = noteIdx >= 0 && noteIdx < cells.length
        ? (decodeCell(ColumnType.markdown, cells[noteIdx]) as String?) ?? ''
        : '';
    final rowNum = i + 1;
    rows.add(
      CaptureRow(
        sheetRow: rowNum,
        text: text,
        source: source,
        createdAt: createdAt,
        rawTaken: rawTaken,
        taskId: captureTaskId(sheetRow: rowNum, text: text, source: source, createdAt: createdAt),
        note: note,
      ),
    );
  }
  return ParsedCapture(takenColIndex: takenIdx, rows: rows);
}

/// Result of claiming and creating tasks from untaken `capture` rows: [createdTaskIds] were written to local `tasks`
/// (and need pushing), and [markTakenRows] are 1-based row numbers in `capture` to mark `TRUE` once pushed.
class CapturePlan {
  const CapturePlan({required this.takenColIndex, required this.createdTaskIds, required this.markTakenRows});

  final int takenColIndex;
  final Set<String> createdTaskIds;
  final Set<int> markTakenRows;

  static const empty = CapturePlan(takenColIndex: -1, createdTaskIds: {}, markTakenRows: {});
}

/// Claims untaken rows from [capture] and turns them into Inbox tasks using [parseQuickAdd].
///
/// Only makes extra network requests when untaken non-empty rows exist:
/// 1. Pre-checks live `capture` `taken` cells + `tasks` ids in the Sheet so another device's completed capture is seen.
/// 2. Writes a short-lived `claim:<deviceId>|<utc>` value, re-reads both columns, and creates each task locally ONLY
///    for rows where this device owns the claim and the deterministic id is not yet in `tasks`.
Future<CapturePlan> claimAndCreateCapturedTasks({
  required SheetsBackend backend,
  required LocalStore store,
  required String spreadsheetId,
  required String deviceId,
  required ParsedCapture capture,
  required List<String> tasksHeader,
  required DateTime Function() clock,
  String? deviceZone,
}) async {
  final now = clock();
  final rawCandidates = [
    for (final r in capture.rows)
      if (r.text.trim().isNotEmpty && !_isTakenDone(r.rawTaken) && !_isActiveClaim(r.rawTaken, now)) r,
  ];
  if (rawCandidates.isEmpty) return CapturePlan.empty;

  final markTakenRows = <int>{};
  final toClaim = <CaptureRow>[];
  for (final r in rawCandidates) {
    if (await store.getRow('tasks', r.taskId) != null) {
      markTakenRows.add(r.sheetRow);
    } else {
      toClaim.add(r);
    }
  }
  if (toClaim.isEmpty) {
    return CapturePlan(takenColIndex: capture.takenColIndex, createdTaskIds: const {}, markTakenRows: markTakenRows);
  }

  final lists = await store.rowsById('lists');
  final inboxId = lists.values
      .map((r) => r.fields)
      .where((f) => f['is_inbox'] == true && f['deleted'] != true)
      .map((f) => f['id'] as String)
      .firstOrNull;
  if (inboxId == null) return CapturePlan.empty;

  final takenLetter = columnLetter(capture.takenColIndex);
  final tasksIdIdx = tasksHeader.indexOf('id');
  final tasksIdLetter = columnLetter(tasksIdIdx < 0 ? 0 : tasksIdIdx);

  // Re-check fresh Sheet state before writing a claim, so another device finishing between initial read and here
  // never gets its TRUE overwritten.
  final preCheck = await backend.readRanges(spreadsheetId, [
    'capture!$takenLetter:$takenLetter',
    'tasks!$tasksIdLetter:$tasksIdLetter',
  ]);
  final remoteTakenCol = preCheck[0];
  final remoteTaskIds = {
    for (final row in preCheck[1])
      if (row.isNotEmpty && row.first != null && '${row.first}'.isNotEmpty) '${row.first}',
  };

  Object? cellAt(List<List<Object?>> col, int sheetRow) =>
      sheetRow - 1 < col.length && col[sheetRow - 1].isNotEmpty ? col[sheetRow - 1].first : null;

  final stillOpen = <CaptureRow>[];
  for (final r in toClaim) {
    final currentTaken = cellAt(remoteTakenCol, r.sheetRow);
    if (remoteTaskIds.contains(r.taskId)) {
      if (!_isTakenDone(currentTaken) && !_isActiveClaim(currentTaken, now)) {
        markTakenRows.add(r.sheetRow);
      }
      continue;
    }
    if (_isTakenDone(currentTaken) || _isActiveClaim(currentTaken, now)) continue;
    stillOpen.add(r);
  }

  if (stillOpen.isEmpty) {
    return CapturePlan(takenColIndex: capture.takenColIndex, createdTaskIds: const {}, markTakenRows: markTakenRows);
  }

  final claimNow = clock();
  final claimValue = '$_claimPrefix$deviceId|${formatUtc(claimNow)}';
  await backend.writeRanges(spreadsheetId, {
    for (final r in stillOpen) 'capture!$takenLetter${r.sheetRow}': [
      [claimValue],
    ],
  });

  final verify = await backend.readRanges(spreadsheetId, [
    'capture!$takenLetter:$takenLetter',
    'tasks!$tasksIdLetter:$tasksIdLetter',
  ]);
  final verifiedTakenCol = verify[0];
  final verifiedTaskIds = {
    for (final row in verify[1])
      if (row.isNotEmpty && row.first != null && '${row.first}'.isNotEmpty) '${row.first}',
  };

  final writer = LocalWriter(store, deviceId: deviceId, clock: clock);
  final createdTaskIds = <String>{};
  final dates = TaskDates(zone: deviceZone);

  for (final r in stillOpen) {
    final currentTaken = cellAt(verifiedTakenCol, r.sheetRow);
    if (verifiedTaskIds.contains(r.taskId)) {
      if (!_isTakenDone(currentTaken)) markTakenRows.add(r.sheetRow);
      continue;
    }
    if (currentTaken != claimValue) continue; // Another device claimed this row simultaneously.

    final anchorInstant = DateTime.tryParse(r.createdAt) ?? clock();
    final anchorWall = dates.wallOf(anchorInstant);
    final parsed = parseQuickAdd(r.text.trim(), now: anchorWall, zone: deviceZone);
    final created = await createQuickAddTask(
      writer,
      parsed,
      fallbackListId: inboxId,
      taskId: r.taskId,
      content: r.note.trim().isNotEmpty ? r.note : null,
    );
    createdTaskIds.add(created.id);
    markTakenRows.add(r.sheetRow);
  }

  return CapturePlan(
    takenColIndex: capture.takenColIndex,
    createdTaskIds: createdTaskIds,
    markTakenRows: markTakenRows,
  );
}

/// Marks [CapturePlan.markTakenRows] as `TRUE` in the `capture` tab once tasks have been pushed to the Sheet.
Future<void> finalizeCapturedRows({
  required SheetsBackend backend,
  required String spreadsheetId,
  required CapturePlan plan,
}) async {
  if (plan.markTakenRows.isEmpty || plan.takenColIndex < 0) return;
  final takenLetter = columnLetter(plan.takenColIndex);
  await backend.writeRanges(spreadsheetId, {
    for (final row in plan.markTakenRows) 'capture!$takenLetter$row': [
      [true],
    ],
  });
}
