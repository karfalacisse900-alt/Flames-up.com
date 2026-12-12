import test from 'node:test';
import assert from 'node:assert/strict';
import { teaPage, teaDetail, teaNoteListings, teaInterestTarget, TeaUnavailable, TeaInputError } from '../src/tea.ts';
import { readFeedCursor, FeedCursorError } from '../src/feed-pagination.ts';

const key = 'a-test-key-that-is-not-a-production-secret';
const viewer = 'viewer';
const now = Date.parse('2026-11-11T22:00:00Z');
const id = n => '00000000-0000-4000-8000-' + String(n).padStart(12, '0');
const at = '2026-11-11T21:00:00.123456+00:00';
const old = '2026-11-11T21:00:00.123455+00:00';
const schedule = { startsAt: old, endsAt: '2026-11-12T02:00:00Z', timeZone: 'America/New_York',
  address: '100 Main St, Brooklyn, NY', city: 'Brooklyn' };

test('Note listing actions recheck canonical deals, expiration and privacy without changing checkout',async()=>{
  const f=fixture();
  f.activity(1,'deal');f.activity(2,'deal',{row:{expires_at:old,capacity:1,quantity_committed:1}});
  f.activity(3,'deal',{post:{visibility:'private'}});
  f.activity(4,'deal',{row:{status:'draft'}});
  f.activity(5,'club',{row:{capacity:1,quantity_committed:1}});
  const result=await teaNoteListings(f.deps,[id(1),id(2),id(3),id(4),id(5),id(1)],now);
  assert.equal(result.get(id(1)).state,'active');assert.equal(result.get(id(1)).entry.destination.id,id(1));
  assert.equal(result.get(id(2)).state,'ended');
  for(const n of [3,4]) {assert.equal(result.get(id(n)).state,'unavailable');assert.equal(result.get(id(n)).entry,undefined);}
  assert.equal(result.get(id(5)).entry.status,'sold_out');
  assert.equal(f.calls.length,1,'Bounded, deduplicated page lookup');
  f.blocked.add('user-1');assert.equal((await teaNoteListings(f.deps,[id(1)],now)).get(id(1)).state,'unavailable');
});

function fixture() {
  const calls = [];
  const postRows = new Map(), owners = new Map(), blocked = new Set();
  const rows = { app_purchasables: [], app_businesses: [] };
  const user = (n, extra = {}) => ({ id: 'user-' + n, supabase_user_id: id(200 + n), is_private: false, metadata: {}, ...extra });
  function activity(n, contentType, overrides = {}) {
    const owner = overrides.linkedOwner ?? user(n, overrides.owner);
    owners.set(owner.supabase_user_id, owner);
    const post = { id: id(500 + n), legacy_post_id: 'post-' + n, status: 'active',
      user_id: owner.supabase_user_id, app_user_id: owner.id, visibility: 'public', metadata: {}, ...overrides.post };
    postRows.set(post.id, post);
    const row = { id: id(n), post_id: post.id, creator_id: owner.supabase_user_id, content_type: contentType,
      title: 'Activity ' + n, status: 'active', audience: 'anyone', visibility: 'public',
      ...(contentType === 'club' ? {} : { starts_at: schedule.startsAt, ends_at: schedule.endsAt,
        address: schedule.address, timezone: schedule.timeZone }),
      created_at: at, city: 'New York', ...overrides.row };
    rows.app_purchasables.push(row);
    return row;
  }
  function business(n, overrides = {}) {
    const owner = user(100 + n, { professional_business_active: true, ...overrides.owner });
    owners.set(owner.supabase_user_id, owner);
    const row = { id: id(n), owner_id: owner.supabase_user_id, name: 'Business ' + n, category: 'coffee_bakery',
      latitude: 40.73, longitude: -73.99, published: true, paused: false, location_updated_at: at, ...overrides.row };
    rows.app_businesses.push(row);
    return row;
  }
  const deps = {
    async query(table, query) {
      calls.push([table, query]);
      const time = table === 'app_businesses' ? 'location_updated_at' : 'created_at';
      if (table === 'app_posts') {
        if (query.filters.id || query.filters.legacy_post_id) return [...postRows.values()].filter(row =>
          (query.filters.id?.includes(row.id) || query.filters.legacy_post_id === 'eq.' + row.legacy_post_id)
          && (query.filters.listing !== 'is.null' || !rows.app_purchasables.some(activity => activity.post_id === row.id)));
        const allowed = query.filters.and.match(/post_type\.in\.\(([^)]+)\)/)[1].split(',');
        assert.equal(query.filters['activity_object.kind'], 'eq.event');
        assert.ok(query.select.includes('activity_object:app_post_objects(kind,public_data)'));
        rows.app_posts = [...postRows.values()].filter(post => (allowed.includes(post.post_type) || post.activity_object?.kind === 'event')
          && !rows.app_purchasables.some(listing => listing.post_id === post.id));
      }
      if (query.filters.id?.startsWith('eq.')) return rows[table].filter(row => 'eq.' + row.id === query.filters.id);
      if (query.filters.id?.startsWith('in.(')) return rows[table].filter(row => query.filters.id.includes(row.id));
      let results = rows[table];
      if (query.filters.or) {
        const [, timestamp, compare, boundary] = query.filters.or.match(/\((?:created_at|location_updated_at)\.lt\.([^,]+),and\([^.]+\.eq\.[^,]+,id\.(lt|lte)\.([^)]+)\)\)/);
        results = results.filter(row => row[time] < timestamp || (row[time] === timestamp &&
          (compare === 'lte' ? row.id <= boundary : row.id < boundary)));
      }
      return [...results].sort((a,b) => b[time].localeCompare(a[time]) || b.id.localeCompare(a.id)).slice(0, query.limit);
    },
    access: async () => ({ posts: postRows, owners, blocked }),
    isActiveUser: user => (user.metadata.status ?? 'active') === 'active',
    commerce: async row => ({ canonicalID: row.id }),
  };
  return { deps, calls, activity, business, owners, blocked, postRows };
}

test('private interest resolves only a live public listing, its real creator and the unshadowed fallback post', async () => {
  const f = fixture();
  const resolve = (n, actor = viewer) => teaInterestTarget(f.deps, actor, 'activity', id(n), now);
  for (const [n, kind] of [[1,'club'],[2,'deal'],[3,'meetup'],[4,'event']]) {
    const activity = f.activity(n,kind);
    const target = await resolve(n);
    assert.equal(target.creatorID, 'user-' + n);
    assert.equal(target.title, activity.title);
    assert.equal(target.postID, 'post-' + n, 'commerce links to the underlying public post');
    await assert.rejects(resolve(n,target.creatorID),TeaUnavailable);
    await assert.rejects(resolve(n,activity.creator_id),TeaUnavailable);
  }
  f.activity(5,'club',{owner:{is_private:true}});
  f.activity(6,'club',{row:{audience:'friends'}});
  f.activity(7,'club',{owner:{metadata:{status:'suspended'}}});
  f.activity(8,'deal',{row:{expires_at:old}});
  f.activity(9,'meetup',{row:{ends_at:new Date(now).toISOString()}});
  f.activity(10,'meetup',{row:{address:'NYC'}});
  f.activity(11,'club',{post:{visibility:'private'}});
  f.activity(12,'club',{post:{metadata:{discover_blocked_at:at}}});
  f.activity(13,'club',{post:{editor_data:{moderation:{status:'pending'}}}});
  f.activity(14,'club',{row:{creator_app_user_id:'another'}});
  f.activity(15,'club',{post:{user_id:id(999)}});
  f.activity(16,'booking');
  f.activity(17,'deal',{row:{status:'draft'}});
  const blocked = f.activity(18,'club');
  f.blocked.add(blocked.creator_id);
  const restricted = f.activity(19,'club',{row:{visibility:'private'},post:{post_type:'club',title:'Hidden'}});
  for (let n=5;n<=19;n++) await assert.rejects(resolve(n),TeaUnavailable);
  await assert.rejects(teaInterestTarget(f.deps,viewer,'post',restricted.post_id,now),TeaUnavailable);
  await assert.rejects(teaInterestTarget(f.deps,viewer,'business',id(1),now),TeaInputError);
  await assert.rejects(teaInterestTarget(f.deps,viewer,'post','invalid,id.eq.bad',now),TeaInputError);
  const legacy = { ...f.postRows.get(id(501)), id:id(888), legacy_post_id:'legacy-sketch', title:'Sketch group', post_type:'club' };
  f.postRows.set(legacy.id,legacy);
  for (const key of [legacy.id,legacy.legacy_post_id]) {
    const target = await teaInterestTarget(f.deps,viewer,'post',key,now);
    assert.equal(target.id,legacy.id);
    assert.equal(target.postID,legacy.legacy_post_id);
    assert.equal(target.creatorID,'user-1');
  }
  legacy.post_type = 'general';
  await assert.rejects(teaInterestTarget(f.deps,viewer,'post',legacy.id,now),TeaUnavailable);
});

test('Tea returns individually addressable public objects; all visibility checks also run for direct details', async () => {
  const f = fixture();
  f.activity(1, 'club');
  f.activity(2, 'event');
  f.activity(3, 'meetup');
  f.activity(4, 'deal', { row: { capacity: 2, quantity_committed: 2 } });
  f.activity(5, 'booking');
  const eligibleShop = f.business(6, { row: { paused: true } });
  const rejected = [
    f.activity(7, 'club', { owner: { is_private: true } }),
    f.activity(8, 'event', { owner: { metadata: { status: 'suspended' } } }),
    f.activity(9, 'event', { post: { visibility: 'private' } }),
    f.activity(10, 'event', { post: { status: 'removed' } }),
    f.activity(13, 'club', { row: { audience: 'followers' } }),
    f.activity(14, 'club', { row: { status: 'draft' } }),
    f.activity(15, 'club', { post: { metadata: { discover_blocked_at: old } } }),
    f.activity(16, 'club', { post: { user_id: id(999) } }),
    f.activity(17, 'club', { post: { metadata: { moderation_status: 'pending' } } }),
    f.activity(18, 'club', { row: { visibility: 'private' } }),
  ];
  f.activity(11, 'meetup', { row: { ends_at: old } });
  f.activity(12, 'deal', { row: { expires_at: old } });
  assert.equal((await teaDetail(f.deps, 'activity', id(11), now)).item.status, 'ended');
  assert.equal((await teaDetail(f.deps, 'activity', id(12), now)).item.status, 'expired');
  const blocked = f.activity(19, 'deal');
  f.blocked.add(f.owners.get(blocked.creator_id).id);
  rejected.push(blocked);
  const hiddenShop = f.business(20, { row: { published: false } });
  const result = await teaPage(f.deps, key, viewer, {}, now);
  assert.deepEqual(result.items.map(row => row.kind), ['business','reservation','offer','meetup','meetup','club']);
  assert.equal(result.items[0].status, 'paused');
  assert.equal(result.items[2].status, 'sold_out');
  assert.equal(result.nextCursor, null);
  assert.equal('owner_id' in (await teaDetail(f.deps, 'business', eligibleShop.id, now)).business, false);
  const detail = await teaDetail(f.deps, 'activity', id(2), now);
  assert.equal(detail.commerce.canonicalID, id(2));
  assert.equal(detail.post.id, 'post-2');
  for (const row of rejected) await assert.rejects(teaDetail(f.deps, 'activity', row.id, now), TeaUnavailable);
  await assert.rejects(teaDetail(f.deps, 'business', hiddenShop.id, now), TeaUnavailable);
  await assert.rejects(teaDetail(f.deps, 'post', id(2), now), TeaUnavailable);
});

test('legacy structured posts remain in Tea exactly once without creating commerce records or exposing private posts', async () => {
  const f = fixture();
  const linked = f.activity(1, 'club');
  f.postRows.get(linked.post_id).post_type = 'club';
  const owner = f.owners.get(linked.creator_id);
  f.owners.set(owner.id, owner);
  for (const [number, type, patch] of [
    [801, 'event', {metadata: {creator_event: schedule}}], [802, 'meetup', {activity_object: {kind:'event',public_data:schedule}}],
    [803, 'deal', {metadata: {creator_event: {endsAt: schedule.endsAt}}}],
    [804, 'general', { title: 'A normal photo mentions a club' }],
    [805, 'event', { visibility: 'private' }], [806, 'event', { metadata: { moderation_status: 'pending' } }],
    [807, 'event', { metadata: { creator_event: { endsAt: old } } }],
    [808, 'club', { status: 'removed' }],
    [809, 'club', { user_id: null }],
    [810, 'general', { activity_object: { kind: 'event', public_data: schedule } }],
    [811, 'general', { activity_object: { kind: 'event', public_data: { endsAt: old } } }],
    [812, 'general', { activity_object: { kind: 'event', public_data: {} }, visibility: 'private' }],
    [813, 'general', { activity_object: { kind: 'receipt', public_data: {} } }],
    [814, 'event', {metadata: {creator_event: {...schedule, address:'NYC'}}}],
  ]) f.postRows.set(id(number), { id: id(number), legacy_post_id: 'legacy-' + number, user_id: owner.supabase_user_id,
    app_user_id: owner.id, status: 'active', visibility: 'public', metadata: {}, post_type: type,
    title: 'Existing ' + type, content: 'Original writing', created_at: at, ...patch });
  assert.equal((await teaPage(f.deps, key, viewer, {}, now)).items.length, 1, 'Older clients receive only navigable sources');
  const result = await teaPage(f.deps, key, viewer, { includePosts: true }, now);
  assert.deepEqual(result.items.map(row => row.kind), ['meetup','club','offer','meetup','meetup','club']);
  const legacy = result.items.filter(row => row.destination.source === 'post');
  assert.equal(legacy.length, 5);
  assert.deepEqual(legacy.map(row => row.post.id), ['legacy-810','legacy-809','legacy-803','legacy-802','legacy-801']);
  assert.equal(legacy[0].post.post_type, 'meetup', 'The trusted relationship supplies the listing identity');
  assert.ok(f.calls.some(([table, query]) => table === 'app_posts' && query.filters.listing === 'is.null'));
  const noteLinks = await teaNoteListings(f.deps, [803,804,805,807,811].map(n => 'post:' + id(n)), now);
  assert.equal(noteLinks.get('post:' + id(803)).entry.post.id, 'legacy-803');
  for (const n of [804,805]) assert.equal(noteLinks.get('post:' + id(n)).state, 'unavailable');
  for (const n of [807,811]) assert.equal(noteLinks.get('post:' + id(n)).state, 'ended');
  f.blocked.add(owner.id);
  assert.equal((await teaPage(f.deps, key, viewer, { includePosts: true }, now)).items.length, 0);
});

test('Tea pages preserve cross-source ties, microseconds, and viewer/location bindings', async () => {
  const f = fixture();
  for (let n=1; n<=30; n++) f.activity(n, 'event');
  f.business(11);
  f.business(10, { row: { location_updated_at: old } });
  const first = await teaPage(f.deps, key, viewer, {}, now);
  assert.equal(first.items.length, 20);
  assert.equal(first.items[19].id, 'activity:' + id(11));
  const second = await teaPage(f.deps, key, viewer, { cursor: first.nextCursor }, now);
  assert.equal(second.items[0].id, 'business:' + id(11));
  assert.equal(second.items.at(-1).id, 'business:' + id(10));
  assert.equal(new Set([...first.items, ...second.items].map(row => row.id)).size, 32);
  assert.equal(second.nextCursor, null);
  assert.ok(f.calls.every(([, query]) => query.limit <= 32));
  await assert.rejects(teaPage(f.deps, key, 'different-viewer', { cursor: first.nextCursor }, now), FeedCursorError);
  await assert.rejects(teaPage(f.deps, key, viewer, { cursor: first.nextCursor, city: 'Boston' }, now), FeedCursorError);
  await assert.rejects(teaPage(f.deps, key, viewer, { city: 'New York)*' }, now), TeaInputError);
  await assert.rejects(teaPage(f.deps, key, viewer, { lat: '40.73' }, now), TeaInputError);
});

test('Tea uses coarse locality and handles the pending Business migration without swallowing outages', async () => {
  const f = fixture();
  f.activity(1, 'event');
  f.activity(2, 'meetup', { row: { city: 'Boston' } });
  f.business(3);
  f.business(4, { row: { latitude: 42.36, longitude: -71.05 } });
  const scoped = await teaPage(f.deps, key, viewer, { city: 'New York', lat: '40.73', lon: '-73.99' }, now);
  assert.deepEqual(scoped.items.map(row => row.id), ['business:' + id(3), 'activity:' + id(1)]);
  const query = f.deps.query;
  f.deps.query = async (table, input) => {
    if (table === 'app_businesses') throw new Error('SUPABASE_QUERY_FAILED:app_businesses:404:{"code":"PGRST205"}');
    return query(table, input);
  };
  assert.equal((await teaPage(f.deps, key, viewer, {}, now)).items.length, 2);
  await assert.rejects(teaDetail(f.deps, 'business', id(3), now), TeaUnavailable);
  f.deps.query = async () => { throw new Error('database unavailable'); };
  await assert.rejects(teaPage(f.deps, key, viewer, {}, now), /database unavailable/);
});

test('Tea follows only explicitly linked public events by the same club owner', async () => {
  const f = fixture();
  const club = f.activity(1, 'club', { row: { private_config: { tea_linked_event_ids: [id(2), id(3), id(4), id(5), id(2)] } } });
  const owner = f.owners.get(club.creator_id);
  f.activity(2, 'event', { linkedOwner: owner });
  f.activity(3, 'event', { linkedOwner: owner, post: { visibility: 'private' } });
  f.activity(4, 'event');
  f.activity(5, 'deal', { linkedOwner: owner });
  f.activity(6, 'event', { linkedOwner: owner });
  const result = await teaDetail(f.deps, 'activity', club.id, now);
  assert.deepEqual(result.linkedEvents.map(item => item.id), ['activity:' + id(2)]);
});

test('Tea continues beyond an empty scan window without disclosing a hidden record ID', async () => {
  const f = fixture();
  for (let n=1; n<=99; n++) f.activity(n, 'event', n === 1 ? {} : { owner: { is_private: true } });
  const first = await teaPage(f.deps, key, viewer, {}, now);
  assert.equal(first.items.length, 0);
  assert.ok(first.nextCursor);
  assert.equal(first.nextCursor.includes(id(4)), false);
  const cursor = await readFeedCursor(key, first.nextCursor, { viewer, scope: 'tea', city: '["",null]' }, now);
  assert.equal(cursor.boundary.id, id(4));
  const next = await teaPage(f.deps, key, viewer, { cursor: first.nextCursor }, now);
  assert.deepEqual(next.items.map(row => row.id), ['activity:' + id(1)]);
});

 test('Tea hides suspended or absent Business roles without hiding ordinary events',async()=>{
  const f=fixture();const shop=f.business(1,{owner:{professional_business_active:false}});f.activity(2,'event');
  assert.deepEqual((await teaPage(f.deps,key,viewer,{},now)).items.map(v=>v.kind),['meetup']);
  await assert.rejects(teaDetail(f.deps,viewer,'business',shop.id,now),TeaUnavailable);
 });

test('NYC aliases resolve only public city listings with author identity and listing copy',async()=>{
  const f=fixture();
  f.activity(1,'club',{row:{city:'New York City',description:'Artist workshops'},owner:{full_name:'Club creator',avatar_url:'https://example.org/creator.jpg'}});
  f.activity(2,'event',{row:{city:'New York Mills'}});
  const page=await teaPage(f.deps,key,viewer,{city:'NYC'},now);
  assert.equal(page.items.length,1);
  assert.equal(page.items[0].creatorID, 'user-1');
  assert.equal(page.items[0].creatorName,'Club creator');
  assert.equal(page.items[0].creatorPhoto,'https://example.org/creator.jpg');
  assert.equal(page.items[0].summary,'Artist workshops');
});

test('mixed discovery excludes a past start without an end and keeps ongoing activities', async () => {
  const f = fixture();
  const future = new Date(now + 86400000).toISOString();
  f.activity(1, 'event', {row: {starts_at: old, ends_at: null}});
  f.activity(2, 'meetup', {row: {starts_at: old, ends_at: future}});
  f.activity(3, 'deal', {row: {expires_at: old}});
  const page = await teaPage(f.deps, key, viewer, {includePosts: true}, now);
  assert.deepEqual(page.items.map(item => item.kind), ['meetup']);
  assert.equal(page.items[0].endsAt, future);
});

test('a meetup and a deal leave discovery at the exact end time while existing links retain their history', async () => {
  const f = fixture();
  f.activity(1,'meetup',{row:{ends_at:schedule.endsAt,location_name:'Open Studio'}});
  f.activity(2,'deal',{row:{ends_at:schedule.endsAt, payment_model:'paid',
    prices:[{unit_amount:1500, currency:'USD', active:true, billing_period:'one_time'}]}});
  f.activity(3,'event',{row:{address:'Queens'}});
  f.activity(4,'club');
  const end = Date.parse(schedule.endsAt);
  const before = await teaPage(f.deps,key,viewer,{},end-1);
  assert.deepEqual(before.items.map(item => item.kind), ['club','offer','meetup']);
  assert.equal(before.items[1].collectionPrice,1500);
  assert.equal(before.items[2].locationName,'Open Studio');
  assert.equal(before.items[2].timeZone,schedule.timeZone);
  const after = await teaPage(f.deps,key,viewer,{},end);
  assert.deepEqual(after.items.map(item => item.kind), ['club']);
  const oldLinks = await teaNoteListings(f.deps,[id(1),id(2),id(3)],end);
  assert.equal(oldLinks.get(id(1)).entry.status,'ended');
  assert.equal(oldLinks.get(id(2)).entry.status,'expired');
  assert.equal((await teaDetail(f.deps,'activity',id(1),end)).item.status,'ended');
  assert.equal((await teaDetail(f.deps,'activity',id(2),end)).item.status,'expired');
});
