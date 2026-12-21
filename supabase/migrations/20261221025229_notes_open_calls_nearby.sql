begin;

-- App post IDs keep existing moderation, reporting, erasure and /post links.
-- No legacy row is rewritten or reclassified.
alter table public.app_posts add column notes_call jsonb;
create unique index notes_call_retry on public.app_posts
  (app_user_id, (metadata->>'client_request_id')) where post_type='open_call' and notes_call is not null;
create index notes_public_activity_time on public.app_posts (created_at desc, id desc)
  where visibility='public' and status='active' and post_type in ('club','meetup','open_call');

create function public.captro_notes_city(city text, region text)
returns text language sql immutable security invoker set search_path='' as $$
  select case when lower(trim(region)) in ('ny','new york') and lower(trim(city)) in
    ('nyc','new york','new york city','manhattan','bronx','the bronx','queens','brooklyn','staten island')
    then 'nyc' else lower(trim(city)) || '/' || lower(trim(region)) end
$$;

-- Older gatherings can carry the schedule on the linked object or post.
-- A malformed historical date must never prevent the rest of Notes loading.
create function public.captro_notes_end(schedule jsonb) returns timestamptz
language plpgsql stable strict security invoker set search_path='' as $$
declare
  starts timestamptz := null;
  ends timestamptz := null;
begin
  starts := coalesce(schedule->>'startsAt',schedule->>'starts_at')::timestamptz;
  ends := coalesce(schedule->>'endsAt',schedule->>'ends_at')::timestamptz;
  if starts is null or ends is null or starts>=ends then return null; end if;
  return least(ends,coalesce(schedule->>'expiresAt',schedule->>'expires_at')::timestamptz);
exception when data_exception then return null;
end $$;

-- A short-lived, viewer-bound cursor carries the score boundary. The origin is
-- read-only request data. Only the selected post's MapKit result participates.
create function public.captro_notes_discovery(
  p_viewer text, p_kind text, p_area jsonb, p_radius double precision, p_snapshot timestamptz,
  p_lane integer, p_rank timestamptz, p_id uuid, p_source text
) returns jsonb language sql stable security invoker set search_path='' as $$
with candidates as (
  select n.id, 'note' as source, 'note' as kind, n.created_at as at_time, null::jsonb as place
  from public.app_tea_conversations n join public.app_users u on u.id=n.author_id
  where p_kind='all' and p_area is null and n.status='active' and n.created_at<=p_snapshot
    and u.is_private=false and public.captro_tea_author_visible(p_viewer,n.author_id)
  union all
  select coalesce(a.id,p.id),case when a.id is null then 'post' else 'activity' end,
    kind.value,coalesce(a.created_at,p.created_at),p.metadata->'place'
  from public.app_posts p
  join public.app_users u on u.id=p.app_user_id and u.supabase_user_id=p.user_id
  left join public.app_purchasables a on a.post_id=p.id
  left join public.app_post_objects o on o.post_id=p.id and o.kind='event'
  cross join lateral (select case
    when p.post_type='open_call' and a.id is null and p.notes_call is not null then 'open_call'
    when coalesce(a.content_type,p.post_type) in ('club','group') then 'club'
    when coalesce(a.content_type,p.post_type) in ('meetup','event','party','ticket','access_pass','concert','show') then 'meetup'
    when a.id is null and o.post_id is not null then 'meetup'
    end as value) kind
  where p.status='active' and p.visibility='public' and u.is_private=false
    and coalesce(a.created_at,p.created_at)<=p_snapshot
    and kind.value is not null and (p_kind='all' or kind.value=p_kind)
    and p.post_type not in ('deal','offer','local_offer')
    and (a.id is not null or kind.value<>'meetup' or
      (nullif(trim(coalesce(o.public_data,p.metadata->'creator_event')->>'address'),'') is not null
       and public.captro_notes_end(coalesce(o.public_data,p.metadata->'creator_event'))>now()))
    and (p.metadata->>'removed_at') is null and (p.metadata->>'discover_blocked_at') is null
    and coalesce(p.metadata->>'moderation_status','approved')='approved'
    and coalesce(p.editor_data#>>'{moderation,status}','approved')='approved'
    and (a.id is null or (a.creator_id=p.user_id and a.creator_app_user_id=p.app_user_id
      and a.visibility='public' and a.audience in ('anyone','approval') and a.status in ('active','sold_out')
      and (a.expires_at is null or a.expires_at>now())
      and (kind.value='club' or (a.starts_at is not null and coalesce(a.ends_at,a.expires_at)>greatest(now(),a.starts_at)
        and nullif(trim(a.address),'') is not null))))
    and (kind.value<>'open_call' or ((p.notes_call->>'spots')::int>0 and (p.notes_call->>'deadline')::timestamptz>now()))
    and public.captro_tea_author_visible(p_viewer,p.app_user_id)
), located as (
  select c.*, case when p_area is not null and place->>'provider'='apple_mapkit'
    and nullif(place->>'id','') is not null and jsonb_typeof(place->'lat')='number'
    and jsonb_typeof(place->'lng')='number' and (place->>'lat')::float8 between -90 and 90
    and (place->>'lng')::float8 between -180 and 180 then
    12742 * asin(sqrt(least(1.0,
      power(sin(radians((place->>'lat')::float8-(p_area->>'lat')::float8)/2),2)
      +cos(radians((p_area->>'lat')::float8))*cos(radians((place->>'lat')::float8))
      *power(sin(radians((place->>'lng')::float8-(p_area->>'lng')::float8)/2),2)))) end as km
  from candidates c
), ranked as (
  select *, case when km>p_radius then 1 else 0 end as lane,
    at_time - coalesce(km,0)*interval '4 hours' as rank_at
  from located where p_area is null or km<=p_radius or
    -- Only supplement a local result set smaller than a full page.
    (km is not null and (select count(*) from (select 1 from located where km<=p_radius limit 20) nearby)<20
      and nullif(place->>'city','') is not null
      and public.captro_notes_city(place->>'city',place->>'region') =
          public.captro_notes_city(p_area->>'city',p_area->>'region'))
), page as (
  select * from ranked where p_rank is null or lane>p_lane
    or (lane=p_lane and (rank_at,id,source)<(p_rank,p_id,p_source))
  order by lane,rank_at desc,id desc,source desc limit 21
)
select coalesce(jsonb_agg(jsonb_build_object(
  'id',q.id,'source',q.source,'kind',q.kind,'lane',q.lane,'rank',q.rank_at,
  'label',coalesce(nullif(q.place->>'neighborhood',''),nullif(q.place->>'name',''),q.place->>'city'),
  'note',case when q.source='note' then public.captro_tea_post_json(n,p_viewer) end
) order by q.lane,q.rank_at desc,q.id desc,q.source desc),'[]'::jsonb)
from page q left join public.app_tea_conversations n on q.source='note' and n.id=q.id
$$;

-- Serialize creator edits and Interested inserts against the same post row.
-- A send never decrements spots. Zero is terminal, including after a retry.
create function public.captro_notes_set_spots(p_actor text,p_id uuid,p_spots integer)
returns boolean language plpgsql security invoker set search_path='' as $$
begin
  if p_spots is null or p_spots not between 0 and 9999 then return false; end if;
  update public.app_posts set notes_call=jsonb_set(notes_call,'{spots}',to_jsonb(p_spots)), updated_at=now()
  where id=p_id and app_user_id=p_actor and post_type='open_call' and status='active'
    and visibility='public' and (notes_call->>'deadline')::timestamptz>clock_timestamp()
    and ((notes_call->>'spots')::int>0 or p_spots=0);
  return found;
end $$;

create function public.captro_notes_check_send() returns trigger
language plpgsql security invoker set search_path='' as $$
declare target public.app_posts;
begin
  select * into target from public.app_posts where id=(new.media#>>'{interest,call_id}')::uuid for update;
  if not found or target.post_type<>'open_call' or target.status<>'active' or target.visibility<>'public'
    or new.receiver_id<>target.app_user_id or new.sender_id=new.receiver_id or target.notes_call is null
    or coalesce((target.notes_call->>'spots')::int,0)<=0
    or coalesce((target.notes_call->>'deadline')::timestamptz,'-infinity')<=clock_timestamp()
    or not public.captro_tea_author_visible(new.sender_id,new.receiver_id)
  then raise exception 'TEA_CALL_CLOSED'; end if;
  return new;
end $$;
create trigger notes_call_send before insert on public.app_messages for each row
  when (new.media#>>'{interest,call_id}' is not null) execute function public.captro_notes_check_send();

revoke all on function public.captro_notes_end(jsonb),public.captro_notes_city(text,text),public.captro_notes_check_send(),
  public.captro_notes_set_spots(text,uuid,integer),
  public.captro_notes_discovery(text,text,jsonb,float8,timestamptz,integer,timestamptz,uuid,text)
  from public,anon,authenticated;
grant execute on function public.captro_notes_end(jsonb),public.captro_notes_city(text,text),public.captro_notes_check_send(),
  public.captro_notes_set_spots(text,uuid,integer),
  public.captro_notes_discovery(text,text,jsonb,float8,timestamptz,integer,timestamptz,uuid,text)
  to service_role;
commit;
