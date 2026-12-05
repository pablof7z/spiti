import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { symlinkSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { makeFixture } from './fixture.ts';
import { connect } from './live-fixture.ts';
import { runOperator } from '../src/operator.ts';
import type { Write } from '../src/sync-contract.ts';

test('rotates installation credentials and applies authorization before receipt replay', async t => {
  const f = await makeFixture();
  t.after(() => f.close());
  assert.notEqual(f.a.token, f.b.token);
  const write: Write = { kind: 'write', mutationID: randomUUID(), noteID: randomUUID(),
    base: null, body: 'Private fixture' };
  const saved = await f.send(f.a.token, write);
  assert.equal(saved.status, 200);
  assert.equal((await f.send(undefined, write)).status, 401);
  assert.deepEqual((await f.send('x'.repeat(43), write)).value, { code: 'approval_required' });

  assert.deepEqual(runOperator(f.db, ['revoke', f.a.installationID]), { revoked: true });
  assert.deepEqual((await f.send(f.a.token, write)).value, { code: 'approval_required' });
  assert.equal((await f.send(f.a.token)).status, 401);
  const renewed = runOperator(f.db, ['rotate', f.a.installationID]);
  assert.ok('token' in renewed);
  assert.equal(renewed.installationID, f.a.installationID);
  assert.notEqual(renewed.token, f.a.token);
  assert.deepEqual((await f.send(renewed.token, write)).value.receipt, saved.value.receipt);
  const stored = JSON.stringify(f.db.prepare('SELECT * FROM installation').all());
  assert.equal(stored.includes(renewed.token), false);
});

test('operator runs from the deployed current-release symlink', async t => {
  const f = await makeFixture();
  t.after(() => f.close());
  const release = join(f.directory, 'current');
  symlinkSync(fileURLToPath(new URL('../', import.meta.url)), release, 'dir');
  const result = spawnSync(process.execPath, [
    join(release, 'src/operator.ts'), '--state-dir', f.directory, 'approve',
  ], { encoding: 'utf8' });
  assert.equal(result.status, 0);
  const approved = JSON.parse(result.stdout) as { token: string };
  assert.equal((await f.send(approved.token)).status, 200);
});

test('operator bootstraps a named invite with an approved credential in its fragment', async t => {
  const f = await makeFixture();
  t.after(() => f.close());
  const issued = runOperator(f.db, ['invite', '  María  ']);
  assert.ok('link' in issued && typeof issued.link === 'string');
  const url = new URL(issued.link);
  assert.equal(url.origin + url.pathname, 'https://notes-staging.f7z.io/invite');
  assert.equal(url.search, '');
  const payload = JSON.parse(Buffer.from(url.hash.slice(4), 'base64url').toString('utf8'));
  assert.equal(payload.name, 'María');
  assert.equal((await f.send(payload.credential)).status, 200);
});

test('linked devices use a stable roster and fresh in-app invites stay unlinked', async t => {
  const events: object[] = [];
  const f = await makeFixture(event => events.push(event));
  t.after(() => f.close());

  const alex = runOperator(f.db, ['member-add', 'Alex', 'First Alex']);
  const otherAlex = runOperator(f.db, ['member-add', 'Alex', 'Second Alex']);
  assert.ok('memberID' in alex && 'memberID' in otherAlex);
  assert.notEqual(alex.memberID, otherAlex.memberID);

  function personalInvite(memberID: string) {
    const issued = runOperator(f.db, ['invite-member', memberID]);
    assert.ok('link' in issued && typeof issued.link === 'string');
    const url = new URL(issued.link);
    const payload = JSON.parse(Buffer.from(url.hash.slice(4), 'base64url').toString('utf8')) as {
      name: string; credential: string;
    };
    return { token: payload.credential, installationID: issued.installationID };
  }
  const first = personalInvite(alex.memberID);
  const second = personalInvite(alex.memberID);
  for (const token of [first.token, second.token]) {
    const roster = (await f.send(token)).value.roster;
    assert.equal(roster?.currentMemberID, alex.memberID);
    assert.equal(roster?.members.length, 2);
    assert.equal(roster?.members.find(member => member.id === otherAlex.memberID)?.detail, 'Second Alex');
  }
  assert.equal((await f.send(f.a.token)).value.roster?.currentMemberID, null);

  const invite = await f.invite(first.token);
  assert.equal(invite.status, 201);
  assert.equal(invite.cache, 'no-store');
  assert.ok(invite.value.token);
  assert.notEqual(invite.value.token, first.token);
  assert.equal((await f.send(invite.value.token)).value.roster?.currentMemberID, null);
  assert.deepEqual((await f.invite()).value, { code: 'approval_required' });

  runOperator(f.db, ['member-update', alex.memberID, 'Alexander']);
  await f.restart();
  assert.equal((await f.send(second.token)).value.roster?.members
    .find(member => member.id === alex.memberID)?.name, 'Alexander');

  const rotated = runOperator(f.db, ['rotate', first.installationID]);
  assert.ok('token' in rotated);
  assert.equal((await f.send(rotated.token)).value.roster?.currentMemberID, alex.memberID);
  assert.equal((await f.invite(first.token)).status, 401);

  const noteID = randomUUID();
  await f.send(second.token, { kind: 'write', mutationID: randomUUID(), noteID, base: null, body: 'Packing' });
  const peer = await connect(f.liveURL, second.token);
  peer.send({ type: 'join', noteID, name: 'Alexander' });
  await peer.next('joined');

  assert.deepEqual(runOperator(f.db, ['member-retire', alex.memberID]), { retired: true });
  const closed = once(peer.ws, 'close');
  peer.send({ type: 'presence', editing: true, range: null });
  assert.equal((await closed)[0], 1008);
  assert.equal((await f.send(second.token)).status, 401);
  assert.equal((await f.send(rotated.token)).status, 401);
  assert.equal((await f.invite(second.token)).status, 401);
  await assert.rejects(() => connect(f.liveURL, second.token), /401/);
  const oldInvite = await f.send(invite.value.token);
  assert.equal(oldInvite.status, 200);
  assert.equal(oldInvite.value.roster.members.find(member => member.id === alex.memberID)?.active, false);
  assert.throws(() => personalInvite(alex.memberID), /active household member/i);
  assert.throws(() => runOperator(f.db, ['rotate', second.installationID]), /member is retired/i);
  const logs = JSON.stringify(events);
  for (const privateValue of [alex.memberID, second.token, invite.value.token, 'Alexander']) {
    assert.equal(logs.includes(privateValue), false);
  }
});
