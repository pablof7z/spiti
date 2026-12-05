import { randomUUID } from 'node:crypto';
import type { DatabaseSync } from 'node:sqlite';
import { transaction } from './db.ts';
import { approve } from './installations.ts';
import type { HouseholdMember, Roster } from './sync-contract.ts';

type MemberRow = { id: string; name: string; detail: string | null; active: number };

function checkedLabel(value: string) {
  const clean = value.trim();
  if (!clean || Buffer.byteLength(clean) > 240 || /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/.test(clean)) {
    throw new Error('Provide a nonblank single-line name or detail of at most 240 bytes');
  }
  return clean;
}

export function addMember(db: DatabaseSync, name: string, detail?: string) {
  const memberID = randomUUID();
  db.prepare('INSERT INTO household_member (id, name, detail) VALUES (?, ?, ?)')
    .run(memberID, checkedLabel(name), detail === undefined ? null : checkedLabel(detail));
  return { memberID };
}

export function updateMember(db: DatabaseSync, memberID: string, name: string, detail?: string) {
  const cleanName = checkedLabel(name);
  if (detail === undefined) {
    return { updated: Boolean(db.prepare('UPDATE household_member SET name = ? WHERE id = ?').run(cleanName, memberID).changes) };
  }
  const cleanDetail = detail.trim() ? checkedLabel(detail) : null;
  return { updated: Boolean(db.prepare('UPDATE household_member SET name = ?, detail = ? WHERE id = ?')
    .run(cleanName, cleanDetail, memberID).changes) };
}

export function retireMember(db: DatabaseSync, memberID: string) {
  return transaction(db, 'write', () => {
    const retired = Boolean(db.prepare('UPDATE household_member SET active = 0 WHERE id = ? AND active = 1')
      .run(memberID).changes);
    if (retired) {
      db.prepare(`UPDATE installation SET revoked_at = ?
        WHERE revoked_at IS NULL AND id IN (
          SELECT installation_id FROM installation_member WHERE member_id = ?
        )`).run(new Date().toISOString(), memberID);
    }
    return { retired };
  });
}

export function listMembers(db: DatabaseSync): HouseholdMember[] {
  const rows = db.prepare('SELECT id, name, detail, active FROM household_member ORDER BY name COLLATE NOCASE, id')
    .all() as MemberRow[];
  return rows.map(({ id, name, detail, active }) => ({
    id, name, ...(detail === null ? {} : { detail }), active: Boolean(active),
  }));
}

export function rosterFor(db: DatabaseSync, installationID: string): Roster {
  const current = db.prepare('SELECT member_id AS id FROM installation_member WHERE installation_id = ?')
    .get(installationID)?.id;
  const members = listMembers(db);
  return { currentMemberID: members.find(member => member.id === current && member.active)?.id ?? null, members };
}

export function approveForMember(db: DatabaseSync, memberID: string) {
  return transaction(db, 'write', () => {
    const member = db.prepare('SELECT name FROM household_member WHERE id = ? AND active = 1').get(memberID);
    if (typeof member?.name !== 'string') throw new Error('Active household member not found');
    const approval = approve(db);
    db.prepare('INSERT INTO installation_member (installation_id, member_id) VALUES (?, ?)')
      .run(approval.installationID, memberID);
    return { ...approval, name: member.name };
  });
}
