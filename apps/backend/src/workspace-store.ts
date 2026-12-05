import { createHash, randomBytes } from 'node:crypto';
import {
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  watch,
  writeFileSync,
  type FSWatcher,
} from 'node:fs';
import { dirname, join } from 'node:path';
import type { DatabaseSync } from 'node:sqlite';
import { LoroDoc, VersionVector } from 'loro-crdt';
import { normalizeWorkspacePath, resolveInsideNotesDir, slugifyName } from './workspace-path.ts';

export type ClientFileSync = {
  path: string;
  version?: string;
  update?: string;
};

export type ServerFileSync = {
  path: string;
  version: string;
  update?: string;
};

export type WorkspaceSyncResponse = {
  files: ServerFileSync[];
  deletedPaths: string[];
  roster: unknown;
};

type TrackedDoc = {
  path: string;
  doc: LoroDoc;
  lastDiskSha256: string;
  snapshotFile: string;
};

export type WorkspaceStoreEvents = {
  onFileUpdated?: (path: string, delta: Uint8Array, author?: string) => void;
  onWorkspaceChanged?: () => void;
};

function sha256(text: string): string {
  return createHash('sha256').update(text, 'utf8').digest('hex');
}

function snapshotFilename(relativePath: string): string {
  return createHash('sha256').update(relativePath, 'utf8').digest('hex') + '.loro';
}

function atomicWrite(fullPath: string, content: string | Uint8Array): void {
  mkdirSync(dirname(fullPath), { recursive: true });
  const tmp = join(dirname(fullPath), `.tmp-${randomBytes(6).toString('hex')}`);
  writeFileSync(tmp, content);
  renameSync(tmp, fullPath);
}

function deriveTitle(body: string): string {
  const withoutFrontmatter = body.replace(/^---\r?\n[\s\S]*?\r?\n---\r?\n?/, '');
  for (const rawLine of withoutFrontmatter.split(/\r?\n/)) {
    const cleaned = rawLine
      .replace(/^\s*(?:#{1,6}\s+|[-+*]\s+\[[ xX]\]\s*|[-+*]\s+|\d+[.)]\s+|>\s*)/, '')
      .trim();
    if (cleaned.length > 0) return cleaned;
  }
  return 'note';
}

export class WorkspaceStore {
  readonly notesDir: string;
  readonly sidecarDir: string;
  private readonly docs = new Map<string, TrackedDoc>();
  private watcher?: FSWatcher;
  private debounceTimer?: ReturnType<typeof setTimeout>;
  private events: WorkspaceStoreEvents;

  constructor(notesDir: string, sidecarDir: string, events: WorkspaceStoreEvents = {}) {
    this.notesDir = notesDir;
    this.sidecarDir = sidecarDir;
    this.events = events;
    mkdirSync(this.notesDir, { recursive: true });
    mkdirSync(this.sidecarDir, { recursive: true, mode: 0o700 });
    this.reconcileFromDisk(false);
  }

  setEvents(events: WorkspaceStoreEvents): void {
    this.events = events;
  }

  startWatching(): void {
    if (this.watcher) return;
    try {
      this.watcher = watch(this.notesDir, { recursive: true }, (_eventType, filename) => {
        if (typeof filename === 'string') {
          const base = filename.split(/[\\/]/).pop() ?? '';
          if (base.startsWith('.tmp-') || base.startsWith('.')) return;
        }
        if (this.debounceTimer) clearTimeout(this.debounceTimer);
        this.debounceTimer = setTimeout(() => {
          this.debounceTimer = undefined;
          this.reconcileFromDisk(true);
        }, 80);
        this.debounceTimer.unref?.();
      });
    } catch {
      // Recursive fs.watch may be unavailable on some filesystems; sync sweeps still reconcile.
    }
  }

  close(): void {
    if (this.debounceTimer) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = undefined;
    }
    this.watcher?.close();
    this.watcher = undefined;
  }

  /**
   * One-time export of legacy SQLite notes into real `.md` files when the notes directory is empty.
   */
  migrateLegacySQLiteNotes(db: DatabaseSync): number {
    if (this.docs.size > 0) return 0;
    const rows = db
      .prepare(
        `SELECT n.id, r.body
         FROM note n
         JOIN revision r ON r.note_id = n.id AND r.version = n.head_revision
         ORDER BY n.id ASC`,
      )
      .all() as Array<{ id: string; body: string }>;
    if (rows.length === 0) return 0;

    const used = new Set<string>();
    let count = 0;
    for (const row of rows) {
      const baseSlug = slugifyName(deriveTitle(row.body));
      let candidate = `${baseSlug}.md`;
      let suffix = 2;
      while (used.has(candidate.toLowerCase()) || this.docs.has(candidate)) {
        candidate = `${baseSlug}-${suffix}.md`;
        suffix += 1;
      }
      used.add(candidate.toLowerCase());
      const fullPath = resolveInsideNotesDir(this.notesDir, candidate);
      if (!fullPath) continue;
      atomicWrite(fullPath, row.body);
      count += 1;
    }
    if (count > 0) {
      this.reconcileFromDisk(false);
    }
    return count;
  }

  listPaths(): string[] {
    return [...this.docs.keys()].sort();
  }

  getText(relativePath: string): string | undefined {
    const normalized = normalizeWorkspacePath(relativePath);
    if (!normalized) return undefined;
    return this.docs.get(normalized)?.doc.getText('content').toString();
  }

  exportSnapshot(relativePath: string): Uint8Array | undefined {
    const normalized = normalizeWorkspacePath(relativePath);
    if (!normalized) return undefined;
    const tracked = this.docs.get(normalized);
    if (!tracked) return undefined;
    return tracked.doc.export({ mode: 'snapshot' });
  }

  /**
   * Scans `notesDir` and reconciles external additions, edits, and deletions with Loro docs.
   */
  reconcileFromDisk(emitEvents = true): boolean {
    const discovered = new Map<string, string>();
    this.walkDir(this.notesDir, '', discovered);

    let structureChanged = false;

    for (const [relativePath, fullPath] of discovered) {
      let diskText: string;
      try {
        diskText = readFileSync(fullPath, 'utf8');
      } catch {
        continue;
      }
      const hash = sha256(diskText);
      const existing = this.docs.get(relativePath);

      if (!existing) {
        const snapshotFile = join(this.sidecarDir, snapshotFilename(relativePath));
        const doc = new LoroDoc();
        if (existsSync(snapshotFile)) {
          try {
            doc.import(readFileSync(snapshotFile));
          } catch {
            // Corrupted sidecar falls back cleanly to canonical disk content.
          }
        }
        const currentText = doc.getText('content').toString();
        if (currentText !== diskText) {
          doc.getText('content').update(diskText);
          doc.commit();
        }
        atomicWrite(snapshotFile, doc.export({ mode: 'snapshot' }));
        this.docs.set(relativePath, { path: relativePath, doc, lastDiskSha256: hash, snapshotFile });
        structureChanged = true;
      } else if (existing.lastDiskSha256 !== hash) {
        const before = existing.doc.version();
        const currentText = existing.doc.getText('content').toString();
        if (currentText !== diskText) {
          existing.doc.getText('content').update(diskText);
          existing.doc.commit();
        }
        existing.lastDiskSha256 = hash;
        atomicWrite(existing.snapshotFile, existing.doc.export({ mode: 'snapshot' }));
        if (emitEvents) {
          const delta = existing.doc.export({ mode: 'update', from: before });
          if (delta.length > 0) {
            this.events.onFileUpdated?.(relativePath, delta, undefined);
          }
        }
      }
    }

    for (const trackedPath of [...this.docs.keys()]) {
      if (!discovered.has(trackedPath)) {
        const removed = this.docs.get(trackedPath)!;
        this.docs.delete(trackedPath);
        try {
          rmSync(removed.snapshotFile, { force: true });
        } catch {
          // Ignore cleanup errors on missing sidecar.
        }
        structureChanged = true;
      }
    }

    if (structureChanged && emitEvents) {
      this.events.onWorkspaceChanged?.();
    }
    return structureChanged;
  }

  /**
   * Imports a client Loro update/snapshot into `relativePath`, persists atomically to disk
   * and sidecar, and returns the delta + current version vector.
   */
  applyClientUpdate(
    relativePath: string,
    updateBytes: Uint8Array,
    author?: string,
    emitEvents = true,
  ): { path: string; version: Uint8Array; delta: Uint8Array; text: string; created: boolean } | undefined {
    const normalized = normalizeWorkspacePath(relativePath);
    if (!normalized) return undefined;
    const fullPath = resolveInsideNotesDir(this.notesDir, normalized);
    if (!fullPath) return undefined;

    let tracked = this.docs.get(normalized);
    let created = false;
    if (!tracked) {
      const snapshotFile = join(this.sidecarDir, snapshotFilename(normalized));
      const doc = new LoroDoc();
      tracked = { path: normalized, doc, lastDiskSha256: '', snapshotFile };
      this.docs.set(normalized, tracked);
      created = true;
    }

    const before = tracked.doc.version();
    tracked.doc.import(updateBytes);
    tracked.doc.commit();

    const text = tracked.doc.getText('content').toString();
    const hash = sha256(text);
    const delta = created
      ? tracked.doc.export({ mode: 'snapshot' })
      : tracked.doc.export({ mode: 'update', from: before });

    if (created || hash !== tracked.lastDiskSha256 || !existsSync(fullPath)) {
      tracked.lastDiskSha256 = hash;
      atomicWrite(fullPath, text);
    }
    atomicWrite(tracked.snapshotFile, tracked.doc.export({ mode: 'snapshot' }));

    if (emitEvents) {
      if (created) {
        this.events.onWorkspaceChanged?.();
      }
      if (delta.length > 0) {
        this.events.onFileUpdated?.(normalized, delta, author);
      }
    }

    return {
      path: normalized,
      version: tracked.doc.version().encode(),
      delta,
      text,
      created,
    };
  }

  /**
   * Exchanges version vectors and incremental Loro updates for all workspace `.md` files.
   */
  sync(clientFiles: ClientFileSync[], roster: unknown, author?: string): WorkspaceSyncResponse {
    this.reconcileFromDisk(true);

    const clientMap = new Map<string, ClientFileSync>();
    for (const file of clientFiles) {
      const normalized = normalizeWorkspacePath(file.path);
      if (!normalized) continue;
      clientMap.set(normalized, { ...file, path: normalized });
      if (file.update && file.update.length > 0) {
        const bytes = Buffer.from(file.update, 'base64');
        if (bytes.length > 0) {
          this.applyClientUpdate(normalized, bytes, author, true);
        }
      }
    }

    const deletedPaths: string[] = [];
    for (const clientPath of clientMap.keys()) {
      if (!this.docs.has(clientPath)) {
        deletedPaths.push(clientPath);
      }
    }
    deletedPaths.sort();

    const files: ServerFileSync[] = [];
    for (const path of this.listPaths()) {
      const tracked = this.docs.get(path)!;
      const serverVersionBytes = tracked.doc.version().encode();
      const serverVersionB64 = Buffer.from(serverVersionBytes).toString('base64');
      const clientEntry = clientMap.get(path);

      let missingUpdate: Uint8Array | undefined;
      if (!clientEntry || !clientEntry.version) {
        missingUpdate = tracked.doc.export({ mode: 'snapshot' });
      } else {
        try {
          const clientVV = VersionVector.decode(Buffer.from(clientEntry.version, 'base64'));
          const diff = tracked.doc.export({ mode: 'update', from: clientVV });
          if (diff.length > 0 && Buffer.compare(serverVersionBytes, clientVV.encode()) !== 0) {
            missingUpdate = diff;
          }
        } catch {
          missingUpdate = tracked.doc.export({ mode: 'snapshot' });
        }
      }

      files.push({
        path,
        version: serverVersionB64,
        ...(missingUpdate && missingUpdate.length > 0
          ? { update: Buffer.from(missingUpdate).toString('base64') }
          : {}),
      });
    }

    return { files, deletedPaths, roster };
  }

  private walkDir(currentDir: string, prefix: string, out: Map<string, string>): void {
    let entries;
    try {
      entries = readdirSync(currentDir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      if (entry.name.startsWith('.')) continue;
      const full = join(currentDir, entry.name);
      let stat;
      try {
        stat = lstatSync(full);
      } catch {
        continue;
      }
      if (stat.isSymbolicLink()) continue;
      const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
      if (stat.isDirectory()) {
        this.walkDir(full, rel, out);
      } else if (stat.isFile()) {
        const normalized = normalizeWorkspacePath(rel);
        if (normalized) {
          out.set(normalized, full);
        }
      }
    }
  }
}
