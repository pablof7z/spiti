import { createConnection } from 'node:net';

export type VerifiedPeer = {
  authorized: boolean;
  group_id?: string;
  member_id?: string | null;
  member_name?: string | null;
};

export type PeerHealth = {
  ok: boolean;
  group_id?: string | null;
  endpoint_id?: string;
};

export interface PeerControlClient {
  verifyPeer(socketPath: string, endpointId: string): Promise<VerifiedPeer>;
  health(socketPath: string): Promise<PeerHealth>;
}

async function sendSocketRpc(socketPath: string, payload: Record<string, unknown>, timeoutMs = 5_000): Promise<Record<string, unknown>> {
  return new Promise((resolve, reject) => {
    const socket = createConnection(socketPath);
    let settled = false;
    let buffer = '';

    const finish = (err: Error | null, result?: Record<string, unknown>) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      socket.destroy();
      if (err) reject(err);
      else resolve(result ?? {});
    };

    const timer = setTimeout(() => finish(new Error('peer_socket_timeout')), timeoutMs);

    socket.on('error', (err) => finish(err));
    socket.on('connect', () => {
      socket.write(`${JSON.stringify(payload)}\n`);
    });
    socket.on('data', (chunk) => {
      buffer += chunk.toString('utf8');
      const nl = buffer.indexOf('\n');
      if (nl !== -1) {
        try {
          const parsed = JSON.parse(buffer.slice(0, nl)) as Record<string, unknown>;
          finish(null, parsed);
        } catch (err) {
          finish(err instanceof Error ? err : new Error('invalid_peer_response'));
        }
      }
    });
    socket.on('end', () => {
      if (!settled) finish(new Error('peer_socket_closed'));
    });
  });
}

export class UnixPeerClient implements PeerControlClient {
  async verifyPeer(socketPath: string, endpointId: string): Promise<VerifiedPeer> {
    const res = await sendSocketRpc(socketPath, { op: 'verify_peer', endpoint_id: endpointId });
    if (res.ok === false) {
      throw new Error(String(res.error ?? 'verify_failed'));
    }
    return {
      authorized: res.authorized === true,
      group_id: typeof res.group_id === 'string' ? res.group_id : undefined,
      member_id: typeof res.member_id === 'string' ? res.member_id : null,
      member_name: typeof res.member_name === 'string' ? res.member_name : null,
    };
  }

  async health(socketPath: string): Promise<PeerHealth> {
    const res = await sendSocketRpc(socketPath, { op: 'health' });
    return {
      ok: res.ok === true,
      group_id: typeof res.group_id === 'string' ? res.group_id : null,
      endpoint_id: typeof res.endpoint_id === 'string' ? res.endpoint_id : undefined,
    };
  }
}
