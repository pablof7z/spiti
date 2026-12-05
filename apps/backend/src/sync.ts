import { createHash } from 'node:crypto';
import type { DatabaseSync } from 'node:sqlite';
import { transaction } from './db.ts';
import { approvedInstallation } from './installations.ts';
import { rosterFor } from './household-members.ts';
import { mergeNote } from './note-document.ts';
import { SyncError, type Exchange, type Mutation, type Note, type Receipt, type Write } from './sync-contract.ts';

type Head = { noteID: string; revision: number; body: string };
export type CommittedEdit = { noteID: string; revision: number; before: string; after: string };
type StoredReceipt = { digest: string; noteID: string; revision: number; submittedBody: string | null };

export function headFor(db: DatabaseSync, id: string): Head | undefined {
  return db.prepare(`SELECT n.id AS noteID, r.version AS revision, r.body
    FROM note n JOIN revision r ON r.note_id = n.id AND r.version = n.head_revision WHERE n.id = ?`)
    .get(id) as Head | undefined;
}

function notes(db: DatabaseSync): Note[] {
  // The installed pilot build requires this field to decode the v1 response.
  return (db.prepare(`SELECT n.id AS noteID, r.version AS revision, r.body
    FROM note n JOIN revision r ON r.note_id = n.id AND r.version = n.head_revision ORDER BY n.id`).all() as Head[])
    .map(head => ({ ...head, reviews: [] }));
}

function storedReceipt(db: DatabaseSync, installation: string, id: string): StoredReceipt | undefined {
  return db.prepare(`SELECT request_digest AS digest, note_id AS noteID, version AS revision,
    submitted_body AS submittedBody
    FROM receipt WHERE installation_id = ? AND mutation_id = ?`).get(installation, id) as StoredReceipt | undefined;
}

function resolveBase(db: DatabaseSync, installation: string, write: Write, head: Head | undefined): string {
  if (!write.base) {
    if (head) throw new SyncError('note_id_collision');
    return '';
  }
  if (!head) throw new SyncError('unknown_base');
  if ('revision' in write.base) {
    const base = db.prepare('SELECT body FROM revision WHERE note_id = ? AND version = ?')
      .get(write.noteID, write.base.revision);
    if (typeof base?.body === 'string') return base.body;
  } else {
    const base = storedReceipt(db, installation, write.base.submissionID);
    if (base?.noteID === write.noteID && base.submittedBody !== null) return base.submittedBody;
  }
  throw new SyncError('unknown_base');
}

function saveRevision(db: DatabaseSync, noteID: string, head: Head | undefined, body: string): number {
  const revision = (head?.revision ?? 0) + 1;
  if (!head) db.prepare('INSERT INTO note (id, head_revision) VALUES (?, ?)').run(noteID, revision);
  db.prepare('INSERT INTO revision (note_id, version, body) VALUES (?, ?, ?)').run(noteID, revision, body);
  if (head) db.prepare('UPDATE note SET head_revision = ? WHERE id = ?').run(revision, noteID);
  return revision;
}

type QueuedEdit = { id: string; noteID: string; base: string; shared: string; submitted: string; partial: string };

export function applyQueuedEdits(db: DatabaseSync): void {
  transaction(db, 'write', () => {
    const queued = db.prepare(`SELECT q.id, q.note_id AS noteID, q.base_text AS base, q.head_text AS shared,
        q.submitted_text AS submitted, r.body AS partial
      FROM review q
      JOIN receipt p ON p.installation_id = q.installation_id AND p.mutation_id = q.mutation_id
      JOIN revision r ON r.note_id = p.note_id AND r.version = p.version
      WHERE q.resolved_revision IS NULL ORDER BY q.note_id, p.version DESC`).all() as QueuedEdit[];
    const finish = db.prepare('UPDATE review SET resolved_revision = ? WHERE id = ?');
    for (const edit of queued) {
      const current = headFor(db, edit.noteID)!;
      const recovered = mergeNote(edit.base, edit.submitted, edit.shared);
      // Rebase the recovered portion onto the current note, giving newer text priority.
      const body = mergeNote(edit.partial, current.body, recovered);
      const revision = body === current.body ? current.revision : saveRevision(db, edit.noteID, current, body);
      finish.run(revision, edit.id);
    }
  });
}

function apply(db: DatabaseSync, installation: string, mutation: Mutation): { receipt: Receipt; committed?: CommittedEdit } {
  const digest = createHash('sha256').update(JSON.stringify(mutation)).digest('hex');
  const existing = storedReceipt(db, installation, mutation.mutationID);
  if (existing) {
    if (existing.digest !== digest) throw new SyncError('mutation_id_reused');
    return { receipt: { mutationID: mutation.mutationID, noteID: existing.noteID,
      revision: existing.revision, reviewIDs: [] } };
  }

  // An older device may still hold an uncommitted review action in its offline queue.
  if (mutation.kind === 'resolveReview') throw new SyncError('stale_review');

  const head = headFor(db, mutation.noteID);
  const base = resolveBase(db, installation, mutation, head);
  const body = mergeNote(base, mutation.body, head?.body ?? '');
  const revision = saveRevision(db, mutation.noteID, head, body);
  db.prepare(`INSERT INTO receipt (installation_id, mutation_id, request_digest, note_id, version, submitted_body, review_ids)
    VALUES (?, ?, ?, ?, ?, ?, '[]')`).run(installation, mutation.mutationID, digest, mutation.noteID, revision, mutation.body);
  return {
    committed: { noteID: mutation.noteID, revision, before: head?.body ?? '', after: body },
    receipt: { mutationID: mutation.mutationID, noteID: mutation.noteID, revision, reviewIDs: [] },
  };
}

export function exchange(db: DatabaseSync, token: string, mutation?: Mutation,
                         didCommit?: (edit: CommittedEdit) => void): Exchange {
  const { write, snapshot, roster } = transaction(db, mutation ? 'write' : 'read', () => {
    const installation = approvedInstallation(db, token);
    if (!installation) throw new SyncError('approval_required');
    const write = mutation ? apply(db, installation, mutation) : undefined;
    return { write, snapshot: notes(db), roster: rosterFor(db, installation) };
  });
  if (write?.committed) didCommit?.(write.committed);
  return { receipt: write?.receipt ?? null, notes: snapshot, roster };
}
