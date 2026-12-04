import { createHash, randomUUID } from 'node:crypto';
import type { DatabaseSync } from 'node:sqlite';
import { transaction } from './db.ts';
import { approvedInstallation } from './installations.ts';
import { merge } from './merge.ts';
import { SyncError, type Exchange, type Mutation, type Note, type Receipt, type Review, type Write } from './sync-contract.ts';

type Head = { noteID: string; revision: number; body: string };
type StoredReceipt = { digest: string; noteID: string; revision: number; submittedBody: string | null; reviewIDs: string };

function headFor(db: DatabaseSync, id: string): Head | undefined {
  return db.prepare(`SELECT n.id AS noteID, r.version AS revision, r.body
    FROM note n JOIN revision r ON r.note_id = n.id AND r.version = n.head_revision WHERE n.id = ?`)
    .get(id) as Head | undefined;
}

function notes(db: DatabaseSync): Note[] {
  const heads = db.prepare(`SELECT n.id AS noteID, r.version AS revision, r.body
    FROM note n JOIN revision r ON r.note_id = n.id AND r.version = n.head_revision ORDER BY n.id`).all() as Head[];
  const reviews = db.prepare(`SELECT id AS reviewID, base_text AS baseText,
    head_text AS headText, submitted_text AS submittedText
    FROM review WHERE note_id = ? AND resolved_revision IS NULL ORDER BY id`);
  return heads.map(head => ({ ...head, reviews: reviews.all(head.noteID) as Review[] }));
}

function storedReceipt(db: DatabaseSync, installation: string, id: string): StoredReceipt | undefined {
  return db.prepare(`SELECT request_digest AS digest, note_id AS noteID, version AS revision,
    submitted_body AS submittedBody, review_ids AS reviewIDs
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

function apply(db: DatabaseSync, installation: string, mutation: Mutation): Receipt {
  const digest = createHash('sha256').update(JSON.stringify(mutation)).digest('hex');
  const existing = storedReceipt(db, installation, mutation.mutationID);
  if (existing) {
    if (existing.digest !== digest) throw new SyncError('mutation_id_reused');
    return { mutationID: mutation.mutationID, noteID: existing.noteID,
      revision: existing.revision, reviewIDs: JSON.parse(existing.reviewIDs) as string[] };
  }

  const head = headFor(db, mutation.noteID);
  const revision = (head?.revision ?? 0) + 1;
  let review: { id: string; base: string; head: string; submitted: string } | undefined;
  let body: string;
  if (mutation.kind === 'write') {
    const base = resolveBase(db, installation, mutation, head);
    const previous = head?.body ?? '';
    const merged = merge(base, mutation.body, previous);
    body = merged.body;
    if (merged.review) review = { id: randomUUID(), base, head: previous, submitted: mutation.body };
  } else {
    const available = db.prepare('SELECT id FROM review WHERE id = ? AND note_id = ? AND resolved_revision IS NULL')
      .get(mutation.reviewID, mutation.noteID);
    if (!head || head.revision !== mutation.expectedRevision || !available) throw new SyncError('stale_review');
    body = head.body;
  }

  if (!head) db.prepare('INSERT INTO note (id, head_revision) VALUES (?, ?)').run(mutation.noteID, revision);
  db.prepare('INSERT INTO revision (note_id, version, body) VALUES (?, ?, ?)').run(mutation.noteID, revision, body);
  if (head) db.prepare('UPDATE note SET head_revision = ? WHERE id = ?').run(revision, mutation.noteID);

  const reviewIDs = review ? [review.id] : [];
  db.prepare(`INSERT INTO receipt (installation_id, mutation_id, request_digest, note_id, version, submitted_body, review_ids)
    VALUES (?, ?, ?, ?, ?, ?, ?)`).run(installation, mutation.mutationID, digest, mutation.noteID,
      revision, mutation.kind === 'write' ? mutation.body : null, JSON.stringify(reviewIDs));
  if (review) {
    db.prepare(`INSERT INTO review (id, note_id, installation_id, mutation_id, base_text, head_text, submitted_text)
      VALUES (?, ?, ?, ?, ?, ?, ?)`).run(review.id, mutation.noteID, installation, mutation.mutationID,
        review.base, review.head, review.submitted);
  }
  if (mutation.kind === 'resolveReview') {
    db.prepare('UPDATE review SET resolved_revision = ? WHERE id = ?').run(revision, mutation.reviewID);
  }
  return { mutationID: mutation.mutationID, noteID: mutation.noteID, revision, reviewIDs };
}

export function exchange(db: DatabaseSync, token: string, mutation?: Mutation): Exchange {
  return transaction(db, mutation ? 'write' : 'read', () => {
    const installation = approvedInstallation(db, token);
    if (!installation) throw new SyncError('approval_required');
    return { receipt: mutation ? apply(db, installation, mutation) : null, notes: notes(db) };
  });
}
