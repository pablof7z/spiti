import assert from 'node:assert/strict';
import { once } from 'node:events';
import type { AddressInfo } from 'node:net';
import { setTimeout as delay } from 'node:timers/promises';
import test from 'node:test';
import { createTelegramInbox } from '../src/telegram-inbox.ts';
import { startTelegramInboxWorker } from '../src/telegram-inbox-worker.ts';
import type { TelegramUpdate } from '../src/telegram.ts';

const auth = { authorization: 'Bearer delivery-test' };

test('debounces per topic, delivers tagged messages over WebSocket, and falls back without duplicate processing', async (t) => {
  const quietMs = 800;
  const inbox = createTelegramInbox(':memory:', {
    webhookSecret: 'telegram-test', workerToken: 'delivery-test', botId: 99,
    botUsername: 'transparent_bot', chatIds: [-100], userIds: [9],
    captureUsers: { 8: [-100] },
  }, quietMs);
  t.after(() => inbox.close());
  inbox.server.listen(0, '127.0.0.1');
  await once(inbox.server, 'listening');
  const base = `http://127.0.0.1:${(inbox.server.address() as AddressInfo).port}/telegram`;
  const post = (id: number, text: string, user = 9, topic = 2, wireId = id, chatId = -100) => fetch(`${base}/webhook`, {
    method: 'POST',
    headers: { 'x-telegram-bot-api-secret-token': 'telegram-test' },
    body: JSON.stringify({
      update_id: wireId, message: {
        chat: { id: chatId, type: chatId > 0 ? 'private' : 'supergroup' }, message_id: id, date: 1, message_thread_id: topic,
        from: { id: user, is_bot: false },
        ...(text ? { caption: text } : { photo: [{ file_id: "shopping_photo", width: 320, height: 240 }] }),
      },
    }),
  });
  const handled: number[][] = [];
  let releaseTagged: (() => void) | undefined;
  const bridge = {
    async handleBatch(updates: TelegramUpdate[]) {
      handled.push(updates.map((item) => item.message!.message_id));
      for (const item of updates) {
        if (item.message?.message_id === 2) assert.equal(item.message.photo?.[0].file_id, 'shopping_photo');
      }
      if (updates[0].message!.message_id === 4) {
        await new Promise<void>((resolve) => { releaseTagged = resolve; });
      }
      if (updates[0].message!.message_id === 6) throw new Error('test gateway retry');
    },
  };
  async function check(expected: number[][]) {
    for (let i = 0; i < 80 && handled.length < expected.length; i++) await delay(20);
    assert.deepEqual(handled, expected);
  }

  assert.equal((await fetch(`${base}/inbox`)).status, 401);
  const stopPush = startTelegramInboxWorker({ url: `${base}/inbox`, token: 'delivery-test', bridge, pollingInterval: 60_000 });
  t.after(stopPush);
  assert.equal((await post(1, 'Buy apples')).status, 204);
  await delay(200);
  await post(2, '');
  await post(3, 'Unmapped actor', 7);
  await post(31, 'Unapproved chat', 8, 2, 31, -200);
  await post(32, 'Unapproved direct message', 8, 2, 32, 8);
  await post(33, '/pause@transparent_bot', 8);
  await post(4, '@transparent_bot Capture this immediately');
  await check([[4]]);
  await post(7, '/stop@transparent_bot');
  await check([[4], [7]]);
  releaseTagged?.();
  const early = await fetch(`${base}/inbox?priority=batch`, { headers: auth });
  assert.deepEqual(await early.json(), []);
  await check([[4], [7], [1, 2]]);
  stopPush();

  const stopPoll = startTelegramInboxWorker({
    url: `${base}/inbox`, token: 'delivery-test', bridge, pollingInterval: 100, useWebSocket: false,
  });
  t.after(stopPoll);
  await post(4, '@transparent_bot Duplicate', 9, 2, 45);
  await post(1, 'Duplicate', 9, 2, 46);
  await post(6, '@transparent_bot Test deferred delivery');
  await post(5, 'Fallback note', 8, 3);
  await check([[4], [7], [1, 2], [6], [5]]);
  await delay(150);
  assert.deepEqual(handled, [[4], [7], [1, 2], [6], [5]]);
});
