import { posix, resolve, sep } from 'node:path';

export const maxWorkspacePathLength = 240;

/**
 * Validates and normalizes a workspace-relative POSIX path to a `.md` file.
 * Rejects leading slashes, backslashes, `..` / `.` segments, hidden dot-entries,
 * control characters, and non-Markdown extensions.
 */
export function normalizeWorkspacePath(input: string): string | undefined {
  if (typeof input !== 'string' || input.length === 0 || input.length > maxWorkspacePathLength) {
    return undefined;
  }
  if (input.includes('\\') || input.includes('\0') || /[\x00-\x1f\x7f]/.test(input)) {
    return undefined;
  }
  const stripped = input.replace(/^\/+/, '');
  if (stripped.length === 0 || stripped.endsWith('/')) return undefined;
  const segments = stripped.split('/');
  for (const segment of segments) {
    if (
      segment.length === 0 ||
      segment === '.' ||
      segment === '..' ||
      segment.startsWith('.') ||
      segment.includes(':')
    ) {
      return undefined;
    }
  }
  const normalized = posix.normalize(segments.join('/'));
  if (!normalized.toLowerCase().endsWith('.md')) return undefined;
  if (normalized.startsWith('/') || normalized.startsWith('..')) return undefined;
  return normalized;
}

/**
 * Resolves a validated workspace path safely inside `notesDir`.
 * Returns `undefined` if the path escapes `notesDir`.
 */
export function resolveInsideNotesDir(notesDir: string, relativePath: string): string | undefined {
  const normalized = normalizeWorkspacePath(relativePath);
  if (!normalized) return undefined;
  const root = resolve(notesDir);
  const full = resolve(root, ...normalized.split('/'));
  if (full !== root && !full.startsWith(root + sep)) return undefined;
  return full;
}

/**
 * Derives a clean filesystem slug from a note title or list item label.
 */
export function slugifyName(input: string): string {
  const cleaned = input
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
  return cleaned.slice(0, 64) || 'note';
}
