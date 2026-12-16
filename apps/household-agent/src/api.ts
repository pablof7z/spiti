import { randomUUID } from 'node:crypto';
import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import { authenticateRequest } from './auth.ts';
import { AgentError, type AgentConfig, type GroupConfig } from './config.ts';
import type { PeerControlClient } from './peer-client.ts';
import { readPiTranscript, sessionFilePath, type PiSessionManager } from './pi-manager.ts';
import type { AgentStore, SessionEventRecord, SessionRecord } from './store.ts';
import { sanitizeSessionTitle } from './store.ts';
import { verifyTelegramSecret, type TelegramBridge, type TelegramUpdate } from './telegram.ts';

const MAX_BODY_BYTES = 256 * 1024;
const KEEPALIVE_MS = 15_000;

export type AuditLogEntry = {
  request_id: string;
  method: string;
  route: string;
  group_id?: string;
  member_id?: string;
  session_id?: string;
  turn_id?: string;
  status_code: number;
  latency_ms: number;
  error_code?: string;
};

export type AuditLogger = (entry: AuditLogEntry) => void;

export function defaultAuditLogger(entry: AuditLogEntry): void {
  // Constitution Principle II / FR-015: structured operational metadata only, zero message bodies or credentials.
  process.stdout.write(`${JSON.stringify(entry)}\n`);
}

async function readBody(req: IncomingMessage): Promise<Buffer> {
  const chunks: Buffer[] = [];
  let total = 0;
  for await (const chunk of req) {
    const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    total += buf.length;
    if (total > MAX_BODY_BYTES) {
      throw new AgentError('body_too_large', 'Request body exceeds 256 KiB', 413);
    }
    chunks.push(buf);
  }
  return Buffer.concat(chunks);
}

function sendJson(res: ServerResponse, status: number, body: unknown): void {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
  });
  res.end(payload);
}

function formatSessionSummary(s: SessionRecord) {
  return {
    id: s.id,
    group_id: s.group_id,
    title: s.title,
    status: s.status,
    last_message_preview: s.last_message_preview,
    source_channels: s.source_channels,
    created_at_ms: s.created_at_ms,
    updated_at_ms: s.updated_at_ms,
  };
}

function writeSseEvent(res: ServerResponse, evt: SessionEventRecord): void {
  res.write(`id: ${evt.seq}\nevent: ${evt.event_type}\ndata: ${JSON.stringify(evt.payload)}\n\n`);
}

export function createAgentHttpServer(deps: {
  config: AgentConfig;
  store: AgentStore;
  peerClient: PeerControlClient;
  pi: PiSessionManager;
  telegram?: TelegramBridge;
  log?: AuditLogger;
  nowSeconds?: () => number;
}): Server {
  const groupsById = new Map<string, GroupConfig>(
    deps.config.groups.map((g) => [g.groupId.toLowerCase(), g]),
  );
  const log = deps.log ?? defaultAuditLogger;

  return createServer(async (req, res) => {
    const startedAt = Date.now();
    const requestId = randomUUID();
    const method = (req.method ?? 'GET').toUpperCase();
    const rawUrl = req.url ?? '/';
    const url = new URL(rawUrl, 'http://localhost');
    const pathname = url.pathname;
    const audit: Partial<AuditLogEntry> = { request_id: requestId, method, route: pathname };

    const finishLog = (statusCode: number, errorCode?: string) => {
      log({
        request_id: requestId,
        method,
        route: pathname,
        ...(audit.group_id ? { group_id: audit.group_id } : {}),
        ...(audit.member_id ? { member_id: audit.member_id } : {}),
        ...(audit.session_id ? { session_id: audit.session_id } : {}),
        ...(audit.turn_id ? { turn_id: audit.turn_id } : {}),
        status_code: statusCode,
        latency_ms: Date.now() - startedAt,
        ...(errorCode ? { error_code: errorCode } : {}),
      });
    };

    try {
      // Unauthenticated liveness probe (zero household data).
      if (method === 'GET' && pathname === '/healthz') {
        sendJson(res, 200, { ok: true });
        finishLog(200);
        return;
      }

      // Unified Telegram webhook route.
      if (method === 'POST' && pathname === '/telegram/webhook') {
        if (!deps.config.telegram || !deps.telegram || deps.config.telegram.inbox) {
          sendJson(res, 404, { error: 'telegram_not_configured' });
          finishLog(404, 'telegram_not_configured');
          return;
        }
        if (!verifyTelegramSecret(req.headers['x-telegram-bot-api-secret-token'], deps.config.telegram.webhookSecret)) {
          sendJson(res, 401, { error: 'invalid_webhook_secret' });
          finishLog(401, 'invalid_webhook_secret');
          return;
        }
        const rawBody = await readBody(req);
        let update: TelegramUpdate;
        try {
          update = JSON.parse(rawBody.toString('utf8')) as TelegramUpdate;
        } catch {
          sendJson(res, 400, { error: 'invalid_json' });
          finishLog(400, 'invalid_json');
          return;
        }
        await deps.telegram.handleUpdate(update);
        res.writeHead(204, { 'cache-control': 'no-store' });
        res.end();
        finishLog(204);
        return;
      }

      // Match /v1/groups/:groupId/...
      const groupMatch = /^\/v1\/groups\/([^/]+)(\/.*)?$/.exec(pathname);
      if (!groupMatch) {
        sendJson(res, 404, { error: 'not_found' });
        finishLog(404, 'not_found');
        return;
      }

      const groupIdParam = decodeURIComponent(groupMatch[1]);
      const subpath = groupMatch[2] ?? '';
      audit.group_id = groupIdParam;
      const group = groupsById.get(groupIdParam.toLowerCase());
      if (!group) {
        sendJson(res, 404, { error: 'group_not_configured', message: 'No agent is configured for this group.' });
        finishLog(404, 'group_not_configured');
        return;
      }

      const rawBody = method === 'GET' || method === 'DELETE' ? Buffer.alloc(0) : await readBody(req);
      const member = await authenticateRequest({
        method,
        pathAndQuery: rawUrl,
        headers: req.headers,
        rawBody,
        expectedGroupId: group.groupId,
        group,
        peerClient: deps.peerClient,
        nowSeconds: deps.nowSeconds,
      });
      audit.member_id = member.memberId;

      // GET /v1/groups/:groupId/status
      if (method === 'GET' && subpath === '/status') {
        const state = deps.store.getServiceState(group.groupId);
        sendJson(res, 200, {
          group_id: group.groupId,
          available: true,
          paused: state.paused,
          member_id: member.memberId,
          member_name: member.memberName,
        });
        finishLog(200);
        return;
      }

      // GET /v1/groups/:groupId/sessions
      if (method === 'GET' && subpath === '/sessions') {
        const sessions = deps.store.listSessions(group.groupId, member.memberId).map(formatSessionSummary);
        sendJson(res, 200, { sessions });
        finishLog(200);
        return;
      }

      // POST /v1/groups/:groupId/sessions
      if (method === 'POST' && subpath === '/sessions') {
        const body = rawBody.length > 0 ? JSON.parse(rawBody.toString('utf8')) as { title?: string } : {};
        const id = randomUUID();
        const created = deps.store.createSession({
          id,
          groupId: group.groupId,
          ownerMemberId: member.memberId,
          title: body.title ?? 'New session',
          piSessionPath: sessionFilePath(group, id),
          sourceChannel: 'app',
        });
        audit.session_id = created.id;
        sendJson(res, 201, formatSessionSummary(created));
        finishLog(201);
        return;
      }

      // /v1/groups/:groupId/sessions/:sessionId[/messages|/stop|/stream]
      const sessMatch = /^\/sessions\/([^/]+)(\/messages|\/stop|\/stream)?$/.exec(subpath);
      if (!sessMatch) {
        sendJson(res, 404, { error: 'not_found' });
        finishLog(404, 'not_found');
        return;
      }
      const sessionId = decodeURIComponent(sessMatch[1]);
      const action = sessMatch[2] ?? '';
      audit.session_id = sessionId;

      const session = deps.store.getSession(group.groupId, member.memberId, sessionId);
      if (!session) {
        sendJson(res, 404, { error: 'session_not_found' });
        finishLog(404, 'session_not_found');
        return;
      }

      if (method === 'GET' && action === '') {
        const transcript = readPiTranscript(session.pi_session_path);
        sendJson(res, 200, {
          session: formatSessionSummary(session),
          transcript,
          last_event_seq: session.last_event_seq,
        });
        finishLog(200);
        return;
      }

      if (method === 'PATCH' && action === '') {
        const body = JSON.parse(rawBody.toString('utf8')) as { title?: string };
        if (typeof body.title !== 'string' || !body.title.trim()) {
          throw new AgentError('invalid_title', 'title must be a non-empty string', 400);
        }
        const updated = deps.store.updateSession(session.id, { title: sanitizeSessionTitle(body.title) })!;
        sendJson(res, 200, formatSessionSummary(updated));
        finishLog(200);
        return;
      }

      if (method === 'DELETE' && action === '') {
        deps.pi.terminate(session.id);
        deps.store.archiveSession(group.groupId, member.memberId, session.id);
        res.writeHead(204, { 'cache-control': 'no-store' });
        res.end();
        finishLog(204);
        return;
      }

      if (method === 'POST' && action === '/messages') {
        if (deps.store.getServiceState(group.groupId).paused) {
          sendJson(res, 423, { error: 'agent_paused', message: 'Household agent is paused.' });
          finishLog(423, 'agent_paused');
          return;
        }
        const body = JSON.parse(rawBody.toString('utf8')) as {
          client_message_id?: string;
          text?: string;
          streaming_behavior?: 'steer' | 'followUp';
        };
        const text = typeof body.text === 'string' ? body.text.trim() : '';
        if (!text) {
          throw new AgentError('empty_message', 'text must be non-empty', 400);
        }
        const clientMessageId = typeof body.client_message_id === 'string' && body.client_message_id.trim()
          ? body.client_message_id.trim()
          : randomUUID();

        const existingTurn = deps.store.findTurnByClientMessageId(session.id, clientMessageId);
        if (existingTurn) {
          audit.turn_id = existingTurn.id;
          sendJson(res, 200, {
            turn_id: existingTurn.id,
            status: existingTurn.status,
            session_id: session.id,
            deduplicated: true,
          });
          finishLog(200);
          return;
        }

        // Auto-title brand new sessions from the first user prompt.
        if (session.title === 'New session' && !session.last_turn_id) {
          deps.store.updateSession(session.id, { title: sanitizeSessionTitle(text) });
        }

        const turnId = randomUUID();
        audit.turn_id = turnId;
        deps.store.createTurn({
          id: turnId,
          sessionId: session.id,
          clientMessageId,
          source: 'app',
        });

        const refreshed = deps.store.getSessionById(session.id) ?? session;
        void deps.pi.runTurn({
          session: refreshed,
          group,
          turnId,
          message: text,
          streamingBehavior: body.streaming_behavior,
        });

        sendJson(res, 202, {
          turn_id: turnId,
          status: 'streaming',
          session_id: session.id,
          deduplicated: false,
        });
        finishLog(202);
        return;
      }

      if (method === 'POST' && action === '/stop') {
        const stoppedTurnId = await deps.pi.stopTurn(session.id);
        sendJson(res, 200, {
          turn_id: stoppedTurnId,
          status: 'stopped',
        });
        finishLog(200);
        return;
      }

      if (method === 'GET' && action === '/stream') {
        const headerAfter = req.headers['last-event-id'];
        const queryAfter = url.searchParams.get('after');
        const rawAfter = typeof headerAfter === 'string' ? headerAfter : queryAfter;
        const afterSeq = rawAfter && /^\d+$/.test(rawAfter.trim()) ? Number(rawAfter.trim()) : 0;

        res.writeHead(200, {
          'content-type': 'text/event-stream; charset=utf-8',
          'cache-control': 'no-store',
          'connection': 'keep-alive',
          'x-accel-buffering': 'no',
        });
        res.flushHeaders?.();

        let lastSent = afterSeq;
        for (const evt of deps.store.listEventsAfter(session.id, afterSeq)) {
          writeSseEvent(res, evt);
          lastSent = evt.seq;
        }

        const unsubscribe = deps.pi.subscribe(session.id, (evt) => {
          if (evt.seq > lastSent) {
            writeSseEvent(res, evt);
            lastSent = evt.seq;
          }
        });
        const keepalive = setInterval(() => {
          res.write(': keepalive\n\n');
        }, KEEPALIVE_MS);

        req.on('close', () => {
          clearInterval(keepalive);
          unsubscribe();
          finishLog(200);
        });
        return;
      }

      sendJson(res, 404, { error: 'not_found' });
      finishLog(404, 'not_found');
    } catch (err) {
      if (err instanceof AgentError) {
        sendJson(res, err.status, { error: err.code, message: err.message });
        finishLog(err.status, err.code);
      } else {
        sendJson(res, 500, { error: 'internal_error', message: 'Internal server error' });
        finishLog(500, 'internal_error');
      }
    }
  });
}
