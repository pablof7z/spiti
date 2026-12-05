import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import test from 'node:test';
import { makeFixture } from './fixture.ts';

import { connect } from './live-fixture.ts';

test('live peers share a credential but receive events only for their own note', async () => {
  const f = await makeFixture();
  try {
    const write = (noteID: string, body: string, base: { revision: number } | null = null) =>
      ({ kind: 'write', noteID, body, base, mutationID: randomUUID() });
    const noteID = randomUUID();
    const otherID = randomUUID();
    await f.send(f.a.token, write(noteID, 'a🙂b'));
    await f.send(f.a.token, write(otherID, 'Different note'));
    const a = await connect(f.liveURL, f.a.token);
    const b = await connect(f.liveURL, f.a.token);
    const other = await connect(f.liveURL, f.b.token);
    a.send({ type: 'join', noteID, name: 'Alex' });
    b.send({ type: 'join', noteID, name: 'Sam' });
    other.send({ type: 'join', noteID: otherID, name: 'Jo' });
    const mine = await a.next('joined');
    const remote = await b.next('joined');
    assert.ok(mine.type === "joined" && remote.type === "joined");
    assert.notEqual(mine.peerID, remote.peerID);
    await other.next('joined');

    const viewer = await a.next('peer');
    assert.ok(viewer.type === 'peer' && viewer.name === 'Sam' && !viewer.editing);
    await b.next('peer');
    const range = { revision: 1, start: 1, end: 3 };
    a.send({ type: 'presence', editing: true, range, activity: 1 });
    const peer = await b.next('peer');
    assert.ok(peer.type === 'peer' && peer.name === 'Alex');
    assert.deepEqual(peer.range, range);
    assert.ok(peer.typingMS && peer.typingMS <= 5000);
    assert.deepEqual(other.messages, []);
    assert.deepEqual(a.messages, []);

    const mutation = write(noteID, 'a🙂c', { revision: 1 });
    const first = await f.send(f.a.token, mutation, mine.writeID);
    assert.equal(first.status, 200);
    assert.deepEqual(Object.keys(first.value).sort(), ['notes', 'receipt', 'roster']);
    assert.deepEqual(first.value.roster, { currentMemberID: null, members: [] });
    const splices = [{ start: 3, removed: 1, inserted: 1 }];
    assert.deepEqual(await a.next('changed'), { type: 'changed', revision: 2, splices });
    assert.deepEqual(await b.next('changed'), { type: 'changed', revision: 2, splices, author: 'Alex' });
    assert.deepEqual((await f.send(f.a.token, mutation)).value.receipt, first.value.receipt);
    a.send({ type: 'presence', editing: true, range, activity: 1 });
    const stale = await b.next('peer');
    assert.ok(stale.type === 'peer' && stale.range === null);
    assert.deepEqual(b.messages, []);
    assert.deepEqual(other.messages, []);

    const closed = once(a.ws, 'close');
    a.ws.send('{"type":"join"}');
    assert.equal((await closed)[0], 1008);
  } finally { await f.close(); }
});
