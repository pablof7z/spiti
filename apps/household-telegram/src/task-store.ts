import { randomUUID } from 'node:crypto';
import {
  closeSync, constants, fstatSync, fsyncSync, lstatSync, openSync, readFileSync,
  realpathSync, renameSync, unlinkSync, writeFileSync,
} from 'node:fs';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { fingerprint, PilotError } from './config.ts';
import type { Configuration } from './config.ts';
import type { Task } from './propose.ts';
import type { Delivery } from './telegram.ts';

type State = {
  identity: string; paused: boolean; generation: number; earliestMessage: number;
  offset: number | null; lastPoll: number;
};
type ProposalState = 'awaiting_preview' | 'pending' | 'declined' | 'invalidated' | 'applying' |
  'conflicted' | 'failed' | 'applied' | 'uncertain' | 'uncertain_closed';
type Proposal = {
  id: string; requestKey: string; authorId: number; generation: number; baseDigest: string;
  state: ProposalState; task?: Task; previewDelivery?: Delivery; resultDelivery?: Delivery;
  reason?: string; intent?: { beforeDigest: string; afterDigest: string; operationId: string };
};
type Outcome = {
  messageKey: string; kind: string; disposition: string; at: number; reason: string; proposalId?: string;
};

const reference = /^[a-f0-9]{32}$/;
const maxRecordBytes = 1024 * 1024;

function checkExistingFile(path: string): void {
  try {
    const info = lstatSync(path);
    if (!info.isFile() || info.nlink !== 1) throw new PilotError('unsafe_staging_file');
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
  }
}

export function workerLock(directory: string): () => void {
  const path = join(directory, 'worker.sqlite');
  checkExistingFile(path);
  const db = new DatabaseSync(path);
  try { db.exec('BEGIN IMMEDIATE'); }
  catch { db.close(); throw new PilotError('worker_already_running'); }
  return () => { db.exec('ROLLBACK'); db.close(); };
}

function syncPath(path: string): void {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try { fsyncSync(fd); } finally { closeSync(fd); }
}

export function describeTask(task: Task): string {
  return [task.summary, task.owner && `Owner: ${task.owner}`, task.timing && `When: ${task.timing}`,
    task.context && `Context: ${task.context}`].filter(Boolean).join(' — ');
}

function normalized(text: string): string {
  return text.normalize('NFKC').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
}

function duplicate(text: string, summary: string): boolean {
  const candidate = normalized(summary);
  const tokens = (value: string) => value.split(' ').filter(token => token.length > 2).sort().join(' ');
  return text.split('\n').some(line => {
    const match = /^\s*[-*+]\s+\[[ xX]\]\s+(.+)$/.exec(line);
    if (!match) return false;
    const existing = normalized(match[1].split('<!--')[0].split(' — ')[0]);
    const key = tokens(candidate);
    return existing === candidate || (key.includes(' ') && tokens(existing) === key);
  });
}

export class TaskStore {
  private readonly db: DatabaseSync;
  private readonly directory: string;
  private readonly recordPath: string;
  private readonly identity: string;

  constructor(config: Configuration, readOnly = false) {
    this.directory = config.directory;
    this.recordPath = join(config.directory, 'tasks.md');
    const path = join(config.directory, 'pilot.sqlite');
    checkExistingFile(path);
    checkExistingFile(`${path}-journal`);
    this.db = new DatabaseSync(path, { readOnly });
    this.identity = fingerprint(JSON.stringify(config));
    try {
      if (readOnly) return;
      this.db.exec(`
        PRAGMA journal_mode=DELETE;
        PRAGMA synchronous=EXTRA;
        PRAGMA secure_delete=ON;
        CREATE TABLE IF NOT EXISTS pilot (id INTEGER PRIMARY KEY CHECK(id=1), body TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS proposals (id TEXT PRIMARY KEY, request_key TEXT NOT NULL UNIQUE, body TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS outcomes (message_key TEXT PRIMARY KEY, body TEXT NOT NULL);
      `);
      const existing = this.db.prepare('SELECT body FROM pilot WHERE id=1').get();
      if (!existing) this.writeState({ identity: this.identity, paused: true, generation: 0, earliestMessage: 0, offset: null, lastPoll: 0 });
      else if (this.state().identity !== this.identity) {
        if (!this.state().paused || this.proposals().some(p => ['applying', 'uncertain'].includes(p.state))) {
          throw new PilotError('pause_and_reconcile_before_configuration_change');
        }
        this.pause();
        this.writeState({ ...this.state(), identity: this.identity, offset: null, lastPoll: 0 });
      }
    } catch (error) {
      this.db.close();
      throw error;
    }
  }

  close(): void { this.db.close(); }

  state(): State {
    const row = this.db.prepare('SELECT body FROM pilot WHERE id=1').get();
    if (!row) throw new PilotError('pilot_not_initialized');
    return JSON.parse(String(row.body)) as State;
  }

  private writeState(state: State): void {
    this.db.prepare('INSERT OR REPLACE INTO pilot(id, body) VALUES (1, ?)').run(JSON.stringify(state));
  }

  private transaction(action: () => void): void {
    this.db.exec('BEGIN IMMEDIATE');
    try { action(); this.db.exec('COMMIT'); }
    catch (error) { this.db.exec('ROLLBACK'); throw error; }
  }

  advance(offset: number | null, seconds: number): void {
    this.writeState({ ...this.state(), offset, lastPoll: seconds });
  }

  seen(messageKey: string): boolean {
    return this.db.prepare('SELECT 1 FROM outcomes WHERE message_key=?').get(messageKey) !== undefined;
  }

  record(outcome: Outcome): void {
    this.db.prepare('INSERT OR IGNORE INTO outcomes(message_key, body) VALUES (?, ?)').run(outcome.messageKey, JSON.stringify(outcome));
  }

  private proposals(): Proposal[] {
    return this.db.prepare('SELECT body FROM proposals ORDER BY rowid DESC').all().map(row => JSON.parse(String(row.body)) as Proposal);
  }

  proposal(id: string): Proposal | undefined {
    const row = this.db.prepare('SELECT body FROM proposals WHERE id=?').get(id);
    return row && JSON.parse(String(row.body)) as Proposal;
  }

  hasProposal(requestKey: string): boolean {
    return this.db.prepare('SELECT 1 FROM proposals WHERE request_key=?').get(requestKey) !== undefined;
  }

  private put(proposal: Proposal): void {
    this.db.prepare(`INSERT INTO proposals(id, request_key, body) VALUES (?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET body=excluded.body`).run(proposal.id, proposal.requestKey, JSON.stringify(proposal));
  }

  private finish(proposal: Proposal, state: ProposalState, reason?: string): ProposalState {
    delete proposal.task;
    this.put({ ...proposal, state, reason,
      resultDelivery: state === 'applied' ? proposal.resultDelivery ?? 'unknown' : proposal.resultDelivery });
    return state;
  }

  private readRecord(): Buffer {
    if (realpathSync(this.directory) !== this.directory) throw new PilotError('staging_directory_changed');
    const fd = openSync(this.recordPath, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    try {
      const info = fstatSync(fd);
      if (!info.isFile() || info.nlink !== 1 || info.size > maxRecordBytes) throw new PilotError('invalid_staging_record');
      const contents = readFileSync(fd);
      const text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(contents);
      if (contents.length > maxRecordBytes || !/^#\s+\S/.test(text) || text.includes('\0')) {
        throw new PilotError('invalid_staging_record');
      }
      return contents;
    } finally { closeSync(fd); }
  }

  ready(): boolean {
    try {
      if (this.state().identity !== this.identity || this.proposals().some(p => ['applying', 'uncertain'].includes(p.state))) return false;
      this.readRecord();
      return true;
    } catch { return false; }
  }

  status() {
    const { paused, generation } = this.state();
    const proposals = this.proposals().slice(0, 30).map(({ id, state, reason, previewDelivery, resultDelivery }) =>
      ({ id, state, reason, previewDelivery, resultDelivery }));
    const outcomes = this.db.prepare('SELECT body FROM outcomes ORDER BY rowid DESC LIMIT 30').all().map(row => JSON.parse(String(row.body)) as Outcome);
    return { ready: this.ready(), paused, generation, proposals, outcomes };
  }

  prepare(requestKey: string, authorId: number, task: Task): string | null {
    const state = this.state();
    if (state.paused || !this.ready()) throw new PilotError('pilot_unavailable');
    const record = this.readRecord();
    if (duplicate(record.toString('utf8'), task.summary)) return null;
    const id = randomUUID().replaceAll('-', '');
    this.put({ id, requestKey, authorId, task, generation: state.generation, baseDigest: fingerprint(record), state: 'awaiting_preview' });
    return id;
  }

  preview(id: string, delivery: Delivery): void {
    const proposal = this.proposal(id);
    if (proposal?.state !== 'awaiting_preview') return;
    if (delivery !== 'acknowledged') this.finish({ ...proposal, previewDelivery: delivery }, 'failed', 'preview_unconfirmed');
    else this.put({ ...proposal, previewDelivery: delivery, state: 'pending' });
  }

  setResultDelivery(id: string, resultDelivery: Delivery): void {
    const proposal = this.proposal(id);
    if (proposal) this.put({ ...proposal, resultDelivery });
  }

  decline(id: string): ProposalState | undefined {
    const proposal = this.proposal(id);
    return proposal?.state === 'pending' ? this.finish(proposal, 'declined') : proposal?.state;
  }

  pause(): void {
    this.transaction(() => {
      const state = this.state();
      this.writeState({ ...state, paused: true, generation: state.generation + 1 });
      for (const proposal of this.proposals()) {
        if (['pending', 'awaiting_preview'].includes(proposal.state)) this.finish(proposal, 'invalidated', 'pilot_paused');
      }
    });
  }

  resume(seconds: number): boolean {
    if (!this.ready()) return false;
    const state = this.state();
    if (state.paused) this.writeState({ ...state, paused: false, generation: state.generation + 1, earliestMessage: seconds });
    return true;
  }

  confirm(id: string): ProposalState | undefined {
    const proposal = this.proposal(id);
    if (!proposal || proposal.state !== 'pending') return proposal?.state;
    const state = this.state();
    if (state.paused || proposal.generation !== state.generation) return this.finish(proposal, 'invalidated', 'pilot_paused');
    if (!proposal.task || !reference.test(id)) return this.finish(proposal, 'failed', 'invalid_proposal');
    let replaced = false;
    const temporary = this.temporary(id);
    let created = false;
    try {
      const before = this.readRecord();
      const digest = fingerprint(before);
      if (digest !== proposal.baseDigest) return this.finish(proposal, 'conflicted', 'record_changed');
      const escape = (text: string) => text.replace(/[\\`*_{}\[\]()#+.!|<>&~\-]/gu, '\\$&');
      const prefix = before.at(-1) === 10 ? '' : '\n';
      const addition = `${prefix}- [ ] ${escape(describeTask(proposal.task))} <!-- household-task:${id} -->\n`;
      const after = Buffer.concat([before, Buffer.from(addition)]);
      if (after.length > maxRecordBytes) return this.finish(proposal, 'failed', 'record_too_large');
      proposal.intent = { beforeDigest: digest, afterDigest: fingerprint(after), operationId: id };
      this.put({ ...proposal, state: 'applying' });
      const file = openSync(temporary, 'wx', 0o600);
      created = true;
      try { writeFileSync(file, after); fsyncSync(file); } finally { closeSync(file); }
      if (fingerprint(this.readRecord()) !== digest) return this.finish(proposal, 'conflicted', 'record_changed');
      renameSync(temporary, this.recordPath);
      replaced = true;
      syncPath(this.directory);
      if (!this.hasApplied(proposal, this.readRecord())) throw new PilotError('record_verification_failed');
      return this.finish(proposal, 'applied');
    } catch {
      if (replaced) {
        this.finish(proposal, 'uncertain', 'write_unverified');
        this.pause();
        return 'uncertain';
      }
      return this.finish(proposal, 'failed', 'record_unavailable');
    } finally {
      if (created && !replaced) this.removeTemporary(id);
    }
  }

  private temporary(id: string): string {
    if (!reference.test(id)) throw new PilotError('invalid_proposal_reference');
    return join(this.directory, `.task-${id}.tmp`);
  }

  private removeTemporary(id: string): void {
    try { unlinkSync(this.temporary(id)); }
    catch (error) { if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error; }
  }

  private hasApplied(proposal: Proposal, contents: Buffer): boolean {
    const marker = `<!-- household-task:${proposal.id} -->`;
    return contents.toString('utf8').split(marker).length === 2 && fingerprint(contents) === proposal.intent?.afterDigest;
  }

  reconcile(): void {
    for (const proposal of this.proposals()) {
      if (proposal.state === 'awaiting_preview') this.finish(proposal, 'failed', 'preview_unconfirmed');
      if (!['applying', 'uncertain'].includes(proposal.state)) continue;
      this.removeTemporary(proposal.id);
      try {
        const contents = this.readRecord();
        if (this.hasApplied(proposal, contents)) {
          syncPath(this.recordPath);
          syncPath(this.directory);
          this.finish(proposal, 'applied', 'recovered_write');
          continue;
        }
        if (fingerprint(contents) === proposal.intent?.beforeDigest &&
          !contents.includes(`<!-- household-task:${proposal.id} -->`)) {
          this.finish(proposal, 'failed', 'interrupted_before_save');
          continue;
        }
      } catch { /* An unreadable record does not establish a write outcome. */ }
      this.finish(proposal, 'uncertain', 'write_unverified');
      if (!this.state().paused) this.pause();
    }
  }

  closeUncertain(id: string): void {
    const proposal = this.proposal(id);
    if (!this.state().paused || proposal?.state !== 'uncertain') throw new PilotError('paused_uncertain_attempt_required');
    this.readRecord();
    this.finish(proposal, 'uncertain_closed', 'operator_reviewed');
  }
}
