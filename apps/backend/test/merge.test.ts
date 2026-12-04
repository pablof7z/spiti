import assert from 'node:assert/strict';
import test from 'node:test';
import { merge } from '../src/merge.ts';

test('combines adjacent, disjoint edits without normalizing text', () => {
  assert.equal(merge('0123456789', '012AA56789', '01234BB789'), '012AABB789');
  assert.equal(merge('👨‍👩‍👦\t\né', '👨‍👩‍👧\t\né', '👨‍👩‍👦\t\nê'), '👨‍👩‍👧\t\nê');
  assert.equal(merge('milk\nsalt\npear', 'milk\nsea salt\napple', 'oat milk\nsalt\npear'),
    'oat milk\nsea salt\napple');
});

test('keeps both list additions at the same spot and applies identical edits once', () => {
  assert.equal(merge('milk\nsalt', 'milk\nbread\nsalt', 'milk\noats\nsalt'), 'milk\noats\nbread\nsalt');
  assert.equal(merge('milk', 'milk\nbread', 'milk\noats'), 'milk\noats\nbread');
  assert.equal(merge('milk', 'milk\nbread', 'milk\noats\n'), 'milk\noats\nbread');
  assert.equal(merge('milk\n', 'milk\nbread', 'milk\noats'), 'milk\noats\nbread');
  assert.equal(merge('milk\n', 'milk\nbread', 'milk\noats\n'), 'milk\noats\nbread');
  assert.equal(merge('milk\r\n', 'milk\r\nbread\r\n', 'milk\r\noats\r\n'), 'milk\r\noats\r\nbread\r\n');
  assert.equal(merge('milk', 'milk\nbread', 'milk\nbread'), 'milk\nbread');
});

test('takes the incoming wording at an overlap and merges independent lines', () => {
  assert.equal(merge('abc', 'a!bc', 'a?bc'), 'a!bc');
  assert.equal(merge('🙂🙂🙂', '🙂🙂', '🤔🙂🙂'), '🙂🙂');
  assert.equal(merge('milk\nsalt\npear', 'bread\nsalt\npear', 'oats\nsalt\napple'), 'bread\nsalt\napple');
  assert.equal(merge('milk\npear', 'bread\npear', 'oats\napple'), 'bread\napple');
});
