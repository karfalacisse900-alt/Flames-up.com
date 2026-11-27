export const DIRECT_VIDEO_MAX_BYTES = 200_000_000;
const DEFAULT_VIDEO_MAX_SECONDS = 60;
export const HOME_VIDEO_MAX_SECONDS = 180;

export function uploadVideoLimit(context: unknown): number {
  return context === 'home_post' ? HOME_VIDEO_MAX_SECONDS : DEFAULT_VIDEO_MAX_SECONDS;
}

// The completed, approved Stream asset contains the duration of the uploaded edit.
// Do not trust the media type or duration supplied with the publication request.
export function postSoundtrackLimit(postType: string, approvedAssets: readonly {media_type?: string; duration_seconds?: unknown}[]): number {
  if (!['general', 'social', 'moment'].includes(postType)) return 30;
  let longest = 0;
  for (const asset of approvedAssets) {
    const duration = Number(asset.duration_seconds);
    if (asset.media_type === 'video' && Number.isFinite(duration) && duration > longest) longest = duration;
  }
  return longest > 0 ? Math.min(HOME_VIDEO_MAX_SECONDS, Math.floor(longest)) : 30;
}

export function streamProcessingState(video: { readyToStream?: boolean; status?: { state?: string; errorReasonCode?: string } } | null | undefined): 'ready' | 'processing' | 'failed' {
  const state = String(video?.status?.state || '').toLowerCase();
  if (state === 'error' || state === 'failed' || video?.status?.errorReasonCode) return 'failed';
  return video?.readyToStream === true && state === 'ready' ? 'ready' : 'processing';
}

export function streamUID(reference: string): string {
  const clean = String(reference || '').trim();
  if (clean.startsWith('cfstream:')) {
    const uid = clean.slice('cfstream:'.length);
    return /^[a-zA-Z0-9_-]{6,128}$/.test(uid) ? uid : '';
  }
  try {
    const url = new URL(clean);
    const host = url.hostname.toLowerCase();
    if (!['videodelivery.net', 'cloudflarestream.com'].some((domain) => host === domain || host.endsWith(`.${domain}`))) return '';
    const uid = url.pathname.split('/').filter(Boolean)[0] || '';
    return /^[a-zA-Z0-9_-]{6,128}$/.test(uid) ? uid : '';
  } catch {
    return '';
  }
}

export function orderPostMediaAssets<T extends { id: string }>(assets: T[], requestedIds: string[]): T[] {
  const byId = new Map(assets.map((asset) => [asset.id, asset]));
  return requestedIds.flatMap((id) => {
    const asset = byId.get(id);
    return asset ? [asset] : [];
  });
}
