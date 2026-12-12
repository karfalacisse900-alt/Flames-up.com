-- Profile rows still represent explicit opt-in. Existing profiles retain their
-- chosen photos, borough, invitation history and original join timestamp.
alter table public.app_meet_profiles
  alter column borough drop not null,
  add column meet_bio text check (char_length(meet_bio) <= 280),
  add column video_id text references public.app_media_assets(id) on delete set null,
  add column preview_id text;
create index app_meet_video_asset on public.app_meet_profiles(video_id) where video_id is not null;

-- Post IDs refer to public Captro photos. 'media:' refers only to phone
-- photos uploaded to Meet. Never promote a Story, private post or DM upload.
-- Read the latest eligibility on discovery, profile edits and invitations.
create function public.captro_meet_gallery(p_owner text,p_photos text[],p_video text)
returns jsonb language sql stable security invoker set search_path = '' as $$
  with approved as materialized (
    select a.id,a.media_type,a.storage_provider,a.storage_key,a.public_url,a.duration_seconds
    from public.app_media_assets a
    where a.id=any(array_append(array(
      select substr(v,7) from unnest(p_photos) as v where v like 'media:%'
    ),p_video))
      and a.user_id=p_owner and a.metadata->>'upload_context'='meet'
      and a.legacy_post_id is null and a.upload_status='uploaded' and a.moderation_status='approved'
      and a.storage_key <> ''
  ), images as (
    select id,url from public.captro_meet_photos(p_owner,p_photos) where id not like 'media:%'
    union all
    select 'media:'||a.id,a.public_url from approved a
    where 'media:'||a.id=any(p_photos) and a.storage_provider='images' and a.media_type='image'
      and a.public_url like 'https://imagedelivery.net/%' and split_part(a.public_url,'/',5)=a.storage_key
  )
  select jsonb_build_object(
    'photos',coalesce((select jsonb_agg(i order by array_position(p_photos,i.id)) from images i),'[]'),
    'video',(select jsonb_build_object('id',v.id,'url',v.public_url,'storageKey',v.storage_key,
                      'durationSeconds',v.duration_seconds)
      from approved v where v.id=p_video and v.storage_provider='stream' and v.media_type='video'
        and v.duration_seconds>0 and v.duration_seconds<=60
        and v.public_url='https://videodelivery.net/'||v.storage_key||'/manifest/video.m3u8')
  )
$$;
revoke all on function public.captro_meet_gallery(text,text[],text) from public,anon,authenticated;
grant execute on function public.captro_meet_gallery(text,text[],text) to service_role;

-- Keep the existing RPC and mutation checks. Legacy builds still submit
-- boroughs. New builds always send a boolean to distinguish saving from leaving.
create or replace function public.captro_meet(p_actor text,p_action text,p_data jsonb,p_blocked text[])
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  actor_private boolean;
  peer text;
  invite public.app_meet_invitations;
  photos text[];
  modern boolean := p_action='profile_v2';
  selected_video text := nullif(p_data->>'videoId','');
  selected_preview text := nullif(p_data->>'previewId','');
  gallery jsonb;
  chosen_time timestamptz;
  result jsonb;
begin
  select u.is_private into actor_private from public.app_users u
    where u.id=p_actor and coalesce(u.metadata->>'status','active')='active';
  if not found then raise exception 'MEET_FORBIDDEN'; end if;

  if p_action='profile' or modern then
    if (modern and jsonb_typeof(p_data->'enrolled') is distinct from 'boolean') or
       (not modern and p_data ? 'enrolled') then raise exception 'MEET_FORBIDDEN'; end if;
    if (modern and p_data->'enrolled'='false'::jsonb)
       or (not modern and nullif(p_data->>'borough','') is null) then
      delete from public.app_meet_profiles where user_id=p_actor;
      update public.app_meet_invitations set status='withdrawn',revision=revision+1,updated_at=now()
        where p_actor in (sender_id,recipient_id) and status='pending';
    else
      if actor_private then raise exception 'MEET_PRIVATE'; end if;
      photos := array(select jsonb_array_elements_text(p_data->'photoIds'));
      if cardinality(photos)>6 or cardinality(photos)<>(select count(distinct id) from unnest(photos) as id)
        then raise exception 'MEET_PHOTO'; end if;
      gallery := public.captro_meet_gallery(p_actor,photos,selected_video);
      if jsonb_array_length(gallery->'photos')<>cardinality(photos) then raise exception 'MEET_PHOTO'; end if;
      if modern then
        if selected_video is not null and (gallery#>>'{video,id}' is null or selected_video=any(photos))
          then raise exception 'MEET_VIDEO'; end if;
        if selected_preview is not null and selected_preview is distinct from selected_video
           and not selected_preview=any(photos) then raise exception 'MEET_PREVIEW'; end if;
        if char_length(p_data->>'bio')>280 then raise exception 'MEET_BIO'; end if;
        insert into public.app_meet_profiles(user_id,photo_ids,meet_bio,video_id,preview_id)
          values(p_actor,photos,p_data->>'bio',selected_video,selected_preview)
          on conflict(user_id) do update set photo_ids=excluded.photo_ids,meet_bio=excluded.meet_bio,
            video_id=excluded.video_id,preview_id=excluded.preview_id;
      else
        insert into public.app_meet_profiles(user_id,borough,photo_ids) values(p_actor,p_data->>'borough',photos)
          on conflict(user_id) do update set borough=excluded.borough,photo_ids=excluded.photo_ids;
      end if;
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
    select r.*,row_number() over (order by r.joined_at desc,r.id) as pos from visible r
  ), eligible as materialized (
    select d.*,mp.meet_bio,mp.preview_id,public.captro_meet_gallery(d.id,d.photo_ids,mp.video_id) as gallery
      from directory d join public.app_meet_profiles mp on mp.user_id=d.id
      where d.pos<=200 or d.id=p_actor or d.id in(select peer_id from recent)
  ), people as materialized (
    select e.id,e.pos,e.gallery || jsonb_build_object(
      'id',e.id,'name',e.name,'username',e.username,'avatarUrl',e."avatarUrl",
      'bio',coalesce(e.meet_bio,e.bio),'borough',coalesce(e.borough,''),
      'previewId',case when e.preview_id=e.gallery#>>'{video,id}'
        or (e.gallery->'photos') @> jsonb_build_array(jsonb_build_object('id',e.preview_id))
        then e.preview_id else coalesce(e.gallery#>>'{photos,0,id}',e.gallery#>>'{video,id}') end
    ) as profile from eligible e
  )
  select jsonb_build_object(
    'profiles',coalesce((select jsonb_agg(profile order by pos) from people where id<>p_actor and pos<=200),'[]'),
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
