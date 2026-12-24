export const title = "Spiti+ Loro Drafts, Publish, Sync, and Folder Projection";

function peerRole(v, p) {
  const ids = ["u1", "u2"];
  let drafts = 0;
  let published = 0;
  let tombstones = 0;
  for (const id of ids) {
    if (!v.exists[p][id]) continue;
    if (v.tombstone[p][id]) tombstones++;
    else if (v.isDraft[p][id]) drafts++;
    else published++;
  }
  const onDisk = Object.values(v.disk[p]).filter((x) => x !== "NONE").length;
  if (drafts === 0 && published === 0) {
    return tombstones > 0 ? "Discarded" : "Empty";
  }
  if (published === 0) return `Draft (${drafts})`;
  if (drafts > 0) return `Published + Draft`;
  return onDisk === published ? `Published (on disk)` : `Published (pending disk)`;
}

export const state = (v) => ({
  Peer1: peerRole(v, "p1"),
  Peer2: peerRole(v, "p2"),
});

export const step = (action, from, to) => {
  switch (action) {
    case "CreateDraft":
      return "start draft";
    case "SavePublished":
      return "save published note";
    case "PublishDraft":
      return "publish draft";
    case "DiscardDraft":
      return "discard empty draft";
    case "SyncMerge":
      return "sync peers";
    case "ReconcileFolder":
      return "project to local folder";
    case "Stutter":
      return null;
    default:
      return action;
  }
};
