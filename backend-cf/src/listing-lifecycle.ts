// Public discovery and direct links must agree even while old clients still send
// the previous field names. Read through both Post and Commerce representations.
const gatherings = new Set(['meetup', 'event', 'party', 'concert', 'show', 'ticket', 'access_pass']);
const offers = new Set(['deal', 'offer', 'local_offer', 'reservation', 'booking']);

export function listingType(type: string) {
  return gatherings.has(type) ? 'meetup' : type;
}

export function isRetiredGathering(type: string) {
  return type !== 'meetup' && gatherings.has(type);
}

// Creation only. A public Club can still require approval for membership.
// Reservations and bookings are separate products, not Deals.
export function publicListingCreation(postType: string, commerce: any) {
  const types = [postType];
  if (commerce?.enabled !== false) {
    const declared = commerce?.contentType ?? commerce?.content_type;
    if (typeof declared === 'string') types.push(declared.trim().toLowerCase());
  }
  return types.some(type => gatherings.has(type) || ['club', 'open_call', 'group', 'deal', 'offer', 'local_offer'].includes(type));
}

export function publicListingAudience(input: any) {
  return [input.visibility, input.commerce?.visibility].every(value => value === undefined || value === 'public')
    && [input.audience, input.commerce?.audience].every(value =>
      value === undefined || ['anyone', 'approval', 'public'].includes(value));
}

// Require a complete local date, clock and explicit offset. JS would silently
// turn February 31 into a different day, or parse a date alone at UTC midnight.
export function listingInstant(value: unknown): number {
  if (typeof value !== 'string') return NaN;
  const parts = /^(\d{4})-(\d\d)-(\d\d)T(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-]\d\d:\d\d)$/.exec(value);
  if (!parts) return NaN;
  const lastDay = new Date(Date.UTC(Number(parts[1]), Number(parts[2]), 0)).getUTCDate();
  return Number(parts[3]) <= lastDay ? Date.parse(value) : NaN;
}

export function hasStreetAddress(address: unknown, city?: unknown): boolean {
  if (typeof address !== 'string') return false;
  const [street, locality] = address.trim().split(/\s*,\s*/);
  // Numbered streets including Queens' hyphenated building numbers, and named
  // thoroughfares without a suffix (e.g. Broadway). A venue name isn't a street.
  const streetLine = /^\d{1,6}(?:-\d{1,6})?[a-z]?\s+(?:[\p{L}\p{M}\d.'’ -]+\s+(?:street|st|avenue|ave|av|road|rd|lane|ln|drive|dr|court|ct|way|boulevard|blvd|place|pl|plaza|square|sq|parkway|pkwy|highway|hwy|terrace|ter|trail|trl|circle|cir|row|walk|turnpike|tpke|park|concourse)|(?:[ewns]\.?\s+)?broadway|avenue\s+[a-z])\.?(?:\s+(?:north|east|south|west|n|e|s|w|ne|nw|se|sw))?$/iu;
  return streetLine.test(street) && /\p{L}{2}/u.test(locality || (typeof city === 'string' ? city : ''));
}

export function privateMeetingPlace(name: string, address: string, category = '') {
  return /\b(home|apartment|apt|unit|private residence|residential)\b/i.test([name, address, category].join(' '));
}

export function listingSchedule(row: any) {
  return {
    startsAt: row?.starts_at ?? row?.startsAt ?? null, endsAt: row?.ends_at ?? row?.endsAt ?? null,
    expiresAt: row?.expires_at ?? row?.expiresAt ?? null, timeZone: row?.timezone ?? row?.timeZone ?? null,
    locationName: row?.location_name ?? row?.locationName ?? row?.venueName ?? null,
    address: row?.address ?? null, city: row?.city ?? null,
  };
}

// A missing deadline is not a license to show a listing forever, nor is the
// start of an old gathering a reliable substitute for its end.
export function listingState(type: string, value: any, now = Date.now()) {
  if (type === 'open_call') {
    if (value?.spots === 0) return 'filled';
    const deadline = listingInstant(value?.deadline);
    return !Number.isFinite(deadline) ? 'incomplete' : deadline <= now ? 'expired' : 'active';
  }
  const meetup = gatherings.has(type);
  if (!meetup && !offers.has(type)) return 'active';
  const data = listingSchedule(value);
  const start = listingInstant(data.startsAt);
  const end = listingInstant(data.endsAt ?? data.expiresAt);
  const expiry = listingInstant(data.expiresAt);
  if (end <= now || expiry <= now) return meetup ? 'ended' : 'expired';
  if (!Number.isFinite(end) || (data.startsAt && (!Number.isFinite(start) || end <= start || expiry <= start))) return 'incomplete';
  if (meetup && (!Number.isFinite(start) || !hasStreetAddress(data.address, data.city)
    || privateMeetingPlace(data.locationName, data.address))) return 'incomplete';
  return 'active';
}

export function validateListingSchedule(type: string, event?: Record<string, any>, purchase?: Record<string, any>, now = Date.now()) {
  const kind = purchase?.content_type || type;
  if (isRetiredGathering(type) || isRetiredGathering(kind)) throw new Error('Use Meetup for scheduled gatherings.');
  if (type !== kind && !(offers.has(type) && offers.has(kind))
    && (gatherings.has(type) || gatherings.has(kind) || offers.has(type) || offers.has(kind))) {
    throw new Error('The listing type and details must match.');
  }
  if (kind !== 'meetup' && !offers.has(kind)) return event;
  if (purchase && event) {
    for (const [column, key] of Object.entries({ starts_at: 'startsAt', ends_at: 'endsAt', timezone: 'timeZone', address: 'address' })) {
      if (purchase[column] && event[key] && purchase[column] !== event[key]) throw new Error('Use the same address and time in both sets of details.');
      purchase[column] ??= event[key] ?? null;
    }
    purchase.city = event.city || purchase.city;
    purchase.location_name = event.venueName || purchase.location_name;
  }
  const data = listingSchedule(purchase ?? event);
  const start = listingInstant(data.startsAt);
  if (kind === 'meetup') {
    if (!Number.isFinite(start)) throw new Error('Choose a meetup start date and time.');
    if (!hasStreetAddress(data.address, data.city) || privateMeetingPlace(data.locationName, data.address)) {
      throw new Error('Enter a public street address with the building number, street and city.');
    }
  }
  const end = listingInstant(data.endsAt ?? (kind === 'meetup' ? null : data.expiresAt));
  const expiry = listingInstant(data.expiresAt);
  if ((data.startsAt && !Number.isFinite(start)) || (data.expiresAt && !Number.isFinite(expiry))) {
    throw new Error('Choose a valid date and time.');
  }
  if (!Number.isFinite(end)) throw new Error('Choose an end date and time.');
  if (end <= now || expiry <= now) throw new Error('Choose an end time in the future.');
  if (end <= start || expiry <= start) throw new Error('End time must be after the start time.');
  try {
    if (!data.timeZone) throw new Error();
    new Intl.DateTimeFormat('en', { timeZone: data.timeZone });
  } catch { throw new Error('Choose a valid time zone for this location.'); }
  if (kind !== 'meetup' || !purchase) return event;
  // There must only be one enrollment path. Attached commerce uses its own
  // eligibility checks and the existing free join endpoint.
  return { ...event, startsAt: data.startsAt, endsAt: data.endsAt, timeZone: data.timeZone,
    address: data.address, city: data.city, venueName: data.locationName, attendanceEnabled: false };
}

export function discoverableListing(post: any, now = Date.now()) {
  const listing = post.commerce ?? post.detail?.commerce;
  const type = listing?.contentType ?? post.post_type;
  if (listing && !['active', 'sold_out'].includes(listing.status)) return false;
  return listingState(type, type === 'open_call' ? post.notes_call : listing ?? post.detail?.event, now) === 'active';
}
