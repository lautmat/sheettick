const test = require('node:test');
const assert = require('node:assert/strict');
const {
  DUE_STATE_COUNT_KEY,
  DUE_STATE_CHUNK_PREFIX,
  classifyDueChange,
  diffDueDates,
  packDueState,
  unpackDueState,
} = require('../DueHistory.js');

const NOW = Date.parse('2026-12-21T06:00:00Z');
const NOW_ISO = '2026-12-21T06:00:00Z';

function task(overrides) {
  return Object.assign(
    { id: 't1', title: 'Sample task', status: 0, deleted: false, due_at: '' },
    overrides
  );
}

test('initial uninitialized run seeds open undeleted tasks and emits no events', () => {
  const rows = [
    task({ id: 'open-1', due_at: '2026-12-21' }),
    task({ id: 'open-2', due_at: '' }),
    task({ id: 'done-1', status: 2, due_at: '2026-12-20' }),
    task({ id: 'wont-1', status: -1, due_at: '2026-12-20' }),
    task({ id: 'del-1', deleted: true, due_at: '2026-12-20' }),
    task({ id: 'del-2', deleted: 'TRUE', due_at: '2026-12-20' }),
  ];
  const res = diffDueDates(rows, {}, false, NOW);
  assert.deepEqual(res.events, []);
  assert.deepEqual(res.nextState, { 'open-1': '2026-12-21', 'open-2': '' });
});

test('postponing an all-day task emits postponed with positive delta_days', () => {
  const rows = [task({ id: 't1', title: 'Write  report', due_at: '2026-12-23' })];
  const res = diffDueDates(rows, { t1: '2026-12-21' }, true, NOW);
  assert.deepEqual(res.events, [
    [NOW_ISO, 't1', 'Write report', '2026-12-21', '2026-12-23', 2, 'postponed'],
  ]);
  assert.deepEqual(res.nextState, { t1: '2026-12-23' });
});

test('pulling a task earlier emits pulled_in with negative delta_days', () => {
  const rows = [task({ id: 't1', title: 'Call dentist', due_at: '2026-12-22' })];
  const res = diffDueDates(rows, { t1: '2026-12-25' }, true, NOW);
  assert.deepEqual(res.events, [
    [NOW_ISO, 't1', 'Call dentist', '2026-12-25', '2026-12-22', -3, 'pulled_in'],
  ]);
});

test('same-day timed moves classify later as postponed, earlier as pulled_in, and mixed as changed', () => {
  assert.deepEqual(
    classifyDueChange('2026-12-21T09:00:00+09:00', '2026-12-21T14:00:00+09:00'),
    { kind: 'postponed', deltaDays: 0 }
  );
  assert.deepEqual(
    classifyDueChange('2026-12-21T14:00:00+09:00', '2026-12-21T09:00:00+09:00'),
    { kind: 'pulled_in', deltaDays: 0 }
  );
  assert.deepEqual(
    classifyDueChange('2026-12-21', '2026-12-21T09:00:00+09:00'),
    { kind: 'changed', deltaDays: 0 }
  );
});

test('adding a due date is scheduled and clearing a due date is cleared', () => {
  const rows = [
    task({ id: 't-add', title: 'Add due', due_at: '2026-12-24' }),
    task({ id: 't-clr', title: 'Clear due', due_at: '' }),
  ];
  const res = diffDueDates(rows, { 't-add': '', 't-clr': '2026-12-24' }, true, NOW);
  assert.deepEqual(res.events, [
    [NOW_ISO, 't-add', 'Add due', '', '2026-12-24', '', 'scheduled'],
    [NOW_ISO, 't-clr', 'Clear due', '2026-12-24', '', '', 'cleared'],
  ]);
});

test('brand-new open tasks after initialization are tracked without emitting an event', () => {
  const rows = [
    task({ id: 't1', due_at: '2026-12-21' }),
    task({ id: 't-new', due_at: '2026-12-22' }),
  ];
  const res = diffDueDates(rows, { t1: '2026-12-21' }, true, NOW);
  assert.deepEqual(res.events, []);
  assert.deepEqual(res.nextState, { t1: '2026-12-21', 't-new': '2026-12-22' });
});

test('completed, wont-do, and deleted tasks are dropped from nextState with no events', () => {
  const prev = { t1: '2026-12-21', t2: '2026-12-21', t3: '2026-12-21', t4: '2026-12-21' };
  const rows = [
    task({ id: 't1', status: 2, due_at: '2026-12-25' }),
    task({ id: 't2', status: -1, due_at: '2026-12-25' }),
    task({ id: 't3', deleted: true, due_at: '2026-12-25' }),
    task({ id: 't4', deleted: 'TRUE', due_at: '2026-12-25' }),
  ];
  const res = diffDueDates(rows, prev, true, NOW);
  assert.deepEqual(res.events, []);
  assert.deepEqual(res.nextState, {});
});

test('non-string and invalid due_at values are handled safely without crashing', () => {
  assert.deepEqual(classifyDueChange('not-a-date', '2026-12-22'), { kind: 'changed', deltaDays: '' });
  assert.deepEqual(classifyDueChange('2026-02-30', '2026-12-22'), { kind: 'changed', deltaDays: '' });

  const rows = [task({ id: 't1', due_at: new Date('2026-12-21T00:00:00Z') })];
  const res = diffDueDates(rows, { t1: '2026-12-21' }, true, NOW);
  assert.deepEqual(res.events, [
    [NOW_ISO, 't1', 'Sample task', '2026-12-21', '', '', 'cleared'],
  ]);
  assert.deepEqual(res.nextState, { t1: '' });
});

test('packDueState and unpackDueState round-trip across multiple chunks', () => {
  assert.deepEqual(unpackDueState({}), { initialized: false, state: {} });
  assert.deepEqual(unpackDueState(null), { initialized: false, state: {} });

  const state = {
    'task-alpha': '2026-12-21',
    'task-beta': '2026-12-22T09:00:00+09:00',
    'task-gamma': '',
  };
  const packed = packDueState(state, 20);
  assert.ok(packed.count > 1);
  assert.equal(packed.entries[DUE_STATE_COUNT_KEY], String(packed.count));
  for (let i = 0; i < packed.count; i++) {
    assert.ok(Object.prototype.hasOwnProperty.call(packed.entries, DUE_STATE_CHUNK_PREFIX + i));
  }
  assert.deepEqual(unpackDueState(packed.entries), { initialized: true, state });
});
