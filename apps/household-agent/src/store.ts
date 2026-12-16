import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

export type SessionStatus = 'idle' | 'running' | 'error' | 'archived';
export type TurnSource = 'app' | 'telegram_text' | 'telegram_voice';
export type TurnStatus = 'queued' | 'streaming' | 'completed' | 'stopped' | 'failed';
export type EventType =
  | 'turn_started'
  | 'text_delta'
  | 'activity'
  | 'note_link'
  | 'turn_completed'
  | 'turn_stopped'
  | 'turn_failed';

export type SessionRecord = {
  id: string;
  group_id: string;
  owner_member_id: string;
  title: string;
  pi_session_path: string;
  status: SessionStatus;
  last_turn_id: string | null;
  last_event_seq: number;
  last_message_preview: string | null;
  source_channels: string[];
  created_at_ms: number;
  updated_at_ms: number;
};

export type TurnRecord = {
  id: string;
  session_id: string;
  client_message_id: string;
  source: TurnSource;
  status: TurnStatus;
  error_code: string | null;
  edited_paths: string[];
  started_at_ms: number;
  finished_at_ms: number | null;
};

export type SessionEventRecord = {
  session_id: string;
  seq: number;
  turn_id: string;
  event_type: EventType;
  payload: Record<string, unknown>;
  created_at_ms: number;
};

export type ServiceStateRecord = {
  group_id: string;
  paused: boolean;
  updated_by: string;
  updated_at_ms: number;
};

const MAX_TITLE_CHARS = 80;
const MAX_EVENTS_PER_SESSION = 2000;

export function sanitizeSessionTitle(raw: string): string {
  const cleaned = raw
    .replace(/[\u0000-\u001f\u007f]/gu, ' ')
    .replace(/\s+/gu, ' ')
    .trim();
  if (!cleaned) return 'New session';
  return cleaned.length > MAX_TITLE_CHARS ? `${cleaned.slice(0, MAX_TITLE_CHARS - 1).trimEnd()}…` : cleaned;
}

export class AgentStore {
  private readonly db: DatabaseSync;

  constructor(dbPath: string) {
    if (dbPath !== ':memory:') {
      mkdirSync(dirname(dbPath), { recursive: true });
    }
    this.db = new DatabaseSync(dbPath);
    this.db.exec(`
      PRAGMA journal_mode = WAL;
      PRAGMA foreign_keys = ON;

      CREATE TABLE IF NOT EXISTS sessions (
        id TEXT PRIMARY KEY,
        group_id TEXT NOT NULL,
        owner_member_id TEXT NOT NULL,
        title TEXT NOT NULL,
        pi_session_path TEXT NOT NULL UNIQUE,
        status TEXT NOT NULL CHECK (status IN ('idle', 'running', 'error', 'archived')),
        last_turn_id TEXT,
        last_event_seq INTEGER NOT NULL DEFAULT 0,
        last_message_preview TEXT,
        source_channels_json TEXT NOT NULL DEFAULT '[]',
        created_at_ms INTEGER NOT NULL,
        updated_at_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_sessions_group_owner ON sessions(group_id, owner_member_id, updated_at_ms DESC);

      CREATE TABLE IF NOT EXISTS turns (
        id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
        client_message_id TEXT NOT NULL,
        source TEXT NOT NULL CHECK (source IN ('app', 'telegram_text', 'telegram_voice')),
        status TEXT NOT NULL CHECK (status IN ('queued', 'streaming', 'completed', 'stopped', 'failed')),
        error_code TEXT,
        edited_paths_json TEXT NOT NULL DEFAULT '[]',
        started_at_ms INTEGER NOT NULL,
        finished_at_ms INTEGER,
        UNIQUE(session_id, client_message_id)
      );

      CREATE TABLE IF NOT EXISTS session_events (
        session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
        seq INTEGER NOT NULL,
        turn_id TEXT NOT NULL,
        event_type TEXT NOT NULL CHECK (event_type IN ('turn_started','text_delta','activity','note_link','turn_completed','turn_stopped','turn_failed')),
        payload_json TEXT NOT NULL,
        created_at_ms INTEGER NOT NULL,
        PRIMARY KEY (session_id, seq)
      );

      CREATE TABLE IF NOT EXISTS telegram_routes (
        chat_id INTEGER NOT NULL,
        message_id INTEGER NOT NULL,
        session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
        group_id TEXT NOT NULL,
        created_at_ms INTEGER NOT NULL,
        PRIMARY KEY (chat_id, message_id)
      );

      CREATE TABLE IF NOT EXISTS telegram_dedupe (
        update_key TEXT PRIMARY KEY,
        disposition TEXT NOT NULL,
        session_id TEXT,
        at_ms INTEGER NOT NULL
      );

      CREATE TABLE IF NOT EXISTS service_state (
        group_id TEXT PRIMARY KEY,
        paused INTEGER NOT NULL DEFAULT 0,
        updated_by TEXT NOT NULL,
        updated_at_ms INTEGER NOT NULL
      );
    `);
  }

  close(): void {
    this.db.close();
  }

  private mapSession(row: Record<string, unknown>): SessionRecord {
    return {
      id: String(row.id),
      group_id: String(row.group_id),
      owner_member_id: String(row.owner_member_id),
      title: String(row.title),
      pi_session_path: String(row.pi_session_path),
      status: String(row.status) as SessionStatus,
      last_turn_id: row.last_turn_id ? String(row.last_turn_id) : null,
      last_event_seq: Number(row.last_event_seq),
      last_message_preview: row.last_message_preview ? String(row.last_message_preview) : null,
      source_channels: JSON.parse(String(row.source_channels_json || '[]')) as string[],
      created_at_ms: Number(row.created_at_ms),
      updated_at_ms: Number(row.updated_at_ms),
    };
  }

  createSession(input: {
    id: string;
    groupId: string;
    ownerMemberId: string;
    title: string;
    piSessionPath: string;
    sourceChannel?: string;
    nowMs?: number;
  }): SessionRecord {
    const now = input.nowMs ?? Date.now();
    const channels = input.sourceChannel ? [input.sourceChannel] : [];
    const title = sanitizeSessionTitle(input.title);
    this.db.prepare(`
      INSERT INTO sessions (id, group_id, owner_member_id, title, pi_session_path, status, last_turn_id, last_event_seq, last_message_preview, source_channels_json, created_at_ms, updated_at_ms)
      VALUES (?, ?, ?, ?, ?, 'idle', NULL, 0, NULL, ?, ?, ?)
    `).run(input.id, input.groupId, input.ownerMemberId, title, input.piSessionPath, JSON.stringify(channels), now, now);
    return this.getSession(input.groupId, input.ownerMemberId, input.id)!;
  }

  listSessions(groupId: string, ownerMemberId: string): SessionRecord[] {
    const rows = this.db.prepare(`
      SELECT * FROM sessions
      WHERE group_id = ? AND owner_member_id = ? AND status != 'archived'
      ORDER BY updated_at_ms DESC
    `).all(groupId, ownerMemberId) as Record<string, unknown>[];
    return rows.map((row) => this.mapSession(row));
  }

  getSession(groupId: string, ownerMemberId: string, sessionId: string): SessionRecord | undefined {
    const row = this.db.prepare(`
      SELECT * FROM sessions
      WHERE id = ? AND group_id = ? AND owner_member_id = ? AND status != 'archived'
    `).get(sessionId, groupId, ownerMemberId) as Record<string, unknown> | undefined;
    return row ? this.mapSession(row) : undefined;
  }

  getSessionById(sessionId: string): SessionRecord | undefined {
    const row = this.db.prepare(`SELECT * FROM sessions WHERE id = ?`).get(sessionId) as Record<string, unknown> | undefined;
    return row ? this.mapSession(row) : undefined;
  }

  updateSession(
    sessionId: string,
    patch: {
      title?: string;
      status?: SessionStatus;
      lastTurnId?: string | null;
      lastMessagePreview?: string | null;
      addSourceChannel?: string;
      nowMs?: number;
    },
  ): SessionRecord | undefined {
    const existing = this.getSessionById(sessionId);
    if (!existing) return undefined;
    const now = patch.nowMs ?? Date.now();
    const title = patch.title !== undefined ? sanitizeSessionTitle(patch.title) : existing.title;
    const status = patch.status ?? existing.status;
    const lastTurnId = patch.lastTurnId !== undefined ? patch.lastTurnId : existing.last_turn_id;
    const preview = patch.lastMessagePreview !== undefined ? patch.lastMessagePreview : existing.last_message_preview;
    const channels = new Set(existing.source_channels);
    if (patch.addSourceChannel) channels.add(patch.addSourceChannel);
    this.db.prepare(`
      UPDATE sessions
      SET title = ?, status = ?, last_turn_id = ?, last_message_preview = ?, source_channels_json = ?, updated_at_ms = ?
      WHERE id = ?
    `).run(title, status, lastTurnId, preview, JSON.stringify([...channels]), now, sessionId);
    return this.getSessionById(sessionId);
  }

  archiveSession(groupId: string, ownerMemberId: string, sessionId: string): boolean {
    const res = this.db.prepare(`
      UPDATE sessions SET status = 'archived', updated_at_ms = ?
      WHERE id = ? AND group_id = ? AND owner_member_id = ? AND status != 'archived'
    `).run(Date.now(), sessionId, groupId, ownerMemberId);
    return Number(res.changes) > 0;
  }

  findTurnByClientMessageId(sessionId: string, clientMessageId: string): TurnRecord | undefined {
    const row = this.db.prepare(`
      SELECT * FROM turns WHERE session_id = ? AND client_message_id = ?
    `).get(sessionId, clientMessageId) as Record<string, unknown> | undefined;
    return row ? this.mapTurn(row) : undefined;
  }

  createTurn(input: {
    id: string;
    sessionId: string;
    clientMessageId: string;
    source: TurnSource;
    nowMs?: number;
  }): TurnRecord {
    const now = input.nowMs ?? Date.now();
    this.db.prepare(`
      INSERT INTO turns (id, session_id, client_message_id, source, status, error_code, edited_paths_json, started_at_ms, finished_at_ms)
      VALUES (?, ?, ?, ?, 'streaming', NULL, '[]', ?, NULL)
    `).run(input.id, input.sessionId, input.clientMessageId, input.source, now);
    this.updateSession(input.sessionId, {
      status: 'running',
      lastTurnId: input.id,
      addSourceChannel: input.source === 'app' ? 'app' : 'telegram',
      nowMs: now,
    });
    return this.getTurn(input.id)!;
  }

  getTurn(turnId: string): TurnRecord | undefined {
    const row = this.db.prepare(`SELECT * FROM turns WHERE id = ?`).get(turnId) as Record<string, unknown> | undefined;
    return row ? this.mapTurn(row) : undefined;
  }

  finishTurn(turnId: string, status: TurnStatus, editedPaths: string[], errorCode: string | null = null): TurnRecord | undefined {
    const now = Date.now();
    this.db.prepare(`
      UPDATE turns SET status = ?, error_code = ?, edited_paths_json = ?, finished_at_ms = ?
      WHERE id = ?
    `).run(status, errorCode, JSON.stringify([...new Set(editedPaths)]), now, turnId);
    const turn = this.getTurn(turnId);
    if (turn) {
      const nextSessionStatus: SessionStatus = status === 'failed' ? 'error' : 'idle';
      this.updateSession(turn.session_id, { status: nextSessionStatus, nowMs: now });
    }
    return turn;
  }

  private mapTurn(row: Record<string, unknown>): TurnRecord {
    return {
      id: String(row.id),
      session_id: String(row.session_id),
      client_message_id: String(row.client_message_id),
      source: String(row.source) as TurnSource,
      status: String(row.status) as TurnStatus,
      error_code: row.error_code ? String(row.error_code) : null,
      edited_paths: JSON.parse(String(row.edited_paths_json || '[]')) as string[],
      started_at_ms: Number(row.started_at_ms),
      finished_at_ms: row.finished_at_ms !== null && row.finished_at_ms !== undefined ? Number(row.finished_at_ms) : null,
    };
  }

  appendEvent(
    sessionId: string,
    turnId: string,
    eventType: EventType,
    payload: Record<string, unknown>,
  ): SessionEventRecord {
    const now = Date.now();
    const row = this.db.prepare(`SELECT last_event_seq FROM sessions WHERE id = ?`).get(sessionId) as { last_event_seq: number } | undefined;
    const seq = (row?.last_event_seq ?? 0) + 1;
    this.db.prepare(`
      INSERT INTO session_events (session_id, seq, turn_id, event_type, payload_json, created_at_ms)
      VALUES (?, ?, ?, ?, ?, ?)
    `).run(sessionId, seq, turnId, eventType, JSON.stringify(payload), now);
    this.db.prepare(`UPDATE sessions SET last_event_seq = ?, updated_at_ms = ? WHERE id = ?`).run(seq, now, sessionId);

    if (seq > MAX_EVENTS_PER_SESSION) {
      this.db.prepare(`DELETE FROM session_events WHERE session_id = ? AND seq <= ?`)
        .run(sessionId, seq - MAX_EVENTS_PER_SESSION);
    }

    return { session_id: sessionId, seq, turn_id: turnId, event_type: eventType, payload, created_at_ms: now };
  }

  listEventsAfter(sessionId: string, afterSeq: number): SessionEventRecord[] {
    const rows = this.db.prepare(`
      SELECT * FROM session_events WHERE session_id = ? AND seq > ? ORDER BY seq ASC
    `).all(sessionId, afterSeq) as Record<string, unknown>[];
    return rows.map((row) => ({
      session_id: String(row.session_id),
      seq: Number(row.seq),
      turn_id: String(row.turn_id),
      event_type: String(row.event_type) as EventType,
      payload: JSON.parse(String(row.payload_json)) as Record<string, unknown>,
      created_at_ms: Number(row.created_at_ms),
    }));
  }

  saveTelegramRoute(chatId: number, messageId: number, sessionId: string, groupId: string): void {
    this.db.prepare(`
      INSERT OR REPLACE INTO telegram_routes (chat_id, message_id, session_id, group_id, created_at_ms)
      VALUES (?, ?, ?, ?, ?)
    `).run(chatId, messageId, sessionId, groupId, Date.now());
  }

  lookupTelegramRoute(chatId: number, messageId: number): { sessionId: string; groupId: string } | undefined {
    const row = this.db.prepare(`
      SELECT session_id, group_id FROM telegram_routes WHERE chat_id = ? AND message_id = ?
    `).get(chatId, messageId) as { session_id: string; group_id: string } | undefined;
    return row ? { sessionId: row.session_id, groupId: row.group_id } : undefined;
  }

  findLatestTelegramSession(chatId: number, groupId: string, ownerMemberId: string): SessionRecord | undefined {
    const row = this.db.prepare(`
      SELECT s.* FROM sessions s
      JOIN telegram_routes r ON r.session_id = s.id
      WHERE r.chat_id = ? AND s.group_id = ? AND s.owner_member_id = ? AND s.status != 'archived'
      ORDER BY r.created_at_ms DESC LIMIT 1
    `).get(chatId, groupId, ownerMemberId) as Record<string, unknown> | undefined;
    return row ? this.mapSession(row) : undefined;
  }

  hasTelegramUpdate(updateKey: string): boolean {
    const row = this.db.prepare(`SELECT 1 AS seen FROM telegram_dedupe WHERE update_key = ?`).get(updateKey);
    return Boolean(row);
  }

  createTelegramTurn(input: {
    id: string;
    sessionId: string;
    source: TurnSource;
    chatId: number;
    groupId: string;
    messages: Array<{ key: string; id: number }>;
  }): boolean {
    this.db.exec('BEGIN IMMEDIATE');
    try {
      if (input.messages.some(({ key }) => this.hasTelegramUpdate(key))) {
        this.db.exec('ROLLBACK');
        return false;
      }
      this.createTurn({ ...input, clientMessageId: input.messages[0].key });
      for (const { key, id } of input.messages) {
        this.recordTelegramUpdate(key, 'processed', input.sessionId);
        this.saveTelegramRoute(input.chatId, id, input.sessionId, input.groupId);
      }
      this.db.exec('COMMIT');
      return true;
    } catch (error) {
      this.db.exec('ROLLBACK');
      throw error;
    }
  }

  recordTelegramUpdate(updateKey: string, disposition: string, sessionId: string | null = null): void {
    this.db.prepare(`
      INSERT OR IGNORE INTO telegram_dedupe (update_key, disposition, session_id, at_ms)
      VALUES (?, ?, ?, ?)
    `).run(updateKey, disposition, sessionId, Date.now());
  }

  getServiceState(groupId: string): ServiceStateRecord {
    const row = this.db.prepare(`SELECT * FROM service_state WHERE group_id = ?`).get(groupId) as Record<string, unknown> | undefined;
    if (!row) {
      return { group_id: groupId, paused: false, updated_by: 'default', updated_at_ms: 0 };
    }
    return {
      group_id: String(row.group_id),
      paused: Number(row.paused) !== 0,
      updated_by: String(row.updated_by),
      updated_at_ms: Number(row.updated_at_ms),
    };
  }

  setPaused(groupId: string, paused: boolean, updatedBy: string): ServiceStateRecord {
    const now = Date.now();
    this.db.prepare(`
      INSERT INTO service_state (group_id, paused, updated_by, updated_at_ms)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(group_id) DO UPDATE SET paused = excluded.paused, updated_by = excluded.updated_by, updated_at_ms = excluded.updated_at_ms
    `).run(groupId, paused ? 1 : 0, updatedBy, now);
    return this.getServiceState(groupId);
  }
}
