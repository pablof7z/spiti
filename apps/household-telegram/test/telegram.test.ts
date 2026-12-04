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
    if (method === 'getChat') return response({ id: f.config.chatId, is_forum: true, type: 'supergroup', title: 'Household Mgmt Staging' });
    if (method === 'sendMessage') return response({ chat: { id: f.config.chatId }, message_thread_id: 1 });
    throw Error('unexpected_call');
  };
  const bot = new Telegram(f.config, `${f.config.botId}:${'F'.repeat(36)}`, request);
  await bot.preflight();
  assert.equal(await bot.reply('A staging response'), 'unknown');
  assert.deepEqual(calls.map(call => call.method), ['getMe', 'getChat', 'sendMessage']);
  assert.equal(calls[2].body.chat_id, f.config.chatId);
  assert.equal(calls[2].body.message_thread_id, f.config.topicId);
});


test('preflight rejects a production group even when its ID matches the mistaken configuration', async t => {
  const f = fixture(); t.after(f.close);
  const request: typeof fetch = async input => {
    const method = String(input).split('/').at(-1);
    if (method === 'getMe') return response({ id: f.config.botId, username: f.config.botUsername, is_bot: true });
    if (method === 'getChat') return response({ id: f.config.chatId, is_forum: true, type: 'supergroup', title: 'Household Mgmt' });
    throw Error('unexpected_call');
  };
  const bot = new Telegram(f.config, `${f.config.botId}:${'F'.repeat(36)}`, request);
  await assert.rejects(bot.preflight(), /telegram_403/);
});

test('General replies omit the thread ID and acknowledge a General result only', async t => {
  const f = fixture(() => 'acknowledged', 1); t.after(f.close);
  let responseIsNamedTopic = false;
  const request: typeof fetch = async (input, init) => {
    assert.equal(String(input).split('/').at(-1), 'sendMessage');
    const body = JSON.parse(String(init?.body)) as Record<string, unknown>;
    assert.equal(body.chat_id, f.config.chatId);
    assert.equal('message_thread_id' in body, false);
    return response({ chat: { id: f.config.chatId }, ...(responseIsNamedTopic ? { is_topic_message: true, message_thread_id: 12 } : {}) });
  };
  const bot = new Telegram(f.config, `${f.config.botId}:${'F'.repeat(36)}`, request);
  assert.equal(await bot.reply('A staging response'), 'acknowledged');
  responseIsNamedTopic = true;
  assert.equal(await bot.reply('A staging response'), 'unknown');
});
