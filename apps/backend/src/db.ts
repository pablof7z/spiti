import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

export function openStore(stateDirectory: string): DatabaseSync {
  mkdirSync(stateDirectory, { recursive: true, mode: 0o700 });
  const db = new DatabaseSync(join(stateDirectory, 'notes.sqlite'), { timeout: 5000 });
  db.exec(`
    PRAGMA foreign_keys = ON;
    PRAGMA synchronous = FULL;

    CREATE TABLE IF NOT EXISTS installation (
      id TEXT PRIMARY KEY NOT NULL,
      token_digest TEXT NOT NULL UNIQUE,
      revoked_at TEXT
    ) STRICT;
    CREATE TABLE IF NOT EXISTS household_member (
      id TEXT PRIMARY KEY NOT NULL,
      name TEXT NOT NULL CHECK (length(trim(name)) > 0),
      detail TEXT,
      active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0, 1))
    ) STRICT;
    CREATE TABLE IF NOT EXISTS installation_member (
      installation_id TEXT PRIMARY KEY NOT NULL REFERENCES installation(id),
      member_id TEXT NOT NULL REFERENCES household_member(id)
    ) STRICT;
    CREATE TABLE IF NOT EXISTS note (
      id TEXT PRIMARY KEY NOT NULL,
      head_revision INTEGER NOT NULL CHECK (head_revision > 0),
      FOREIGN KEY (id, head_revision) REFERENCES revision(note_id, version)
        DEFERRABLE INITIALLY DEFERRED
    ) STRICT;
    CREATE TABLE IF NOT EXISTS revision (
      note_id TEXT NOT NULL REFERENCES note(id),
      version INTEGER NOT NULL CHECK (version > 0),
      body TEXT NOT NULL,
      PRIMARY KEY (note_id, version)
    ) STRICT;
    CREATE TABLE IF NOT EXISTS receipt (
      installation_id TEXT NOT NULL REFERENCES installation(id),
      mutation_id TEXT NOT NULL,
      request_digest TEXT NOT NULL,
      note_id TEXT NOT NULL,
      version INTEGER NOT NULL,
      submitted_body TEXT,
      review_ids TEXT NOT NULL,
      PRIMARY KEY (installation_id, mutation_id),
      FOREIGN KEY (note_id, version) REFERENCES revision(note_id, version)
    ) STRICT;
    CREATE TABLE IF NOT EXISTS review (
      id TEXT PRIMARY KEY NOT NULL,
      note_id TEXT NOT NULL REFERENCES note(id),
      installation_id TEXT NOT NULL,
      mutation_id TEXT NOT NULL,
      base_text TEXT NOT NULL,
      head_text TEXT NOT NULL,
      submitted_text TEXT NOT NULL,
      resolved_revision INTEGER,
      FOREIGN KEY (installation_id, mutation_id) REFERENCES receipt(installation_id, mutation_id),
      FOREIGN KEY (note_id, resolved_revision) REFERENCES revision(note_id, version)
    ) STRICT;
  `);
  return db;
}

export function transaction<T>(db: DatabaseSync, mode: 'read' | 'write', run: () => T): T {
  db.exec(mode === 'write' ? 'BEGIN IMMEDIATE' : 'BEGIN');
  try {
    const result = run();
    db.exec('COMMIT');
    return result;
  } catch (error) {
    // SQLite can already have rolled back after an I/O failure.
    if (db.isTransaction) db.exec('ROLLBACK');
    throw error;
  }
}
