-- The Worker supplies the authenticated app user ID. The Data API never grants
-- direct access to a room, a participant list or the contents of an invitation.
create table public.app_meet_profiles (
  user_id text primary key references public.app_users(id) on delete cascade,
  borough text not null check (borough in ('Bronx','Brooklyn','Queens','Manhattan','Staten Island')),
  photo_ids text[] not null default '{}' check (cardinality(photo_ids) <= 6),
  joined_at timestamptz not null default now()
);
create index app_meet_by_borough on public.app_meet_profiles(borough, joined_at desc, user_id);

create table public.app_meet_invitations (
  id uuid primary key,
  sender_id text not null references public.app_users(id) on delete cascade,
  recipient_id text not null references public.app_users(id) on delete cascade,
  respondent_id text not null,
  activity text not null check (length(btrim(activity)) between 1 and 80),
  place text not null check (length(btrim(place)) between 2 and 160),
  address text not null check (length(btrim(address)) between 5 and 260),
  starts_at timestamptz not null,
  note text check (length(note) <= 280),
  status text not null default 'pending' check (status in ('pending','accepted','passed','withdrawn')),
  revision integer not null default 0,
  updated_at timestamptz not null default now(),
  check (sender_id <> recipient_id and respondent_id in (sender_id,recipient_id))
);
create unique index app_meet_one_pending on public.app_meet_invitations
  (least(sender_id,recipient_id),greatest(sender_id,recipient_id)) where status = 'pending';
create index app_meet_sender on public.app_meet_invitations(sender_id,updated_at desc);
create index app_meet_recipient on public.app_meet_invitations(recipient_id,updated_at desc);

alter table public.app_meet_profiles enable row level security;
alter table public.app_meet_invitations enable row level security;
revoke all on public.app_meet_profiles,public.app_meet_invitations from public,anon,authenticated,service_role;
grant select,insert,update,delete on public.app_meet_profiles to service_role;
grant select,insert,update,delete on public.app_meet_invitations to service_role;

-- Store references only. Every read rechecks ownership, moderation and the
-- original post's audience. A later edit or removal invalidates the preview.
create function public.captro_meet_photos(p_owner text, p_ids text[])
returns table(id text,url text)
language sql stable security invoker set search_path = '' as $$
  select p.legacy_post_id, image.url
  from public.app_posts p
  cross join lateral (
    select coalesce(p.media->0->>'url',p.media->0->>'feedMediaUrl',p.media->0->>'feed_media_url',
                    case when jsonb_typeof(p.media->0)='string' then p.media->>0 end,
                    p.metadata->>'image') as url
  ) image
  where p.app_user_id=p_owner and p.status='active' and p.visibility='public'
    and (p_ids is null or p.legacy_post_id=any(p_ids))
    and coalesce(p.post_type,'general') in ('general','media','photo','image','social','moment','post')
    and coalesce(p.media->0->>'type',p.media->0->>'media_type','image') in ('image','photo')
    and coalesce(p.editor_data->'moderation'->>'status','approved')='approved'
    and coalesce(p.metadata->>'discover_blocked_at','')=''
    and image.url ~ '^(https://|/api/media/)' and image.url !~* '\.(mp4|mov|m3u8|webm)([?#]|$)'
    and not exists(select 1 from public.app_purchasables l where l.post_id=p.id)
    and not exists(select 1 from public.app_post_objects o where o.post_id=p.id)
  order by array_position(p_ids,p.legacy_post_id),p.created_at desc,p.legacy_post_id
  limit 60
$$;

-- The same account and block predicate protects discovery, writes, invite
-- history and chat handoff. p_blocked also covers legacy account aliases.
create function public.captro_meet_visible(p_actor text, p_blocked text[])
returns table(id text, name text, username text, "avatarUrl" text, bio text, borough text, photo_ids text[], joined_at timestamptz)
language sql stable security invoker set search_path = '' as $$
  select u.id,coalesce(nullif(btrim(u.full_name),''),u.username::text,''),
    coalesce(u.username::text,''),u.avatar_url,u.bio,mp.borough,mp.photo_ids,mp.joined_at
  from public.app_meet_profiles mp join public.app_users u on mp.user_id=u.id
  where not u.is_private and coalesce(u.metadata->>'status','active')='active'
    and not (u.id=any(p_blocked) or coalesce(u.supabase_user_id::text,'')=any(p_blocked))
    and not exists(select 1 from public.app_blocks b
      where (b.blocker_id=p_actor and b.blocked_id=u.id) or (b.blocker_id=u.id and b.blocked_id=p_actor))
    and not exists(select 1 from jsonb_array_elements(case when jsonb_typeof(u.metadata->'restrictions')='array'
      then u.metadata->'restrictions' else '[]' end) r
      where coalesce(r->>'restriction_type',r->>'type') in ('all','discover','handshake')
        and coalesce(nullif(r->>'starts_at','')::timestamptz,'-infinity')<=now()
        and coalesce(nullif(r->>'ends_at','')::timestamptz,'infinity')>now())
$$;

create function public.captro_meet(p_actor text,p_action text,p_data jsonb,p_blocked text[])
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  actor_private boolean;
  peer text;
  invite public.app_meet_invitations;
  photos text[];
  chosen_time timestamptz;
  result jsonb;
begin
  select u.is_private into actor_private from public.app_users u
    where u.id=p_actor and coalesce(u.metadata->>'status','active')='active';
  if not found then raise exception 'MEET_FORBIDDEN'; end if;

  if p_action='profile' then
    if nullif(p_data->>'borough','') is null then
      delete from public.app_meet_profiles where user_id=p_actor;
      update public.app_meet_invitations set status='withdrawn',revision=revision+1,updated_at=now()
        where p_actor in (sender_id,recipient_id) and status='pending';
    else
      if actor_private then raise exception 'MEET_PRIVATE'; end if;
      photos := array(select jsonb_array_elements_text(p_data->'photoIds'));
      if cardinality(photos)>6 or cardinality(photos)<>(select count(*) from public.captro_meet_photos(p_actor,photos))
        then raise exception 'MEET_PHOTO'; end if;
      insert into public.app_meet_profiles(user_id,borough,photo_ids) values(p_actor,p_data->>'borough',photos)
        on conflict(user_id) do update set borough=excluded.borough,photo_ids=excluded.photo_ids;
    end if;
  elsif p_action in ('invite','accept','pass','suggest','withdraw','chat') then
    if p_action='invite' then
      peer := p_data->>'recipientId';
      -- Serialize concurrent opt-out with invitation creation. If opt-out wins
      -- the visibility check fails. Otherwise opt-out withdraws the pending row.
      perform 1 from public.app_meet_profiles where user_id in (p_actor,peer)
        order by user_id for key share;
    else
      select * into invite from public.app_meet_invitations
        where id=(p_data->>'id')::uuid and p_actor in (sender_id,recipient_id) for update;
      if not found then raise exception 'MEET_UNAVAILABLE'; end if;
      peer := case when invite.sender_id=p_actor then invite.recipient_id else invite.sender_id end;
    end if;
    if not exists(select 1 from public.captro_meet_visible(p_actor,p_blocked) where id=p_actor)
      then raise exception 'MEET_OPT_IN'; end if;
    if p_actor=peer or not exists(select 1 from public.captro_meet_visible(p_actor,p_blocked) where id=peer)
      then raise exception 'MEET_UNAVAILABLE'; end if;
    if p_action='chat' then
      if invite.status<>'accepted' then raise exception 'MEET_UNAVAILABLE'; end if;
      return jsonb_build_object('peerId',peer);
    end if;
    if p_action in ('invite','suggest') then
      chosen_time := (p_data->>'startsAt')::timestamptz;
      if chosen_time is null or chosen_time<=now() then raise exception 'MEET_TIME'; end if;
    end if;
    if p_action='invite' then
      -- A retry uses the same client UUID. Concurrent sends cannot create two
      -- pending rows, even when the two people send at the same instant.
      update public.app_meet_invitations set status='withdrawn',revision=revision+1,updated_at=now()
        where status='pending' and starts_at<=now() and
          ((sender_id=p_actor and recipient_id=peer) or (sender_id=peer and recipient_id=p_actor));
      insert into public.app_meet_invitations(id,sender_id,recipient_id,respondent_id,activity,place,address,starts_at,note)
        values((p_data->>'id')::uuid,p_actor,peer,peer,p_data->>'activity',p_data->>'place',
          p_data->>'address',chosen_time,p_data->>'note') on conflict do nothing;
      if not found and not exists(select 1 from public.app_meet_invitations i where i.id=(p_data->>'id')::uuid
        and i.sender_id=p_actor and i.recipient_id=peer and i.activity=p_data->>'activity'
        and i.place=p_data->>'place' and i.address=p_data->>'address' and i.starts_at=chosen_time
        and i.note is not distinct from p_data->>'note') then raise exception 'MEET_PENDING'; end if;
    else
      if invite.status<>'pending' or invite.revision is distinct from (p_data->>'revision')::integer
        then raise exception 'MEET_CHANGED'; end if;
      if (p_action='withdraw' and p_actor<>invite.sender_id) or
         (p_action<>'withdraw' and p_actor<>invite.respondent_id)
        then raise exception 'MEET_FORBIDDEN'; end if;
      if invite.starts_at<=now() and p_action<>'withdraw' then raise exception 'MEET_TIME'; end if;
      update public.app_meet_invitations set revision=revision+1,updated_at=now(),
        status=case p_action when 'accept' then 'accepted' when 'pass' then 'passed'
          when 'withdraw' then 'withdrawn' else 'pending' end,
        starts_at=coalesce(chosen_time,starts_at),
        respondent_id=case when p_action='suggest' then peer else respondent_id end
        where id=invite.id;
    end if;
  elsif p_action<>'read' then raise exception 'MEET_FORBIDDEN';
  end if;

  with visible as materialized (
    select * from public.captro_meet_visible(p_actor,p_blocked)
  ), recent as (
    select i.*,case when i.sender_id=p_actor then i.recipient_id else i.sender_id end as peer_id
    from public.app_meet_invitations i where p_actor in (i.sender_id,i.recipient_id)
      and exists(select 1 from visible where id=p_actor)
      and (status<>'pending' or starts_at>now())
    order by (status='pending') desc,updated_at desc,id limit 100
  ), directory as (
    select r.*,row_number() over (partition by r.borough order by r.joined_at desc,r.id) as pos from visible r
  ), people as materialized (
    select d.id,d.borough,d.pos,jsonb_build_object('id',d.id,'name',d.name,'username',d.username,
      'avatarUrl',d."avatarUrl",'bio',d.bio,'borough',d.borough,
      'photos',coalesce((select jsonb_agg(ph) from public.captro_meet_photos(d.id,d.photo_ids) ph),'[]')) as profile
    from directory d where d.pos<=40 or d.id=p_actor or d.id in(select peer_id from recent)
  )
  select jsonb_build_object(
    'profiles',coalesce((select jsonb_agg(profile order by borough,pos) from people where id<>p_actor and pos<=40),'[]'),
    -- A private account is hidden, but its owner must still be able to leave.
    'enrolled',exists(select 1 from public.app_meet_profiles where user_id=p_actor),
    'me',(select profile from people where id=p_actor),
    'availablePhotos',coalesce((select jsonb_agg(ph) from public.captro_meet_photos(p_actor,null) ph where not actor_private),'[]'),
    'invitations',coalesce((select jsonb_agg(jsonb_build_object('id',i.id,'senderId',i.sender_id,'recipientId',i.recipient_id,
      'respondentId',i.respondent_id,'peer',p.profile,'activity',i.activity,'place',i.place,'address',i.address,
      'startsAt',to_char(i.starts_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'note',i.note,'status',i.status,'revision',i.revision)
      order by (i.status='pending') desc,i.updated_at desc,i.id)
      from recent i join people p on p.id=i.peer_id),'[]')
  ) into result;
  return result;
end;
$$;

revoke all on function public.captro_meet_photos(text,text[]),public.captro_meet_visible(text,text[]),public.captro_meet(text,text,jsonb,text[]) from public,anon,authenticated;
grant execute on function public.captro_meet_photos(text,text[]),public.captro_meet_visible(text,text[]),public.captro_meet(text,text,jsonb,text[]) to service_role;
