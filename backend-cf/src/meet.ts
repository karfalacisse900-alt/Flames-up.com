import { hasStreetAddress, privateMeetingPlace } from './listing-lifecycle.ts';

type Services = {
  auth: any;
  viewer(c: any): Promise<string>;
  blocked(c: any, actor: string): Promise<Set<string>>;
  limit(c: any, write: boolean, invite: boolean): Promise<Response | null>;
  restriction(c: any, type: 'messaging' | 'discover' | 'handshake'): Promise<Response | null>;
  screen(c: any, text: string, surface: 'meet_invitation' | 'meet_bio'): Promise<Response | null>;
  rpc(c: any, name: string, args: Record<string, unknown>): Promise<any>;
  image(c: any, value: unknown): string;
  streamOrigin(c: any, key: string): Promise<string>;
};

const boroughs = new Set(['Bronx', 'Brooklyn', 'Manhattan', 'Queens', 'Staten Island']);
const userID = /^[a-z0-9_.:-]{1,120}$/i;
const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i;
const fieldNames = new Map([['recipient_id', 'recipientId'], ['starts_at', 'startsAt'], ['photo_ids', 'photoIds'],
  ['video_id', 'videoId'], ['preview_id', 'previewId']]);
class InputError extends Error {}

function fields(raw: any, allowed: string[]) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) throw new InputError('Check the request.');
  const data: Record<string, any> = {};
  for (const [key, value] of Object.entries(raw)) {
    const name = fieldNames.get(key) ?? key;
    if (!allowed.includes(name) || name in data) throw new InputError('Unexpected field.');
    data[name] = value;
  }
  return data;
}

function text(value: unknown, max: number, name: string, min = 1) {
  if (typeof value !== 'string' || value.trim().length < min || [...value.trim()].length > max ||
      /[\u0000-\u0008\u000b\u000c\u000e-\u001f]/.test(value)) throw new InputError('Check the ' + name + '.');
  return value.trim();
}

function futureDate(value: unknown) {
  if (typeof value !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)$/.test(value) ||
      !(Date.parse(value) > Date.now())) throw new InputError('Choose a date and time in the future.');
  return new Date(value).toISOString();
}

function parse(route: string, raw: unknown, id: string): { action: string, data: Record<string, any> } {
  if (route === 'read') return { action: route, data: {} };
  if (route === 'profile') {
    const modern = !!raw && typeof raw === 'object' && 'enrolled' in raw;
    const { enrolled, borough, photoIds = [], videoId = null, previewId = null, bio = '' } = fields(raw,
      modern ? ['enrolled', 'photoIds', 'videoId', 'previewId', 'bio'] : ['borough', 'photoIds']);
    if (!Array.isArray(photoIds) || photoIds.length > 6 || new Set(photoIds).size !== photoIds.length ||
        photoIds.some(value => typeof value !== 'string' || !userID.test(value))) {
      throw new InputError('Choose up to six public photos.');
    }
    if (!modern) {
      if (borough !== null && borough !== '' && !boroughs.has(borough)) throw new InputError('Choose your borough.');
      return { action: route, data: { borough, photoIds } };
    }
    // Previous versions used an empty borough as opt-out. Use a distinct RPC
    // action so that an older database can never treat an edit as leaving.
    if (typeof enrolled !== 'boolean') throw new InputError('Choose whether to join Meet.');
    if (!enrolled) return { action: 'profile_v2', data: { enrolled } };
    if (videoId !== null && (typeof videoId !== 'string' || !uuid.test(videoId))) {
      throw new InputError('Choose an uploaded video.');
    }
    if (previewId !== null && previewId !== videoId && !photoIds.includes(previewId)) {
      throw new InputError('Choose a preview from your Meet photos or video.');
    }
    if (typeof bio !== 'string' || [...bio.trim()].length > 280 ||
        /[\u0000-\u0008\u000b-\u001f\u007f]/.test(bio.replace(/\r\n/g, '\n'))) {
      throw new InputError('Keep your bio to 280 characters or fewer.');
    }
    return { action: 'profile_v2', data: { enrolled, photoIds, videoId, previewId, bio: bio.trim() } };
  }
  if (route === 'invite') {
    const data = fields(raw, ['id', 'recipientId', 'activity', 'place', 'address', 'startsAt', 'note']);
    if (typeof data.id !== 'string' || !uuid.test(data.id) ||
        typeof data.recipientId !== 'string' || !userID.test(data.recipientId)) throw new InputError('Check the invitation.');
    data.activity = text(data.activity, 80, 'activity');
    data.place = text(data.place, 160, 'public place', 2);
    data.address = text(data.address, 260, 'address');
    if (!hasStreetAddress(data.address) || privateMeetingPlace(data.place, data.address) ||
        !/\p{L}/u.test(data.place) || /^(?:NYC|Brooklyn|Manhattan|Queens|Bronx|Staten Island|New York)$/i.test(data.place)) {
      throw new InputError('Choose a public place with a street number, street and city.');
    }
    data.note = data.note == null ? null : text(data.note, 280, 'note', 0) || null;
    data.startsAt = futureDate(data.startsAt);
    return { action: route, data };
  }
  if (!uuid.test(id)) throw new InputError('Check the invitation.');
  if (route === 'chat') return { action: route, data: { id } };
  const { action, revision, startsAt } = fields(raw, ['action', 'revision', 'startsAt']);
  if (!['accept', 'pass', 'suggest', 'withdraw'].includes(action) || !Number.isSafeInteger(revision) ||
      revision < 0 || revision > 2147483647 || (action !== 'suggest' && startsAt != null)) {
    throw new InputError('Refresh the invitation and try again.');
  }
  return { action, data: { id, revision, ...(action === 'suggest' && { startsAt: futureDate(startsAt) }) } };
}

const errors: Record<string, [number, string]> = {
  MEET_FORBIDDEN: [403, 'You cannot perform this action.'],
  MEET_PRIVATE: [403, 'A public profile is required to join Meet.'],
  MEET_OPT_IN: [403, 'Join Meet before inviting someone.'],
  MEET_UNAVAILABLE: [404, 'This profile or invitation is unavailable.'],
  MEET_CHANGED: [409, 'This invitation has changed. Refresh to see the latest response.'],
  MEET_PENDING: [409, 'An invitation is already pending. Refresh your invitations.'],
  MEET_TIME: [422, 'Choose a date and time in the future.'],
  MEET_PHOTO: [422, 'Choose up to six approved Meet photos or your own public photos.'],
  MEET_VIDEO: [422, 'Choose an approved Meet video up to 60 seconds long.'],
  MEET_PREVIEW: [422, 'Choose a preview from your Meet photos or video.'],
  MEET_BIO: [422, 'Keep your bio to 280 characters or fewer.'],
};

// The database validates the owner, upload context, provider, and approval on
// every read. Build playback URLs only for the resulting eligible Stream IDs.
async function presentMeet(c: any, services: Services, result: any) {
  const photos = (items: any[]) => items.map(({ id, url }) => ({ id, url: services.image(c, url) })).filter(p => p.url);
  result.availablePhotos = photos(result.availablePhotos);
  const profiles = [result.me, ...result.profiles, ...result.invitations.map((i: any) => i.peer)].filter(Boolean);
  const origins = new Map<string, Promise<string>>();
  let index = 0;
  async function prepare() {
    while (index < profiles.length) {
      const profile = profiles[index++];
      if (c.req.query('version') === '2') delete profile.borough;
      profile.avatarUrl = services.image(c, profile.avatarUrl) || null;
      profile.photos = photos(profile.photos);
      const video = profile.video;
      profile.video = null;
      if (video && /^[a-f0-9]{32}$/i.test(video.storageKey) && video.durationSeconds > 0 && video.durationSeconds <= 60) {
        const key = video.storageKey;
        if (!origins.has(key)) origins.set(key, services.streamOrigin(c, key).catch(() => ''));
        const origin = await origins.get(key);
        if (origin) {
          profile.video = {
            id: video.id, durationSeconds: video.durationSeconds, url: origin + '/manifest/video.m3u8',
            posterUrl: origin + '/thumbnails/thumbnail.jpg?time=10p&height=720',
          };
        }
      }
      if (profile.previewId !== profile.video?.id && !profile.photos.some((photo: any) => photo.id === profile.previewId)) {
        profile.previewId = null;
      }
    }
  }
  await Promise.all(Array.from({ length: Math.min(4, profiles.length) }, prepare));
}

export function mountMeet(api: any, services: Services) {
  const handle = (route: string) => async (c: any) => {
    c.header('Cache-Control', 'private, no-store');
    try {
      const write = route !== 'read' && route !== 'chat';
      const limited = await services.limit(c, write, route === 'invite');
      if (limited) return limited;
      const actor = await services.viewer(c);
      if (!actor) return c.json({ detail: 'Sign in to use Meet.' }, 403);
      const body = write ? await c.req.json().catch(() => null) : null;
      const { action, data } = parse(route, body, c.req.param('id'));
      const leaving = action === 'profile_v2' ? !data.enrolled : action === 'profile' && !data.borough;
      if (!['withdraw', 'pass'].includes(action) && !leaving) {
        const denied = await services.restriction(c, 'discover') ||
          (route !== 'profile' && route !== 'read' && (
            await services.restriction(c, 'handshake') || await services.restriction(c, 'messaging')
          ));
        if (denied) return denied;
      }
      const blocked = await services.blocked(c, actor);
      if (action === 'profile_v2' && data.bio) {
        const denied = await services.screen(c, data.bio, 'meet_bio');
        if (denied) return denied;
      }
      if (action === 'invite') {
        if (actor === data.recipientId || blocked.has(data.recipientId)) throw new Error('MEET_UNAVAILABLE');
        const denied = await services.screen(c, [data.activity, data.place, data.address, data.note].filter(Boolean).join('\n'), 'meet_invitation');
        if (denied) return denied;
      }
      const result = await services.rpc(c, 'captro_meet', {
        p_actor: actor, p_action: action, p_data: data, p_blocked: [...blocked],
      });
      if (route !== 'chat') await presentMeet(c, services, result);
      return c.json(result);
    } catch (error) {
      if (error instanceof InputError) return c.json({ detail: error.message }, 422);
      // Never return or log raw RPC failures, which may include invitation text.
      const code = error instanceof Error && error.message.match(/\bMEET_[A-Z_]+\b/)?.[0];
      if (code && errors[code]) return c.json({ code, detail: errors[code][1] }, errors[code][0]);
      return c.json({ detail: 'Meet is temporarily unavailable. Please retry.' }, 503);
    }
  };
  api.get('/meet', services.auth, handle('read'));
  api.put('/meet/profile', services.auth, handle('profile'));
  api.post('/meet/invitations', services.auth, handle('invite'));
  api.post('/meet/invitations/:id', services.auth, handle('respond'));
  api.get('/meet/invitations/:id/chat', services.auth, handle('chat'));
}
