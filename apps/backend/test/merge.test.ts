import assert from 'node:assert/strict';
import test from 'node:test';
import { merge } from '../src/merge.ts';

test('combines adjacent, disjoint edits without normalizing text', () => {
  assert.deepEqual(merge('0123456789', '012AA56789', '01234BB789'), { body: '012AABB789', review: false });
  assert.deepEqual(merge('👨‍👩‍👦\t\né', '👨‍👩‍👧\t\né', '👨‍👩‍👦\t\nê'), { body: '👨‍👩‍👧\t\nê', review: false });
});

test('applies identical edits once and detects competing insertions and repeated text', () => {
  assert.deepEqual(merge('abc', 'a!bc', 'a!bc'), { body: 'a!bc', review: false });
  assert.deepEqual(merge('abc', 'a!bc', 'a?bc'), { body: 'a?bc', review: true });
  assert.equal(merge('🙂🙂🙂', '🙂🙂', '🤔🙂🙂').review, true);
});

test('keeps the head at an overlap and merges the independent tail', () => {
  assert.deepEqual(
    merge('milk\nsalt\npear', 'bread\nsalt\napple', 'oats\nsalt\npear'),
    { body: 'oats\nsalt\napple', review: true },
  );
});
