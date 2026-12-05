import type { LiveSplice } from './live-contract.ts';
import { diffArrays } from 'diff';

const segmenter = new Intl.Segmenter('und', { granularity: 'grapheme' });
const graphemes = (body: string) => Array.from(segmenter.segment(body), part => part.segment);
const lineEnding = (body: string) => body.match(/(?:\r\n|\r|\n)$/)?.[0];
const lines = (body: string) => body.match(/[^\r\n]*(?:\r\n|\r|\n)|[^\r\n]+$/g) ?? [];

type Range = { start: number; end: number };
type Span = Range & { parts: string[] };

function spans(base: string[], changed: string[]): Span[] | undefined {
  const changes = diffArrays(base, changed, { timeout: 150, maxEditLength: 4096 });
  if (!changes) return undefined;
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
        span.parts = span.parts.concat(change.value);
      }
    }
  }
  if (span) result.push(span);
  return result;
}

function reversedSpans(base: string[], changed: string[]): Span[] | undefined {
  return spans(base.toReversed(), changed.toReversed())?.map(span => ({
    start: base.length - span.end,
    end: base.length - span.start,
    parts: span.parts.toReversed(),
  }));
}

function overlaps(a: Range, b: Range): boolean {
  if (a.start === a.end && b.start === b.end) return a.start === b.start;
  if (a.start === a.end) return b.start < a.start && a.start < b.end;
  if (b.start === b.end) return a.start < b.start && b.start < a.end;
  return Math.max(a.start, b.start) < Math.min(a.end, b.end);
}

function render(base: string[], range: Range, edits: Span[]): string {
  let at = range.start;
  const output: string[] = [];
  for (const edit of edits) {
    output.push(base.slice(at, edit.start).join(''), edit.parts.join(''));
    at = edit.end;
  }
  output.push(base.slice(at, range.end).join(''));
  return output.join('');
}

function combine(
  base: string[], submitted: Span[], head: Span[],
  resolve: (original: string, incoming: string, shared: string, start: number) => string | undefined,
): string | undefined {
  const changes = [
    ...head.map(span => ({ span, incoming: false })),
    ...submitted.map(span => ({ span, incoming: true })),
  ].sort((a, b) => a.span.start - b.span.start || a.span.end - b.span.end);
  const output: string[] = [];
  let at = 0;
  let index = 0;

  while (index < changes.length) {
    const group = { start: changes[index].span.start, end: changes[index].span.end };
    const incoming: Span[] = [];
    const shared: Span[] = [];
    do {
      const { span, incoming: isIncoming } = changes[index++];
      (isIncoming ? incoming : shared).push(span);
      group.end = Math.max(group.end, span.end);
    } while (index < changes.length && overlaps(group, changes[index].span));

    const left = render(base, group, incoming);
    const right = render(base, group, shared);
    let merged = incoming.length ? left : right;
    if (incoming.length && shared.length && left !== right) {
      const resolved = resolve(base.slice(group.start, group.end).join(''), left, right, group.start);
      if (resolved === undefined) return undefined;
      merged = resolved;
    }
    output.push(base.slice(at, group.start).join(''), merged);
    at = group.end;
  }
  output.push(base.slice(at).join(''));
  return output.join('');
}

function joinAddedLines(incoming: string, shared: string): string | undefined {
  const firstBreak = incoming.match(/^(?:\r\n|\r|\n)/)?.[0];
  if (firstBreak && /^(?:\r\n|\r|\n)/.test(shared)) {
    return shared + (lineEnding(shared) ? incoming.slice(firstBreak.length) : incoming);
  }
  if (lineEnding(incoming) && lineEnding(shared)) return shared + incoming;
  return undefined;
}

function mergeGraphemes(original: string, incoming: string, shared: string): string | undefined {
  const base = graphemes(original);
  const submitted = graphemes(incoming);
  const head = graphemes(shared);
  const resolve = (text: string, left: string, right: string) => text ? undefined : joinAddedLines(left, right);
  const left = spans(base, submitted);
  const right = spans(base, head);
  if (!left || !right) return undefined;
  const forward = combine(base, left, right, resolve);
  if (forward === undefined) return undefined;
  const reverseLeft = reversedSpans(base, submitted);
  const reverseRight = reversedSpans(base, head);
  if (!reverseLeft || !reverseRight) return undefined;
  return forward === combine(base, reverseLeft, reverseRight, resolve) ? forward : undefined;
}

function lineChanges(base: string[], changed: string[]): Span[] | undefined {
  return spans(base, changed)?.flatMap(span => {
    // Match equal-length replacements line for line so adjacent edits can merge independently.
    if (span.end - span.start !== span.parts.length) return [span];
    return span.parts.map((part, index) => ({
      start: span.start + index, end: span.start + index + 1, parts: [part],
    }));
  });
}

export function merge(base: string, submitted: string, head: string): string {
  if (submitted === head || submitted === base) return head;
  if (head === base) return submitted;

  const original = lines(base);
  const left = lineChanges(original, lines(submitted));
  const right = lineChanges(original, lines(head));
  if (!left || !right) return mergeGraphemes(base, submitted, head) ?? submitted;
  return combine(original, left, right, (text, incoming, shared, start) => {
    if (!text) {
      const separator = lineEnding(original[start - 1] ?? '') ?? '\n';
      return shared + (lineEnding(shared) ? '' : separator) + incoming;
    }
    if (!incoming || !shared) return incoming;
    return mergeGraphemes(text, incoming, shared) ?? incoming;
  }) ?? submitted;
}

// Positions refer to the committed body before the edit, in UTF-16 code units.
export function liveSplices(previous: string, next: string): LiveSplice[] | undefined {
  const base = graphemes(previous);
  const changes = spans(base, graphemes(next));
  if (!changes || changes.length > 16) return;
  const offsets = [0];
  for (const part of base) offsets.push(offsets[offsets.length - 1] + part.length);
  return changes.map(change => ({
    start: offsets[change.start],
    removed: offsets[change.end] - offsets[change.start],
    inserted: change.parts.reduce((length, part) => length + part.length, 0),
  }));
}
