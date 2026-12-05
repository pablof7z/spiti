import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import type { DatabaseSync } from 'node:sqlite';
import { attachLive } from './live.ts';
import { transaction } from './db.ts';
import { approve, approvedInstallation } from './installations.ts';
import { applyQueuedEdits, exchange } from './sync.ts';
import { maxRequestBytes, readMutation, SyncError } from './sync-contract.ts';

function bearerToken(request: IncomingMessage) {
  return request.headers.authorization?.match(/^Bearer ([A-Za-z0-9_-]{43})$/i)?.[1];
}

function send(response: ServerResponse, status: number, body: unknown) {
  response.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
  response.end(JSON.stringify(body));
}

async function bodyOf(request: IncomingMessage): Promise<unknown> {
  const type = request.headers['content-type']?.split(';')[0].trim();
  if (type !== 'application/json') throw new SyncError('invalid_request');
  if (Number(request.headers['content-length']) > maxRequestBytes) {
    throw new SyncError('request_too_large');
  }
  let size = 0;
  const chunks: Buffer[] = [];
  for await (const chunk of request.iterator({ destroyOnReturn: false }) as AsyncIterable<Buffer>) {
    size += chunk.length;
    if (size > maxRequestBytes) throw new SyncError('request_too_large');
    chunks.push(chunk);
  }
  try {
    return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks)));
  } catch {
    throw new SyncError('invalid_request');
  }
}

export function createHTTPServer(db: DatabaseSync, log: (event: object) => void = event => console.log(JSON.stringify(event))) {
  applyQueuedEdits(db);
  const server = createServer(async (request, response) => {
    const started = Date.now();
    let status: number;
    let category: string;
    try {
      if (request.method === 'GET' && request.url === '/ready') {
        db.prepare('SELECT count(*) FROM installation').get();
        status = 200;
        category = 'ready';
        send(response, status, { ready: true });
      } else if (request.method === 'POST' && request.url === '/v1/sync') {
        const token = bearerToken(request);
        if (!token || !approvedInstallation(db, token)) throw new SyncError('approval_required');
        const mutation = readMutation(await bodyOf(request));
        const writeID = request.headers['x-notes-live-write'];
        const result = exchange(db, token, mutation, edit =>
          live.committed(edit, token, typeof writeID === 'string' ? writeID : undefined));
        status = 200;
        category = mutation?.kind ?? 'poll';
        send(response, status, result);
      } else if (request.method === 'POST' && request.url === '/v1/invites') {
        const token = bearerToken(request);
        const invited = transaction(db, 'write', () => {
          if (!token || !approvedInstallation(db, token)) throw new SyncError('approval_required');
          if (request.headers['transfer-encoding'] || Number(request.headers['content-length'] ?? 0) !== 0) {
            throw new SyncError('invalid_request');
          }
          return approve(db);
        });
        status = 201;
        category = 'invite';
        send(response, status, { token: invited.token });
      } else {
        status = 404;
        category = 'not_found';
        send(response, status, { code: category });
      }
    } catch (error) {
      const failure = error instanceof SyncError ? error : new SyncError('temporarily_unavailable');
      status = failure.status;
      category = failure.code;
      if (!request.complete) {
        response.setHeader('Connection', 'close');
      }
      send(response, status, { code: category });
    }
    log({ status, category, durationMS: Date.now() - started });
  });
  const live = attachLive(server, db);
  return Object.assign(server, { stopLive: live.close });
}
