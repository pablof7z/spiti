export const maxRequestBytes = 256 * 1024;

export type Base = { revision: number } | { submissionID: string } | null;
export type Write = { kind: 'write'; mutationID: string; noteID: string; base: Base; body: string };
export type ResolveReview = {
  kind: 'resolveReview';
  mutationID: string;
  noteID: string;
  expectedRevision: number;
  reviewID: string;
};
export type Mutation = Write | ResolveReview;
export type Receipt = { mutationID: string; noteID: string; revision: number; reviewIDs: [] };
export type Note = { noteID: string; revision: number; body: string; reviews: [] };
export type HouseholdMember = { id: string; name: string; detail?: string; active: boolean };
export type Roster = { currentMemberID: string | null; members: HouseholdMember[] };
export type Exchange = { receipt: Receipt | null; notes: Note[]; roster: Roster };

const statuses = {
  invalid_request: 400,
  approval_required: 401,
  unknown_base: 409,
  note_id_collision: 409,
  mutation_id_reused: 409,
  stale_review: 409,
  request_too_large: 413,
  temporarily_unavailable: 503,
} as const;

export class SyncError extends Error {
  code: keyof typeof statuses;

  constructor(code: keyof typeof statuses) {
    super(code);
    this.code = code;
  }

  get status() { return statuses[this.code]; }
}

export function isID(value: unknown): value is string {
  return typeof value === 'string' && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(value);
}

function object(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function hasFields(value: Record<string, unknown>, fields: string[]) {
  return Object.keys(value).length === fields.length && fields.every(field => Object.hasOwn(value, field));
}

function revision(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 1;
}

function readBase(value: unknown): Base {
  if (value === null) return null;
  if (object(value)) {
    if (hasFields(value, ['revision']) && revision(value.revision)) return { revision: value.revision };
    if (hasFields(value, ['submissionID']) && isID(value.submissionID)) {
      return { submissionID: value.submissionID.toLowerCase() };
    }
  }
  throw new SyncError('invalid_request');
}

export function readMutation(body: unknown): Mutation | undefined {
  if (!object(body)) throw new SyncError('invalid_request');
  if (Object.keys(body).length === 0) return undefined;
  const input = body.mutation;
  if (!hasFields(body, ['mutation']) || !object(input) || !isID(input.mutationID) || !isID(input.noteID)) {
    throw new SyncError('invalid_request');
  }
  const mutationID = input.mutationID.toLowerCase();
  const noteID = input.noteID.toLowerCase();
  if (input.kind === 'write' && hasFields(input, ['kind', 'mutationID', 'noteID', 'base', 'body'])
      && typeof input.body === 'string' && input.body.isWellFormed()) {
    return { kind: 'write', mutationID, noteID, base: readBase(input.base), body: input.body };
  }
  if (input.kind === 'resolveReview' && hasFields(input, ['kind', 'mutationID', 'noteID', 'expectedRevision', 'reviewID'])
      && revision(input.expectedRevision) && isID(input.reviewID)) {
    return { kind: 'resolveReview', mutationID, noteID, expectedRevision: input.expectedRevision,
      reviewID: input.reviewID.toLowerCase() };
  }
  throw new SyncError('invalid_request');
}
