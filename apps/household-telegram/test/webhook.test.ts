import assert from 'node:assert/strict';
import { once } from 'node:events';
import { test } from 'node:test';
import { enroll } from '../src/enrollment.ts';
import { webhook } from '../src/webhook.ts';
import { fixture } from './fixture.ts';

test('webhook authenticates before invoking the serial update handler', async t => {
  const handled: number[] = [];
  const secret = 'j'.repeat(48);
  const server = webhook(secret, async update => { handled.push(update.update_id); }, () => false);
  t.after(() => server.close());
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const address = server.address();
  assert(address && typeof address !== 'string');
  const base = `http://127.0.0.1:${address.port}`;
  const post = (header: string, body: string) => fetch(`${base}/telegram/webhook`, {
    method: 'POST', headers: { 'X-Telegram-Bot-Api-Secret-Token': header }, body,
  });
  assert.equal(await (await fetch(`${base}/healthz`)).text(), 'awaiting-staging-setup\n');
  assert.equal((await post('q'.repeat(48), '{"update_id":1}')).status, 401);
  assert.equal((await post(secret, 'broken JSON')).status, 400);
  assert.equal((await post(secret, '{"update_id":2}')).status, 204);
  assert.deepEqual(handled, [2]);
});

test('one-time enrollment requires a staging topic and the designated owner', t => {
  const f = fixture(); t.after(f.close);
  const setup = { directory: f.directory, botId: f.config.botId, botUsername: 'stagingbot', owner: 'pablof7z', provider: 'ollama', model: 'test-model' };
  const chat = { title: 'Household Mgmt Staging', id: f.config.chatId, type: 'supergroup', is_forum: true };
  const from = { id: 33, is_bot: false, username: 'pablof7z' };
  assert.equal(enroll(f.update(1, '/setup@stagingbot', { chat, from: { ...from, username: 'someone_else' } }), setup), undefined);
  assert.equal(enroll(f.update(1, '/setup@stagingbot', { from, chat: { ...chat, title: 'Household Mgmt' } }), setup), undefined);
  assert.equal(enroll(f.update(1, '/setup@stagingbot', { chat, from, is_topic_message: undefined, message_thread_id: undefined }), setup)?.topicId, 1);
  assert.equal(enroll(f.update(1, '/setup@stagingbot', { chat, from, is_topic_message: false, message_thread_id: 87 }), setup)?.topicId, 1);
  assert.equal(enroll(f.update(1, '/setup@stagingbot', { chat, from, is_topic_message: true, message_thread_id: undefined }), setup), undefined);
  const config = enroll(f.update(1, '/setup@stagingbot', { chat, from }), setup);
  assert.equal(config?.chatId, chat.id);
  assert.equal(config?.topicId, 12);
  assert.deepEqual(config?.operators, [33]);
  assert.equal(config?.approvedFingerprints.length, 3);
});
