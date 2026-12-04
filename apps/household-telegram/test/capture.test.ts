import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { body, fixture } from './fixture.ts';

test('approved request previews the exact entry before an authorized confirmation writes it once', async t => {
  const f = fixture(); t.after(f.close);
  await f.send(1, '/resume@stagingbot');
  await f.send(2, `/capture@stagingbot ${body}`);
  const proposal = f.store.status().proposals[0];
  assert.equal(proposal.state, 'pending');
  assert.match(f.outputs.at(-1) ?? '', /Refill the guest-room water jug.*Sam/s);
  assert.equal(readFileSync(f.path, 'utf8'), '# Staging tasks\n');
  await f.send(3, `/confirm@stagingbot ${proposal.id}`);
  await f.send(4, `/confirm@stagingbot ${proposal.id}`);
  const saved = readFileSync(f.path, 'utf8');
  assert.equal(saved.split('<!-- household-task:').length, 2);
  assert.match(saved, /Refill the guest\\-room water jug.*Sam/s);
  assert.equal(f.store.status().proposals[0].state, 'applied');
});

test('ambiguous and declined proposals do not write an entry', async t => {
  const f = fixture(); t.after(f.close);
  await f.send(1, '/resume@stagingbot');
  await f.send(2, '/capture@stagingbot Something unclear');
  assert.match(f.outputs.at(-1) ?? '', /clearer|more specific/i);
  await f.send(3, `/capture@stagingbot ${body}`);
  const { id } = f.store.status().proposals[0];
  await f.send(4, `/decline@stagingbot ${id}`);
  await f.send(5, `/confirm@stagingbot ${id}`);
  assert.equal(f.store.status().proposals[0].state, 'declined');
  assert.equal(readFileSync(f.path, 'utf8'), '# Staging tasks\n');
});

test('a proposal with unconfirmed preview delivery cannot be approved', async t => {
  const f = fixture(text => text.startsWith('Proposed task') ? 'unknown' : 'acknowledged'); t.after(f.close);
  await f.send(1, '/resume@stagingbot');
  await f.send(2, `/capture@stagingbot ${body}`);
  const { id, state } = f.store.status().proposals[0];
  assert.equal(state, 'failed');
  await f.send(3, `/confirm@stagingbot ${id}`);
  assert.equal(readFileSync(f.path, 'utf8'), '# Staging tasks\n');
});

test('a second request for the same task asks about the existing entry', async t => {
  const f = fixture(); t.after(f.close);
  await f.send(1, '/resume@stagingbot');
  await f.send(2, `/capture@stagingbot ${body}`);
  await f.send(3, `/confirm@stagingbot ${f.store.status().proposals[0].id}`);
  await f.send(4, `/capture@stagingbot ${body}`);
  assert.match(f.outputs.at(-1) ?? '', /similar task/);
  assert.equal(f.store.status().proposals.length, 1);
});
