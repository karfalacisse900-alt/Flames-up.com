-- Preserve memberships and messages; filter blocked/inactive senders before pagination.
create or replace function public.captro_club_author_visible(p_viewer text,p_author text) returns boolean
language sql stable security invoker set search_path='' as $$
 select exists(select 1 from public.app_users a join public.app_users v on v.id=p_viewer
 where a.id=p_author and coalesce(a.metadata->>'status','active')='active'
 and coalesce(v.metadata->>'status','active')='active' and not exists(
 select 1 from public.app_blocks b where
 (b.blocker_id in(v.id,v.supabase_user_id::text) and b.blocked_id in(a.id,a.supabase_user_id::text)) or
 (b.blocked_id in(v.id,v.supabase_user_id::text) and b.blocker_id in(a.id,a.supabase_user_id::text))));
$$;
revoke all on function public.captro_club_author_visible(text,text) from public,anon,authenticated;
grant execute on function public.captro_club_author_visible(text,text) to service_role;

create or replace function public.captro_tea_club(p_actor text,p_club uuid,p_action text,p_data jsonb default '{}') returns jsonb
language plpgsql security invoker set search_path='' as $$
declare club public.app_purchasables; actor public.app_users; member public.app_group_chat_members;
 settings public.app_tea_club_settings; selected_room public.app_tea_club_rooms; msg public.app_group_messages;
 saved public.app_tea_club_links; invitation public.app_tea_club_invites;
 gid text; admin boolean; result jsonb; room_id uuid; target text;
begin
 select * into actor from public.app_users where id=p_actor and coalesce(metadata->>'status','active')='active';
 if actor.id is null then raise exception 'TEA_CLUB_FORBIDDEN'; end if;
 select * into club from public.app_purchasables where id=p_club and content_type in ('club','group');
 gid:=club.private_config->>'group_chat_id';
 if gid is null or club.status not in ('active','sold_out','paused') then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
 if exists(select 1 from public.app_blocks b where
   (b.blocker_id in (p_actor,actor.supabase_user_id::text) and b.blocked_id in (club.creator_app_user_id,club.creator_id::text)) or
   (b.blocked_id in (p_actor,actor.supabase_user_id::text) and b.blocker_id in (club.creator_app_user_id,club.creator_id::text))) then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
 if p_action not in ('overview','messages','message','links','members','invites','inviteRequests') then
   perform 1 from public.app_group_chats where id=gid for update;
 end if;
 select * into member from public.app_group_chat_members where group_id=gid and user_id=p_actor for share;
 if member.id is null then raise exception 'TEA_CLUB_FORBIDDEN'; end if;
 admin:=coalesce(member.role in ('owner','admin'),false);
 select * into settings from public.app_tea_club_settings where club_id=p_club;
 room_id:=nullif(p_data->>'room','')::uuid;
 if room_id is not null then
   select * into selected_room from public.app_tea_club_rooms where id=room_id and club_id=p_club;
   if selected_room.id is null or not coalesce(settings.rooms_enabled,false) then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
 end if;
 if p_action='overview' then
   return jsonb_build_object('id',club.id,'groupId',gid,'name',club.title,'description',club.description,
     'role',member.role,'viewerId',p_actor,'memberCount',(select count(*) from public.app_group_chat_members where group_id=gid),
     'rules',coalesce(settings.rules,''),'officialLinks',coalesce(settings.official_links,'[]'),
     'roomsEnabled',coalesce(settings.rooms_enabled,false),'version',coalesce(settings.version,1),
     'generalUnread',exists(select 1 from public.app_group_messages m where m.group_id=gid and m.tea_room_id is null and m.sender_id<>p_actor and m.media->>'removed_at' is null and public.captro_club_author_visible(p_actor,m.sender_id)
       and m.created_at>coalesce((select seen_at from public.app_tea_club_reads where club_id=p_club and user_id=p_actor and room='general'),'epoch')),
     'approvalRequired',club.approval_required,'postId',club.post_id,
     'image',(select metadata->>'image_url' from public.app_group_chats where id=gid),
     'legacyPin',case when not coalesce(settings.pin_migrated,false) and not exists(select 1 from public.app_blocks b where b.blocker_id in(p_actor,actor.supabase_user_id::text) or b.blocked_id in(p_actor,actor.supabase_user_id::text)) then (select nullif(metadata->>'pinned_message','') from public.app_group_chats where id=gid) end,
     'pin',(select jsonb_build_object('id',m.id,'body',m.body,'room',m.tea_room_id) from public.app_group_messages m where m.id=settings.pinned_message_id and m.group_id=gid and m.media->>'removed_at' is null and public.captro_club_author_visible(p_actor,m.sender_id)),
     'rooms',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'name',r.name,'announcements',r.announcements,
       'unread',exists(select 1 from public.app_group_messages m where m.group_id=gid and m.tea_room_id=r.id and m.sender_id<>p_actor and m.media->>'removed_at' is null and public.captro_club_author_visible(p_actor,m.sender_id)
       and m.created_at>coalesce((select seen_at from public.app_tea_club_reads where club_id=p_club and user_id=p_actor and room=r.id::text),'epoch')))
       order by r.created_at,r.id) from public.app_tea_club_rooms r where r.club_id=p_club and coalesce(settings.rooms_enabled,false)),'[]'));
 end if;
 if p_action in ('messages','message') then
   if p_action='messages' and p_data->>'through' is not null then
     select * into msg from public.app_group_messages where id=p_data->>'through' and group_id=gid
       and tea_room_id is not distinct from room_id and media->>'removed_at' is null and public.captro_club_author_visible(p_actor,sender_id);
     if msg.id is null then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
   end if;
   select coalesce(jsonb_agg(q.value order by q.created_at desc,q.id desc),'[]') into result from (
     select m.id,m.created_at,jsonb_build_object('id',m.id,'body',m.body,'createdAt',m.created_at,'room',m.tea_room_id,
       'mediaURL',m.media_url,'mediaType',m.media_type,
       'author',jsonb_build_object('id',u.id,'name',coalesce(nullif(u.full_name,''),u.username,'Captro member'),'username',coalesce(u.username,'')),
       'quote',(select jsonb_build_object('id',q.id,'body',q.body,'room',q.tea_room_id) from public.app_group_messages q
          where q.id=m.tea_quote_id and q.group_id=gid and q.media->>'removed_at' is null and public.captro_club_author_visible(p_actor,q.sender_id))) value
     from public.app_group_messages m join public.app_users u on u.id=m.sender_id
     where m.group_id=gid and m.media->>'removed_at' is null and public.captro_club_author_visible(p_actor,m.sender_id) and
       ((p_action='message' and m.id=p_data->>'message') or
        (p_action='messages' and m.tea_room_id is not distinct from room_id and
         (p_data->>'through' is null or (m.created_at,m.id)<=(msg.created_at,msg.id)) and
         (p_data->>'before' is null or (m.created_at,m.id)<((p_data->>'before')::timestamptz,p_data->>'boundary'))))
     order by m.created_at desc,m.id desc limit 51) q;
   return result;
 end if;
 if p_action='links' then
   select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc,q.id desc),'[]') into result from (
     select l.*,coalesce(nullif(u.full_name,''),u.username) shared_name from public.app_tea_club_links l
       left join public.app_users u on u.id=l.shared_by where l.club_id=p_club and l.removed_at is null and public.captro_club_author_visible(p_actor,l.shared_by) and (l.message_id is null or exists(select 1 from public.app_group_messages source where source.id=l.message_id and source.group_id=gid and source.media->>'removed_at' is null and public.captro_club_author_visible(p_actor,source.sender_id)))
       and (p_data->>'before' is null or (l.created_at,l.id)<((p_data->>'before')::timestamptz,(p_data->>'boundary')::uuid))
     order by l.created_at desc,l.id desc limit 51) q; return result;
 end if;
 if p_action='members' then
   select coalesce(jsonb_agg(q.value),'[]') into result from (
     select jsonb_build_object('id',u.id,'name',coalesce(nullif(u.full_name,''),u.username,'Captro member'),'username',coalesce(u.username,''),'role',m.role) value
     from public.app_group_chat_members m join public.app_users u on u.id=m.user_id where m.group_id=gid and public.captro_club_author_visible(p_actor,m.user_id) and m.user_id>coalesce(p_data->>'after','')
     order by m.user_id limit 51) q; return result;
 end if;
 -- Serialize mutations for stale-version/idempotency checks; no network inside this transaction.
 perform 1 from public.app_group_chats where id=gid for update;
 if p_action='send' then
   if selected_room.announcements and not admin then raise exception 'TEA_CLUB_FORBIDDEN'; end if;
   if length(btrim(coalesce(p_data->>'body',''))) not between 1 and 2000 then raise exception 'TEA_CLUB_INVALID'; end if;
   target:=nullif(p_data->>'quote','');
   if target is not null and not exists(select 1 from public.app_group_messages where id=target and group_id=gid and media->>'removed_at' is null and public.captro_club_author_visible(p_actor,sender_id))
     then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
   select * into msg from public.app_group_messages where id=p_data->>'id';
   if msg.id is not null then
     if msg.sender_id<>p_actor or msg.group_id<>gid or msg.body<>p_data->>'body' or msg.tea_room_id is distinct from room_id or msg.tea_quote_id is distinct from target
       then raise exception 'TEA_CLUB_CONFLICT'; end if;
   else
     insert into public.app_group_messages(id,group_id,sender_id,body,tea_room_id,tea_quote_id)
       values(p_data->>'id',gid,p_actor,p_data->>'body',room_id,target);
     update public.app_group_chats set updated_at=now() where id=gid;
   end if;
   return public.captro_tea_club(p_actor,p_club,'message',jsonb_build_object('message',p_data->>'id'));
 elsif p_action='read' then
   select * into msg from public.app_group_messages where id=p_data->>'message' and group_id=gid and tea_room_id is not distinct from room_id;
   if msg.id is null then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
   insert into public.app_tea_club_reads values(p_club,p_actor,coalesce(room_id::text,'general'),msg.created_at)
     on conflict(club_id,user_id,room) do update set seen_at=greatest(public.app_tea_club_reads.seen_at,excluded.seen_at);
 elsif p_action='saveLink' then
   target:=nullif(p_data->>'message','');
   -- The Worker validates the canonical URL against the message text. Recheck
   -- membership and source visibility atomically here, including removal races.
   if target is not null and not exists(select 1 from public.app_group_messages where id=target and group_id=gid and media->>'removed_at' is null and public.captro_club_author_visible(p_actor,sender_id))
     then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
   insert into public.app_tea_club_links(id,club_id,title,url,shared_by,saved_by,message_id)
     values((p_data->>'id')::uuid,p_club,p_data->>'title',p_data->>'url',
       case when target is null then p_actor else (select sender_id from public.app_group_messages where id=target and group_id=gid) end,p_actor,target) on conflict(id) do nothing;
   select * into saved from public.app_tea_club_links where id=(p_data->>'id')::uuid;
   if saved.club_id<>p_club or saved.saved_by<>p_actor or saved.title<>p_data->>'title' or saved.url<>p_data->>'url' or saved.message_id is distinct from target
     then raise exception 'TEA_CLUB_CONFLICT'; end if;
   return to_jsonb(saved);
 else
   if not admin then raise exception 'TEA_CLUB_FORBIDDEN'; end if;
   if p_action in ('editLink','removeLink') then
     select * into saved from public.app_tea_club_links where id=(p_data->>'id')::uuid and club_id=p_club for update;
     if saved.id is null then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
     if p_action='removeLink' and saved.removed_at is not null then return to_jsonb(saved); end if;
     if p_action='editLink' and saved.title=p_data->>'title' and saved.url=p_data->>'url' then return to_jsonb(saved); end if;
     if saved.version is distinct from (p_data->>'version')::integer then raise exception 'TEA_CLUB_CONFLICT'; end if;
     update public.app_tea_club_links set title=case when p_action='editLink' then p_data->>'title' else title end,
       url=case when p_action='editLink' then p_data->>'url' else url end,
       removed_at=case when p_action='removeLink' then now() else null end,version=version+1 where id=saved.id returning * into saved;
     return to_jsonb(saved);
   elsif p_action='createRoom' then
     if exists(select 1 from public.app_tea_club_rooms where club_id=p_club and name=p_data->>'name' and id<>(p_data->>'id')::uuid) then raise exception 'TEA_CLUB_CONFLICT'; end if;
     if (select count(*) from public.app_tea_club_rooms where club_id=p_club)>=30 and not exists(select 1 from public.app_tea_club_rooms where id=(p_data->>'id')::uuid and club_id=p_club) then raise exception 'TEA_CLUB_INVALID'; end if;
     insert into public.app_tea_club_rooms(id,club_id,name,announcements) values((p_data->>'id')::uuid,p_club,p_data->>'name',(p_data->>'announcements')::boolean) on conflict(id) do nothing;
     select * into selected_room from public.app_tea_club_rooms where id=(p_data->>'id')::uuid;
     if selected_room.club_id<>p_club or selected_room.name<>p_data->>'name' or selected_room.announcements is distinct from (p_data->>'announcements')::boolean then raise exception 'TEA_CLUB_CONFLICT'; end if;
     insert into public.app_tea_club_settings(club_id,rooms_enabled) values(p_club,true) on conflict(club_id) do update set rooms_enabled=true;
     return to_jsonb(selected_room);
   elsif p_action in ('pin','settings') then
     insert into public.app_tea_club_settings(club_id) values(p_club) on conflict do nothing;
     select * into settings from public.app_tea_club_settings where club_id=p_club for update;
     if p_action='pin' then
       target:=nullif(p_data->>'message','');
       if target is not null and not exists(select 1 from public.app_group_messages where id=target and group_id=gid and media->>'removed_at' is null and public.captro_club_author_visible(p_actor,sender_id)) then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
       if settings.pin_migrated and settings.pinned_message_id is not distinct from target then return jsonb_build_object('ok',true); end if;
     end if;
     if p_action='settings' and settings.rules is not distinct from p_data->>'rules' and settings.official_links is not distinct from p_data->'links' then return jsonb_build_object('ok',true); end if;
     if settings.version is distinct from (p_data->>'version')::integer then raise exception 'TEA_CLUB_CONFLICT'; end if;
     if p_action='pin' then update public.app_tea_club_settings set pinned_message_id=target,pin_migrated=true,version=version+1 where club_id=p_club;
     else update public.app_tea_club_settings set rules=p_data->>'rules',official_links=p_data->'links',version=version+1 where club_id=p_club; end if;
   elsif p_action='invites' then
     select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc,q.id desc),'[]') into result from (select i.* from public.app_tea_club_invites i where i.club_id=p_club
       and (p_data->>'before' is null or (i.created_at,i.id)<((p_data->>'before')::timestamptz,(p_data->>'boundary')::uuid)) order by i.created_at desc,i.id desc limit 51) q;
     return result;
   elsif p_action='createInvite' then
     if (p_data->>'expires')::timestamptz<=now() or (p_data->>'expires')::timestamptz>now()+interval '30 days' then raise exception 'TEA_CLUB_INVALID'; end if;
     insert into public.app_tea_club_invites(id,club_id,created_by,token_hash,requires_approval,expires_at)
       values((p_data->>'id')::uuid,p_club,p_actor,p_data->>'hash',club.approval_required or (p_data->>'approval')::boolean,(p_data->>'expires')::timestamptz) on conflict(id) do nothing;
     select * into invitation from public.app_tea_club_invites where id=(p_data->>'id')::uuid;
     if invitation.club_id<>p_club or invitation.created_by<>p_actor or invitation.token_hash<>p_data->>'hash' or invitation.expires_at is distinct from (p_data->>'expires')::timestamptz or invitation.requires_approval is distinct from (club.approval_required or (p_data->>'approval')::boolean) then raise exception 'TEA_CLUB_CONFLICT'; end if;
     return to_jsonb(invitation)-'token_hash';
   elsif p_action='revokeInvite' then
     update public.app_tea_club_invites set revoked_at=coalesce(revoked_at,now()) where id=(p_data->>'id')::uuid and club_id=p_club;
     if not found then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
   elsif p_action='inviteRequests' then
     select coalesce(jsonb_agg(q.value order by q.created_at desc,q.id desc),'[]') into result from (
       select r.created_at,r.invite_id::text||':'||r.user_id id,jsonb_build_object('id',r.invite_id::text||':'||r.user_id,'createdAt',r.created_at,'inviteId',r.invite_id,'userId',r.user_id,'name',coalesce(u.full_name,u.username),'status',r.status) value
       from public.app_tea_club_invite_requests r join public.app_tea_club_invites i on i.id=r.invite_id join public.app_users u on u.id=r.user_id where i.club_id=p_club and r.status='pending'
       and (p_data->>'before' is null or (r.created_at,r.invite_id::text||':'||r.user_id)<((p_data->>'before')::timestamptz,p_data->>'boundary'))
       order by r.created_at desc,r.invite_id::text||':'||r.user_id desc limit 51) q; return result;
   elsif p_action='decideInvite' then
     if exists(select 1 from public.app_tea_club_invite_requests r join public.app_tea_club_invites i on i.id=r.invite_id where i.club_id=p_club and r.invite_id=(p_data->>'id')::uuid and r.user_id=p_data->>'user'
       and r.status not in ('pending',case when (p_data->>'approve')::boolean then 'approved' else 'denied' end)) then raise exception 'TEA_CLUB_CONFLICT'; end if;
     update public.app_tea_club_invite_requests r set status=case when (p_data->>'approve')::boolean then 'approved' else 'denied' end,decided_by=p_actor,decided_at=now()
     from public.app_tea_club_invites i where i.id=r.invite_id and i.club_id=p_club and r.invite_id=(p_data->>'id')::uuid and r.user_id=p_data->>'user';
     if not found then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
   elsif p_action in ('removeMember','memberRole') then
     target:=p_data->>'user';
     if not exists(select 1 from public.app_group_chat_members where group_id=gid and user_id=target and role<>'owner') then raise exception 'TEA_CLUB_FORBIDDEN'; end if;
     if p_action='memberRole' then
       if member.role<>'owner' or p_data->>'role' not in ('admin','member') then raise exception 'TEA_CLUB_FORBIDDEN'; end if;
       update public.app_group_chat_members set role=p_data->>'role' where group_id=gid and user_id=target;
     else
       if member.role<>'owner' and exists(select 1 from public.app_group_chat_members where group_id=gid and user_id=target and role='admin') then raise exception 'TEA_CLUB_FORBIDDEN'; end if;
       delete from public.app_group_chat_members where group_id=gid and user_id=target;
     end if;
   else raise exception 'TEA_CLUB_INVALID'; end if;
 end if;
 return jsonb_build_object('ok',true);
end $$;
revoke all on function public.captro_tea_club(text,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.captro_tea_club(text,uuid,text,jsonb) to service_role;

-- Resolve exact report evidence under the reporter's existing access rules.
-- Only the Worker service role can call this; the actor comes from the verified session.
create or replace function public.captro_tea_report_target(p_actor text,p_type text,p_id text) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare n public.app_tea_conversations; r public.app_tea_replies; m public.app_group_messages; c uuid; result jsonb; owner_id text;
begin
 if not exists(select 1 from public.app_users where id=p_actor and coalesce(metadata->>'status','active')='active') then raise exception 'TEA_DISCUSSION_FORBIDDEN'; end if;
 if p_type='tea_note' then
   select * into n from public.app_tea_conversations where id=p_id::uuid and status='active' and public.captro_tea_author_visible(p_actor,author_id);
   if n.id is null then raise exception 'TEA_DISCUSSION_UNAVAILABLE'; end if;
   owner_id:=n.author_id; result:=jsonb_build_object('contentId',n.id,'body',n.body,'title',n.title);
 elsif p_type='tea_reply' then
   select * into r from public.app_tea_replies where id=p_id::uuid and status='active' and public.captro_tea_author_visible(p_actor,author_id);
   if r.id is null then raise exception 'TEA_DISCUSSION_UNAVAILABLE'; end if;
   perform public.captro_tea_read(p_viewer:=p_actor,p_kind:='detail',p_id:=r.conversation_id);
   owner_id:=r.author_id; result:=jsonb_build_object('contentId',r.conversation_id,'body',r.body);
 elsif p_type='club_message' then
   select * into m from public.app_group_messages where id=p_id and media->>'removed_at' is null;
   select id into c from public.app_purchasables where content_type in('club','group') and private_config->>'group_chat_id'=m.group_id limit 1;
   if c is null or not public.captro_club_author_visible(p_actor,m.sender_id) then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
   result:=public.captro_tea_club(p_actor,c,'message',jsonb_build_object('message',p_id));
   if jsonb_array_length(result)<>1 then raise exception 'TEA_CLUB_UNAVAILABLE'; end if;
   owner_id:=m.sender_id; result:=jsonb_build_object('contentId',c,'body',m.body);
 else raise exception 'TEA_DISCUSSION_INVALID'; end if;
 if owner_id=p_actor then raise exception 'TEA_DISCUSSION_FORBIDDEN'; end if;
 return result || jsonb_build_object('targetOwnerUserId',owner_id);
end $$;
revoke all on function public.captro_tea_report_target(text,text,text) from public,anon,authenticated;
grant execute on function public.captro_tea_report_target(text,text,text) to service_role;

-- Extend the current versioned console; legacy write routes remain disabled.
create or replace function public.captro_admin_execute(p_actor text,p_request jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare
  op uuid := (p_request->>'id')::uuid; act text := p_request->>'action'; target text := p_request->>'target';
  role_name text; actor_status text; previous public.app_admin_operations%rowtype;
  r public.app_reports%rowtype; u public.app_users%rowtype; a public.app_admin_appeals%rowtype;
  v bigint; result jsonb; code text; reason text := btrim(p_request->>'reason');
  note text := coalesce(p_request->>'note',''); stamp timestamptz := clock_timestamp();
  after_value jsonb := '{}'::jsonb; target_kind text; required_role boolean; expires timestamptz;
begin
  -- Serializes role changes before row locks, including last-owner checks.
  if act='role' then perform pg_advisory_xact_lock(hashtextextended('captro-admin-roles',0)); end if;
  select ar.role,coalesce(au.metadata->>'status','active') into role_name,actor_status
    from app_admin_roles ar join app_users au on au.id=ar.user_id
    where ar.user_id=p_actor for share of ar,au;
  if role_name is null or actor_status<>'active' then return jsonb_build_object('ok',false,'code','FORBIDDEN'); end if;
  perform pg_advisory_xact_lock(hashtextextended(p_actor||':'||op::text,0));
  select * into previous from app_admin_operations where actor_id=p_actor and id=op;
  if found then
    if previous.request<>p_request then return jsonb_build_object('ok',false,'code','IDEMPOTENCY_CONFLICT'); end if;
    return previous.result;
  end if;
  begin
    if coalesce(length(reason),0) not between 3 and 800 or length(note)>2000 then raise exception 'INVALID_REASON'; end if;
    if coalesce(p_request->>'version','') !~ '^[0-9]+$' then raise exception 'STALE_VERSION'; end if;
    required_role := case
      when act in ('note','assign','review','dismiss','escalate','resolve','remove_reported_content','duplicate','warn','restrict','appeal_review','appeal_uphold') then role_name in ('owner','admin','moderator')
      when act in ('suspend','ban','reinstate') then role_name in ('owner','admin')
      when act='role' then role_name='owner'
      else false end;
    if not required_role then raise exception 'FORBIDDEN'; end if;
    if act in ('note','assign','review','dismiss','escalate','resolve','remove_reported_content','duplicate') then
      target_kind:='report'; select * into r from app_reports where id=target for update;
      if not found then raise exception 'NOT_FOUND'; end if;
      if r.admin_version<>(p_request->>'version')::bigint then raise exception 'STALE_VERSION'; end if;
      if act='assign' and nullif(p_request->>'assignee','') is not null and not exists(
        select 1 from app_admin_roles ar join app_users au on au.id=ar.user_id
        where ar.user_id=p_request->>'assignee' and ar.role in ('owner','admin','moderator') and coalesce(au.metadata->>'status','active')='active'
      ) then raise exception 'INVALID_ASSIGNEE'; end if;
      if act='duplicate' and (target=p_request->>'duplicate_of' or not exists(select 1 from app_reports where id=p_request->>'duplicate_of' and target_type=r.target_type and target_id=r.target_id)) then raise exception 'INVALID_DUPLICATE'; end if;
      if act='remove_reported_content' then
        if r.target_type='tea_note' then
          update app_tea_conversations set status='removed' where id::text=r.target_id;
        elsif r.target_type='tea_reply' then
          update app_tea_replies set status='removed' where id::text=r.target_id;
        elsif r.target_type='club_message' then
          update app_group_messages set media=coalesce(media,'{}'::jsonb)||jsonb_build_object(
            'removed_at',stamp,'removed_by',p_actor,'removal_reason',reason) where id::text=r.target_id;
        else raise exception 'UNSUPPORTED_TARGET'; end if;
        if not found then raise exception 'NOT_FOUND'; end if;
      end if;
      r.status:=case act when 'review' then 'under_review' when 'dismiss' then 'dismissed' when 'escalate' then 'escalated' when 'resolve' then 'action_taken' when 'remove_reported_content' then 'action_taken' else r.status end;
      -- Resolution is a case disposition, NOT a content removal or entitlement mutation.
      if act='assign' then r.assigned_to:=nullif(p_request->>'assignee',''); end if;
      if act='duplicate' then r.metadata:=r.metadata||jsonb_build_object('duplicate_of',p_request->>'duplicate_of'); end if;
      if act='note' then
        if length(note)<1 then raise exception 'NOTE_REQUIRED'; end if;
        r.metadata:=r.metadata||jsonb_build_object('internal_notes',coalesce(r.metadata->'internal_notes','[]'::jsonb)||jsonb_build_array(jsonb_build_object('id',op,'note',note,'admin_id',p_actor,'created_at',stamp)));
      end if;
      update app_reports set status=r.status,assigned_to=r.assigned_to,metadata=r.metadata,reviewed_by=p_actor,
        closed_at=case when r.status in ('dismissed','action_taken') then stamp else null end,
        updated_at=stamp,admin_version=admin_version+1 where id=target;
      after_value:=jsonb_build_object('status',r.status,'assigned_to',r.assigned_to,'version',r.admin_version+1,'reported_type',r.target_type,'reported_id',r.target_id);
    elsif act in ('warn','restrict','suspend','ban','reinstate') then
      target_kind:='user'; select * into u from app_users where id=target for update;
      if not found then raise exception 'NOT_FOUND'; end if;
      if target=p_actor or exists(select 1 from app_admin_roles where user_id=target) then raise exception 'PROTECTED_ADMIN'; end if;
      v:=coalesce((u.metadata->>'admin_version')::bigint,0);
      if v<>(p_request->>'version')::bigint then raise exception 'STALE_VERSION'; end if;
      if coalesce(u.metadata->>'status','active') in ('deleted','deletion_pending') then raise exception 'ACCOUNT_UNAVAILABLE'; end if;
      if act in ('restrict','suspend') then
        if coalesce((p_request->>'hours')::int,0) not between 1 and 2160 then raise exception 'INVALID_DURATION'; end if;
        expires:=stamp+make_interval(hours=>(p_request->>'hours')::int);
      end if;
      if act='warn' then u.metadata:=u.metadata||jsonb_build_object('warning_count',coalesce((u.metadata->>'warning_count')::int,0)+1,'last_warning_reason',reason); end if;
      if act='restrict' then
        if coalesce(p_request->>'scope','') not in ('posting','commenting','messaging','commerce','all') then raise exception 'INVALID_SCOPE'; end if;
        u.metadata:=u.metadata||jsonb_build_object('restrictions',coalesce(u.metadata->'restrictions','[]'::jsonb)||jsonb_build_array(jsonb_build_object('id',op,'restriction_type',p_request->>'scope','reason',reason,'starts_at',stamp,'ends_at',expires,'created_by',p_actor)));
      end if;
      if act='suspend' then u.metadata:=u.metadata||jsonb_build_object('status','suspended','suspended_until',expires,'ban_reason',reason); end if;
      if act='ban' then u.metadata:=u.metadata||jsonb_build_object('status','banned','banned_at',stamp,'ban_reason',reason,'session_revoked_at',stamp); end if;
      if act='reinstate' then u.metadata:=(u.metadata-'suspended_until'-'banned_at'-'ban_reason')||jsonb_build_object('status','active'); end if;
      -- Revocation markers intentionally survive reinstatement.
      update app_users set metadata=u.metadata||jsonb_build_object('admin_version',v+1),updated_at=stamp where id=target;
      after_value:=jsonb_build_object('status',coalesce(u.metadata->>'status','active'),'version',v+1,'scope',p_request->>'scope','expires_at',expires);
      insert into app_notifications(id,user_id,type,title,body,data) values(op::text,target,'moderation_notice','Account safety update',reason,jsonb_build_object('decision_id',op,'action',act));
    elsif act='role' then
      target_kind:='admin_access';
      if not exists(select 1 from app_users where id=target and coalesce(metadata->>'status','active')='active') then raise exception 'NOT_FOUND'; end if;
      select admin_version into v from app_admin_roles where user_id=target for update;
      if coalesce(v,0)<>(p_request->>'version')::bigint then raise exception 'STALE_VERSION'; end if;
      if p_request->>'role' not in ('owner','moderator','support','none') then raise exception 'INVALID_ROLE'; end if;
      -- A disabled or orphaned owner is not a usable fallback for account recovery.
      if p_request->>'role'<>'owner' and exists(select 1 from app_admin_roles where user_id=target and role='owner')
        and (select count(*) from app_admin_roles ar join app_users au on au.id=ar.user_id
          where ar.role='owner' and coalesce(au.metadata->>'status','active')='active')<=1
        then raise exception 'LAST_OWNER'; end if;
      if p_request->>'role'='none' then delete from app_admin_roles where user_id=target;
      else insert into app_admin_roles(user_id,role,created_by,admin_version) values(target,p_request->>'role',p_actor,coalesce(v,0)+1)
        on conflict(user_id) do update set role=excluded.role,admin_version=excluded.admin_version,updated_at=stamp; end if;
      after_value:=jsonb_build_object('role',p_request->>'role','version',coalesce(v,0)+1);
    elsif act in ('appeal_review','appeal_uphold') then
      target_kind:='appeal'; select * into a from app_admin_appeals where id=target::uuid for update;
      if not found then raise exception 'NOT_FOUND'; end if;
      if a.admin_version<>(p_request->>'version')::bigint then raise exception 'STALE_VERSION'; end if;
      if exists(select 1 from app_moderation_actions where id=a.decision_id and actor_admin_user_id=p_actor) then raise exception 'INDEPENDENT_REVIEW_REQUIRED'; end if;
      if a.status not in ('open','in_review') then raise exception 'APPEAL_CLOSED'; end if;
      update app_admin_appeals set status=case when act='appeal_uphold' then 'upheld' else 'in_review' end,
        outcome_notice=case when act='appeal_uphold' then reason else null end,admin_version=admin_version+1,updated_at=stamp where id=a.id;
      after_value:=jsonb_build_object('status',case when act='appeal_uphold' then 'upheld' else 'in_review' end,'version',a.admin_version+1);
      if act='appeal_uphold' then insert into app_notifications(id,user_id,type,title,body,data) values(op::text,a.appellant_id,'appeal_outcome','Appeal reviewed',reason,jsonb_build_object('appeal_id',a.id)); end if;
    end if;
    result:=jsonb_build_object('ok',true,'id',op,'outcome',after_value);
  exception when others then
    code:=case when sqlerrm in ('FORBIDDEN','NOT_FOUND','UNSUPPORTED_TARGET','STALE_VERSION','INVALID_REASON','NOTE_REQUIRED','INVALID_ASSIGNEE','INVALID_DUPLICATE','PROTECTED_ADMIN','INVALID_DURATION','INVALID_SCOPE','ACCOUNT_UNAVAILABLE','INVALID_ROLE','LAST_OWNER','INDEPENDENT_REVIEW_REQUIRED','APPEAL_CLOSED') then sqlerrm else 'OPERATION_FAILED' end;
    result:=jsonb_build_object('ok',false,'id',op,'code',code);
  end;
  -- Failures are committed too; internal errors/credentials never enter audit details.
  insert into app_admin_operations(actor_id,id,request,result) values(p_actor,op,p_request,result);
  insert into app_audit_logs(id,actor_admin_user_id,actor_role,action_type,target_type,target_id,reason,internal_note,after_state,request_id,metadata)
    values(op::text,p_actor,role_name,'console_'||act,coalesce(target_kind,'unknown'),target,coalesce(reason,''),note,after_value,op::text,jsonb_build_object('result',result));
  if result->>'ok'='true' then
    insert into app_moderation_actions(id,actor_admin_user_id,actor_role,action_type,target_type,target_id,target_user_id,reason,note,metadata)
      values(op::text,p_actor,role_name,'console_'||act,target_kind,target,case when target_kind='user' then target end,reason,note,after_value);
  end if;
  return result;
end $$;
revoke all on function public.captro_admin_execute(text,jsonb) from public,anon,authenticated;
grant execute on function public.captro_admin_execute(text,jsonb) to service_role;

