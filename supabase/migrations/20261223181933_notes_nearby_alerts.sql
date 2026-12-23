begin;

-- A writer can explicitly tag a public area. There is no default from the reader's origin.
alter table public.app_tea_conversations add column notes_place jsonb;
create function public.captro_tea_create_located(p_actor text, p_action text, p_id uuid, p_data jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare prior public.app_tea_conversations; result jsonb;
begin
  if p_action is distinct from 'create' or p_data->'place' is null then raise exception 'TEA_NOTE_INVALID'; end if;
  perform 1 from public.app_users where id=p_actor for update;
  select * into prior from public.app_tea_conversations where id=p_id;
  result := public.captro_tea_note_write(p_actor,p_action,p_id,p_data-'place');
  if prior.id is null then
    update public.app_tea_conversations set notes_place=p_data->'place' where id=p_id and author_id=p_actor;
  elsif prior.notes_place is distinct from (p_data->'place') then
    raise exception 'TEA_DISCUSSION_CONFLICT';
  end if;
  return result;
end $$;

-- Discovery and alert delivery use one set of access, deadline and distance rules.
create function public.captro_notes_eligible(p_viewer text,p_kind text,p_area jsonb,p_snapshot timestamptz,p_since timestamptz)
returns table(id uuid,source text,kind text,at_time timestamptz,place jsonb,creator text,km double precision)
language sql stable security invoker set search_path='' as $$
with candidates as (
  select n.id, 'note' as source, 'note' as kind, n.created_at as at_time, n.notes_place as place, n.author_id as creator
  from public.app_tea_conversations n join public.app_users u on u.id=n.author_id
  where p_kind='all' and n.status='active' and n.created_at<=p_snapshot and n.created_at>p_since
    and u.is_private=false and public.captro_tea_author_visible(p_viewer,n.author_id)
  union all
  select coalesce(a.id,p.id),case when a.id is null then 'post' else 'activity' end,
    kind.value,coalesce(a.created_at,p.created_at),p.metadata->'place',p.app_user_id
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
    and coalesce(a.created_at,p.created_at)<=p_snapshot and coalesce(a.created_at,p.created_at)>p_since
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
)
select c.*, case when p_area is not null and place->>'provider'='apple_mapkit'
    and nullif(place->>'id','') is not null and jsonb_typeof(place->'lat')='number'
    and jsonb_typeof(place->'lng')='number' and (place->>'lat')::float8 between -90 and 90
    and (place->>'lng')::float8 between -180 and 180 then
    12742 * asin(sqrt(least(1.0,
      power(sin(radians((place->>'lat')::float8-(p_area->>'lat')::float8)/2),2)
      +cos(radians((p_area->>'lat')::float8))*cos(radians((place->>'lat')::float8))
      *power(sin(radians((place->>'lng')::float8-(p_area->>'lng')::float8)/2),2)))) end as km
from candidates c
$$;

create or replace function public.captro_notes_discovery(
  p_viewer text, p_kind text, p_area jsonb, p_radius double precision, p_snapshot timestamptz,
  p_lane integer, p_rank timestamptz, p_id uuid, p_source text
) returns jsonb language sql stable security invoker set search_path='' as $$
with located as (
  select * from public.captro_notes_eligible(p_viewer,p_kind,p_area,p_snapshot,'-infinity')
), ranked as (
  -- One disjoint ordering for the whole snapshot, including pages after the
  -- last local result. Untagged and distant posts share the chronological tail.
  select *, case when p_area is null then 2
                 when km<=p_radius then 0
                 when km<=greatest(50.0,p_radius*2) then 1 else 2 end as lane,
    case when km<=p_radius then at_time - km*interval '4 hours'
         -- Use the same microsecond timestamp key as the other lanes. The
         -- snapshot is fixed across pages, so closer places sort first.
         when km<=greatest(50.0,p_radius*2) then p_snapshot - km*interval '1 hour'
         else at_time end as rank_at
  from located
), page as (
  select * from ranked where p_rank is null or lane>p_lane
    or (lane=p_lane and (rank_at,id,source)<(p_rank,p_id,p_source))
  order by lane,rank_at desc,id desc,source desc limit 21
)
select coalesce(jsonb_agg(jsonb_build_object(
  'id',q.id,'source',q.source,'kind',q.kind,'lane',q.lane,'rank',q.rank_at,
  'label',coalesce(nullif(q.place->>'neighborhood',''),nullif(q.place->>'city',''),q.place->>'name'),
  'note',case when q.source='note' then public.captro_tea_post_json(n,p_viewer) end
) order by q.lane,q.rank_at desc,q.id desc,q.source desc),'[]'::jsonb)
from page q left join public.app_tea_conversations n on q.source='note' and n.id=q.id
$$;

-- Opt-in only. The area is rounded by the API, never included in a push or public response.
create table public.captro_nearby_preferences (
  user_id text primary key references public.app_users(id) on delete cascade,
  area jsonb not null,
  kinds text[] not null check (cardinality(kinds) between 1 and 4 and kinds <@ array['note','club','open_call','meetup']),
  since timestamptz not null default now(), due timestamptz not null default now(),
  last_sent timestamptz
);
alter table public.captro_nearby_preferences enable row level security;
revoke all on public.captro_nearby_preferences from public, anon, authenticated;
grant select, insert, update, delete on public.captro_nearby_preferences to service_role;
create policy captro_nearby_service on public.captro_nearby_preferences
  for all to service_role using (true) with check (true);
create index captro_nearby_due on public.captro_nearby_preferences(due,user_id);
create unique index captro_nearby_once on public.app_notifications(user_id,reference_id)
  where type='nearby_activity';

-- A single transaction groups new eligible posts, records one unread notification
-- and advances the watermark. Overlapping cron runs cannot deliver the same batch.
create function public.captro_nearby_batch(p_radius double precision)
returns setof jsonb language plpgsql security invoker set search_path='' as $$
declare pref public.captro_nearby_preferences; hit record; inserted_id text;
  cutoff timestamptz := statement_timestamp() - interval '30 seconds';
  copy text;
begin
  for pref in select * from public.captro_nearby_preferences
    where due<=now() and since<cutoff order by due,user_id limit 100 for update skip locked
  loop
    select e.id,e.source,e.kind,e.creator,count(*) over() as total into hit
    from public.captro_notes_eligible(pref.user_id,'all',pref.area,cutoff,greatest(pref.since,cutoff-interval '24 hours')) e
    where e.km<=least(100,greatest(0,p_radius)) and e.kind=any(pref.kinds) and e.creator<>pref.user_id
      and exists(select from public.app_users u where u.id=pref.user_id and coalesce(u.metadata->>'status','active')='active')
      and not exists(select from public.app_notifications a where a.user_id=pref.user_id
          and a.type='nearby_activity'
          and (a.created_at>now()-interval '3 hours' or a.reference_id=e.source||':'||e.id::text))
    order by e.at_time-e.km*interval '4 hours' desc,e.id desc,e.source desc limit 1;
    update public.captro_nearby_preferences set since=cutoff,
      due=now()+case when hit.id is null then interval '4 minutes' else interval '3 hours' end,
      last_sent=case when hit.id is null then last_sent else now() end
      where user_id=pref.user_id;
    if hit.id is null then continue; end if;
    copy := case hit.kind when 'open_call' then 'A new Open Call near you'
       when 'meetup' then 'A new Meetup near you' when 'club' then 'A new Club near you'
       else 'A new Note near you' end ||
       case when hit.total>1 then ' and '||(hit.total-1)::text||' more nearby.' else '.' end;
    insert into public.app_notifications(id,user_id,from_user_id,type,title,body,content,reference_id,data,is_read,created_at,updated_at)
      values('nearby-'||gen_random_uuid()::text,pref.user_id,hit.creator,'nearby_activity','Nearby activity',copy,copy,
        hit.source||':'||hit.id::text,jsonb_build_object('source',hit.source,'target_id',hit.id,'kind',hit.kind),false,now(),now())
      on conflict do nothing returning id into inserted_id;
    if inserted_id is not null then
      return next jsonb_build_object('id',inserted_id,'userId',pref.user_id,'body',copy);
    end if;
  end loop;
end $$;

revoke all on function public.captro_tea_create_located(text,text,uuid,jsonb),
  public.captro_notes_eligible(text,text,jsonb,timestamptz,timestamptz),
  public.captro_nearby_batch(float8) from public,anon,authenticated;
grant execute on function public.captro_tea_create_located(text,text,uuid,jsonb),
  public.captro_notes_eligible(text,text,jsonb,timestamptz,timestamptz),
  public.captro_nearby_batch(float8) to service_role;
commit;
