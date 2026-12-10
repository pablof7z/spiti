import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import test from 'node:test';
import { authenticateRequest, canonicalSigningPayload, sha256Hex } from '../src/auth.ts';
import type { GroupConfig } from '../src/config.ts';
import type { PeerControlClient } from '../src/peer-client.ts';

const groupId = '550e8400-e293-41d4-a716-446655440000';
const group: GroupConfig = {
  groupId,
  name: 'Home',
  peerSocket: '/tmp/test.sock',
  markdownDir: '/tmp/md',
  sessionsDir: '/tmp/sessions',
};

function makeKeyPair() {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const spki = publicKey.export({ format: 'der', type: 'spki' });
  const endpointId = spki.subarray(spki.length - 32).toString('hex');
  return { endpointId, privateKey };
}

function signedHeaders(input: {
  endpointId: string;
  privateKey: ReturnType<typeof generateKeyPairSync>['privateKey'];
  method: string;
  pathAndQuery: string;
  body: Buffer;
  timestamp: number;
  headerGroup?: string;
}) {
  const ts = String(input.timestamp);
  const g = input.headerGroup ?? groupId;
  const payload = canonicalSigningPayload({
    method: input.method,
    pathAndQuery: input.pathAndQuery,
    groupId: g,
    timestamp: ts,
    bodySha256: sha256Hex(input.body),
  });
  const sig = sign(null, payload, input.privateKey).toString('base64url');
  return {
    'x-spiti-group': g,
    'x-spiti-endpoint': input.endpointId,
    'x-spiti-timestamp': ts,
    'x-spiti-signature': sig,
  };
}

test('authenticates enrolled Ed25519 peer and rejects tampered, expired, or revoked peers', async () => {
  const { endpointId, privateKey } = makeKeyPair();
  let enrolled = true;
  const peerClient: PeerControlClient = {
    async verifyPeer(_sock, ep) {
      if (enrolled && ep === endpointId) {
        return { authorized: true, group_id: groupId, member_id: 'member-pablo', member_name: 'Pablo' };
      }
      return { authorized: false };
    },
    async health() { return { ok: true, group_id: groupId }; },
  };

  const now = 1_765_280_000;
  const body = Buffer.from('{"hello":"world"}');
  const headers = signedHeaders({
    endpointId,
    privateKey,
    method: 'POST',
    pathAndQuery: `/v1/groups/${groupId}/sessions`,
    body,
    timestamp: now,
  });

  const member = await authenticateRequest({
    method: 'POST',
    pathAndQuery: `/v1/groups/${groupId}/sessions`,
    headers,
    rawBody: body,
    expectedGroupId: groupId,
    group,
    peerClient,
    nowSeconds: () => now,
  });
  assert.equal(member.memberId, 'member-pablo');
  assert.equal(member.memberName, 'Pablo');

  // Tampered body fails with 401
  await assert.rejects(
    authenticateRequest({
      method: 'POST',
      pathAndQuery: `/v1/groups/${groupId}/sessions`,
      headers,
      rawBody: Buffer.from('{"hello":"tampered"}'),
      expectedGroupId: groupId,
      group,
      peerClient,
      nowSeconds: () => now,
    }),
    (err: { code?: string; status?: number }) => err.code === 'invalid_signature' && err.status === 401,
  );

  // Expired timestamp fails with 401
  await assert.rejects(
    authenticateRequest({
      method: 'POST',
      pathAndQuery: `/v1/groups/${groupId}/sessions`,
      headers,
      rawBody: body,
      expectedGroupId: groupId,
      group,
      peerClient,
      nowSeconds: () => now + 120,
    }),
    (err: { code?: string; status?: number }) => err.code === 'signature_expired' && err.status === 401,
  );

  // Immediate revocation after peer is removed from `.household.json` -> 403
  enrolled = false;
  await assert.rejects(
    authenticateRequest({
      method: 'POST',
      pathAndQuery: `/v1/groups/${groupId}/sessions`,
      headers,
      rawBody: body,
      expectedGroupId: groupId,
      group,
      peerClient,
      nowSeconds: () => now,
    }),
    (err: { code?: string; status?: number }) => err.code === 'peer_not_authorized' && err.status === 403,
  );
});
