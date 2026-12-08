import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { body, fixture, now } from './fixture.ts';

test('route, sender, and capture approval are checked before any model input', async t => {
  const f = fixture(); t.after(f.close);
  await f.send(1, '/resume@fixturebot');
  const capture = `/capture@fixturebot ${body}`;
  await f.send(2, 'Ordinary private conversation');
  await f.send(5, capture, { sender_chat: { id: f.config.chatId } });
  await f.send(6, capture, { from: { id: 11, is_bot: false } });
  await f.send(7, capture, { from: { id: 10, is_bot: true } });
  await f.send(8, capture, { chat: { id: -1000000001250, type: 'supergroup' } });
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

test('the configured supergroup accepts setup retries and captures without topics', async t => {
  const f = fixture(); t.after(f.close);
  await f.send(1, '/setup@fixturebot');
  assert.match(f.outputs.at(-1) ?? '', /configured.*Paused/);
  await f.send(2, '/resume@fixturebot');
  await f.send(4, `/capture@fixturebot ${body}`);
  assert.deepEqual(f.modelInputs, [{ text: body, source: 'typed_command' }]);
  const { id } = f.store.status().proposals[0];
  await f.send(5, `/confirm@fixturebot ${id}`);
  assert.match(readFileSync(f.path, 'utf8'), new RegExp(id));
});

test('authorized voice notes reach Pi once with speech-to-text provenance and require confirmation', async t => {
  const f = fixture(() => 'acknowledged', body); t.after(f.close);
  const voice = { file_id: 'telegram-file', duration: 6 };
  const note = { voice, text: undefined, entities: undefined };
  await f.send(1, '', note);
  await f.send(2, '/resume@fixturebot');
  await f.send(3, '', { ...note, chat: { id: -1000000001250, type: 'supergroup' } });
  await f.send(4, '', { ...note, from: { id: 11, is_bot: false } });
  assert.deepEqual(f.voiceInputs, []);
  await f.send(5, '', note);
  await f.send(5, '', note);
  assert.deepEqual(f.voiceInputs, [voice]);
  assert.deepEqual(f.modelInputs, [{ text: body, source: 'telegram_voice_stt' }]);
  assert.match(f.outputs.at(-1) ?? '', /Proposed task from voice note/);
  assert.equal(readFileSync(f.path, 'utf8'), '# Household tasks\n');
  const { id } = f.store.status().proposals[0];
  await f.send(6, `/confirm@fixturebot ${id}`);
  assert.match(readFileSync(f.path, 'utf8'), new RegExp(id));
});

test('Brain dump accepts local text and voice, with confirmation confined to the source group', async t => {
  const f = fixture(() => 'acknowledged', 'The jug is on the shelf.'); t.after(f.close);
  await f.send(1, '/resume@fixturebot');
  await f.send(2, body);
  await f.sendBrainDump(2, body, { from: { id: 11, is_bot: false } });
  assert.equal(f.modelInputs.length, 0);
  await f.sendBrainDump(3, 'The jug is on the shelf.');
  await f.sendBrainDump(4, '', { voice: { file_id: 'telegram-file', duration: 6 } });
  await f.sendBrainDump(7, 'Something unclear');
  assert.deepEqual(f.brainDumpOutputs, []);
  assert.deepEqual(f.modelInputs.map(input => input.source), ['telegram_text_note', 'telegram_voice_stt', 'telegram_text_note']);
  await f.sendBrainDump(5, body);
  assert.match(f.brainDumpOutputs.at(-1) ?? '', /Proposed task/);
  assert.equal(f.outputs.length, 1);
  const { id } = f.store.status().proposals[0];
  await f.send(6, `/confirm@fixturebot ${id}`);
  assert.equal(f.store.proposal(id)?.state, 'pending');
  assert.equal(readFileSync(f.path, 'utf8'), '# Household tasks\n');
  await f.sendBrainDump(6, `/confirm@fixturebot ${id}`);
  assert.equal(f.store.proposal(id)?.state, 'applied');
  assert.match(f.brainDumpOutputs.at(-1) ?? '', /Saved task/);
});
