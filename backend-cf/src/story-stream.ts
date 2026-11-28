type StreamCredentials = { account: string; token: string };

async function streamRequest(credentials: StreamCredentials, uid: string, suffix = '', body?: object) {
  if (!/^[a-f0-9]{32}$/i.test(uid) || !credentials.account || !credentials.token) {
    throw new Error('Story Stream configuration unavailable');
  }
  const response = await fetch(`https://api.cloudflare.com/client/v4/accounts/${credentials.account}/stream/${uid}${suffix}`, {
    method: body ? 'POST' : 'GET',
    headers: { Authorization: `Bearer ${credentials.token}`, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined, signal: AbortSignal.timeout(8_000), redirect: 'error',
  });
  if (!response.ok) throw new Error(`Story Stream request failed (HTTP ${response.status})`);
  const data = await response.json() as { success?: boolean; result?: { uid?: string; requireSignedURLs?: boolean; token?: string } };
  if (!data.success || !data.result) throw new Error('Story Stream response unavailable');
  return data.result;
}

export async function requiresSignedStoryPlayback(credentials: StreamCredentials, uid: string) {
  const video = await streamRequest(credentials, uid);
  if (video.uid !== uid || typeof video.requireSignedURLs !== 'boolean') throw new Error('Unconfirmed Stream privacy');
  return video.requireSignedURLs;
}

export async function signStoryPlayback(credentials: StreamCredentials, uid: string, expiresAt: number) {
  const exp = Math.min(Math.floor(expiresAt / 1000), Math.floor(Date.now() / 1000) + 600);
  if (!Number.isFinite(exp) || exp <= Date.now() / 1000) throw new Error('Story expired');
  const { token } = await streamRequest(credentials, uid, '/token', { exp, downloadable: false });
  if (!token || !/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(token)) throw new Error('Story token unavailable');
  return `https://videodelivery.net/${token}`;
}
