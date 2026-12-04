import assert from 'node:assert/strict';
import { test } from 'node:test';
import { fixture } from './fixture.ts';
import { Telegram } from '../src/telegram.ts';

const response = (result: unknown) => Response.json({ ok: true, result });

test('Telegram uses only the configured destination and has no General fallback', async t => {
  const f = fixture(); t.after(f.close);
  const calls: { method: string; body: Record<string, unknown> }[] = [];
  const request: typeof fetch = async (input, init) => {
    const method = String(input).split('/').at(-1) ?? '';
    const body = JSON.parse(String(init?.body)) as Record<string, unknown>;
    calls.push({ method, body });
    if (method === 'getMe') return response({ id: f.config.botId, username: f.config.botUsername, is_bot: true });
    if (method === 'getWebhookInfo') return response({ url: '' });
    if (method === 'getChat') return response({ id: f.config.chatId, is_forum: true, type: 'supergroup', title: 'Household Mgmt Staging' });
    if (method === 'getUpdates') return response([]);
    if (method === 'sendMessage') return response({ chat: { id: f.config.chatId }, message_thread_id: 1 });
    throw Error('unexpected_call');
  };
  const bot = new Telegram(f.config, `${f.config.botId}:${'F'.repeat(36)}`, request);
  await bot.preflight();
  await bot.poll(23, new AbortController().signal);
  assert.equal(await bot.reply('A staging response'), 'unknown');
  assert.deepEqual(calls.map(call => call.method), ['getMe', 'getWebhookInfo', 'getChat', 'getUpdates', 'sendMessage']);
  assert.equal(calls[3].body.offset, 23);
  assert.deepEqual(calls[3].body.allowed_updates, ['message']);
  assert.equal(calls[4].body.chat_id, f.config.chatId);
  assert.equal(calls[4].body.message_thread_id, f.config.topicId);
});


test('preflight rejects a production group even when its ID matches the mistaken configuration', async t => {
  const f = fixture(); t.after(f.close);
  const request: typeof fetch = async input => {
    const method = String(input).split('/').at(-1);
    if (method === 'getMe') return response({ id: f.config.botId, username: f.config.botUsername, is_bot: true });
    if (method === 'getWebhookInfo') return response({ url: '' });
    if (method === 'getChat') return response({ id: f.config.chatId, is_forum: true, type: 'supergroup', title: 'Household Mgmt' });
    throw Error('unexpected_call');
  };
  const bot = new Telegram(f.config, `${f.config.botId}:${'F'.repeat(36)}`, request);
  await assert.rejects(bot.preflight(), /telegram_403/);
});
