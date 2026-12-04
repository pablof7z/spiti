import { timingSafeEqual } from 'node:crypto';
import { createServer } from 'node:http';
import type { IncomingMessage } from 'node:http';
import type { Update } from './telegram.ts';

export const webhookPath = '/telegram/webhook';
const bodyLimit = 256 * 1024;

function authenticated(request: IncomingMessage, expected: Buffer): boolean {
  const header = request.headers['x-telegram-bot-api-secret-token'];
  if (typeof header !== 'string') return false;
  const supplied = Buffer.from(header);
  return supplied.length === expected.length && timingSafeEqual(supplied, expected);
}

async function readUpdate(request: IncomingMessage): Promise<Update | undefined> {
  const chunks: Buffer[] = [];
  let length = 0;
  for await (const chunk of request) {
    const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    length += buffer.length;
    if (length > bodyLimit) return undefined;
    chunks.push(buffer);
  }
  try {
    const update = JSON.parse(Buffer.concat(chunks).toString('utf8')) as Update | null;
    if (update && Number.isSafeInteger(update.update_id) && update.update_id > 0) return update;
  } catch { /* Invalid Telegram envelope. */ }
  return undefined;
}

export function webhook(secret: string, handle: (update: Update) => Promise<void>, ready: () => boolean) {
  if (!/^[\w-]{32,128}$/.test(secret)) throw Error('webhook_secret_invalid');
  const expected = Buffer.from(secret);
  let outstanding = 0;
  let tail = Promise.resolve();
  return createServer(async (request, response) => {
    const end = (status: number, body = '') => {
      response.writeHead(status, { 'cache-control': 'no-store', 'content-type': 'text/plain; charset=utf-8' });
      response.end(body);
    };
    if (request.method === 'GET' && request.url === '/healthz') return end(200, ready() ? 'configured\n' : 'awaiting-staging-setup\n');
    if (request.method !== 'POST' || request.url !== webhookPath) return end(404);
    if (!authenticated(request, expected)) return end(401);
    if (outstanding >= 8) return end(503);
    outstanding += 1;
    try {
      const update = await readUpdate(request);
      if (!update) return end(400);
      const work = tail.then(() => handle(update));
      tail = work.catch(() => {});
      await work;
      end(204);
    } catch {
      end(503);
      console.error('webhook_update_failed');
    } finally { outstanding -= 1; }
  });
}
