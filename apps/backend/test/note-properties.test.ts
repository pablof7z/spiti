import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import test from 'node:test';
import { makeFixture } from './fixture.ts';
import { mergeNote } from '../src/note-document.ts';
import type { Write } from '../src/sync-contract.ts';

for (const reverse of [false, true]) {
  test('converges competing newly assigned values and preserves independent changes' + (reverse ? ' in reverse' : ''), async t => {
    const f = await makeFixture();
    t.after(() => f.close());
    const noteID = randomUUID();
    const write = (base: Write['base'], body: string): Write =>
      ({ kind: 'write', noteID, mutationID: randomUUID(), base, body });

    await f.send(f.a.token, write(null, 'Packing\nBring shoes\nRemember water\n'));
    const a = write({ revision: 1 }, '---\n"Assigned to": "Alex"\n"Location": "Athens"\n---\nPacking\nBring helmets\nRemember water\n');
    const b = write({ revision: 1 }, '---\nAssigned to: Jordan\n"Transport": "Train"\n---\nPacking\nBring shoes\nRemember snacks\n');
    const first = reverse ? b : a;
    const second = reverse ? a : b;

    assert.equal((await f.send(f.a.token, first)).status, 200);
    const synced = await f.send(f.b.token, second);
    assert.equal(synced.status, 200);
    const body = synced.value.notes[0].body;
    assert.equal(body.match(/"?Assigned to"?:/g)?.length, 1);
    assert.ok(body.includes(reverse ? '"Assigned to": "Alex"' : 'Assigned to: Jordan'));
    assert.ok(body.includes('"Location": "Athens"'));
    assert.ok(body.includes('"Transport": "Train"'));
    assert.ok(body.endsWith('Packing\nBring helmets\nRemember snacks\n'));
    assert.equal(f.db.prepare('SELECT submitted_body AS body FROM receipt WHERE mutation_id = ?')
      .get(first.mutationID)?.body, first.body);
    assert.equal(f.db.prepare('SELECT submitted_body AS body FROM receipt WHERE mutation_id = ?')
      .get(second.mutationID)?.body, second.body);
    await f.restart();
    assert.deepEqual((await f.send(f.a.token)).value.notes, synced.value.notes);
    assert.deepEqual((await f.send(f.b.token, second)).value.receipt, synced.value.receipt);
  });
}

test('retains comments, CRLF and opaque rows alongside valid competing changes', () => {
  const opening = '---\r\n# Keep this\r\n"Café: #": "first\\nline"\r\nunsupported: [one, two]\r\n';
  const base = opening + '---\r\nPacking\r\n';
  const first = opening + 'Assigned to: Alex\r\n---\r\nPacking\r\n';
  const second = opening + '" ASSIGNED TO ": "Jordan"\r\n---\r\nPacking\r\n';
  assert.equal(mergeNote(base, second, first), second);
  assert.equal(mergeNote(base, first.replace('Packing', 'Camping'), second), first.replace('Packing', 'Camping'));
});

test('keeps marker-like body text and malformed blocks in the original text flow', () => {
  const malformed = '---\nDuplicate: one\n"duplicate": "two"\n---\nPacking\n';
  assert.equal(mergeNote(malformed, malformed.replace('Packing', 'Camping'), malformed), malformed.replace('Packing', 'Camping'));
  const markerOnly = '---\nPacking';
  assert.equal(mergeNote(markerOnly, markerOnly + ' list', markerOnly), markerOnly + ' list');
});

test('keeps a literal leading body fence separate after independent final-field deletions', () => {
  const body = '---\nLiteral: in the body\n---\nPacking\n';
  const base = '---\nA: first\nB: second\n---\n' + body;
  const removeA = '---\nB: second\n---\n' + body;
  const removeB = '---\nA: first\n---\n' + body;
  assert.equal(mergeNote(base, removeA, removeB), '---\n---\n' + body);
});
