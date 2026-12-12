import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFileSync, readdirSync } from 'node:fs';
import { PGlite } from '@electric-sql/pglite';
import { citext } from '@electric-sql/pglite/contrib/citext';

const dir = new URL('../../supabase/migrations/', import.meta.url);
const migration = name => readFileSync(new URL(readdirSync(dir).find(s => s.endsWith('_' + name + '.sql')), dir), 'utf8').replaceAll('\r', '');

// Reuse the production table definitions, without loading any customer records.
function table(source, name) {
  const sql = migration(source);
  const definition = new RegExp('create table (?:if not exists )?public[.]' + name + ' *[(][\\s\\S]*?\\n[)];', 'i');
  const match = sql.match(definition);
  assert.ok(match, name);
  return match[0];
}

test('Meet profile previews survive the borough upgrade and track current visibility', async t => {
  const db = new PGlite({ extensions: { citext } });
  t.after(() => db.close());
  await db.exec(`
    create extension citext;
    create schema auth;
    create table auth.users(id uuid primary key);
    create table public.scanned_receipts(id uuid primary key);
    create role anon; create role authenticated; create role service_role bypassrls;
    ${table('captro_core','app_users')}
    ${table('captro_core','app_posts')}
    ${migration('supabase_primary_post_identity').split('do $$')[0]}
    create unique index canonical_post_id on public.app_posts(id);
    ${table('captro_operational','app_blocks')}
    ${table('captro_operational','app_media_assets')}
    ${table('captro_post_objects_and_scan_evidence','app_post_objects')}
    ${table('captro_post_objects_and_scan_evidence','app_post_attendance')}
    ${['app_purchasables','app_prices','app_booking_slots','app_purchases'].map(n => table('captro_commerce_entitlements',n)).join('\n')}
    ${table('aura_social_meetups','aura_meetup_joins')}
    grant usage on schema public to service_role;
    grant select on all tables in schema public to service_role;
    insert into app_users(id,username,bio) values ('a','aya','original bio'),('b','bia',''),('c','cia','');
    insert into app_posts(legacy_post_id,app_user_id,media,visibility) values
      ('old','a','["https://captro.test/old.jpg"]','public'),
      ('hidden','a','["https://captro.test/hidden.jpg"]','private');
  `);
  await db.exec(migration('captro_meet_rooms'));
  await db.exec(migration('captro_meetup_listing_lifecycle'));
  async function rpc(actor, action='read', data={}) {
    await db.exec('set role service_role');
    try {
      return (await db.query("select captro_meet($1,$2,$3::jsonb,'{}') as snapshot",
        [actor, action, JSON.stringify(data)])).rows[0].snapshot;
    } finally {
      await db.exec('reset role');
    }
  }
  const save = (patch={}) => rpc('a', 'profile_v2', { enrolled:true, photoIds:[], bio:'Sketching', ...patch });
  const legacy = () => rpc('a', 'profile', { borough:'Bronx', photoIds:['old'] });
  await legacy();
  await assert.rejects(save(), /MEET_FORBIDDEN/);
  await db.exec(migration('captro_meet_profile_preview'));
  for (const role of ['anon','authenticated']) {
    await db.exec('set role ' + role);
    await assert.rejects(db.query("select captro_meet_gallery('a','{}',null)"), /permission denied/);
    await assert.rejects(db.query("select captro_meet('a','read','{}','{}')"), /permission denied/);
    await assert.rejects(db.query('select * from app_meet_profiles'), /permission denied/);
    await db.exec('reset role');
  }

  await t.test('no synthetic profiles or boroughs, legacy saves preserve new fields', async () => {
    const old = (await rpc('b')).profiles[0];
    assert.equal(old.bio, 'original bio');
    assert.equal(old.previewId, 'old');
    assert.equal(old.borough, 'Bronx');
    assert.equal((await rpc('b','profile_v2',{enrolled:true,photoIds:[]})).me.borough,'');
    assert.equal((await db.query("select borough from app_meet_profiles where user_id='b'")).rows[0].borough,null);
    assert.equal((await rpc('c')).enrolled,false);
    assert.deepEqual((await rpc('c')).profiles.map(p=>p.id),['b','a']);
    await assert.rejects(rpc('a','profile_v2',{}),/MEET_FORBIDDEN/);
    await assert.rejects(rpc('a','profile',{enrolled:true}),/MEET_FORBIDDEN/);
    assert.equal((await rpc('a')).enrolled,true);
    await db.exec(`
      insert into app_media_assets(id,user_id,media_type,storage_provider,storage_key,public_url,upload_status,moderation_status,metadata)
        select 'img'||n,'a','image','images','key'||n,'https://imagedelivery.net/test/key'||n||'/public',
        'uploaded','approved','{"upload_context":"meet"}' from generate_series(1,7) n;
      insert into app_media_assets(id,user_id,media_type,storage_provider,storage_key,public_url,upload_status,moderation_status,metadata,duration_seconds)
        values('clip','a','video','stream','s1','https://videodelivery.net/s1/manifest/video.m3u8',
        'uploaded','approved','{"upload_context":"meet"}',14);
    `);
    const photos = ['media:img2','old','media:img1','media:img3','media:img5','media:img4'];
    const full = {photoIds:photos,videoId:'clip',previewId:'clip'};
    await save(full);
    const profile = (await rpc('b')).profiles[0];
    assert.deepEqual(profile.photos.map(p=>p.id),photos);
    assert.equal(profile.previewId,'clip');
    assert.equal(profile.video.durationSeconds,14);
    assert.equal(profile.bio,'Sketching');
    const revised = (await save({...full,previewId:photos[2]})).me;
    assert.equal(revised.previewId,photos[2]);
    assert.equal(revised.video.id,'clip');
    const oldClient = (await legacy()).me;
    assert.equal(oldClient.video.id,'clip');
    assert.equal(oldClient.bio,'Sketching');
    assert.equal(oldClient.previewId,'old');
    assert.equal((await db.query("select bio from app_users where id='a'")).rows[0].bio,'original bio');
    assert.equal((await db.query('select count(*)::int n from app_posts')).rows[0].n,2);
  });

  await t.test('reject forged, hidden, duplicate and oversize selections without changing the saved profile', async () => {
    await assert.rejects(save({photoIds:['hidden']}),/MEET_PHOTO/);
    await assert.rejects(save({photoIds:['media:clip']}),/MEET_PHOTO/);
    await assert.rejects(save({videoId:'img1'}),/MEET_VIDEO/);
    await assert.rejects(save({photoIds:['old','old']}),/MEET_PHOTO/);
    await assert.rejects(save({photoIds:Array.from({length:7},(_,i)=>'media:img'+(i+1))}),/MEET_PHOTO/);
    await assert.rejects(save({previewId:'old'}),/MEET_PREVIEW/);
    await assert.rejects(save({bio:'x'.repeat(281)}),/MEET_BIO/);
    assert.equal((await rpc('a')).me.previewId,'old');
  });

  await t.test('read-time revalidation, fallback on removal, old links and pending invitations', async () => {
    const selection = {photoIds:['media:img1','old'],videoId:'clip',previewId:'media:img1'};
    const id = crypto.randomUUID();
    await rpc('a','invite',{id,recipientId:'b',activity:'Sketch',place:'Library',address:'100 Main St, NY',startsAt:'2099-03-10T14:00:00Z'});
    await save(selection);
    for (const set of ["user_id='c'","moderation_status='pending_moderation'","upload_status='failed'",
      "metadata='{\"upload_context\":\"story\"}'","metadata='{\"upload_context\":\"home_post\"}'","legacy_post_id='hidden'"]) {
      await db.exec("update app_media_assets set " + set + " where id in ('img1','clip')");
      const result = await rpc('b');
      for (const peer of [result.profiles[0],result.invitations[0].peer]) {
        assert.equal(peer.previewId,'old');
        assert.deepEqual(peer.photos.map(p=>p.id),['old']);
        assert.equal(peer.video,null);
      }
      await assert.rejects(save(selection),/MEET_PHOTO/);
      await assert.rejects(save({videoId:'clip'}),/MEET_VIDEO/);
      await db.exec(`update app_media_assets set user_id='a', upload_status='uploaded', moderation_status='approved',
        metadata='{"upload_context":"meet"}', legacy_post_id=null where id in ('img1','clip')`);
    }
    await db.exec("update app_posts set visibility='private' where legacy_post_id='old'; delete from app_media_assets where id='img1'");
    assert.equal((await rpc('b')).profiles[0].previewId,'clip');
    await db.exec("update app_media_assets set duration_seconds=61 where id='clip'");
    await assert.rejects(save({videoId:'clip'}),/MEET_VIDEO/);
    await db.exec("delete from app_media_assets where id='clip'");
    const empty=(await rpc('b')).profiles[0];
    assert.deepEqual(empty.photos,[]);
    assert.equal(empty.video,null);
    assert.equal(empty.previewId,null);
    await db.exec("insert into app_blocks(id,blocker_id,blocked_id) values('1','a','b')");
    for (const actor of ['a','b']) {
      const view=await rpc(actor);
      assert.deepEqual(view.profiles,[]);
      assert.deepEqual(view.invitations,[]);
    }
    await db.exec("delete from app_blocks; update app_users set is_private=true where id='a'");
    await assert.rejects(save(),/MEET_PRIVATE/);
    assert.deepEqual((await rpc('b')).profiles,[]);
    await save({enrolled:false});
    assert.equal((await db.query('select status from app_meet_invitations where id=$1',[id])).rows[0].status,'withdrawn');
  });
});
