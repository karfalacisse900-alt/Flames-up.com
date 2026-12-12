import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFile } from 'node:fs/promises';
import { PGlite } from '@electric-sql/pglite';

const migration = new URL('../../supabase/migrations/20261212164337_captro_meet_rooms.sql', import.meta.url);

const retirement = new URL('../../supabase/migrations/20261212195020_retire_captro_meet.sql', import.meta.url);

test('Meet retirement preserves historical data, unrelated chats and scheduled Meetups while allowing account cleanup', async t => {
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
    create table app_messages(id text primary key, sender_id text, recipient_id text, body text);
    grant select on all tables in schema public to service_role;
    insert into app_users(id,full_name,username) values ('a','Al','al'),('b','Bea','bea'),('c','Cam','cam');
    insert into app_posts(legacy_post_id,app_user_id,post_type) values ('outing','b','meetup');
    insert into app_messages values ('chat','a','b','Existing conversation');
  `);
  await db.exec(await readFile(migration, 'utf8'));
  await db.exec(`
    insert into app_meet_profiles(user_id,borough) values ('a','Queens'), ('b','Bronx');
    insert into app_meet_invitations(id,sender_id,recipient_id,respondent_id,activity,place,address,starts_at,status) values
      (gen_random_uuid(),'a','b','b','Sketch','Library','476 Fifth Ave',now()+interval '1 day','accepted'),
      (gen_random_uuid(),'b','a','a','Walk','Public park','1 Green Street',now()+interval '1 day','pending'),
      (gen_random_uuid(),'b','c','c','Read','Library','476 Fifth Ave',now()+interval '1 day','passed');
  `);
  await db.exec(await readFile(retirement, 'utf8'));
  const rows = async sql => (await db.query(sql)).rows;
  const denied = sql => assert.rejects(db.query(sql), /permission denied/);
  assert.deepEqual(await rows("select proname from pg_proc where proname in ('captro_meet','captro_meet_visible','captro_meet_photos','captro_meet_gallery')"), []);
  assert.deepEqual(await rows('select borough from app_meet_profiles order by user_id'), [{borough:'Queens'}, {borough:'Bronx'}]);
  assert.deepEqual(await rows('select status from app_meet_invitations order by status'), [{status:'accepted'},{status:'passed'},{status:'pending'}]);

  for (const role of ['anon', 'authenticated', 'service_role']) {
    await db.exec('set role ' + role);
    await denied('select borough,photo_ids from app_meet_profiles');
    await denied('select id,place,address,note from app_meet_invitations');
    await denied("insert into app_meet_profiles(user_id,borough) values ('c','Queens')");
    await denied("update app_meet_invitations set status='passed'");
    if (role !== 'service_role') {
      await denied('select user_id from app_meet_profiles');
      await denied('select sender_id,recipient_id from app_meet_invitations');
      await denied('delete from app_meet_invitations');
      await denied('delete from app_meet_profiles');
    }
    await db.exec('reset role');
  }

  // Exercise the same column filters and return=minimal deletes as account erasure.
  await db.exec(`
    set role service_role;
    delete from app_meet_invitations where sender_id='a';
    delete from app_meet_invitations where recipient_id='a';
    delete from app_meet_profiles where user_id='a';
    reset role;
  `);
  assert.deepEqual(await rows('select user_id from app_meet_profiles'), [{user_id:'b'}]);
  assert.deepEqual(await rows('select sender_id,recipient_id from app_meet_invitations'), [{sender_id:'b',recipient_id:'c'}]);
  assert.deepEqual(await rows('select body from app_messages'), [{body:'Existing conversation'}]);
  assert.deepEqual(await rows('select post_type from app_posts'), [{post_type:'meetup'}]);
  await db.exec("delete from app_users where id='b'");
  assert.deepEqual(await rows('select * from app_meet_profiles'), []);
  assert.deepEqual(await rows('select * from app_meet_invitations'), []);
});
