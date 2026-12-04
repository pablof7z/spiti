import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { makeFixture } from './fixture.ts';
import type { Write } from '../src/sync-contract.ts';

test('replays a committed receipt, preserves later typing, and survives restart', async t => {
  const f = await makeFixture();
  t.after(() => f.close());
  const noteID = randomUUID();
  const write = (base: Write['base'], body: string): Write =>
    ({ kind: 'write', noteID, mutationID: randomUUID(), base, body });

  const seed = write(null, 'milk\npear');
  const ack = await f.send(f.a.token, seed);
  assert.equal(ack.status, 200);
  assert.equal(ack.cache, 'no-store');
  assert.equal(ack.value.notes.length, 1);
  assert.deepEqual((await f.send(f.a.token, seed)).value.receipt, ack.value.receipt);
  assert.equal((await f.send(f.a.token, { ...seed, body: 'changed' })).value.code, 'mutation_id_reused');

  const left = write({ revision: 1 }, 'oat milk\npear');
  const right = write({ revision: 1 }, 'milk\napple');
  assert.equal((await f.send(f.a.token, left)).status, 200);
  const merged = await f.send(f.b.token, right);
  assert.equal(merged.value.notes[0].body, 'oat milk\napple');
  assert.equal((await f.send(f.a.token, write({ submissionID: right.mutationID }, 'foreign'))).value.code, 'unknown_base');
  const followup = write({ submissionID: right.mutationID }, 'milk\napple\nsalt');
  assert.equal((await f.send(f.b.token, followup)).value.notes[0].body, 'oat milk\napple\nsalt');
  await f.restart();
  assert.equal((await f.send(f.a.token)).value.notes[0].body, 'oat milk\napple\nsalt');
  assert.equal((await f.send(f.a.token, seed)).value.notes.length, 1);
});

test('rolls back a failed write and creates one note when retried', async t => {
  const f = await makeFixture();
  t.after(() => f.close());
  const write: Write = { kind: 'write', mutationID: randomUUID(), noteID: randomUUID(), base: null, body: 'offline' };
  f.db.exec(`CREATE TRIGGER reject_receipt BEFORE INSERT ON receipt
    BEGIN SELECT RAISE(FAIL, 'test only'); END;`);
  assert.equal((await f.send(f.a.token, write)).status, 503);
  assert.deepEqual((await f.send(f.a.token)).value.notes, []);
  f.db.exec('DROP TRIGGER reject_receipt');
  assert.equal((await f.send(f.a.token, write)).status, 200);
  assert.equal((await f.send(f.a.token, write)).value.notes.length, 1);
});
