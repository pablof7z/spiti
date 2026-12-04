import { diffArrays } from 'diff';
import { SyncError } from './sync-contract.ts';

const segmenter = new Intl.Segmenter('und', { granularity: 'grapheme' });
const tokens = (body: string) => Array.from(segmenter.segment(body), part => part.segment);

type Span = { start: number; end: number; parts: string[] };
type Result = { body: string; review: boolean };

function spans(base: string[], changed: string[]): Span[] {
  const changes = diffArrays(base, changed, { timeout: 150, maxEditLength: 4096 });
  if (!changes) throw new SyncError('temporarily_unavailable');
  const result: Span[] = [];
  let at = 0;
  let span: Span | undefined;
  for (const change of changes) {
    if (!change.added && !change.removed) {
      if (span) result.push(span);
      span = undefined;
      at += change.count;
    } else {
      span ??= { start: at, end: at, parts: [] };
      if (change.removed) {
        at += change.count;
        span.end = at;
      } else {
        span.parts.push(...change.value);
      }
    }
  }
  if (span) result.push(span);
  return result;
}

function reversedSpans(base: string[], changed: string[]): Span[] {
  return spans(base.toReversed(), changed.toReversed()).map(span => ({
    start: base.length - span.end,
    end: base.length - span.start,
    parts: span.parts.toReversed(),
  }));
}

function overlaps(a: Span, b: Span): boolean {
  if (a.start === a.end && b.start === b.end) return a.start === b.start;
  if (a.start === a.end) return b.start < a.start && a.start < b.end;
  if (b.start === b.end) return a.start < b.start && b.start < a.end;
  return Math.max(a.start, b.start) < Math.min(a.end, b.end);
}

function combine(base: string[], submitted: Span[], head: Span[]): Result {
  let review = false;
  const accepted = [...head];
  for (const edit of submitted) {
    if (head.some(other => other.start === edit.start && other.end === edit.end && other.parts.join('') === edit.parts.join(''))) {
      continue;
    }
    if (head.some(other => overlaps(other, edit))) {
      review = true;
    } else {
      accepted.push(edit);
    }
  }
  accepted.sort((a, b) => a.start - b.start || a.end - b.end);
  let at = 0;
  const output: string[] = [];
  for (const edit of accepted) {
    output.push(base.slice(at, edit.start).join(''), edit.parts.join(''));
    at = edit.end;
  }
  output.push(base.slice(at).join(''));
  return { body: output.join(''), review };
}

export function merge(base: string, submitted: string, head: string): Result {
  if (submitted === head || submitted === base) return { body: head, review: false };
  if (head === base) return { body: submitted, review: false };
  const b = tokens(base);
  const a = tokens(submitted);
  const h = tokens(head);
  const forward = combine(b, spans(b, a), spans(b, h));
  const reverse = combine(b, reversedSpans(b, a), reversedSpans(b, h));
  if (forward.body !== reverse.body || forward.review !== reverse.review) return { body: head, review: true };
  return forward;
}
