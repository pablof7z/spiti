import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { LoroDoc } from 'loro-crdt';
import { openStore, transaction } from '../src/db.ts';
import { normalizeWorkspacePath, resolveInsideNotesDir } from '../src/workspace-path.ts';
import { WorkspaceStore } from '../src/workspace-store.ts';

test('normalizeWorkspacePath rejects traversal, hidden dotfiles, and non-markdown files', () => {
  assert.equal(normalizeWorkspacePath('README.md'), 'README.md');
  assert.equal(normalizeWorkspacePath('/project1/budget.md'), 'project1/budget.md');
  assert.equal(normalizeWorkspacePath('../escape.md'), undefined);
  assert.equal(normalizeWorkspacePath('a/../b.md'), undefined);
  assert.equal(normalizeWorkspacePath('.hidden.md'), undefined);
  assert.equal(normalizeWorkspacePath('folder/.secret.md'), undefined);
  assert.equal(normalizeWorkspacePath('notes.txt'), undefined);
  assert.equal(normalizeWorkspacePath('bad\\path.md'), undefined);
  assert.equal(resolveInsideNotesDir('/tmp/notes', '../etc/passwd.md'), undefined);
});

test('WorkspaceStore reconciles external disk edits and merges concurrent Loro offline edits cleanly', () => {
  const root = mkdtempSync(join(tmpdir(), 'hn-ws-'));
  const notesDir = join(root, 'notes');
  const sidecarDir = join(root, 'loro');
  try {
    const store = new WorkspaceStore(notesDir, sidecarDir);

    // Client A creates README.md
    const clientA = new LoroDoc();
    clientA.getText('content').insert(0, 'Need to buy:\n- [ ] Shampoo\n- [ ] Flight ticket\n');
    clientA.commit();
    const snapA = clientA.export({ mode: 'snapshot' });

    const applied = store.applyClientUpdate('README.md', snapA);
    assert.ok(applied);
    assert.equal(readFileSync(join(notesDir, 'README.md'), 'utf8'), 'Need to buy:\n- [ ] Shampoo\n- [ ] Flight ticket\n');

    // Client B syncs initial state and goes offline
    const clientB = new LoroDoc();
    clientB.import(store.exportSnapshot('README.md')!);

    // External editor (e.g. vim/Obsidian) checks off Shampoo directly on disk
    writeFileSync(join(notesDir, 'README.md'), 'Need to buy:\n- [x] Shampoo\n- [ ] Flight ticket\n', 'utf8');
    let diskDeltaBytes = 0;
    store.setEvents({
      onFileUpdated(path, delta) {
        if (path === 'README.md') diskDeltaBytes = delta.length;
      },
    });
    store.reconcileFromDisk(true);
    assert.ok(diskDeltaBytes > 0);
    assert.equal(store.getText('README.md'), 'Need to buy:\n- [x] Shampoo\n- [ ] Flight ticket\n');

    // Meanwhile offline Client B appends a new bullet
    const vBeforeB = clientB.version();
    clientB.getText('content').insert(clientB.getText('content').length, '* project1\n');
    clientB.commit();
    const updateB = clientB.export({ mode: 'update', from: vBeforeB });

    // Client B reconnects via sync — both external disk edit and offline mobile edit merge cleanly!
    const syncResult = store.sync(
      [{ path: 'README.md', version: Buffer.from(clientB.version().encode()).toString('base64'), update: Buffer.from(updateB).toString('base64') }],
      { currentMemberID: null, members: [] },
    );

    const diskFinal = readFileSync(join(notesDir, 'README.md'), 'utf8');
    assert.ok(diskFinal.includes('- [x] Shampoo'));
    assert.ok(diskFinal.includes('* project1'));

    // Client B imports server's missing update and converges to identical text
    const serverFile = syncResult.files.find(f => f.path === 'README.md');
    assert.ok(serverFile?.update);
    clientB.import(Buffer.from(serverFile!.update!, 'base64'));
    assert.equal(clientB.getText('content').toString(), diskFinal);

    store.close();
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('WorkspaceStore migrates legacy SQLite notes to real .md files once when notesDir is empty', () => {
  const root = mkdtempSync(join(tmpdir(), 'hn-mig-'));
  try {
    const db = openStore(root);
    transaction(db, 'write', () => {
      db.prepare('INSERT INTO note (id, head_revision) VALUES (?, ?)').run('n1', 1);
      db.prepare('INSERT INTO revision (note_id, version, body) VALUES (?, ?, ?)').run('n1', 1, 'Groceries\n- [ ] Oats');
    });

    const store = new WorkspaceStore(join(root, 'notes'), join(root, 'loro'));
    const migrated = store.migrateLegacySQLiteNotes(db);
    assert.equal(migrated, 1);
    assert.deepEqual(store.listPaths(), ['groceries.md']);
    assert.equal(readFileSync(join(root, 'notes', 'groceries.md'), 'utf8'), 'Groceries\n- [ ] Oats');

    // Running again does not duplicate
    assert.equal(store.migrateLegacySQLiteNotes(db), 0);
    store.close();
    db.close();
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
