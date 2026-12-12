import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFile } from 'node:fs/promises';
import { Hono } from 'hono';
import { PGlite } from '@electric-sql/pglite';
import { mountMeet } from '../src/meet.ts';

const migration = new URL('../../supabase/migrations/20261212160401_captro_meet_rooms.sql', import.meta.url);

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
    create table app_blocks(blocker_id text, blocked_id text);
    grant select on all tables in schema public to service_role;
    insert into app_users(id,full_name,username) values ('a','Al','al'),('b','Bea','bea'),('c','Cam','cam');
    insert into app_posts(legacy_post_id,app_user_id,media,visibility) values
      ('pic','a','["https://captro.test/real.jpg"]','public'),('hidden','a','["https://captro.test/private.jpg"]','private'),
      ('movie','a','["https://captro.test/private.mp4"]','public'),('other','b','[{"url":"https://captro.test/b.jpg"}]','public');
  `);
  await db.exec(await readFile(migration, 'utf8'));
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
  mountMeet(app, {
    auth: (c, next) => c.req.header('test-actor') ? next() : c.json({}, 401),
    viewer: async c => c.req.header('test-actor'),
    blocked: async () => blocked,
    restriction: async () => null,
    limit: async () => null,
    screen: async c => allowed ? null : c.json({}, 503),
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
      method: !body ? 'GET' : path === '/profile' ? 'PUT' : 'POST',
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
