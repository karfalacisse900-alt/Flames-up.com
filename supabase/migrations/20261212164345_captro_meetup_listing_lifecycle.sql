-- Keep post/listing IDs, every relationship, prices and issued entitlements.
-- Imported ticket objects retain their issuer's internal kind and private data.
-- Both the old and new API can read post_type = 'meetup'.
update public.app_purchasables
   set content_type = 'meetup'
 where content_type = 'event';

-- A few clients wrote the reverse: the listing lacks fields known to the
-- post. Backfill missing fields only, and quarantine malformed schedules by
-- leaving them incomplete instead of aborting or assigning a synthetic date.
create function pg_temp.captro_listing_instant(value text) returns timestamptz
language plpgsql security invoker set search_path = '' as $$
begin
  if value ~ '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)$' then
    return value::timestamptz;
  end if;
  return null;
exception when invalid_datetime_format or datetime_field_overflow or invalid_time_zone_displacement_value then
  return null;
end $$;
with restored as (
  select l.id, p.metadata->'creator_event' as details, p.metadata->'place' as place,
    coalesce(l.starts_at, pg_temp.captro_listing_instant(p.metadata#>>'{creator_event,startsAt}')) as begins,
    coalesce(l.ends_at, pg_temp.captro_listing_instant(p.metadata#>>'{creator_event,endsAt}')) as finishes
  from public.app_purchasables l join public.app_posts p on p.id=l.post_id
  where l.content_type='meetup' and (p.metadata ? 'creator_event' or p.metadata ? 'place')
)
update public.app_purchasables l
   set starts_at=case when r.finishes<=r.begins then l.starts_at else r.begins end,
       ends_at=case when r.finishes<=r.begins then l.ends_at else r.finishes end,
       timezone=coalesce(l.timezone,r.details->>'timeZone'),
       location_name=coalesce(l.location_name,r.details->>'venueName',nullif(r.place->>'name','')),
       address=coalesce(l.address,r.details->>'address',nullif(r.place->>'formatted_address','')),
       city=coalesce(l.city,r.details->>'city',nullif(r.place->>'city',''))
  from restored r where l.id=r.id;
drop function pg_temp.captro_listing_instant(text);

-- Some old posts stored the schedule only on the listing. Copy known fields
-- into the author's editor without fabricating a date, location or time zone.
-- Never copy a user's profile location into a post.
with facts as (
  select p.id, jsonb_strip_nulls(jsonb_build_object(
    'startsAt', l.starts_at, 'endsAt', coalesce(l.ends_at,l.expires_at),
    'timeZone', l.timezone, 'venueName', coalesce(l.location_name,nullif(p.metadata#>>'{place,name}','')),
    'address', coalesce(l.address,nullif(p.metadata#>>'{place,formatted_address}','')),
    'city', coalesce(l.city,nullif(p.metadata#>>'{place,city}',''))
  )) as known, coalesce(p.metadata->'creator_event','{}'::jsonb) as existing
  from public.app_posts p
  left join public.app_purchasables l on l.post_id = p.id and l.content_type = 'meetup'
  where p.post_type in ('event','meetup') or l.id is not null
     or exists (select 1 from public.app_post_objects o where o.post_id=p.id and o.kind='event')
)
update public.app_posts p
   set post_type='meetup', metadata=jsonb_set(p.metadata, '{creator_event}',
         '{"attendanceEnabled":false}'::jsonb || f.known ||
         case when jsonb_typeof(f.existing)='object' then f.existing else '{}'::jsonb end)
  from facts f where p.id=f.id;

-- A creator's address/date repair through the existing endpoint must update
-- both read paths in one transaction. Keep the original prices and inventory.
create function public.captro_sync_meetup_details() returns trigger
language plpgsql security invoker set search_path = '' as $$
declare
  details jsonb := new.metadata->'creator_event';
begin
  if new.post_type <> 'meetup' or details is null then return new; end if;
  update public.app_purchasables
     set starts_at=(details->>'startsAt')::timestamptz,
         ends_at=(details->>'endsAt')::timestamptz,
         timezone=details->>'timeZone', location_name=details->>'venueName',
         address=details->>'address', city=details->>'city', updated_at=now()
   where post_id=new.id and content_type='meetup';
  return new;
end $$;
revoke all on function public.captro_sync_meetup_details() from public, anon, authenticated;
create trigger captro_sync_meetup_details after update of metadata on public.app_posts
for each row when ((old.metadata->'creator_event') is distinct from (new.metadata->'creator_event'))
execute function public.captro_sync_meetup_details();

-- Catch requests that crossed the deadline between the API check and commit.
-- Do not block refunds, cancellations, support or paid reconciliation.
create function public.captro_check_listing_deadline() returns trigger
language plpgsql security invoker set search_path = '' as $$
declare
  listing public.app_purchasables%rowtype;
  details jsonb;
  kind text;
  deadline timestamptz;
begin
  select * into listing from public.app_purchasables where post_id=new.post_id;
  if found then
    kind := listing.content_type;
    if kind in ('club','group') then return new; end if;
    deadline := least(listing.ends_at,listing.expires_at);
    if kind in ('meetup','event') and
       (listing.starts_at is null or nullif(trim(listing.address),'') is null) then
      raise exception 'CAPTRO_ITEM_UNAVAILABLE' using errcode='23514';
    end if;
  else
    select p.post_type,coalesce(o.public_data,p.metadata->'creator_event')
      into kind,details from public.app_posts p
      left join public.app_post_objects o on o.post_id=p.id and o.kind='event'
      where p.id=new.post_id;
    if kind not in ('event','meetup','concert','show','party','ticket','access_pass','deal','offer','local_offer','reservation','booking')
      then return new; end if;
    deadline := least((details->>'endsAt')::timestamptz,(details->>'expiresAt')::timestamptz);
  end if;
  if deadline is null or deadline <= clock_timestamp() then
    raise exception 'CAPTRO_ITEM_EXPIRED' using errcode='23514';
  end if;
  return new;
end $$;
revoke all on function public.captro_check_listing_deadline() from public, anon, authenticated;
create trigger captro_attendance_deadline before insert on public.app_post_attendance
  for each row execute function public.captro_check_listing_deadline();
create trigger captro_claim_deadline before insert on public.app_purchases
  for each row when (new.total_amount=0)
  execute function public.captro_check_listing_deadline();
create trigger captro_approval_deadline before update of status on public.app_purchases
  for each row when (old.status='approval_pending' and new.status='confirmed' and new.total_amount=0)
  execute function public.captro_check_listing_deadline();
do $$
begin
  if to_regclass('public.aura_meetup_joins') is not null then
    create trigger captro_legacy_join_deadline before insert or update of status on public.aura_meetup_joins
      for each row when (new.status='confirmed')
      execute function public.captro_check_listing_deadline();
  end if;
end $$;
