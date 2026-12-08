import assert from 'node:assert/strict';
import { test } from 'node:test';
import { fixture } from './fixture.ts';
import { Telegram } from '../src/telegram.ts';

const response = (result: unknown) => Response.json({ ok: true, result });

test('Telegram verifies and replies to the configured supergroup', async t => {
  const f = fixture(); t.after(f.close);
  let group = { id: f.config.chatId, is_forum: false, type: 'supergroup' };
  let replyChatId = f.config.chatId;
  const calls: string[] = [];
  const request: typeof fetch = async (input, init) => {
    const method = String(input).split('/').at(-1) ?? '';
    calls.push(method);
    if (method === 'getMe') return response({ id: f.config.botId, username: f.config.botUsername, is_bot: true });
    if (method === 'getChat') return response(group);
    if (method === 'sendMessage') {
      assert.deepEqual(JSON.parse(String(init?.body)), {
        chat_id: f.config.chatId, text: 'A task response', link_preview_options: { is_disabled: true },
      });
      return response({ chat: { id: replyChatId } });
    }
    throw Error('unexpected_call');
  };
  const bot = new Telegram(f.config, `${f.config.botId}:${'F'.repeat(36)}`, request);
  await bot.preflight();
  assert.equal(await bot.reply('A task response'), 'acknowledged');
  assert.deepEqual(calls, ['getMe', 'getChat', 'sendMessage']);
  replyChatId -= 1;
  assert.equal(await bot.reply('A task response'), 'unknown');
  group = { ...group, type: 'group' };
  await bot.preflight();
  group = { ...group, id: f.config.chatId - 1 };
  await assert.rejects(bot.preflight(), /telegram_403/);
  group = { ...group, id: f.config.chatId, is_forum: true };
  await assert.rejects(bot.preflight(), /telegram_403/);
});

test('Telegram voice download uses the file API, validates its path, and bounds the stream', async t => {
  const f = fixture(); t.after(f.close);
  const responses: Response[] = [
    response({ file_path: 'voice/file_42.oga' }), new Response('audio'),
    response({ file_path: '../file_42.oga' }),
    response({ file_path: 'voice/file_42.oga' }), new Response(new Uint8Array(4 * 1024 * 1024 + 1)),
  ];
  const paths: string[] = [];
  const request: typeof fetch = async (input, init) => {
    const url = new URL(String(input));
    assert.equal(url.origin, 'https://api.telegram.org');
    assert.equal(init?.redirect, 'error');
    paths.push(url.pathname.endsWith('/getFile') ? 'getFile' : url.pathname.split('/').slice(-2).join('/'));
    const next = responses.shift();
    assert(next);
    return next;
  };
  const bot = new Telegram(f.config, `${f.config.botId}:${'F'.repeat(36)}`, request);
  const voice = { file_id: 'telegram-file', duration: 6 };
  assert.equal(String(await bot.downloadVoice(voice)), 'audio');
  await assert.rejects(bot.downloadVoice(voice), /telegram_400/);
  await assert.rejects(bot.downloadVoice(voice), /telegram_400/);
  assert.deepEqual(paths, ['getFile', 'voice/file_42.oga', 'getFile', 'getFile', 'voice/file_42.oga']);
});
