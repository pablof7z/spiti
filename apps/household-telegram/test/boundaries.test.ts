import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { body, fixture, now } from './fixture.ts';

test('route, sender, and capture approval are checked before any model input', async t => {
  const f = fixture(); t.after(f.close);
  await f.send(1, '/resume@fixturebot');
  const capture = `/capture@fixturebot ${body}`;
  await f.send(2, 'Ordinary private conversation');
  await f.send(3, capture, { message_thread_id: 44 });
  await f.send(4, capture, { is_topic_message: false, message_thread_id: 12 });
  await f.send(5, capture, { sender_chat: { id: f.config.chatId } });
  await f.send(6, capture, { from: { id: 11, is_bot: false } });
  await f.send(7, capture, { from: { id: 10, is_bot: true } });
  await f.send(8, capture, { chat: { id: -1000000001250, type: 'supergroup', is_forum: true } });
  await f.send(9, '/capture@otherbot Refill the guest-room water jug');
  await f.send(10, capture, { entities: [] });
  await f.bot.handle({ ...f.update(11, capture), message: undefined });
  assert.deepEqual(f.modelInputs, []);
  assert.equal(f.outputs.length, 1);
  await f.send(12, '/capture@fixturebot Unapproved private message');
  assert.deepEqual(f.modelInputs, []);
  assert.match(f.outputs.at(-1) ?? '', /approved capture examples/);
  assert.doesNotMatch(JSON.stringify(f.store.status()), /Unapproved private message|Ordinary private conversation/);
  await f.send(13, capture);
  const { id } = f.store.status().proposals[0];
  const before = f.outputs.length;
  await f.send(14, `/confirm@fixturebot ${id}`, { from: { id: 11, is_bot: false } });
  assert.equal(f.outputs.length, before);
  assert.equal(f.store.proposal(id)?.state, 'pending');
});

test('pause invalidates pending proposals and delayed captures cannot run after resume', async t => {
  const f = fixture(); t.after(f.close);
  await f.send(1, '/resume@fixturebot');
  await f.send(2, `/capture@fixturebot ${body}`);
  const { id } = f.store.status().proposals[0];
  await f.send(3, '/pause@fixturebot');
  await f.send(4, `/confirm@fixturebot ${id}`);
  await f.send(5, '/resume@fixturebot', { date: now + 2 });
  await f.send(6, `/capture@fixturebot ${body}`, { date: now + 1 });
  await f.send(7, `/confirm@fixturebot ${id}`, { date: now + 3 });
  assert.equal(f.store.proposal(id)?.state, 'invalidated');
  assert.equal(readFileSync(f.path, 'utf8'), '# Household tasks\n');
  assert.equal(f.modelInputs.length, 1);
  await f.send(8, `/capture@fixturebot ${body}`, { date: now + 3 });
  assert.equal(f.store.status().proposals[0].state, 'pending');
});

test('a configured General topic accepts setup retries and capture replies but ignores named topics', async t => {
  const f = fixture(() => 'acknowledged', 1); t.after(f.close);
  await f.send(1, '/setup@fixturebot');
  assert.match(f.outputs.at(-1) ?? '', /configured.*Paused/);
  await f.send(2, '/resume@fixturebot');
  await f.send(3, `/capture@fixturebot ${body}`, { is_topic_message: true, message_thread_id: 12 });
  assert.deepEqual(f.modelInputs, []);
  await f.send(4, `/capture@fixturebot ${body}`, { is_topic_message: undefined, message_thread_id: 87 });
  assert.deepEqual(f.modelInputs, [body]);
  const { id } = f.store.status().proposals[0];
  await f.send(5, `/confirm@fixturebot ${id}`);
  assert.match(readFileSync(f.path, 'utf8'), new RegExp(id));
});
