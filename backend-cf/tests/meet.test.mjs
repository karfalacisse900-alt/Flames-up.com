import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFile } from 'node:fs/promises';
import { Hono } from 'hono';
import { PGlite } from '@electric-sql/pglite';
import { mountMeet } from '../src/meet.ts';

const migration = new URL('../../supabase/migrations/20261212164337_captro_meet_rooms.sql', import.meta.url);

const previews = new URL('../../supabase/migrations/20261212174414_captro_meet_profile_preview.sql', import.meta.url);

test('Meet API and real Postgres permission and invitation transitions', async t => {
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec(`
    create role anon; create role authenticated; create role service_role bypassrls;
    create table app_users(id text primary key, metadata jsonb default '{}', avatar_url text, full_name text,
      username text, is_private bool default false, supabase_user_id uuid, bio text);
    create table app_posts(id uuid default gen_random_uuid() primary key, legacy_post_id text unique, app_user_id text,
      media jsonb, metadata jsonb default '{}', editor_data jsonb default '{}', status text default 'active',
      visibility text default 'public', post_type text default 'media', created_at timestamptz default now());
    create table app_purchasables(post_id uuid); create table app_post_objects(post_id uuid);
    create table app_media_assets(id text primary key, user_id text, legacy_post_id text, media_type text,
      storage_provider text,storage_key text,public_url text,duration_seconds double precision,
      upload_status text,moderation_status text,metadata jsonb);
    create table app_blocks(blocker_id text, blocked_id text);
    grant select on all tables in schema public to service_role;
    insert into app_users(id,full_name,username) values ('a','Al','al'),('b','Bea','bea'),('c','Cam','cam');
    insert into app_posts(legacy_post_id,app_user_id,media,visibility) values
      ('pic','a','["https://captro.test/real.jpg"]','public'),('hidden','a','["https://captro.test/private.jpg"]','private'),
      ('movie','a','["https://captro.test/private.mp4"]','public'),('other','b','[{"url":"https://captro.test/b.jpg"}]','public');
  `);
  await db.exec(await readFile(migration, 'utf8'));
  await db.exec(await readFile(previews, 'utf8'));
  for (const role of ['anon', 'authenticated']) {
    await db.exec('set role ' + role);
    await assert.rejects(db.query('select * from app_meet_profiles'), /permission denied/);
    await assert.rejects(db.query('select * from app_meet_invitations'), /permission denied/);
    await assert.rejects(db.query("select captro_meet('a','read','{}','{}')"), /permission denied/);
    await db.exec('reset role');
  }
  const app = new Hono();
  let blocked = new Set();
  let allowed = true;
  let restricted = false;
  let screened = '';
  mountMeet(app, {
    auth: (c, next) => c.req.header('test-actor') ? next() : c.json({}, 401),
    viewer: async c => c.req.header('test-actor'),
    blocked: async () => blocked,
    restriction: async c => restricted ? c.json({}, 403) : null,
    limit: async () => null,
    screen: async (c, text, surface) => {
      screened = surface;
      return allowed ? null : c.json({}, 503);
    },
    streamOrigin: async (_, key) => 'https://videodelivery.net/' + key,
    image: (_, url) => url,
    rpc: async (_, name, { p_actor, p_action, p_data, p_blocked }) => {
      assert.equal(name, 'captro_meet');
      await db.exec('set role service_role');
      try {
        const r = await db.query('select captro_meet($1, $2, $3::jsonb, $4::text[]) as result',
          [p_actor, p_action, JSON.stringify(p_data), p_blocked]);
        return r.rows[0].result;
      } finally { await db.exec('reset role'); }
    },
  });
  async function call(actor, path = '', body, status = 200) {
    const response = await app.request('/meet' + path, {
      method: !body ? 'GET' : path.startsWith('/profile') ? 'PUT' : 'POST',
      headers: { 'test-actor': actor, 'Content-Type': 'application/json' },
      body: body && JSON.stringify(body),
    });
    const result = await response.json();
    assert.equal(response.status, status, actor + ' ' + path + ' returned ' + response.status + ': ' + result.detail);
    if (status === 200) assert.equal(response.headers.get('cache-control'), 'private, no-store');
    return result;
  }
  const profile = (actor, borough, photo_ids = [], status) => call(actor, '/profile', { borough, photo_ids }, status);
  const invites = '/invitations';
  const id = crypto.randomUUID();
  const invite = {
    id, recipient_id: 'b', activity: 'Drawing', place: 'Public library',
    address: '476 5th Ave, New York, NY', starts_at: '2099-02-01T12:00:00Z', note: 'Bring pencils.',
  };
  const respond = (actor, action, revision, status, starts_at) =>
    call(actor, invites + '/' + id, { action, revision, starts_at }, status);
  const chat = invites + '/' + id + '/chat';
  await t.test('opt-in, real public photos only, permissions change on later reads', async () => {
    await call('', '', undefined, 401);
    assert.deepEqual((await call('a')).profiles, []);
    assert.deepEqual((await call('a')).availablePhotos.map(p => p.id), ['pic']);
    await profile('a', 'Fake', [], 422);
    for (const notAllowed of ['hidden', 'movie', 'other']) await profile('a', 'Queens', [notAllowed], 422);
    await profile('a', 'Queens', ['pic']);
    assert.deepEqual((await call('b')).profiles[0].photos, [{id:'pic',url:'https://captro.test/real.jpg'}]);
    await db.exec("update app_posts set visibility='private' where legacy_post_id='pic'");
    assert.deepEqual((await call('b')).profiles[0].photos, []);
    await call('a', invites, invite, 404);
    await db.exec("update app_users set is_private=true where id='b'");
    await profile('b', 'Bronx', [], 403);
    await db.exec("update app_users set is_private=false where id='b'");
    await profile('b', 'Bronx', ['other']);
    assert.equal((await call('a')).profiles[0].photos[0].id, 'other');
  });
  await t.test('a newly private account can leave without reappearing on return to public', async () => {
    assert.equal((await call('c')).enrolled, false);
    assert.equal((await profile('c', 'Manhattan')).enrolled, true);
    await db.exec("update app_users set is_private=true where id='c'");
    const hidden = await call('c');
    assert.equal(hidden.enrolled, true);
    assert.equal(hidden.me, null);
    const directory = await call('b');
    assert.ok(directory.profiles.every(p => p.id !== 'c' && !('enrolled' in p)));
    assert.equal((await profile('c', '')).enrolled, false);
    await db.exec("update app_users set is_private=false where id='c'");
    assert.equal((await call('c')).me, null);
    assert.ok((await call('a')).profiles.every(p => p.id !== 'c'));
  });
  await t.test('screening, venue and identity validation, idempotent retry', async () => {
    for (const invalid of [{address:'NYC'}, {place:'My apartment'}, {sender_id:'b'}, {starts_at:'2020-01-01T00:00:00Z'}]) {
      await call('a', invites, { ...invite, ...invalid }, 422);
    }
    allowed = false;
    await call('a', invites, invite, 503);
    assert.deepEqual((await call('b')).invitations, []);
    allowed = true;
    await call('a', invites, invite);
    assert.equal((await call('a', invites, invite)).invitations.length, 1);
    await call('b', invites, { ...invite, recipient_id:'a', id:crypto.randomUUID() }, 409);
    assert.deepEqual((await call('c')).invitations, []);
    await respond('c', 'accept', 0, 404);
    await respond('a', 'accept', 0, 403);
    await respond('b', 'withdraw', 0, 403);
    await call('b', chat, undefined, 404);
  });
  await t.test('suggestion switches respondent, acceptance gates chat, blocks apply both ways', async () => {
    const proposal = await respond('b', 'suggest', 0, 200, '2099-02-02T12:00:00Z');
    assert.equal(proposal.invitations[0].respondentId, 'a');
    await respond('a', 'accept', 0, 409);
    await respond('b', 'accept', 1, 403);
    assert.equal((await respond('a', 'accept', 1)).invitations[0].status, 'accepted');
    await respond('a', 'withdraw', 2, 409);
    assert.equal((await call('b', chat)).peerId, 'a');
    await call('c', chat, undefined, 404);
    await db.exec("insert into app_blocks values('b','a')");
    for (const actor of ['a','b']) {
      const home = await call(actor);
      assert.deepEqual(home.profiles, []);
      assert.deepEqual(home.invitations, []);
      await call(actor, chat, undefined, 404);
    }
    await db.exec('delete from app_blocks');
    blocked = new Set(['b']);
    await call('a', chat, undefined, 404);
    blocked = new Set();
  });
  await t.test('pass, withdrawal, opt out, no chat or implicit reactivation', async () => {
    for (const action of ['pass','withdraw','optout']) {
      const next = crypto.randomUUID();
      await call('a', invites, { ...invite, id: next });
      const path = invites + '/' + next;
      if (action === 'optout') {
        await profile('a', null);
        assert.deepEqual((await call('b')).invitations, []);
        await profile('a', 'Queens');
      } else {
        await call(action === 'pass' ? 'b' : 'a', path, { action, revision: 0 });
      }
      await call('b', path + '/chat', undefined, 404);
      await call('b', path, { action:'accept', revision:0 }, 409);
    }
  });
  await t.test('Meet editor uses owner-approved uploads and a single preview across every surface', async () => {
    const image = crypto.randomUUID(), video = crypto.randomUUID(), privateImage = crypto.randomUUID();
    const key = '1234567890abcdef1234567890abcdef';
    const videoUrl = 'https://videodelivery.net/' + key + '/manifest/video.m3u8';
    const imageUrl = 'https://imagedelivery.net/example/picture/public';
    await db.query(`insert into app_media_assets values
      ($1,'a',null,'image','images','picture',$2,null,'uploaded','approved','{"upload_context":"meet"}'),
      ($3,'a',null,'video','stream',$4,$5,14,'uploaded','approved','{"upload_context":"meet"}'),
      ($6,'a',null,'image','images','picture',$2,null,'uploaded','approved','{"upload_context":"story"}')`,
      [image,imageUrl,video,key,videoUrl,privateImage]);
    const save = (body, status) => call('a','/profile?version=2',body,status);
    const photo = 'media:' + image;
    const details = { enrolled:true, bio:'Sketch walks', photo_ids:[photo], video_id:video, preview_id:photo };
    for (const bad of [
      {enrolled:'true'}, {photo_ids:[photo,photo]}, {photo_ids:Array(7).fill(photo)},
      {video_id:'bad'}, {videoUrl:videoUrl}, {preview_id:'not-selected'}, {bio:'x'.repeat(281)},
      {photo_ids:['media:'+privateImage],preview_id:null}, {video_id:image}, {photo_ids:['media:'+video],preview_id:null},
    ]) await save({...details,...bad},422);
    await call('b','/profile',details,422);
    restricted = true;
    await save(details,403);
    restricted = false;
    allowed = false;
    await save(details,503);
    assert.equal(screened,'meet_bio');
    allowed = true;
    const me = (await save(details)).me;
    assert.equal('borough' in me,false);
    assert.equal(me.previewId,photo);
    assert.equal(me.bio,details.bio);
    assert.equal(me.video.id,video);
    assert.equal((await db.query("select count(*)::int as n from app_posts")).rows[0].n,4);
    const view = async () => (await call('b','?version=2')).profiles.find(profile=>profile.id==='a');
    const peer = await view();
    assert.deepEqual(peer.photos,[{id:photo,url:imageUrl}]);
    assert.equal(peer.previewId,photo);
    assert.equal(peer.video.durationSeconds,14);
    assert.equal(peer.video.url,videoUrl);
    assert.ok(peer.video.posterUrl.includes('/'+key+'/thumbnails/thumbnail.jpg'));
    assert.equal('storageKey' in peer.video,false);
    await save({...details,preview_id:video});
    assert.equal((await view()).previewId,video);
    const sent = await call('a', invites, {...invite,id:crypto.randomUUID()});
    const invitation = (await call('b','?version=2')).invitations.find(i=>i.status==='pending');
    assert.deepEqual(invitation.peer.video,peer.video);
    assert.equal(invitation.peer.previewId,video);
    await call('a',invites+'/'+sent.invitations.find(i=>i.status==='pending').id,{action:'withdraw',revision:0});
    const legacy = (await profile('a','Brooklyn',[photo])).me;
    assert.equal(legacy.borough,'Brooklyn');
    assert.equal(legacy.previewId,video);
    assert.equal(legacy.video.id,video);
    await db.query("update app_media_assets set moderation_status='rejected' where id=$1",[video]);
    assert.equal((await view()).video,null);
    assert.equal((await view()).previewId,photo);
    await save(details,422);
    await db.query("update app_media_assets set moderation_status='approved' where id=$1",[video]);
    await save({enrolled:true,bio:'Video only',photoIds:[],videoId:video});
    assert.equal((await view()).previewId,video);
    await save({enrolled:true,bio:'Bio only',photoIds:[]});
    assert.equal((await view()).video,null);
    assert.equal((await view()).previewId,null);
    restricted = true;
    assert.equal((await save({enrolled:false})).enrolled,false);
    restricted = false;
    assert.equal(await view(),undefined);
    await profile('a','Queens');
  });
  await t.test('current permissions and time still gate old invitations', async () => {
    const old = crypto.randomUUID();
    await call('a', invites, { ...invite, id: old });
    await db.exec("update app_users set is_private=true where id='a'");
    assert.deepEqual((await call('b')).invitations, []);
    await call('b', invites + '/' + old, { action:'accept', revision:0 }, 404);
    await db.exec("update app_users set is_private=false,metadata='{\"status\":\"deletion_pending\"}' where id='a'");
    await call('a', '', undefined, 403);
    assert.deepEqual((await call('b')).profiles, []);
    await db.exec("update app_users set metadata='{}' where id='a'");
    await db.exec("update app_meet_invitations set starts_at=now()-interval '1 minute' where status='pending'");
    assert.ok((await call('b')).invitations.every(i => i.id !== old));
    await call('b', invites + '/' + old, { action:'accept', revision:0 }, 422);
    await call('a', invites, { ...invite, id:crypto.randomUUID() });
    await db.exec("delete from app_users where id='a'");
    assert.equal((await db.query('select * from app_meet_invitations')).rows.length, 0);
  });
});
