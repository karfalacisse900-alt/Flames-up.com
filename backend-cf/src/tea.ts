import { commerceAvailability } from './commerce.ts';
import { listingInstant, listingSchedule, listingState, listingType } from './listing-lifecycle.ts';
import { decimalProviderUnits } from './currency.ts';
import { FeedCursorError, readFeedCursor, writeFeedCursor, type FeedCursor } from './feed-pagination.ts';

type Source = 'activity' | 'business' | 'post';
type Kind = 'club' | 'meetup' | 'offer' | 'reservation' | 'business';
type Query = (table: string, input: { select: string; filters: Record<string, string>; order?: string; limit: number }) => Promise<any[]>;
type Input = { cursor?: string; city?: string; lat?: string; lon?: string; includePosts?: boolean };
type Point = { latitude: number; longitude: number };
type Candidate = { source: Source; row: any; timestamp: string };
type Access = { posts: Map<string, any>; owners: Map<string, any>; blocked: Set<string> };
type Dependencies = {
  query: Query;
  access: (postIds: string[], ownerIds: string[]) => Promise<Access>;
  isActiveUser: (user: any) => boolean;
  commerce: (purchasable: any) => Promise<unknown>;
};

const types: Record<string, Kind> = {
  club: 'club', group: 'club', event: 'meetup', party: 'meetup', ticket: 'meetup', access_pass: 'meetup',
  meetup: 'meetup', offer: 'offer', deal: 'offer', booking: 'reservation', reservation: 'reservation',
};
const postTypes: Record<string, Kind> = { ...types, local_offer: 'offer', concert: 'meetup', show: 'meetup' };
const colors: Record<Kind, string> = {
  club: 'sage', meetup: 'navy', offer: 'sky', reservation: 'lilac', business: 'sand',
};
const icons: Record<Kind, string> = {
  club: 'people', meetup: 'people', offer: 'ticket', reservation: 'calendar', business: 'storefront',
};
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const listing = 'id,post_id,creator_id,creator_app_user_id,content_type,title,description,status,visibility,audience,city,address,location_name,timezone,starts_at,ends_at,expires_at,capacity,quantity_committed,created_at,payment_model,commerce_class,public_data,prices:app_prices(unit_amount,currency,billing_period,active)';
const businessListing = 'id,owner_id,name,category,paused,published,latitude,longitude,location_updated_at';
const businessDetails = businessListing + ',pickup_address,hours,avatar_url,photos';
const activityTypes = Object.keys(types);
const postListing = 'id,legacy_post_id,user_id,app_user_id,post_type,title,content,status,visibility,metadata,created_at,listing:app_purchasables(),activity_object:app_post_objects(kind,public_data)';
const legacyType = (row: any): string => listingType(postTypes[row.post_type] ? row.post_type : row.activity_object?.kind === 'event' ? 'event' : row.post_type);
const tableBySource = { activity: 'app_purchasables', business: 'app_businesses', post: 'app_posts' };
const timeBySource = { activity: 'created_at', business: 'location_updated_at', post: 'created_at' };
const sourceRank = { activity: 2, business: 1, post: 0 };
const maxBatch = 32;
const pageSize = 20;
const nearbyMiles = 25;

export class TeaInputError extends Error {}
export class TeaUnavailable extends Error {}

const newYorkNames = ['nyc', 'new york', 'new york city'];
function cityName(value: string) {
  const normalized = value.trim().normalize('NFC').toLowerCase();
  return newYorkNames.includes(normalized) ? 'new york' : normalized;
}

function scope(input: Input) {
  const city = cityName(input.city ?? '');
  if (city.length > 80 || !/^[\p{L}\p{M}\p{N} .'’\-]*$/u.test(city)) throw new TeaInputError();
  const latitude = Number(input.lat);
  const longitude = Number(input.lon);
  const hasCoordinates = input.lat !== undefined || input.lon !== undefined;
  if (hasCoordinates && (!input.lat?.trim() || !input.lon?.trim() ||
    !Number.isFinite(latitude) || !Number.isFinite(longitude) || Math.abs(latitude) > 90 || Math.abs(longitude) > 180)) {
    throw new TeaInputError();
  }
  const point = hasCoordinates ? { latitude, longitude } : null;
  return { city, point, binding: JSON.stringify(input.includePosts ? [city, point, 'posts'] : [city, point]) };
}

function distance(from: Point, to: Point) {
  const rad = Math.PI / 180;
  const a = Math.sin((to.latitude - from.latitude) * rad / 2) ** 2
    + Math.cos(from.latitude * rad) * Math.cos(to.latitude * rad)
    * Math.sin((to.longitude - from.longitude) * rad / 2) ** 2;
  return 3958.76 * 2 * Math.asin(Math.sqrt(Math.min(1, a)));
}

function timeMicros(value: string) {
  const fraction = value.match(/\.(\d{1,6})/)?.[1] ?? '';
  return Date.parse(value) * 1000 + Number(fraction.padEnd(6, '0').slice(3));
}

function compare(a: Candidate, b: Candidate) {
  return timeMicros(b.timestamp) - timeMicros(a.timestamp)
    || (a.row.id === b.row.id ? sourceRank[b.source] - sourceRank[a.source] : a.row.id < b.row.id ? 1 : -1);
}

function filtersFor(source: Source, cursor: FeedCursor, search: ReturnType<typeof scope>, now: string) {
  const time = timeBySource[source];
  const filters: Record<string, string> = { [time]: 'lte.' + cursor.snapshot };
  const terms: string[] = [];
  if (source === 'activity') {
    Object.assign(filters, {
      status: 'in.(active,sold_out)', visibility: 'eq.public', audience: 'in.(anyone,approval)',
      content_type: 'in.(' + activityTypes.join(',') + ')',
    });
    if (search.city === 'new york') terms.push('or(' + newYorkNames.map(name => 'city.ilike.' + name).join(',') + ')');
    else if (search.city) filters.city = 'ilike.' + search.city;
    terms.push('or(expires_at.is.null,expires_at.gt.' + now + ')',
      'or(content_type.in.(club,group),ends_at.is.null,ends_at.gt.' + now + ')');
  } else if (source === 'post') {
    // Legacy structured records stay discoverable without creating or migrating
    // purchases. The anti-join prevents duplicate rows for newer listings.
    Object.assign(filters, { status: 'eq.active', visibility: 'eq.public',
      'activity_object.kind': 'eq.event', listing: 'is.null' });
    terms.push('or(post_type.in.(' + Object.keys(postTypes).join(',') + '),activity_object.not.is.null)');
    if (search.city) {
      if (search.city === 'new york') terms.push('or(' + newYorkNames.map(name => 'metadata->>display_city.ilike.' + name).join(',') + ')');
      else filters['metadata->>display_city'] = 'ilike.' + search.city;
      filters['metadata->>display_location_visibility'] = 'eq.public';
    }
  } else {
    filters.published = 'eq.true';
    if (search.point) {
      terms.push('latitude.gte.' + (search.point.latitude - 0.4), 'latitude.lte.' + (search.point.latitude + 0.4));
    }
  }
  if (terms.length) filters.and = '(' + terms.join(',') + ')';
  const b = cursor.boundary;
  if (b) {
    if (!b.source) throw new FeedCursorError();
    const inclusive = sourceRank[source] < sourceRank[b.source];
    filters.or = '(' + time + '.lt.' + b.createdAt + ',and(' + time + '.eq.' + b.createdAt
      + ',id.' + (inclusive ? 'lte.' : 'lt.') + b.id + '))';
  }
  return filters;
}

function businessTableAbsent(error: unknown) {
  if (!(error instanceof Error)) return false;
  const prefix = 'SUPABASE_QUERY_FAILED:app_businesses:404:';
  if (!error.message.startsWith(prefix)) return false;
  return /"code"\s*:\s*"(?:PGRST205|42P01)"/.test(error.message.slice(prefix.length));
}

function eligibility(candidate: Candidate, access: Access, deps: Dependencies, search: ReturnType<typeof scope>, now: number, includeEnded = false) {
  const { row, source } = candidate;
  if (!uuid.test(row.id)) return null;
  const owner = access.owners.get(source === 'activity' ? row.creator_id : source === 'post' ? row.user_id || row.app_user_id : row.owner_id);
  if (!owner || owner.is_private !== false || !deps.isActiveUser(owner)
    || access.blocked.has(owner.id) || access.blocked.has(owner.supabase_user_id)) return null;
  if (source === 'business') {
    if (owner.professional_business_active !== true || row.published !== true || !['coffee_bakery', 'street_food'].includes(row.category)) return null;
    if (search.point && (typeof row.latitude !== 'number' || typeof row.longitude !== 'number'
      || distance(search.point, row) > nearbyMiles)) return null;
    return { kind: 'business' as const, status: row.paused ? 'paused' : 'listed', name: row.name };
  }
  const post = access.posts.get(source === 'post' ? row.id : row.post_id);
  if (!post || post.status !== 'active' || post.visibility !== 'public'
    || (post.user_id !== owner.supabase_user_id && post.app_user_id !== owner.id)
    || (post.app_user_id && post.app_user_id !== owner.id)
    || (post.user_id && post.user_id !== owner.supabase_user_id)
    || post.metadata?.removed_at || post.metadata?.discover_blocked_at
    || (post.metadata?.moderation_status && post.metadata.moderation_status !== 'approved')) return null;
  if (source === 'post') {
    const kind = postTypes[legacyType(row)];
    const schedule = row.activity_object?.public_data ?? post.metadata?.creator_event;
    const status = listingState(legacyType(row), schedule, now);
    if (!kind || status === 'incomplete' || (!includeEnded && status !== 'active')
      || (search.city && (post.metadata?.display_location_visibility !== 'public'
        || cityName(String(post.metadata?.display_city ?? '')) !== search.city))) return null;
    return { kind, status, name: row.title, schedule };
  }
  const kind = types[row.content_type];
  const status = commerceAvailability(row, now);
  if (!kind || row.visibility !== 'public' || !['anyone', 'approval'].includes(row.audience)
    || !(includeEnded ? ['active', 'sold_out', 'expired', 'ended'] : ['active', 'sold_out']).includes(status)
    || (search.city && cityName(String(row.city ?? '')) !== search.city)) return null;
  return { kind, status: status === 'active' && row.capacity != null && row.quantity_committed >= row.capacity ? 'sold_out' : status, name: row.title };
}

// Resolve a fresh, public listing and the canonical recipient. A fallback post
// cannot be used to bypass a private or expired commerce listing on that post.
export async function teaInterestTarget(deps: Dependencies, viewer: string, source: unknown, id: unknown, now?: number) {
  if (!viewer || (source !== 'activity' && source !== 'post') || typeof id !== 'string'
      || !/^[a-zA-Z0-9_.:-]{1,120}$/.test(id)) throw new TeaInputError();
  const canonical = uuid.test(id.toLowerCase());
  if (!canonical && source !== 'post') throw new TeaInputError();
  const filters: Record<string, string> = canonical ? { id: 'eq.' + id.toLowerCase() } : { legacy_post_id: 'eq.' + id };
  if (source === 'post') {
    filters.listing = 'is.null';
    filters['activity_object.kind'] = 'eq.event';
  }
  const [row] = await deps.query(tableBySource[source], {
    select: source === 'post' ? postListing : listing, filters, limit: 1,
  });
  if (!row || (canonical ? row.id !== id.toLowerCase() : row.legacy_post_id !== id)) throw new TeaUnavailable();
  const candidate: Candidate = { source, row, timestamp: row.created_at };
  const access = await loadAccess([candidate], deps);
  const visible = eligibility(candidate, access, deps, scope({}), now ?? Date.now());
  const owner = access.owners.get(source === 'activity' ? row.creator_id : row.user_id || row.app_user_id);
  const post = access.posts.get(source === 'activity' ? row.post_id : row.id);
  if (!visible || !['club', 'offer', 'meetup'].includes(visible.kind)
      || typeof visible.name !== 'string' || !visible.name.trim()
      || !owner?.id || owner.id === viewer || owner.supabase_user_id === viewer
      || (source === 'activity' && row.creator_app_user_id && row.creator_app_user_id !== owner.id)
      || (post?.editor_data?.moderation?.status && post.editor_data.moderation.status !== 'approved')) {
    throw new TeaUnavailable();
  }
  const schedule = listingSchedule(source === 'post' && 'schedule' in visible ? visible.schedule : row);
  const deadline = Math.min(...[schedule.expiresAt, visible.kind === 'club' ? null : schedule.endsAt]
    .filter(Boolean).map(value => Date.parse(value)).filter(Number.isFinite));
  // This is the post behind the listing. A commerce ID cannot open /posts/:postId.
  const postID = /^[a-zA-Z0-9_-][a-zA-Z0-9_.:-]{0,119}$/.test(post.legacy_post_id || '') ? post.legacy_post_id : post.id;
  const title = typeof post.title === 'string' && post.title.trim() ? post.title : visible.name;
  return { id: row.id as string, creatorID: owner.id as string, postID: postID as string, title, deadline };
}

// One bounded lookup per Note page; never infer a borough from a profile/city.
// Ended public listings may be described, but cannot be activated from a Note.
export function openCallEntry(p: any, owner: any, now = Date.now()) {
  const call = p.notes_call;
  const status = !call.spots ? 'filled' : listingInstant(call.deadline)>now ? 'active' : 'expired';
  return { id:'post:'+p.id, kind:'open_call', name:p.title, summary:p.content, color:'lilac', icon:'people',
    timestamp:p.created_at, status, creatorID:owner.id, creatorName:owner.full_name || owner.username,
    creatorPhoto:owner.avatar_url || null, destination:{source:'post',id:p.id}, expiresAt:call.deadline,
    locationName:p.metadata?.place?.name || null, address:p.metadata?.place?.formatted_address || null,
    timeZone:call.timeZone, call };
}

export async function teaNoteListings(deps: Dependencies, ids: string[], now = Date.now(), discovery = false) {
  const unique = [...new Set(ids)].filter(id => uuid.test(id.replace(/^post:/,'')));
  if (!unique.length) return new Map<string, {state: string; entry?: any}>();
  if (unique.length > 21) throw new TeaInputError();
  const candidates: Candidate[] = (await Promise.all((['activity','post'] as const).map(async source => {
    const selected = unique.filter(id => id.startsWith('post:') === (source === 'post')).map(id => id.replace(/^post:/,''));
    if (!selected.length) return [];
    const rows = await deps.query(tableBySource[source], {select: source === 'post' ? postListing + (discovery ? ',notes_call,editor_data' : '') : listing,
      filters: {id: 'in.(' + selected.join(',') + ')'}, limit: selected.length});
    return rows.map(row => ({source,row,timestamp:row.created_at}));
  }))).flat();
  const access = await loadAccess(candidates, deps);
  const result = new Map<string, {state: string; entry?: any}>(unique.map(id => [id, {state: 'unavailable'}]));
  for (const candidate of candidates) {
    const {row,source}=candidate;
    const owner=access.owners.get(source==='post' ? row.app_user_id : row.creator_id);
    if (discovery && source==='post' && row.post_type==='open_call') {
      if (!owner || !row.notes_call || owner.is_private!==false || !deps.isActiveUser(owner)
          || owner.supabase_user_id!==row.user_id || access.blocked.has(owner.id) || access.blocked.has(owner.supabase_user_id)
          || row.status!=='active' || row.visibility!=='public' || row.metadata?.removed_at || row.metadata?.discover_blocked_at
          || (row.metadata?.moderation_status ?? 'approved')!=='approved' || (row.editor_data?.moderation?.status ?? 'approved')!=='approved') continue;
      const entry=openCallEntry(row,owner,now);
      if (entry.status==='active') result.set('post:'+row.id,{state:'active',entry});
      continue;
    }
    const visible = eligibility(candidate, access, deps, scope({}), now, true);
    if (visible) result.set((candidate.source === 'post' ? 'post:' : '') + candidate.row.id, {state: ['expired','ended'].includes(visible.status) ? 'ended' : 'active',
      entry: {...item(candidate,visible), ...(discovery ? {creatorID:owner?.id, creatorName:owner?.full_name || owner?.username,
        creatorPhoto:owner?.avatar_url, summary:row.description || row.content || access.posts.get(row.post_id)?.content} : {})}});
  }
  return result;
}

function listingCollection(row: any) {
  if (row.payment_model !== 'paid') return { paymentModel: 'free' };
  const prices = (Array.isArray(row.prices) ? row.prices : []).filter((p: any) => p.active === true);
  if (prices.length &&
      prices.every((p: any) => p.currency === prices[0].currency && p.billing_period === 'one_time' &&
        Number.isSafeInteger(p.unit_amount) && p.unit_amount > 0)) {
    return { paymentModel: 'paid', collectionPrice: Math.min(...prices.map((p: any) => p.unit_amount)), collectionCurrency: prices[0].currency,
      collectionFrom: prices.length > 1 };
  }
  return { paymentModel: 'paid' };
}

function legacyCollection(schedule: any) {
  if (!(Number(schedule?.price) > 0)) return { paymentModel: 'free' };
  try {
    return { paymentModel: 'paid', collectionPrice: decimalProviderUnits(String(schedule.price), schedule.currency, false),
      collectionCurrency: schedule.currency };
  } catch { return { paymentModel: 'paid' }; }
}

function item(candidate: Candidate, visible: NonNullable<ReturnType<typeof eligibility>>) {
  const { source, row, timestamp } = candidate;
  return {
    id: source + ':' + row.id, kind: visible.kind, name: visible.name, status: visible.status,
    color: colors[visible.kind], icon: icons[visible.kind], timestamp,
    destination: { source, id: row.id },
    ...(source === 'activity' ? { ...listingSchedule(row), ...listingCollection(row) } : {}),
    ...(source === 'post' && 'schedule' in visible ? { ...listingSchedule(visible.schedule), ...legacyCollection(visible.schedule) } : {}),
    ...(source === 'post' ? { post: { id: row.legacy_post_id || row.id, title: row.title,
      content: row.content, post_type: legacyType(row), user_id: row.app_user_id } } : {}),
  };
}

function loadAccess(rows: Candidate[], deps: Dependencies) {
  return deps.access(
    [...new Set(rows.flatMap(candidate => candidate.source === 'activity' ? [candidate.row.post_id] : candidate.source === 'post' ? [candidate.row.id] : []))],
    [...new Set(rows.map(candidate => candidate.source === 'activity' ? candidate.row.creator_id : candidate.source === 'post' ? candidate.row.user_id || candidate.row.app_user_id : candidate.row.owner_id).filter(Boolean))],
  );
}

export async function teaPage(deps: Dependencies, secret: string, viewer: string, input: Input, now = Date.now()) {
  const search = scope(input);
  const timestamp = new Date(now).toISOString();
  let cursor = await readFeedCursor(secret, input.cursor, { viewer, scope: 'tea', city: search.binding }, now);
  const items: ReturnType<typeof item>[] = [];
  let more = true;
  let businessAvailable = true;
  for (let batch = 0; batch < 3 && more && items.length < pageSize; batch += 1) {
    const fetchRows = async (source: Source) => {
      if (source === 'business' && !businessAvailable) return [];
      try {
        const rows = await deps.query(tableBySource[source], {
          select: source === 'activity' ? listing : source === 'post' ? postListing : businessListing,
          filters: filtersFor(source, cursor, search, timestamp),
          order: timeBySource[source] + '.desc,id.desc', limit: maxBatch,
        });
        return rows.map(row => ({ row, source, timestamp: row[timeBySource[source]] }));
      } catch (error) {
        if (source === 'business' && businessTableAbsent(error)) { businessAvailable = false; return []; }
        throw error;
      }
    };
    // Older native versions cannot navigate this source. Keep their existing
    // response contract and bind the cursor to the client's selected sources.
    const pages = await Promise.all([fetchRows('activity'), fetchRows('business'),
      input.includePosts ? fetchRows('post') : Promise.resolve([])]);
    const merged = pages.flat().sort(compare);
    const window = merged.slice(0, maxBatch);
    if (!window.length) { more = false; break; }
    const access = await loadAccess(window, deps);
    let consumed = 0;
    for (const candidate of window) {
      cursor = { ...cursor, boundary: { createdAt: candidate.timestamp, legacyCreatedAt: null,
        id: candidate.row.id, source: candidate.source } };
      consumed += 1;
      const visible = eligibility(candidate, access, deps, search, now);
      if (visible && typeof visible.name === 'string' && visible.name.trim()) {
        const listing = item(candidate, visible);
        const row = candidate.row;
        const owner = access.owners.get(candidate.source === 'activity' ? row.creator_id : row.user_id || row.app_user_id);
        const post = access.posts.get(candidate.source === 'activity' ? row.post_id : row.id);
        items.push(candidate.source === 'business' ? listing : Object.assign(listing, {
          creatorID: owner?.id ?? null,
          creatorName: owner?.full_name || owner?.username || null,
          creatorPhoto: owner?.avatar_url || null,
          summary: row.description || post?.content || null,
        }));
      }
      if (items.length === pageSize) break;
    }
    more = consumed < merged.length || pages.some(page => page.length === maxBatch);
  }
  return { items, nextCursor: more ? await writeFeedCursor(secret, cursor) : null };
}

async function linkedEvents(deps: Dependencies, club: any, now: number) {
  // Optional links are curated on the canonical club by trusted server tooling.
  const configured = club.private_config?.tea_linked_event_ids;
  const ids = Array.isArray(configured)
    ? [...new Set(configured.filter((id): id is string => typeof id === 'string' && uuid.test(id)))].slice(0, 12)
    : [];
  if (!ids.length) return [];
  const rows = await deps.query('app_purchasables', {
    select: listing, filters: { id: 'in.(' + ids.join(',') + ')', creator_id: 'eq.' + club.creator_id },
    order: 'starts_at.asc.nullslast,id.asc', limit: ids.length,
  });
  const candidates: Candidate[] = rows
    .filter(row => row.creator_id === club.creator_id && types[row.content_type] === 'meetup' && ids.includes(row.id))
    .map(row => ({ source: 'activity', row, timestamp: row.created_at }));
  if (!candidates.length) return [];
  const access = await loadAccess(candidates, deps);
  return candidates.flatMap(candidate => {
    const visible = eligibility(candidate, access, deps, scope({}), now);
    return visible && typeof visible.name === 'string' && visible.name.trim() ? [item(candidate, visible)] : [];
  });
}

export async function teaDetail(deps: Dependencies, source: string, id: string, now = Date.now()) {
  if ((source !== 'activity' && source !== 'business') || !uuid.test(id)) throw new TeaUnavailable();
  let row;
  try {
    [row] = await deps.query(tableBySource[source], {
      select: source === 'business' ? businessDetails : '*', filters: { id: 'eq.' + id }, limit: 1,
    });
  } catch (error) {
    if (source === 'business' && businessTableAbsent(error)) throw new TeaUnavailable();
    throw error;
  }
  if (!row) throw new TeaUnavailable();
  const candidate: Candidate = { row, source, timestamp: row[timeBySource[source]] };
  const access = await loadAccess([candidate], deps);
  const visible = eligibility(candidate, access, deps, scope({}), now, true);
  if (!visible) throw new TeaUnavailable();
  if (source === 'business') {
    const { owner_id, ...business } = row;
    return { item: item(candidate, visible), business };
  }
  const post = access.posts.get(row.post_id);
  const [commerce, events] = await Promise.all([
    deps.commerce(row), visible.kind === 'club' ? linkedEvents(deps, row, now) : Promise.resolve([]),
  ]);
  return {
    item: item(candidate, visible),
    post: { id: post.legacy_post_id || post.id, userId: access.owners.get(row.creator_id).id, title: visible.name },
    commerce,
    linkedEvents: events,
  };
}
