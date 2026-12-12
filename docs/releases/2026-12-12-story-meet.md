# Captro Story music and Meet rollout - 2026-12-12

The [API release](https://github.com/karfalacisse900-alt/Flames-up.com/actions/runs/48999340303) used commit `80400a6aed22a82d4ab82df88ab5916765a756ef` on `release/story-meet-api-1212`. For the next API release, preserve that branch's Notes moderation fallback. The iOS source for [the TestFlight run](https://github.com/karfalacisse900-alt/Flames-up.com/actions/runs/48998517833) is `0efe9947`. It uses a different backend baseline.

Cloudflare reported `e4770c43-730a-4a6e-be23-c1e933678e84` at 100% traffic. The previous version was `7ce0ba6d-d34d-49a2-86d9-d6292da82c41`. The isolated runner passed all 495 checks, verified a moderated Note publish and retry, and checked Meet opt-in, address rejection and invitation acceptance before chat with two disposable accounts. The shared staging authentication endpoint returned HTTP 526, so the release used a schema-only Supabase instance on the runner. Production checks verified both public Notes feeds and denial of anonymous access to the Meet directory and chat.

Supabase recorded `20261212164337_captro_meet_rooms` and `20261212164345_captro_meetup_listing_lifecycle`. Use those timestamps for subsequent schema comparisons. The production transaction surrounded the listing migration with the guards below. Two Event posts and their two listings kept their IDs. One missing address remained unset. The five triggers were enabled. Meet tables are private and the app roles cannot execute the service functions.

## Recovery

For an API rollback, first check the live version still matches this release. Restore the previous Cloudflare version and recheck public Notes access and anonymous denials. Leave the additive tables, deadline checks and private invitations intact. The previous API supports the Meetup type. A data rollback is usually unnecessary.

The one-time rollback metadata is in `captro_rollback_1212` outside the exposed schemas. It records only IDs, field presence, type and a change digest. Deleting an original record also removes its rollback metadata. The optional script below stops on schedule edits. Test it against a copy before any future rollback. It does not re-create or delete any posts.

<details><summary>Optional one-time data recovery script</summary>

```sql
-- Run only with the previous Worker restored and after review of any changes.
-- Restore only the original rows if their scheduling fields are still unchanged.
begin;
set local lock_timeout='3s';
lock table public.app_posts,public.app_purchasables in share row exclusive mode;
do $$ begin
 if exists(select 1 from captro_rollback_1212.posts r join public.app_posts p using(id)
  where p.post_type is distinct from 'meetup' or r.applied_digest is distinct from md5((p.metadata->'creator_event')::text))
 or exists(select 1 from captro_rollback_1212.listings r join public.app_purchasables l using(id)
  where l.content_type is distinct from 'meetup' or r.applied_digest is distinct from md5(jsonb_build_array(l.starts_at at time zone 'UTC',l.ends_at at time zone 'UTC',l.timezone,l.location_name,l.address,l.city)::text))
 then raise exception 'Listing changed since migration. Stop and review it manually.'; end if;
end $$;
drop trigger captro_sync_meetup_details on public.app_posts;
update public.app_posts p set post_type=r.old_type,
 metadata=case when r.original_keys is null then p.metadata-'creator_event'
 else jsonb_set(p.metadata,'{creator_event}',coalesce((select jsonb_object_agg(key,value) from jsonb_each(p.metadata->'creator_event') where key=any(r.original_keys)),'{}'::jsonb)) end
 from captro_rollback_1212.posts r where p.id=r.id;
update public.app_purchasables l set content_type=r.old_type,
 starts_at=case when 'starts_at'=any(r.original_keys) then l.starts_at end,
 ends_at=case when 'ends_at'=any(r.original_keys) then l.ends_at end,
 timezone=case when 'timezone'=any(r.original_keys) then l.timezone end,
 location_name=case when 'location_name'=any(r.original_keys) then l.location_name end,
 address=case when 'address'=any(r.original_keys) then l.address end,
 city=case when 'city'=any(r.original_keys) then l.city end
 from captro_rollback_1212.listings r where l.id=r.id;
-- Keep private Meet rows and deadline protections. Do not destroy history.
commit;
```

</details>

<details><summary>Guards used in the original production transaction</summary>

```sql
set local lock_timeout = '3s';
set local statement_timeout = '18s';
-- Keep only original kinds and key presence. No locations, dates, content or user records.
create schema captro_rollback_1212;
revoke all on schema captro_rollback_1212 from public,anon,authenticated,service_role;
create table captro_rollback_1212.posts (
 id uuid primary key references public.app_posts(id) on delete cascade, old_type text not null,
 original_keys text[], applied_digest text
);
create table captro_rollback_1212.listings (
 id uuid primary key references public.app_purchasables(id) on delete cascade, old_type text not null,
 original_keys text[] not null, applied_digest text
);
revoke all on captro_rollback_1212.posts,captro_rollback_1212.listings from public,anon,authenticated,service_role;
alter table captro_rollback_1212.posts enable row level security;
alter table captro_rollback_1212.listings enable row level security;
insert into captro_rollback_1212.posts(id,old_type,original_keys)
 select p.id, p.post_type, case when p.metadata ? 'creator_event' then array(select jsonb_object_keys(p.metadata->'creator_event')) end
 from public.app_posts p where p.post_type in ('meetup','event') or exists (select 1 from public.app_purchasables l where l.post_id=p.id and l.content_type in ('event','meetup'))
 or exists (select 1 from public.app_post_objects o where o.post_id=p.id and o.kind='event') for update;
insert into captro_rollback_1212.listings(id,old_type,original_keys)
 select l.id,l.content_type,array(select jsonb_object_keys(jsonb_strip_nulls(to_jsonb(l)))) from public.app_purchasables l where l.content_type in ('event','meetup') for update;

-- 20261212164345_captro_meetup_listing_lifecycle.sql ran here

update captro_rollback_1212.posts r set applied_digest=md5((p.metadata->'creator_event')::text)
 from public.app_posts p where p.id=r.id and p.post_type='meetup';
update captro_rollback_1212.listings r set applied_digest=md5(jsonb_build_array(l.starts_at at time zone 'UTC',l.ends_at at time zone 'UTC',l.timezone,l.location_name,l.address,l.city)::text)
 from public.app_purchasables l where l.id=r.id and l.content_type='meetup';
do $$ begin
 if exists(select 1 from captro_rollback_1212.posts where applied_digest is null) or exists(select 1 from captro_rollback_1212.listings where applied_digest is null)
 or exists(select 1 from public.app_posts where post_type='event') or exists(select 1 from public.app_purchasables where content_type='event')
 then raise exception 'incomplete conversion'; end if;
end $$;
```

</details>
