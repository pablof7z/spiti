import { randomUUID } from 'node:crypto';
import type { Server } from 'node:http';
import type { DatabaseSync } from 'node:sqlite';
import { WebSocket, WebSocketServer } from 'ws';
import { approvedInstallationByDigest, tokenDigest } from './installations.ts';
import { liveLeaseMS, maxLiveMessageBytes, readLiveMessage, validRange, type LiveOutput, type Presence } from './live-contract.ts';
import { headFor, type CommittedEdit } from './sync.ts';
import { liveSplices } from './merge.ts';

type Participant = {
  noteID: string;
  peerID: string;
  writeID: string;
  name: string;
  presence: Presence;
  typedAt?: number;
};

type Connection = {
  digest: string;
  expiresAt: number;
  participant?: Participant;
};

export function attachLive(
  server: Server,
  db: DatabaseSync,
  interceptUpgrade?: (request: import('node:http').IncomingMessage, socket: import('node:stream').Duplex, head: Buffer) => boolean,
) {
  const live = new WebSocketServer({ noServer: true, maxPayload: maxLiveMessageBytes, perMessageDeflate: false });
  const connections = new Map<WebSocket, Connection>();
  let stopping = false;

  function disconnect(socket: WebSocket, code: number) {
    const participant = connections.get(socket)?.participant;
    connections.delete(socket);
    if (socket.readyState === WebSocket.OPEN) socket.close(code);
    if (participant && !stopping) {
      broadcast(participant.noteID, { type: 'departed', peerID: participant.peerID });
    }
  }

  function current(socket: WebSocket, connection: Connection): boolean {
    if (connection.expiresAt <= performance.now() || !approvedInstallationByDigest(db, connection.digest)) {
      disconnect(socket, 1008);
      return false;
    }
    return true;
  }

  function send(socket: WebSocket, output: LiveOutput) {
    if (socket.bufferedAmount > 64 * 1024) {
      socket.terminate();
    } else if (socket.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify(output));
    }
  }

  function broadcast(noteID: string, output: LiveOutput, except?: WebSocket) {
    for (const [socket, connection] of connections) {
      if (socket !== except && connection.participant?.noteID === noteID && current(socket, connection)) {
        send(socket, output);
      }
    }
  }

  function peer(connection: Connection, participant: Participant): LiveOutput {
    const typingMS = participant.typedAt === undefined ? undefined
      : Math.max(0, Math.ceil(5000 - (performance.now() - participant.typedAt)));
    return { type: 'peer', peerID: participant.peerID, name: participant.name, ...participant.presence, typingMS,
      leaseMS: Math.max(0, Math.min(liveLeaseMS, Math.ceil(connection.expiresAt - performance.now()))) };
  }

  server.on('upgrade', (request, socket, head) => {
    if (interceptUpgrade?.(request, socket, head)) return;
    const token = request.headers.authorization?.match(/^Bearer ([A-Za-z0-9_-]{43})$/i)?.[1];
    const digest = token && tokenDigest(token);
    const status = request.method !== 'GET' || request.url !== '/v1/live' ? '404 Not Found'
      : !digest || !approvedInstallationByDigest(db, digest) ? '401 Unauthorized'
      : stopping || live.clients.size >= 32 ? '503 Service Unavailable' : undefined;
    if (status || !digest) {
      socket.end(`HTTP/1.1 ${status ?? '401 Unauthorized'}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
      return;
    }
    live.handleUpgrade(request, socket, head, client => {
      const connection: Connection = { digest, expiresAt: performance.now() + 5000 };
      connections.set(client, connection);
      client.on('close', () => disconnect(client, 1000));
      client.on('error', () => client.terminate());
      client.on('message', (data, binary) => {
        if (!connections.has(client) || !current(client, connection)) return;
        const input = binary ? undefined : readLiveMessage(data.toString());
        if (!input) { disconnect(client, 1008); return; }
        if (input.type === 'join') {
          const note = headFor(db, input.noteID);
          if (!note || connection.participant) { disconnect(client, 1008); return; }
          const participant: Participant = {
            noteID: input.noteID, peerID: randomUUID(), writeID: randomUUID(), name: input.name,
            presence: { editing: false, range: null },
          };
          connection.participant = participant;
          connection.expiresAt = performance.now() + liveLeaseMS;
          send(client, { type: 'joined', peerID: participant.peerID, revision: note.revision, writeID: participant.writeID });
          broadcast(participant.noteID, peer(connection, participant), client);
          for (const [otherSocket, other] of connections) {
            if (otherSocket !== client && other.participant?.noteID === participant.noteID
                && current(otherSocket, other)) send(client, peer(other, other.participant));
          }
          return;
        }
        const participant = connection.participant;
        if (!participant) { disconnect(client, 1008); return; }
        let range = input.range;
        if (range) {
          const note = headFor(db, participant.noteID);
          if (note?.revision !== range.revision) {
            range = null;
          } else if (!validRange(range, note.body)) {
            disconnect(client, 1008);
            return;
          }
        }
        if ((input.activity ?? 0) > (participant.presence.activity ?? 0)) participant.typedAt = performance.now();
        participant.presence = { editing: input.editing, range, activity: input.activity };
        connection.expiresAt = performance.now() + liveLeaseMS;
        broadcast(participant.noteID, peer(connection, participant), client);
      });
    });
  });
  const timer = setInterval(() => {
    for (const [socket, connection] of connections) current(socket, connection);
  }, 1000).unref();

  function close() {
    if (stopping) return;
    stopping = true;
    clearInterval(timer);
    connections.clear();
    for (const socket of live.clients) socket.terminate();
    live.close();
  }
  server.once('close', close);
  return {
    close,
    committed(edit: CommittedEdit, token: string, writeID?: string) {
      const viewers = [...connections].filter(([, connection]) => connection.participant?.noteID === edit.noteID);
      if (!viewers.length) return;
      const digest = writeID && tokenDigest(token);
      const writer = viewers.find(([, connection]) => connection.digest === digest
        && connection.expiresAt > performance.now() && connection.participant?.writeID === writeID);
      const splices = liveSplices(edit.before, edit.after);
      for (const [socket, connection] of viewers) {
        if (!connections.has(socket) || !current(socket, connection)) continue;
        const author = writer && writer[0] !== socket ? writer[1].participant?.name : undefined;
        const update: LiveOutput = { type: 'changed', revision: edit.revision, splices, author };
        send(socket, Buffer.byteLength(JSON.stringify(update)) <= maxLiveMessageBytes
          ? update : { type: 'changed', revision: edit.revision });
      }
    },
  };
}
