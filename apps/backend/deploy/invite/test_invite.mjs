import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const { resolveSpitiInviteTarget } = require("./invite.js");

const fixturePath = path.resolve(__dirname, "../../../../tests/fixtures/views/invites-links-cases.json");
const fixture = JSON.parse(fs.readFileSync(fixturePath, "utf8"));

let checked = 0;
for (const entry of fixture.inviteAndPairCases) {
  const parsed = new URL(entry.raw);
  if (parsed.protocol !== "https:" || parsed.host !== "notes.f7z.io") {
    continue;
  }
  checked += 1;
  const result = resolveSpitiInviteTarget({
    pathname: parsed.pathname,
    search: parsed.search,
    hash: parsed.hash,
  });
  if (entry.expectedKind === null) {
    assert.equal(result, null, `expected null for ${entry.raw}`);
  } else {
    assert.ok(result, `expected target for ${entry.raw}`);
    assert.equal(result.targetUrl, entry.expectedDeepLink, `deepLink mismatch for ${entry.raw}`);
  }
}

assert.ok(checked >= 6, `expected at least 6 https://notes.f7z.io cases, checked ${checked}`);
console.log(`invite.js conformance OK (${checked} cases)`);
