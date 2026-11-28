type StreamCredentials = { account: string; token: string };

export class StoryStreamError extends Error {
  readonly code: string;
  constructor(code: string) { super(code); this.code = code; }
}

async function streamRequest(credentials: StreamCredentials, uid: string, suffix = '', body?: object) {
  if (!/^[a-f0-9]{32}$/i.test(uid) || !credentials.account || !credentials.token) {
    throw new StoryStreamError('stream_configuration');
  }
  const request = fetch(`https://api.cloudflare.com/client/v4/accounts/${credentials.account}/stream/${uid}${suffix}`, {
    method: body ? 'POST' : 'GET',
    headers: { Authorization: `Bearer ${credentials.token}`, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined, signal: AbortSignal.timeout(8_000), redirect: 'manual',
  });
  const response = await request.catch(() => { throw new StoryStreamError('stream_network'); });
  if (!response.ok) throw new StoryStreamError((suffix ? 'token_http_' : 'privacy_http_') + response.status);
  const data = await response.json() as { success?: boolean; result?: { uid?: string; requireSignedURLs?: boolean; token?: string } };
  if (!data.success || !data.result) throw new StoryStreamError('stream_response');
  return data.result;
}

export async function requiresSignedStoryPlayback(credentials: StreamCredentials, uid: string) {
  const video = await streamRequest(credentials, uid);
  if (video.uid !== uid || typeof video.requireSignedURLs !== 'boolean') throw new StoryStreamError('stream_privacy');
  return video.requireSignedURLs;
}

export async function signStoryPlayback(credentials: StreamCredentials, uid: string, expiresAt: number) {
  const exp = Math.min(Math.floor(expiresAt / 1000), Math.floor(Date.now() / 1000) + 600);
  if (!Number.isFinite(exp) || exp <= Date.now() / 1000) throw new StoryStreamError('story_expiry');
  const { token } = await streamRequest(credentials, uid, '/token', { exp, downloadable: false });
  if (!token || !/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(token)) throw new StoryStreamError('stream_token');
  return `https://videodelivery.net/${token}`;
}
