import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { makeFixture } from './fixture.ts';
import type { ResolveReview, Write } from '../src/sync-contract.ts';

for (const [shared, submitted] of [
  ['Buy bread\nLater', 'Buy oats\nLater'],
  ['Buy bread\nLater', 'Later'],
  ['Later', 'Buy oats\nLater'],
]) {
  test(`syncs overlapping offline edits automatically (${shared} → ${submitted})`, async t => {
    const f = await makeFixture();
    t.after(() => f.close());
    const noteID = randomUUID();
    const write = (base: Write['base'], body: string): Write =>
      ({ kind: 'write', noteID, mutationID: randomUUID(), base, body });

    await f.send(f.a.token, write(null, 'Buy milk\nLater'));
    await f.send(f.a.token, write({ revision: 1 }, shared));
    const incoming = write({ revision: 1 }, submitted);
    const result = await f.send(f.b.token, incoming);
    assert.deepEqual(result.value.notes, [{ noteID, revision: 3, body: submitted, reviews: [] }]);
    assert.deepEqual(result.value.receipt?.reviewIDs, []);
    assert.equal(f.db.prepare('SELECT submitted_body AS body FROM receipt WHERE mutation_id = ?')
      .get(incoming.mutationID)?.body, submitted);

    await f.restart();
    assert.deepEqual((await f.send(f.a.token)).value.notes, result.value.notes);
    assert.deepEqual((await f.send(f.b.token, incoming)).value.receipt, result.value.receipt);
  });
}

test('applies saved overlap records on upgrade while keeping newer overlapping edits', async t => {
  const f = await makeFixture();
  t.after(() => f.close());

  async function seed(later: string) {
    const noteID = randomUUID();
    const write = (base: Write['base'], body: string): Write =>
      ({ kind: 'write', noteID, mutationID: randomUUID(), base, body });
    await f.send(f.a.token, write(null, 'milk\npear\nsalt'));
    await f.send(f.a.token, write({ revision: 1 }, 'bread\npear\nsalt'));
    const incoming = write({ revision: 1 }, 'oats\napple\nsalt');
    await f.send(f.b.token, incoming);
    // Reproduce the revision and persisted review from the previous service.
    f.db.prepare('UPDATE revision SET body = ? WHERE note_id = ? AND version = 3')
      .run('bread\napple\nsalt', noteID);
    const reviewID = randomUUID();
    f.db.prepare(`INSERT INTO review (id, note_id, installation_id, mutation_id, base_text, head_text, submitted_text)
      SELECT ?, note_id, installation_id, mutation_id, ?, ?, submitted_body FROM receipt
      WHERE note_id = ? AND mutation_id = ?`)
      .run(reviewID, 'milk\npear\nsalt', 'bread\npear\nsalt', noteID, incoming.mutationID);
    f.db.prepare('UPDATE receipt SET review_ids = ? WHERE note_id = ? AND mutation_id = ?')
      .run(JSON.stringify([reviewID]), noteID, incoming.mutationID);
    await f.send(f.a.token, write({ revision: 3 }, later));
    return { noteID, reviewID, incoming };
  }

  const recovered = await seed('bread\napple\npepper');
  const editedAgain = await seed('toast\napple\npepper');
  await f.restart();
  const after = await f.send(f.a.token);
  assert.deepEqual(after.value.notes.find(note => note.noteID === recovered.noteID),
    { noteID: recovered.noteID, revision: 5, body: 'oats\napple\npepper', reviews: [] });
  assert.deepEqual(after.value.notes.find(note => note.noteID === editedAgain.noteID),
    { noteID: editedAgain.noteID, revision: 4, body: 'toast\napple\npepper', reviews: [] });
  assert.equal(f.db.prepare('SELECT count(*) AS count FROM review WHERE resolved_revision IS NOT NULL').get()?.count, 2);

  const oldAction: ResolveReview = { kind: 'resolveReview', noteID: recovered.noteID,
    reviewID: recovered.reviewID, expectedRevision: 4, mutationID: randomUUID() };
  assert.equal((await f.send(f.b.token, oldAction)).value.code, 'stale_review');
  assert.deepEqual((await f.send(f.b.token, recovered.incoming)).value.receipt,
    { noteID: recovered.noteID, mutationID: recovered.incoming.mutationID, revision: 3, reviewIDs: [] });

  await f.restart();
  assert.deepEqual((await f.send(f.b.token)).value.notes, after.value.notes);
});
