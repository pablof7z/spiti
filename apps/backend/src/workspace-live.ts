import { randomUUID } from 'node:crypto';
import type { Server } from 'node:http';
import type { DatabaseSync } from 'node:sqlite';
import { WebSocket, WebSocketServer } from 'ws';
import { approvedInstallationByDigest, tokenDigest } from './installations.ts';
import { liveLeaseMS, maxLiveMessageBytes } from './live-contract.ts';
import { normalizeWorkspacePath } from './workspace-path.ts';
import type { WorkspaceStore } from './workspace-store.ts';

type WorkspaceRange = { start: number; end: number };

type WorkspacePresence = {
  editing: boolean;
  range: WorkspaceRange | null;
  activity?: number;
};

type Subscriber = {
  path: string;
  peerID: string;
  name: string;
  presence: WorkspacePresence;
  typedAt?: number;
};

type LiveConnection = {
  digest: string;
  expiresAt: number;
  subscriber?: Subscriber;
};

type IncomingMessage =
  | { type: 'subscribe'; path: string; name: string }
  | { type: 'loro'; path: string; update: string }
  | { type: 'presence'; path: string; editing: boolean; range?: WorkspaceRange | null; activity?: number };

function parseIncoming(raw: string): IncomingMessage | undefined {
  let obj: unknown;
  try {
    obj = JSON.parse(raw);
  } catch {
    return undefined;
  }
  if (!obj || typeof obj !== 'object') return undefined;
  const record = obj as Record<string, unknown>;
  const type = record.type;
  const path = typeof record.path === 'string' ? normalizeWorkspacePath(record.path) : undefined;
  if (!path) return undefined;

  if (type === 'subscribe') {
    const name = typeof record.name === 'string' ? record.name.trim() : '';
    if (!name || name.length > 120) return undefined;
    return { type: 'subscribe', path, name };
  }
  if (type === 'loro') {
    if (typeof record.update !== 'string' || record.update.length === 0) return undefined;
    return { type: 'loro', path, update: record.update };
  }
  if (type === 'presence') {
    if (typeof record.editing !== 'boolean') return undefined;
    let range: WorkspaceRange | null = null;
    if (record.range && typeof record.range === 'object') {
      const r = record.range as Record<string, unknown>;
      if (
        typeof r.start === 'number' &&
        typeof r.end === 'number' &&
        Number.isInteger(r.start) &&
        Number.isInteger(r.end) &&
        r.start >= 0 &&
        r.end >= r.start
      ) {
        range = { start: r.start, end: r.end };
      }
    }
    const activity =
      typeof record.activity === 'number' && Number.isInteger(record.activity) && record.activity >= 0
        ? record.activity
        : undefined;
    return { type: 'presence', path, editing: record.editing, range, activity };
  }
  return undefined;
}

export function attachWorkspaceLive(server: Server, db: DatabaseSync, workspace: WorkspaceStore) {
  const wss = new WebSocketServer({
    noServer: true,
    maxPayload: Math.max(maxLiveMessageBytes, 512 * 1024),
    perMessageDeflate: false,
  });
  const connections = new Map<WebSocket, LiveConnection>();
  let stopping = false;

  function send(socket: WebSocket, payload: object) {
    if (socket.bufferedAmount > 256 * 1024) {
      socket.terminate();
    } else if (socket.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify(payload));
    }
  }

  function disconnect(socket: WebSocket, code: number) {
    const sub = connections.get(socket)?.subscriber;
    connections.delete(socket);
    if (socket.readyState === WebSocket.OPEN) socket.close(code);
    if (sub && !stopping) {
      broadcastToPath(sub.path, { type: 'departed', path: sub.path, peerID: sub.peerID });
    }
  }

  function isValid(socket: WebSocket, conn: LiveConnection): boolean {
    if (conn.expiresAt <= performance.now() || !approvedInstallationByDigest(db, conn.digest)) {
      disconnect(socket, 1008);
      return false;
    }
    return true;
  }

  function broadcastToPath(path: string, payload: object, except?: WebSocket) {
    for (const [socket, conn] of connections) {
      if (socket !== except && conn.subscriber?.path === path && isValid(socket, conn)) {
        send(socket, payload);
      }
    }
  }

  function peerPayload(conn: LiveConnection, sub: Subscriber) {
    const typingMS =
      sub.typedAt === undefined ? undefined : Math.max(0, Math.ceil(5000 - (performance.now() - sub.typedAt)));
    return {
      type: 'peer',
      path: sub.path,
      peerID: sub.peerID,
      name: sub.name,
      editing: sub.presence.editing,
      range: sub.presence.range,
      activity: sub.presence.activity,
      typingMS,
      leaseMS: Math.max(0, Math.min(liveLeaseMS, Math.ceil(conn.expiresAt - performance.now()))),
    };
  }

  workspace.setEvents({
    onFileUpdated(path, delta, author) {
      if (stopping || delta.length === 0) return;
      broadcastToPath(path, {
        type: 'loro',
        path,
        update: Buffer.from(delta).toString('base64'),
        ...(author ? { author } : {}),
      });
    },
    onWorkspaceChanged() {
      if (stopping) return;
      for (const [socket, conn] of connections) {
        if (isValid(socket, conn)) {
          send(socket, { type: 'workspace_changed' });
        }
      }
    },
  });

  function handleUpgrade(request: import('node:http').IncomingMessage, socket: import('node:stream').Duplex, head: Buffer): boolean {
    if (request.url !== '/v2/live') return false;
    const token = request.headers.authorization?.match(/^Bearer ([A-Za-z0-9_-]{43})$/i)?.[1];
    const digest = token && tokenDigest(token);
    const status =
      request.method !== 'GET'
        ? '404 Not Found'
        : !digest || !approvedInstallationByDigest(db, digest)
          ? '401 Unauthorized'
          : stopping || wss.clients.size >= 32
            ? '503 Service Unavailable'
            : undefined;
    if (status || !digest) {
      socket.end(`HTTP/1.1 ${status ?? '401 Unauthorized'}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
      return true;
    }

    wss.handleUpgrade(request, socket, head, client => {
      const conn: LiveConnection = { digest, expiresAt: performance.now() + liveLeaseMS };
      connections.set(client, conn);
      client.on('close', () => disconnect(client, 1000));
      client.on('error', () => client.terminate());
      client.on('message', (data, binary) => {
        if (!connections.has(client) || !isValid(client, conn)) return;
        const msg = binary ? undefined : parseIncoming(data.toString());
        if (!msg) {
          disconnect(client, 1008);
          return;
        }
        conn.expiresAt = performance.now() + liveLeaseMS;

        if (msg.type === 'subscribe') {
          if (conn.subscriber && conn.subscriber.path !== msg.path) {
            broadcastToPath(conn.subscriber.path, {
              type: 'departed',
              path: conn.subscriber.path,
              peerID: conn.subscriber.peerID,
            }, client);
          }
          const sub: Subscriber = {
            path: msg.path,
            peerID: conn.subscriber?.peerID ?? randomUUID(),
            name: msg.name,
            presence: { editing: false, range: null },
          };
          conn.subscriber = sub;
          const snapshot = workspace.exportSnapshot(msg.path);
          send(client, {
            type: 'subscribed',
            path: msg.path,
            peerID: sub.peerID,
            ...(snapshot ? { snapshot: Buffer.from(snapshot).toString('base64') } : {}),
          });
          broadcastToPath(sub.path, peerPayload(conn, sub), client);
          for (const [otherSocket, other] of connections) {
            if (otherSocket !== client && other.subscriber?.path === sub.path && isValid(otherSocket, other)) {
              send(client, peerPayload(other, other.subscriber));
            }
          }
          return;
        }

        const sub = conn.subscriber;
        if (!sub || sub.path !== msg.path) {
          disconnect(client, 1008);
          return;
        }

        if (msg.type === 'loro') {
          const bytes = Buffer.from(msg.update, 'base64');
          const applied = workspace.applyClientUpdate(msg.path, bytes, sub.name, false);
          if (!applied) {
            disconnect(client, 1008);
            return;
          }
          if (applied.created) {
            for (const [otherSocket, other] of connections) {
              if (otherSocket !== client && isValid(otherSocket, other)) {
                send(otherSocket, { type: 'workspace_changed' });
              }
            }
          }
          if (applied.delta.length > 0) {
            broadcastToPath(
              msg.path,
              {
                type: 'loro',
                path: msg.path,
                update: Buffer.from(applied.delta).toString('base64'),
                author: sub.name,
              },
              client,
            );
          }
          return;
        }

        if ((msg.activity ?? 0) > (sub.presence.activity ?? 0)) {
          sub.typedAt = performance.now();
        }
        sub.presence = { editing: msg.editing, range: msg.range ?? null, activity: msg.activity };
        broadcastToPath(sub.path, peerPayload(conn, sub), client);
      });
    });
    return true;
  }

  const timer = setInterval(() => {
    for (const [socket, conn] of connections) isValid(socket, conn);
  }, 1000).unref();

  function close() {
    if (stopping) return;
    stopping = true;
    clearInterval(timer);
    connections.clear();
    for (const socket of wss.clients) socket.terminate();
    wss.close();
  }
  server.once('close', close);
  return { handleUpgrade, close };
}
