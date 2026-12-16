import { WebSocket } from 'ws';
import type { TelegramBridge } from './telegram.ts';
import type { InboxEntry } from './telegram-inbox.ts';
import { telegramPollMs } from './telegram-delivery.ts';

type Priority = 'control' | 'immediate' | 'batch';

export function startTelegramInboxWorker({
  url, token, bridge, pollingInterval = telegramPollMs, useWebSocket = true,
}: {
  url: string;
  token: string;
  bridge: Pick<TelegramBridge, 'handleBatch'>;
  pollingInterval?: number;
  useWebSocket?: boolean;
}) {
  const headers = { authorization: `Bearer ${token}` };
  const priorities: Priority[] = ['control', 'immediate', 'batch'];
  const requested = new Set<Priority>();
  const running = new Set<Priority>();
  let stopped = false;
  let socket: WebSocket | undefined;
  let reconnect: NodeJS.Timeout | undefined;
  let keepalive: NodeJS.Timeout | undefined;

  async function drain(priority: Priority) {
    if (stopped || running.has(priority)) return;
    running.add(priority);
    try {
      while (!stopped && requested.delete(priority)) {
        while (!stopped) {
          const res = await fetch(`${url}?priority=${priority}`, {
            headers, signal: AbortSignal.timeout(15_000),
          });
          if (!res.ok) throw new Error('inbox_read_failed');
          const items = await res.json() as InboxEntry[];
          if (!items.length || stopped) break;
          let retry = false;
          try {
            await bridge.handleBatch(items.map((item) => item.update));
          } catch {
            retry = true;
            console.error(JSON.stringify({ event: 'telegram_batch_deferred', priority, size: items.length }));
          }
          const ack = await fetch(retry ? `${url}?retry=true` : url, {
            method: 'POST',
            headers: { ...headers, 'content-type': 'application/json' },
            body: JSON.stringify(items.map((item) => item.key)),
            signal: AbortSignal.timeout(15_000),
          });
          if (!ack.ok) throw new Error('inbox_ack_failed');
          if (!retry) console.log(JSON.stringify({ event: 'telegram_batch_delivered', priority, size: items.length }));
        }
      }
    } catch {
      console.error(JSON.stringify({ event: 'telegram_inbox_delivery_failed', priority }));
    } finally {
      running.delete(priority);
    }
  }

  function wake() {
    for (const priority of priorities) {
      requested.add(priority);
      void drain(priority);
    }
  }

  const wakeUrl = new URL(`${url}/wake`);
  wakeUrl.protocol = wakeUrl.protocol === 'https:' ? 'wss:' : 'ws:';
  function connect() {
    if (stopped) return;
    const client = new WebSocket(wakeUrl, { headers, handshakeTimeout: 15_000 });
    socket = client;
    const renew = () => {
      clearTimeout(keepalive);
      keepalive = setTimeout(() => client.terminate(), 75_000);
    };
    client.on('open', () => {
      console.log(JSON.stringify({ event: 'telegram_inbox_websocket_connected' }));
      renew();
    });
    client.on('ping', renew);
    client.on('message', wake);
    client.on('error', () => client.terminate());
    client.on('close', () => {
      clearTimeout(keepalive);
      if (!stopped) reconnect = setTimeout(connect, 15_000);
    });
  }

  const poll = setInterval(() => {
    console.log(JSON.stringify({ event: 'telegram_inbox_poll' }));
    wake();
  }, pollingInterval);
  wake();
  if (useWebSocket) connect();
  return () => {
    stopped = true;
    clearTimeout(reconnect);
    clearTimeout(keepalive);
    clearInterval(poll);
    socket?.terminate();
  };
}
