import { createHash, createPublicKey, verify } from 'node:crypto';
import type { IncomingHttpHeaders } from 'node:http';
import { AgentError, type GroupConfig } from './config.ts';
import type { PeerControlClient } from './peer-client.ts';

// ASN.1 SPKI DER header for a raw 32-byte Ed25519 public key.
const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');
const MAX_CLOCK_SKEW_SECONDS = 60;

export type AuthenticatedMember = {
  groupId: string;
  endpointId: string;
  memberId: string;
  memberName: string;
};

export function sha256Hex(data: Buffer | string): string {
  return createHash('sha256').update(data).digest('hex');
}

export function canonicalSigningPayload(input: {
  method: string;
  pathAndQuery: string;
  groupId: string;
  timestamp: string;
  bodySha256: string;
}): Buffer {
  return Buffer.from(
    [
      'spiti-agent-v1',
      input.method.toUpperCase(),
      input.pathAndQuery,
      input.groupId,
      input.timestamp,
      input.bodySha256.toLowerCase(),
    ].join('\n'),
    'utf8',
  );
}

export function ed25519KeyFromEndpointId(endpointId: string) {
  const trimmed = endpointId.trim();
  if (!/^[0-9a-f]{64}$/i.test(trimmed)) {
    throw new AgentError('invalid_endpoint', 'endpoint_id must be a 64-char hex Ed25519 key', 401);
  }
  const raw = Buffer.from(trimmed, 'hex');
  return createPublicKey({
    key: Buffer.concat([ED25519_SPKI_PREFIX, raw]),
    format: 'der',
    type: 'spki',
  });
}

function headerValue(headers: IncomingHttpHeaders, name: string): string | undefined {
  const value = headers[name.toLowerCase()];
  if (typeof value === 'string') return value.trim();
  if (Array.isArray(value) && value.length > 0) return value[0].trim();
  return undefined;
}

export async function authenticateRequest(input: {
  method: string;
  pathAndQuery: string;
  headers: IncomingHttpHeaders;
  rawBody: Buffer;
  expectedGroupId: string;
  group: GroupConfig;
  peerClient: PeerControlClient;
  nowSeconds?: () => number;
}): Promise<AuthenticatedMember> {
  const groupHeader = headerValue(input.headers, 'x-spiti-group');
  const endpointId = headerValue(input.headers, 'x-spiti-endpoint');
  const timestampRaw = headerValue(input.headers, 'x-spiti-timestamp');
  const signatureRaw = headerValue(input.headers, 'x-spiti-signature');

  if (!groupHeader || !endpointId || !timestampRaw || !signatureRaw) {
    throw new AgentError('missing_auth_headers', 'Missing Spiti authentication headers', 401);
  }
  if (groupHeader.toLowerCase() !== input.expectedGroupId.toLowerCase()) {
    throw new AgentError('group_mismatch', 'Group header does not match route group', 403);
  }

  const timestamp = Number(timestampRaw);
  const now = (input.nowSeconds ?? (() => Math.floor(Date.now() / 1000)))();
  if (!Number.isSafeInteger(timestamp) || Math.abs(now - timestamp) > MAX_CLOCK_SKEW_SECONDS) {
    throw new AgentError('signature_expired', 'Request signature timestamp is outside the 60s window', 401);
  }

  let signature: Buffer;
  try {
    signature = Buffer.from(signatureRaw, 'base64url');
  } catch {
    throw new AgentError('invalid_signature', 'Malformed signature encoding', 401);
  }
  if (signature.length !== 64) {
    throw new AgentError('invalid_signature', 'Ed25519 signature must be 64 bytes', 401);
  }

  const publicKey = ed25519KeyFromEndpointId(endpointId);
  const payload = canonicalSigningPayload({
    method: input.method,
    pathAndQuery: input.pathAndQuery,
    groupId: groupHeader,
    timestamp: timestampRaw,
    bodySha256: sha256Hex(input.rawBody),
  });
  if (!verify(null, payload, publicKey, signature)) {
    throw new AgentError('invalid_signature', 'Ed25519 request signature verification failed', 401);
  }

  // Live check against the group's enrolled `.household.json` peers -> instant revocation on unlink.
  const verified = await input.peerClient.verifyPeer(input.group.peerSocket, endpointId);
  if (!verified.authorized) {
    throw new AgentError('peer_not_authorized', 'Device is not enrolled in this household group', 403);
  }
  if (verified.group_id && verified.group_id.toLowerCase() !== input.group.groupId.toLowerCase()) {
    throw new AgentError('group_mismatch', 'Peer socket group ID mismatch', 403);
  }

  return {
    groupId: input.group.groupId,
    endpointId,
    memberId: verified.member_id ?? endpointId,
    memberName: verified.member_name ?? 'Household member',
  };
}
