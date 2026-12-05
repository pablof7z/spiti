import { merge } from './merge.ts';

type Row = { raw: string; key?: string };
type Frontmatter = { opening: string; closing: string; rows: Row[] };
type NoteDocument = { body: string; frontmatter?: Frontmatter };

const quotedKey = /^("(?:[^"\\\u0000-\u001f]|\\.)*")[ \t]*:(?=[ \t]|$)/;
const plainKey = /^([\p{L}\p{M}\p{N}_][\p{L}\p{M}\p{N}_ .-]*):(?=[ \t]|$)/u;

function completeValue(value: string): boolean {
  const text = value.replace(/^[ \t]*/, '');
  const quote = /(?:"(?:[^"\\]|\\.)*"|'(?:[^']|'')*')/y;
  const atEnd = (position: number) => /^(?:[ \t]+(?:#.*)?)?$/.test(text.slice(position));
  if (text.startsWith('"') || text.startsWith("'")) return quote.test(text) && atEnd(quote.lastIndex);
  if (!text.startsWith('[') && !text.startsWith('{')) return true;

  const expected: string[] = [];
  for (let index = 0; index < text.length; index++) {
    const character = text[index];
    if (character === '[' || character === '{') {
      expected.push(character === '[' ? ']' : '}');
    } else if (character === ']' || character === '}') {
      if (expected.pop() !== character) return false;
      if (!expected.length) return atEnd(index + 1);
    } else if (character === '"' || character === "'") {
      quote.lastIndex = index;
      if (!quote.test(text)) return false;
      index = quote.lastIndex - 1;
    } else if (character === '#' && /[ \t,[{]/.test(text[index - 1])) {
      return false;
    }
  }
  return false;
}

function rowKey(line: string): string | undefined {
  const quoted = quotedKey.exec(line);
  const match = quoted ?? plainKey.exec(line);
  if (!match || !completeValue(line.slice(match[0].length))) return;

  let name = match[1];
  if (quoted) {
    try { name = JSON.parse(name) as string; } catch { return; }
  }
  if (!name.isWellFormed() || /[\u0000\u000a-\u000d\u0085\u2028\u2029]/.test(name)) return;
  return name.normalize('NFC').trim().toLowerCase() || undefined;
}

function readDocument(source: string): NoteDocument | undefined {
  if (source === '---') return;
  const opening = /^---\r?\n/.exec(source)?.[0];
  if (!opening) return { body: source };

  const rows: Row[] = [];
  const keys = new Set<string>();
  const lines = /([^\r\n]*)(\r?\n|$)/gy;
  lines.lastIndex = opening.length;
  while (lines.lastIndex < source.length) {
    const line = lines.exec(source);
    if (!line || !line[0] || line[1].includes('\u0000')) return;
    if (line[1] === '---') {
      return { frontmatter: { opening, closing: line[0], rows }, body: source.slice(lines.lastIndex) };
    }
    if (/^[ \t]*(?:#|$)/.test(line[1])) {
      rows.push({ raw: line[0] });
    } else {
      const key = rowKey(line[1]);
      if (!key || keys.has(key)) return;
      keys.add(key);
      rows.push({ raw: line[0], key });
    }
  }
}

function prefix(frontmatter?: Frontmatter): string {
  return frontmatter ? frontmatter.opening + frontmatter.rows.map(row => row.raw).join('') + frontmatter.closing : '';
}

function withBody(frontmatter: Frontmatter | undefined, body: string): string {
  const separator = frontmatter && body && !frontmatter.closing.endsWith('\n') ? frontmatter.opening.slice(3) : '';
  return prefix(frontmatter) + separator + body;
}

function keyed(frontmatter?: Frontmatter): Map<string, Row> {
  const result = new Map<string, Row>();
  for (const row of frontmatter?.rows ?? []) if (row.key) result.set(row.key, row);
  return result;
}

// Merge positions and comments separately. The keyed three-way decision owns row content.
const marker = (key: string) => '\u0000' + JSON.stringify(key) + '\n';
const layout = (frontmatter?: Frontmatter) =>
  frontmatter?.rows.map(row => row.key ? marker(row.key) : row.raw).join('') ?? '';

function mergeFrontmatter(base?: Frontmatter, submitted?: Frontmatter, head?: Frontmatter): Frontmatter | undefined {
  const before = prefix(base);
  if (prefix(submitted) === before) return head;
  if (prefix(head) === before) return submitted;

  const original = keyed(base);
  const incoming = keyed(submitted);
  const shared = keyed(head);
  const selected = new Map<string, Row>();
  for (const key of new Set([...shared.keys(), ...incoming.keys()])) {
    const change = incoming.get(key);
    const chosen = change?.raw === original.get(key)?.raw ? shared.get(key) : change;
    if (chosen) selected.set(marker(key), chosen);
  }

  const rows: Row[] = [];
  const skeleton = merge(layout(base), layout(submitted), layout(head));
  for (const line of skeleton.match(/[^\n]*\n|[^\n]+$/g) ?? []) {
    if (!line.includes('\u0000')) {
      if (/^[ \t]*(?:#|[\r\n]*$)/.test(line)) rows.push({ raw: line });
      continue;
    }
    const row = selected.get(line);
    if (row) rows.push(row);
    selected.delete(line);
  }
  rows.push(...selected.values());

  const template = head ?? submitted;
  return template && rows.length ? { ...template, rows } : undefined;
}

export function mergeNote(base: string, submitted: string, head: string): string {
  if (submitted === head || submitted === base) return head;
  if (head === base) return submitted;

  const original = readDocument(base);
  const incoming = readDocument(submitted);
  const shared = readDocument(head);
  if (!original || !incoming || !shared) return merge(base, submitted, head);

  const body = merge(original.body, incoming.body, shared.body);
  const frontmatter = mergeFrontmatter(original.frontmatter, incoming.frontmatter, shared.frontmatter);
  const template = shared.frontmatter ?? incoming.frontmatter ?? original.frontmatter;
  // Removing the last property must not turn a literal fence in the body into frontmatter.
  const bodyFence = template && /^---(?:\r?\n|$)/.test(body) ? { ...template, rows: [] } : undefined;
  return withBody(frontmatter ?? bodyFence, body);
}
