import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import test from 'node:test';
import { revoke, rotate } from '../src/installations.ts';
import { makeFixture } from './fixture.ts';
import { connect } from './live-fixture.ts';

test('rejects unauthorized upgrades, revokes running peers and restarts with open sockets', async () => {
  const events: object[] = [];
  const f = await makeFixture(event => events.push(event));
  try {
    const noteID = randomUUID();
    await assert.rejects(() => connect(f.liveURL, 'invalid'), /401/);
    await f.send(f.a.token, { kind: 'write', noteID, body: 'Private fixture', base: null, mutationID: randomUUID() });
    const first = await connect(f.liveURL, f.a.token);
    first.send({ type: 'join', noteID, name: 'Private name' });
    await first.next('joined');
    const rotated = rotate(f.db, f.a.installationID)!;
    const closed = once(first.ws, 'close');
    first.send({ type: 'presence', editing: true, range: null });
    assert.equal((await closed)[0], 1008);
    await assert.rejects(() => connect(f.liveURL, f.a.token), /401/);

    const other = await connect(f.liveURL, f.b.token);
    other.send({ type: 'join', noteID, name: 'Reader' });
    await other.next('joined');
    const second = await connect(f.liveURL, rotated.token);
    second.send({ type: 'join', noteID, name: 'Editor' });
    const joined = await second.next('joined');
    await other.next('peer');
    second.send({ type: 'presence', editing: true, range: null });
    await other.next('peer');
    revoke(f.db, f.a.installationID);
    assert.deepEqual(await other.next('departed'), { type: 'departed', peerID: 'peerID' in joined && joined.peerID });
    const stopping = once(other.ws, 'close');
    await f.restart();
    await stopping;
    assert.equal((await f.send(f.b.token)).value.notes[0].revision, 1);
    assert.doesNotMatch(JSON.stringify(events), /Private fixture|Private name|authorization/i);
  } finally {
    await f.close();
  }
});

test('an unrenewed cursor expires and the observer receives departure', { timeout: 12000 }, async () => {
  const f = await makeFixture();
  try {
    const noteID = randomUUID();
    await f.send(f.a.token, { kind: 'write', noteID, body: 'Lease fixture', base: null, mutationID: randomUUID() });
    const a = await connect(f.liveURL, f.a.token);
    const b = await connect(f.liveURL, f.b.token);
    for (const [peer, name] of [[a, 'Alex'], [b, 'Sam']] as const) {
      peer.send({ type: 'join', noteID, name });
      await peer.next('joined');
    }
    await b.next('peer');
    a.send({ type: 'presence', editing: true, range: { revision: 1, start: 0, end: 0 } });
    await b.next('peer');
    const keepAlive = setInterval(() => b.send({ type: 'presence', editing: false, range: null }), 1000);
    try {
      assert.equal((await once(a.ws, 'close'))[0], 1008);
      await b.next('departed');
    } finally { clearInterval(keepAlive); }
  } finally { await f.close(); }
});
