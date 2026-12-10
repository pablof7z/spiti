import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import type { GroupConfig } from './config.ts';
import type { AgentStore, EventType, SessionEventRecord, SessionRecord } from './store.ts';

export type TranscriptActivity = {
  id: string;
  kind: 'thinking' | 'webSearch' | 'readingNote' | 'editingNote' | 'tool';
  label: string;
  note_path?: string;
  state: 'running' | 'done' | 'error';
};

export type TranscriptItem = {
  id: string;
  turn_id: string;
  role: 'user' | 'assistant';
  text: string;
  activities: TranscriptActivity[];
  edited_paths: string[];
  status: string;
  timestamp_ms: number;
};

export type TurnCompletion = {
  turnId: string;
  status: 'completed' | 'stopped' | 'failed';
  assistantText: string;
  editedPaths: string[];
  errorCode?: string;
};

export type EventListener = (event: SessionEventRecord) => void;

type ActiveProcess = {
  sessionId: string;
  child: ChildProcessWithoutNullStreams;
  lineBuffer: string;
  idleTimer: ReturnType<typeof setTimeout> | null;
  activeTurn: {
    turnId: string;
    assistantText: string;
    editedPaths: Set<string>;
    aborted: boolean;
    resolve: (result: TurnCompletion) => void;
  } | null;
  pendingResponses: Map<string, { resolve: (ok: boolean, error?: string) => void }>;
};

export type PiSpawnOptions = {
  piBin: string;
  spitiBin: string;
  idleTimeoutMs: number;
};

function buildSystemPrompt(group: GroupConfig, spitiBin: string): string {
  return [
    `You are the shared household assistant for the Spiti+ group "${group.name}".`,
    `The household Markdown workspace is synced in your current working directory (${group.markdownDir}).`,
    `IMPORTANT: Never write or delete workspace Markdown files directly with bash/write/edit tools.`,
    `Always use the \`${spitiBin}\` CLI (\`${spitiBin} list --json\`, \`${spitiBin} read <path> --json\`, \`${spitiBin} edit --json\` or \`${spitiBin} edit <path> --replace-file ... | --append ... | --create --content-file ...\`) for all document edits.`,
    `Using \`${spitiBin} edit\` ensures live collaborator presence, cursor visibility, safe 3-way conflict merging, lock: true protection, and session attribution in Spiti+ Changes.`,
    `Never edit .household.json or locked notes (lock: true).`,
  ].join('\n');
}

function extractEditedPathsFromToolResult(toolName: string, text: string): string[] {
  const paths: string[] = [];
  if (!text) return paths;
  try {
    const parsed = JSON.parse(text) as { results?: Array<{ path?: string; status?: string }> };
    if (Array.isArray(parsed.results)) {
      for (const item of parsed.results) {
        if (item.path && (item.status === 'applied' || item.status === 'merged')) {
          paths.push(item.path);
        }
      }
      return paths;
    }
  } catch {
    // Non-JSON tool output; fall through to spiti edit regex detection if bash tool ran spiti edit.
  }
  if (toolName.toLowerCase().includes('bash')) {
    const jsonStart = text.indexOf('{');
    if (jsonStart !== -1) {
      try {
        const parsed = JSON.parse(text.slice(jsonStart)) as { results?: Array<{ path?: string; status?: string }> };
        if (Array.isArray(parsed.results)) {
          for (const item of parsed.results) {
            if (item.path && (item.status === 'applied' || item.status === 'merged')) {
              paths.push(item.path);
            }
          }
        }
      } catch { /* ignore */ }
    }
  }
  return paths;
}

function classifyToolActivity(toolName: string, args: Record<string, unknown> | undefined): {
  kind: TranscriptActivity['kind'];
  label: string;
  notePath?: string;
} {
  const name = toolName.toLowerCase();
  const command = typeof args?.command === 'string' ? args.command : '';
  const pathArg = typeof args?.path === 'string' ? args.path : undefined;

  if (name.includes('search') || name.includes('web') || name.includes('fetch')) {
    return { kind: 'webSearch', label: 'Searching the web…' };
  }
  if (command.includes('spiti') && command.includes('edit')) {
    const match = /\bspiti\s+(?:--socket\s+\S+\s+)?edit\s+([^\s-]+\.md)/i.exec(command);
    const notePath = match?.[1];
    return {
      kind: 'editingNote',
      label: notePath ? `Editing ${notePath}` : 'Editing household note…',
      notePath,
    };
  }
  if (name === 'read' || (command.includes('spiti') && command.includes('read'))) {
    return {
      kind: 'readingNote',
      label: pathArg ? `Reading ${pathArg}` : 'Reading workspace notes…',
      notePath: pathArg?.endsWith('.md') ? pathArg : undefined,
    };
  }
  return { kind: 'tool', label: `Running ${toolName}…` };
}

export function readPiTranscript(piSessionPath: string): TranscriptItem[] {
  if (!existsSync(piSessionPath)) return [];
  const raw = readFileSync(piSessionPath, 'utf8');
  const lines = raw.split('\n');
  const items: TranscriptItem[] = [];
  let idx = 0;

  for (const rawLine of lines) {
    const line = rawLine.endsWith('\r') ? rawLine.slice(0, -1) : rawLine;
    if (!line.trim()) continue;
    let entry: Record<string, unknown>;
    try {
      entry = JSON.parse(line) as Record<string, unknown>;
    } catch {
      continue;
    }
    const msg = (entry.type === 'message' && entry.message && typeof entry.message === 'object')
      ? entry.message as Record<string, unknown>
      : entry;
    const role = msg.role;
    if (role !== 'user' && role !== 'assistant') continue;

    let text = '';
    if (typeof msg.content === 'string') {
      text = msg.content;
    } else if (Array.isArray(msg.content)) {
      text = msg.content
        .filter((b): b is { type: string; text?: string } => Boolean(b && typeof b === 'object'))
        .filter((b) => b.type === 'text' && typeof b.text === 'string')
        .map((b) => b.text as string)
        .join('');
    }
    if (!text.trim()) continue;
    const timestampMs = typeof entry.timestamp === 'number'
      ? entry.timestamp
      : typeof entry.timestamp === 'string'
        ? Date.parse(entry.timestamp) || Date.now()
        : Date.now();
    items.push({
      id: typeof entry.id === 'string' ? entry.id : `msg-${idx}`,
      turn_id: typeof entry.id === 'string' ? entry.id : `turn-${idx}`,
      role,
      text,
      activities: [],
      edited_paths: [],
      status: 'completed',
      timestamp_ms: timestampMs,
    });
    idx += 1;
  }
  return items;
}

export class PiSessionManager {
  private readonly processes = new Map<string, ActiveProcess>();
  private readonly listeners = new Map<string, Set<EventListener>>();
  private readonly store: AgentStore;
  private readonly options: PiSpawnOptions;
  private reqCounter = 0;

  constructor(store: AgentStore, options: PiSpawnOptions) {
    this.store = store;
    this.options = options;
  }

  subscribe(sessionId: string, listener: EventListener): () => void {
    let set = this.listeners.get(sessionId);
    if (!set) {
      set = new Set();
      this.listeners.set(sessionId, set);
    }
    set.add(listener);
    return () => {
      set?.delete(listener);
      if (set?.size === 0) this.listeners.delete(sessionId);
    };
  }

  private emit(sessionId: string, turnId: string, eventType: EventType, payload: Record<string, unknown>): SessionEventRecord {
    const record = this.store.appendEvent(sessionId, turnId, eventType, payload);
    const set = this.listeners.get(sessionId);
    if (set) {
      for (const listener of set) {
        try {
          listener(record);
        } catch { /* isolate SSE listener errors */ }
      }
    }
    return record;
  }

  private scheduleIdle(proc: ActiveProcess): void {
    if (proc.idleTimer) clearTimeout(proc.idleTimer);
    proc.idleTimer = setTimeout(() => {
      if (!proc.activeTurn) {
        this.terminate(proc.sessionId);
      }
    }, this.options.idleTimeoutMs);
  }

  private ensureProcess(session: SessionRecord, group: GroupConfig): ActiveProcess {
    const existing = this.processes.get(session.id);
    if (existing && !existing.child.killed && existing.child.exitCode === null) {
      return existing;
    }
    mkdirSync(dirname(session.pi_session_path), { recursive: true });
    mkdirSync(group.markdownDir, { recursive: true });

    const args = [
      '--mode', 'rpc',
      '--session', session.pi_session_path,
      '--session-dir', group.sessionsDir,
      '--append-system-prompt', buildSystemPrompt(group, this.options.spitiBin),
    ];

    const child = spawn(this.options.piBin, args, {
      cwd: group.markdownDir,
      env: {
        ...process.env,
        SPITI_PEER_SOCKET: group.peerSocket,
        SPITI_SESSION_ID: session.id,
        SPITI_SESSION_TITLE: session.title,
      },
      stdio: ['pipe', 'pipe', 'pipe'],
    });

    const proc: ActiveProcess = {
      sessionId: session.id,
      child,
      lineBuffer: '',
      idleTimer: null,
      activeTurn: null,
      pendingResponses: new Map(),
    };

    // Strict LF-only JSONL framing per Pi RPC protocol (never use Node readline!).
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk: string) => {
      proc.lineBuffer += chunk;
      let nl = proc.lineBuffer.indexOf('\n');
      while (nl !== -1) {
        let line = proc.lineBuffer.slice(0, nl);
        proc.lineBuffer = proc.lineBuffer.slice(nl + 1);
        if (line.endsWith('\r')) line = line.slice(0, -1);
        if (line.trim()) {
          this.handleRpcLine(proc, line);
        }
        nl = proc.lineBuffer.indexOf('\n');
      }
    });

    child.on('exit', () => {
      if (proc.idleTimer) clearTimeout(proc.idleTimer);
      this.processes.delete(session.id);
      for (const [, pending] of proc.pendingResponses) {
        pending.resolve(false, 'pi_process_exited');
      }
      proc.pendingResponses.clear();
      if (proc.activeTurn) {
        const turn = proc.activeTurn;
        proc.activeTurn = null;
        const status = turn.aborted ? 'stopped' : 'failed';
        const edited = [...turn.editedPaths];
        this.store.finishTurn(turn.turnId, status, edited, status === 'failed' ? 'pi_process_exited' : null);
        this.emit(
          session.id,
          turn.turnId,
          status === 'stopped' ? 'turn_stopped' : 'turn_failed',
          status === 'stopped'
            ? { turn_id: turn.turnId }
            : { turn_id: turn.turnId, error_code: 'pi_process_exited', message: 'Agent process exited unexpectedly.' },
        );
        turn.resolve({ turnId: turn.turnId, status, assistantText: turn.assistantText, editedPaths: edited, errorCode: status === 'failed' ? 'pi_process_exited' : undefined });
      }
    });

    this.processes.set(session.id, proc);
    return proc;
  }

  private handleRpcLine(proc: ActiveProcess, line: string): void {
    let msg: Record<string, unknown>;
    try {
      msg = JSON.parse(line) as Record<string, unknown>;
    } catch {
      return;
    }

    if (msg.type === 'response' && typeof msg.id === 'string') {
      const pending = proc.pendingResponses.get(msg.id);
      if (pending) {
        proc.pendingResponses.delete(msg.id);
        pending.resolve(msg.success === true, typeof msg.error === 'string' ? msg.error : undefined);
      }
      return;
    }

    const active = proc.activeTurn;
    if (!active) return;

    if (msg.type === 'message_update' && msg.assistantMessageEvent && typeof msg.assistantMessageEvent === 'object') {
      const evt = msg.assistantMessageEvent as Record<string, unknown>;
      if (evt.type === 'text_delta' && typeof evt.delta === 'string' && evt.delta.length > 0) {
        active.assistantText += evt.delta;
        this.emit(proc.sessionId, active.turnId, 'text_delta', {
          turn_id: active.turnId,
          delta: evt.delta,
        });
      }
      return;
    }

    if (msg.type === 'tool_execution_start') {
      const toolName = typeof msg.toolName === 'string' ? msg.toolName : 'tool';
      const toolCallId = typeof msg.toolCallId === 'string' ? msg.toolCallId : `act-${Date.now()}`;
      const args = (msg.args && typeof msg.args === 'object') ? msg.args as Record<string, unknown> : undefined;
      const classified = classifyToolActivity(toolName, args);
      this.emit(proc.sessionId, active.turnId, 'activity', {
        turn_id: active.turnId,
        activity_id: toolCallId,
        kind: classified.kind,
        label: classified.label,
        ...(classified.notePath ? { note_path: classified.notePath } : {}),
        state: 'running',
      });
      return;
    }

    if (msg.type === 'tool_execution_end') {
      const toolName = typeof msg.toolName === 'string' ? msg.toolName : 'tool';
      const toolCallId = typeof msg.toolCallId === 'string' ? msg.toolCallId : `act-${Date.now()}`;
      const isError = msg.isError === true;
      const resultText = typeof msg.result === 'string'
        ? msg.result
        : msg.result && typeof msg.result === 'object'
          ? JSON.stringify(msg.result)
          : '';
      const editedPaths = extractEditedPathsFromToolResult(toolName, resultText);
      for (const path of editedPaths) {
        active.editedPaths.add(path);
        this.emit(proc.sessionId, active.turnId, 'note_link', {
          turn_id: active.turnId,
          path,
          action: 'edited',
        });
      }
      this.emit(proc.sessionId, active.turnId, 'activity', {
        turn_id: active.turnId,
        activity_id: toolCallId,
        kind: editedPaths.length > 0 ? 'editingNote' : 'tool',
        label: editedPaths.length > 0 ? `Updated ${editedPaths[0]}` : `Finished ${toolName}`,
        ...(editedPaths[0] ? { note_path: editedPaths[0] } : {}),
        state: isError ? 'error' : 'done',
      });
      return;
    }

    if (msg.type === 'agent_end' || msg.type === 'turn_end') {
      if (msg.type === 'turn_end' && msg.hasToolCalls === true) {
        return;
      }
      if (msg.type === 'turn_end') {
        // Wait for agent_end unless no agent_end arrives; mock/simple RPC servers emit agent_end.
        return;
      }
      this.completeActiveTurn(proc);
    }
  }

  private completeActiveTurn(proc: ActiveProcess): void {
    const active = proc.activeTurn;
    if (!active) return;
    proc.activeTurn = null;
    const edited = [...active.editedPaths];
    const status = active.aborted ? 'stopped' : 'completed';
    this.store.finishTurn(active.turnId, status, edited, null);
    const preview = active.assistantText.trim().slice(0, 140) || (edited.length > 0 ? `Updated ${edited[0]}` : null);
    const updated = this.store.updateSession(proc.sessionId, {
      status: 'idle',
      lastMessagePreview: preview,
    });
    if (status === 'stopped') {
      this.emit(proc.sessionId, active.turnId, 'turn_stopped', { turn_id: active.turnId });
    } else {
      this.emit(proc.sessionId, active.turnId, 'turn_completed', {
        turn_id: active.turnId,
        title: updated?.title ?? 'Session',
        edited_paths: edited,
      });
    }
    this.scheduleIdle(proc);
    active.resolve({
      turnId: active.turnId,
      status,
      assistantText: active.assistantText,
      editedPaths: edited,
    });
  }

  private sendCommand(proc: ActiveProcess, command: Record<string, unknown>): Promise<{ ok: boolean; error?: string }> {
    const id = `req-${++this.reqCounter}`;
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        proc.pendingResponses.delete(id);
        resolve({ ok: false, error: 'rpc_timeout' });
      }, 15_000);
      proc.pendingResponses.set(id, {
        resolve: (ok, error) => {
          clearTimeout(timer);
          resolve({ ok, error });
        },
      });
      proc.child.stdin.write(`${JSON.stringify({ ...command, id })}\n`);
    });
  }

  async runTurn(input: {
    session: SessionRecord;
    group: GroupConfig;
    turnId: string;
    message: string;
    streamingBehavior?: 'steer' | 'followUp';
  }): Promise<TurnCompletion> {
    const proc = this.ensureProcess(input.session, input.group);
    if (proc.idleTimer) {
      clearTimeout(proc.idleTimer);
      proc.idleTimer = null;
    }

    if (proc.activeTurn) {
      const behavior = input.streamingBehavior ?? 'followUp';
      const queued = await this.sendCommand(proc, {
        type: 'prompt',
        message: input.message,
        streamingBehavior: behavior,
      });
      if (!queued.ok) {
        this.store.finishTurn(input.turnId, 'failed', [], queued.error ?? 'prompt_rejected');
        this.emit(input.session.id, input.turnId, 'turn_failed', {
          turn_id: input.turnId,
          error_code: queued.error ?? 'prompt_rejected',
          message: 'Agent could not accept follow-up message.',
        });
        return { turnId: input.turnId, status: 'failed', assistantText: '', editedPaths: [], errorCode: queued.error };
      }
      return { turnId: input.turnId, status: 'completed', assistantText: '', editedPaths: [] };
    }

    this.emit(input.session.id, input.turnId, 'turn_started', {
      turn_id: input.turnId,
      session_id: input.session.id,
    });

    let resolveCompletion!: (result: TurnCompletion) => void;
    const completionPromise = new Promise<TurnCompletion>((resolve) => {
      resolveCompletion = resolve;
      proc.activeTurn = {
        turnId: input.turnId,
        assistantText: '',
        editedPaths: new Set(),
        aborted: false,
        resolve,
      };
    });

    const accepted = await this.sendCommand(proc, {
      type: 'prompt',
      message: input.message,
    });
    if (!accepted.ok) {
      proc.activeTurn = null;
      this.store.finishTurn(input.turnId, 'failed', [], accepted.error ?? 'prompt_rejected');
      this.emit(input.session.id, input.turnId, 'turn_failed', {
        turn_id: input.turnId,
        error_code: accepted.error ?? 'prompt_rejected',
        message: 'Agent rejected the prompt.',
      });
      resolveCompletion({ turnId: input.turnId, status: 'failed', assistantText: '', editedPaths: [], errorCode: accepted.error });
    }

    return completionPromise;
  }

  async stopTurn(sessionId: string): Promise<string | null> {
    const proc = this.processes.get(sessionId);
    if (!proc || !proc.activeTurn) return null;
    const turnId = proc.activeTurn.turnId;
    proc.activeTurn.aborted = true;
    await this.sendCommand(proc, { type: 'abort' });
    // If the child does not emit agent_end promptly after abort, finalize cleanly.
    setTimeout(() => {
      if (proc.activeTurn && proc.activeTurn.turnId === turnId) {
        this.completeActiveTurn(proc);
      }
    }, 500);
    return turnId;
  }

  terminate(sessionId: string): void {
    const proc = this.processes.get(sessionId);
    if (!proc) return;
    if (proc.idleTimer) clearTimeout(proc.idleTimer);
    this.processes.delete(sessionId);
    try {
      proc.child.kill('SIGTERM');
    } catch { /* ignore */ }
  }

  shutdownAll(): void {
    for (const sessionId of [...this.processes.keys()]) {
      this.terminate(sessionId);
    }
  }
}

export function sessionFilePath(group: GroupConfig, sessionId: string): string {
  return join(group.sessionsDir, `${sessionId}.jsonl`);
}
