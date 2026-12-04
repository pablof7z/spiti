import { isID } from './sync-contract.ts';

export const maxLiveMessageBytes = 1024;
export const liveLeaseMS = 6000;
export type CursorRange = { revision: number; start: number; end: number };
export type Presence = { editing: boolean; range: CursorRange | null };
export type LiveInput =
  | { type: 'join'; noteID: string; name: string }
  | ({ type: 'presence' } & Presence);
export type LiveOutput =
  | { type: 'joined'; peerID: string; revision: number }
  | ({ type: 'peer'; peerID: string; name: string; leaseMS: number } & Presence)
  | { type: 'departed'; peerID: string }
  | { type: 'changed'; revision: number };

function record(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function integer(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value);
}

export function readLiveMessage(text: string): LiveInput | undefined {
  let input: unknown;
  try { input = JSON.parse(text); } catch { return; }
  if (!record(input)) return;
  if (input.type === 'join' && Object.keys(input).length === 3 && isID(input.noteID)
      && typeof input.name === 'string' && input.name.length && input.name === input.name.trim()
      && input.name.isWellFormed() && Buffer.byteLength(input.name) <= 240
      && !/[\p{Cc}\p{Zl}\p{Zp}]/u.test(input.name)) {
    return { type: 'join', noteID: input.noteID.toLowerCase(), name: input.name };
  }
  if (input.type !== 'presence' || Object.keys(input).length !== 3 || typeof input.editing !== 'boolean') return;
  if (input.range === null) return { type: 'presence', editing: input.editing, range: null };
  const range = input.range;
  if (!input.editing || !record(range) || Object.keys(range).length !== 3
      || !integer(range.revision) || !integer(range.start) || !integer(range.end)
      || range.revision < 1 || range.start < 0 || range.end < range.start) return;
  return { type: 'presence', editing: true, range: { revision: range.revision, start: range.start, end: range.end } };
}

export function validRange(range: CursorRange, body: string): boolean {
  const splitsSurrogate = (offset: number) => {
    const unit = body.charCodeAt(offset);
    return unit >= 0xDC00 && unit <= 0xDFFF;
  };
  return range.end <= body.length && !splitsSurrogate(range.start) && !splitsSurrogate(range.end);
}
