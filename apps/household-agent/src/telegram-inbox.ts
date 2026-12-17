import { createServer, type IncomingMessage } from 'node:http';
import { DatabaseSync } from 'node:sqlite';
import { WebSocket, WebSocketServer } from 'ws';
import { isExplicitTelegramMessage, isTelegramControl, telegramMessageKey, telegramPollMs, telegramText } from './telegram-delivery.ts';
import { verifyTelegramSecret, type TelegramUpdate } from './telegram.ts';

const batchLimit = 12;
const webhookLimit = 256 * 1024;
const debounceMs = 5 * 60_000;
const inboxPath = '/telegram/inbox';

export type InboxEntry = { key: string; update: TelegramUpdate };
export type InboxConfig = {
  webhookSecret: string;
  workerToken: string;
  botId: number;
  botUsername: string;
  chatIds: number[];
  userIds: number[];
  captureUsers?: Record<string, number[]>;
  channelAuthors?: Record<string, number>;
};

async function readJson(request: IncomingMessage): Promise<unknown> {
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of request) {
    size += chunk.length;
    if (size > webhookLimit) return null;
    chunks.push(chunk as Buffer);
  }
  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8'));
  } catch {
    return null;
  }
}

export function createTelegramInbox(dbPath: string, config: InboxConfig, quietMs = debounceMs) {
  const db = new DatabaseSync(dbPath);
  db.exec(`
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = FULL;
    CREATE TABLE IF NOT EXISTS inbox (
      key TEXT PRIMARY KEY,
      lane TEXT NOT NULL,
      immediate INTEGER NOT NULL,
      ready_at INTEGER NOT NULL,
      payload TEXT
    );
    CREATE INDEX IF NOT EXISTS inbox_pending ON inbox(immediate, ready_at) WHERE payload IS NOT NULL;
  `);
  const ws = new WebSocketServer({ noServer: true, maxPayload: 64 });
  const authorized = (req: IncomingMessage) =>
    verifyTelegramSecret(req.headers.authorization, `Bearer ${config.workerToken}`);
  const allowedChats = new Set(config.chatIds);
  const allowedUsers = new Set(config.userIds);
  let wakeTimer: NodeJS.Timeout | undefined;

  function wake() {
    for (const socket of ws.clients) {
      if (socket.readyState === WebSocket.OPEN) socket.send('ready');
    }
  }

  function scheduleWake() {
    clearTimeout(wakeTimer);
    const now = Date.now();
    const next = db.prepare('SELECT MIN(ready_at) AS time FROM inbox WHERE payload IS NOT NULL AND ready_at > ?')
      .get(now)?.time;
    if (typeof next === 'number') {
      wakeTimer = setTimeout(() => {
        wake();
        scheduleWake();
      }, next - now);
    }
  }

  function accept(update: TelegramUpdate): void {
    const message = update.message ?? update.channel_post;
    if (!message || !Number.isSafeInteger(message.chat?.id) || !Number.isSafeInteger(message.message_id)) return;
    const chatId = message.chat.id;
    let captureOnly = false;
    if (update.channel_post) {
      if (message.chat.type !== 'channel' || !allowedUsers.has(config.channelAuthors?.[String(chatId)] ?? 0)) return;
    } else {
      const { chat, from } = message;
      const inGroup = chat.type === 'group' || chat.type === 'supergroup';
      if (message.sender_chat !== undefined || from?.is_bot !== false) return;
      if (chat.type !== 'private' && (!inGroup || !allowedChats.has(chatId))) return;
      captureOnly = inGroup && config.captureUsers?.[String(from.id)]?.includes(chatId) === true;
      if (!allowedUsers.has(from.id) && !captureOnly) {
        if (inGroup) console.info(JSON.stringify({ event: 'telegram_sender_unmapped', chatId, messageId: message.message_id }));
        return;
      }
    }
    if (!telegramText(message) && !message.voice?.file_id && !(Array.isArray(message.photo) && message.photo.length)) return;

    const key = telegramMessageKey(chatId, message.message_id);
    const lane = `${chatId}:${message.message_thread_id ?? 0}:${message.from?.id ?? 0}`;
    const control = update.message && isTelegramControl(message, config.botUsername);
    if (captureOnly && control) return;
    const priority = control ? 2
      : Number(isExplicitTelegramMessage(message, config.botUsername, config.botId));
    const immediate = priority !== 0;
    const now = Date.now();
    const ready = immediate ? now : now + quietMs;
    db.exec('BEGIN IMMEDIATE');
    try {
      const result = db.prepare('INSERT OR IGNORE INTO inbox VALUES (?, ?, ?, ?, ?)')
        .run(key, lane, priority, ready, JSON.stringify(update));
      if (result.changes && !immediate) {
        db.prepare(`UPDATE inbox SET ready_at = ?
          WHERE lane = ? AND immediate = 0 AND payload IS NOT NULL AND ready_at > ?`)
          .run(ready, lane, now);
      }
      db.exec('COMMIT');
      if (!result.changes) return;
    } catch (error) {
      db.exec('ROLLBACK');
      throw error;
    }
    wake();
    if (!immediate) scheduleWake();
    console.log(JSON.stringify({ event: 'telegram_received', key, immediate }));
  }

  const server = createServer(async (req, res) => {
    res.setHeader('cache-control', 'no-store');
    const end = (status: number) => { res.statusCode = status; res.end(); };
    try {
      const url = new URL(req.url ?? '/', 'http://localhost');
      if (req.method === 'GET' && url.pathname === '/healthz') return end(200);
      if (req.method === 'POST' && url.pathname === '/telegram/webhook') {
        if (!verifyTelegramSecret(req.headers['x-telegram-bot-api-secret-token'], config.webhookSecret)) return end(401);
        const update = await readJson(req) as TelegramUpdate | null;
        if (!Number.isSafeInteger(update?.update_id) || !update) return end(400);
        accept(update);
        return end(204);
      }
      if (url.pathname !== inboxPath) return end(404);
      if (!authorized(req)) return end(401);

      if (req.method === 'GET') {
        const priority = url.searchParams.get('priority');
        const immediate = priority === 'control' ? 2 : priority === 'immediate' ? 1 : 0;
        const now = Date.now();
        const lane = db.prepare(`SELECT lane FROM inbox WHERE immediate = ? AND ready_at <= ?
          AND payload IS NOT NULL ORDER BY ready_at, rowid LIMIT 1`).get(immediate, now)?.lane;
        const rows = lane === undefined ? [] : db.prepare(`SELECT key, payload FROM inbox
          WHERE lane = ? AND immediate = ? AND ready_at <= ? AND payload IS NOT NULL
          ORDER BY rowid LIMIT ?`).all(lane, immediate, now, immediate ? 1 : batchLimit);
        const items = rows.map((row) => ({ key: row.key, update: JSON.parse(String(row.payload)) }));
        res.setHeader('content-type', 'application/json');
        res.end(JSON.stringify(items));
        return;
      }
      if (req.method === 'POST') {
        const keys = await readJson(req);
        if (!Array.isArray(keys) || keys.length > batchLimit || !keys.every((key) => /^-?\d+:\d+$/.test(key))) {
          return end(400);
        }
        const retry = url.searchParams.get('retry') === 'true';
        const retryAt = Date.now() + telegramPollMs;
        const clear = db.prepare('UPDATE inbox SET payload = NULL WHERE key = ? AND payload IS NOT NULL');
        const defer = db.prepare('UPDATE inbox SET ready_at = ? WHERE key = ? AND payload IS NOT NULL');
        db.exec('BEGIN IMMEDIATE');
        try {
          for (const key of keys) {
            if (retry) defer.run(retryAt, key);
            else clear.run(key);
          }
          db.exec('COMMIT');
        } catch (error) {
          db.exec('ROLLBACK');
          throw error;
        }
        if (retry) scheduleWake();
        return end(204);
      }
      end(405);
    } catch {
      console.error('telegram_inbox_request_failed');
      end(503);
    }
  });
  server.on('upgrade', (req, socket, head) => {
    if (req.url !== `${inboxPath}/wake` || !authorized(req)) {
      socket.end('HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n');
      return;
    }
    ws.handleUpgrade(req, socket, head, (client) => {
      client.on('error', () => client.terminate());
      client.send('ready');
    });
  });
  const alive = new WeakSet<WebSocket>();
  const heartbeat = setInterval(() => {
    for (const client of ws.clients) {
      if (!alive.has(client)) {
        alive.add(client);
        client.once('pong', () => alive.delete(client));
        client.ping();
      } else {
        client.terminate();
      }
    }
  }, 30_000);
  heartbeat.unref();
  scheduleWake();
  return {
    server,
    close() {
      clearTimeout(wakeTimer);
      clearInterval(heartbeat);
      for (const socket of ws.clients) socket.terminate();
      ws.close();
      server.close(() => db.close());
    },
  };
}
