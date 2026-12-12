import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { PGlite } from '@electric-sql/pglite';
import { discoverableListing, hasStreetAddress, listingState, validateListingSchedule } from '../src/listing-lifecycle.ts';
import { validateCreatorEvent } from '../src/post-objects.ts';
import { validateCommerceInput } from '../src/commerce.ts';

const start = '2027-06-01T17:00:00.000Z';
const end = '2027-06-01T18:00:00.000Z';
const now = Date.parse(start) - 1000;
const event = { startsAt: start, endsAt: end, address: '100 Main Street, Queens, NY', timeZone: 'America/New_York' };

test('meetups require a numbered venue address and precise, ordered dates', () => {
  for (const address of ['NYC', 'Brooklyn', '11217', 'Bryant Park', 'Queens Library', '123 Main Street', 'NYC, NY']) {
    assert.equal(hasStreetAddress(address), false);
    assert.throws(() => validateListingSchedule('meetup', { ...event, address }, undefined, now), /address/);
  }
  assert.equal(hasStreetAddress('47-22 31st Ave', 'Queens'), true);
  assert.equal(hasStreetAddress('217 Broadway, New York, NY'), true);
  for (const patch of [{endsAt:null}, {startsAt:null}, {timeZone:'Wrong'}, {endsAt:start}, {venueName:'My home'}]) {
    assert.throws(() => validateListingSchedule('meetup', {...event, ...patch}, undefined, now));
  }
  const normalized = validateCreatorEvent({starts_at:start, ends_at:end, time_zone:event.timeZone, address:event.address});
  const {purchasable} = validateCommerceInput({content_type:'meetup', time_zone:event.timeZone},
    {title:'Picnic', postType:'meetup', description:'', visibility:'public'});
  validateListingSchedule('meetup', normalized, purchasable, now);
  assert.equal(purchasable.address,event.address);
  assert.equal(purchasable.ends_at, end);
  assert.throws(() => validateListingSchedule('meetup', normalized, {...purchasable, address:'100 Wrong St, New York'}, now));
  assert.throws(() => validateListingSchedule('meetup', normalized, undefined, Date.parse(end)));
  assert.throws(() => validateListingSchedule('deal', undefined, {content_type:'deal', timezone:event.timeZone}, now));
  assert.throws(() => validateCommerceInput({content_type:'deal', ends_at:'2028-12-01'}, {title:'Deal', postType:'deal'}));
  assert.throws(() => validateCreatorEvent({...event, startsAt:'2027-02-31T00:00:00Z'}));
});

test('discovery respects exact deadlines across commerce and legacy posts while clubs and ordinary notes stay visible', () => {
  for (const type of ['meetup','event','deal','offer','booking','reservation']) {
    const commerce = { ...event, contentType:type, status:'active' };
    for (const post of [{post_type:type, detail:{event}}, {post_type:type, detail:{commerce}}]) {
      assert.equal(discoverableListing(post, Date.parse(end)-1), true);
      assert.equal(discoverableListing(post, Date.parse(end)), false);
    }
    assert.equal(listingState(type, {...event,endsAt:null},now), 'incomplete');
  }
  assert.equal(discoverableListing({post_type:'meetup', detail:{event:{...event,address:'NYC'}}},now),false);
  for (const type of ['club','note','general']) assert.equal(discoverableListing({post_type:type},now),true);
});

test('legacy migration keeps original links, schedule, audience, replies, price records and history, and repairs without a second listing', async () => {
  const db = new PGlite();
  try {
    await db.exec(`
      create role anon; create role authenticated;
      create table app_posts(id int primary key, post_type text, visibility text default 'public', metadata jsonb default '{}');
      create table app_purchasables(id int primary key, post_id int unique references app_posts,
        content_type text, starts_at timestamptz, ends_at timestamptz, expires_at timestamptz, timezone text,
        address text, location_name text, city text, updated_at timestamptz);
      create table app_post_objects(post_id int references app_posts, kind text, public_data jsonb);
      create table app_post_attendance(post_id int references app_posts);
      create table app_purchases(post_id int references app_posts, status text, total_amount int);
      create table app_prices(purchasable_id int references app_purchasables, unit_amount int);
      create table app_comments(post_id int references app_posts, content text);
      create table aura_meetup_joins(post_id int references app_posts, status text);
      insert into app_posts(id,post_type,visibility,metadata) values
        (1,'event','private','{"moderation_status":"approved"}'),(2,'event','public','{}'),
        (3,'deal','public','{}'),(4,'club','public','{}'),(5,'event','public','{"creator_event":{"address":"99 Main St, Brooklyn"}}'),
        (6,'event','public','{"creator_event":{"startsAt":"2099-06-01T12:00:00Z","endsAt":"2099-06-01T13:00:00Z","address":"9 Park Ave, New York"}}'),
        (7,'event','public','{"creator_event":{"startsAt":"2099-02-31T15:00:00Z"}}');
      insert into app_purchasables(id,post_id,content_type,starts_at,ends_at,timezone,location_name,address) values
        (100,1,'event','2022-03-01T10:00:00Z','2022-03-01T13:00:00Z','America/New_York','Park','123 Main St, Queens'),
        (200,2,'event','2099-03-01T10:00:00Z','2099-03-01T13:00:00Z','America/New_York','Museum',null),
        (300,3,'deal',null,'2022-03-01T13:00:00Z',null,null,null),
        (400,4,'club',null,null,null,null,null),
        (600,6,'event',null,null,null,null,null),
        (700,7,'event',null,null,null,null,null);
      insert into app_purchases values(1,'confirmed',0),(3,'approval_pending',0);
      insert into app_prices values(100,1300),(200,0);
      insert into app_comments values(1,'original reply');
    `);
    await db.exec(readFileSync(new URL('../../supabase/migrations/20261212164345_captro_meetup_listing_lifecycle.sql', import.meta.url),'utf8'));
    const {rows} = await db.query('select * from app_posts order by id');
    assert.equal(rows[0].post_type,'meetup');
    assert.equal(rows[0].visibility,'private');
    assert.equal(rows[0].metadata.moderation_status,'approved');
    assert.equal(rows[0].metadata.creator_event.address,'123 Main St, Queens');
    assert.equal(Date.parse(rows[0].metadata.creator_event.startsAt),Date.parse('2022-03-01T10:00:00Z'));
    assert.equal(rows[1].metadata.creator_event.address,undefined);
    assert.equal(rows[4].metadata.creator_event.address,'99 Main St, Brooklyn');
    assert.equal(rows[4].metadata.creator_event.startsAt,undefined);
    const restored = (await db.query('select starts_at,ends_at,address from app_purchasables where id=600')).rows[0];
    assert.equal(restored.address,'9 Park Ave, New York');
    assert.equal(restored.starts_at.toISOString(),'2099-06-01T12:00:00.000Z');
    assert.equal(restored.ends_at.toISOString(),'2099-06-01T13:00:00.000Z');
    assert.equal((await db.query('select starts_at from app_purchasables where id=700')).rows[0].starts_at,null);
    assert.equal((await db.query('select content from app_comments where post_id=1')).rows[0].content,'original reply');
    assert.equal((await db.query('select unit_amount from app_prices where purchasable_id=100')).rows[0].unit_amount,1300);
    await assert.rejects(db.exec('insert into app_post_attendance values(1)'),/CAPTRO_ITEM_EXPIRED/);
    await assert.rejects(db.exec("insert into app_purchases values(2,'confirmed',0)"),/CAPTRO_ITEM_UNAVAILABLE/);
    await assert.rejects(db.exec("insert into app_purchases values(3,'confirmed',0)"),/CAPTRO_ITEM_EXPIRED/);
    await assert.rejects(db.exec("update app_purchases set status='confirmed' where post_id=3"),/CAPTRO_ITEM_EXPIRED/);
    await db.exec("update app_purchases set status='cancelled' where post_id=1");
    await db.exec("insert into app_purchases values(4,'confirmed',0)");
    await db.exec(`update app_posts set metadata=jsonb_set(metadata, '{creator_event,address}', '"1 Main St, Brooklyn"') where id=2`);
    await db.exec("insert into app_purchases values(2,'confirmed',0)");
    const {rows: repaired} = await db.query('select id,content_type,address from app_purchasables where post_id=2');
    assert.deepEqual(repaired,[{id:200,content_type:'meetup',address:'1 Main St, Brooklyn'}]);
  } finally { await db.close(); }
});
