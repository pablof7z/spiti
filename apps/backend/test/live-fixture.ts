import assert from 'node:assert/strict';
import { once } from 'node:events';
import { setTimeout as sleep } from 'node:timers/promises';
import WebSocket from 'ws';
import type { LiveInput, LiveOutput } from '../src/live-contract.ts';

export async function connect(url: string, token: string) {
  const ws = new WebSocket(url, { headers: { Authorization: `Bearer ${token}` } });
  const messages: LiveOutput[] = [];
  ws.on('message', data => messages.push(JSON.parse(data.toString())));
  await once(ws, 'open');
  return {
    ws, messages,
    send(input: LiveInput) { ws.send(JSON.stringify(input)); },
    async next(type: LiveOutput['type']) {
      const deadline = Date.now() + 3500;
      while (!messages.some(message => message.type === type) && Date.now() < deadline) await sleep(5);
      const index = messages.findIndex(message => message.type === type);
      assert.notEqual(index, -1, `missing ${type}`);
      return messages.splice(index, 1)[0];
    },
  };
}
