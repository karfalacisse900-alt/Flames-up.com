-- Defense in depth for direct REST/Realtime reads; Worker authorization remains.
-- Bind the viewer to auth.uid(), never a caller-supplied account identifier.
create or replace function private.captro_group_author_visible(target_author text) returns boolean
language sql stable security definer set search_path='' as $$
 select public.captro_club_author_visible(private.captro_current_app_user_id(),target_author);
$$;
revoke all on function private.captro_group_author_visible(text) from public,anon;
grant execute on function private.captro_group_author_visible(text) to authenticated;

create or replace function private.captro_viewer_has_blocks() returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.app_users u join public.app_blocks b
 on b.blocker_id in(u.id,u.supabase_user_id::text) or b.blocked_id in(u.id,u.supabase_user_id::text)
 where u.id=private.captro_current_app_user_id());
$$;
revoke all on function private.captro_viewer_has_blocks() from public,anon;
grant execute on function private.captro_viewer_has_blocks() to authenticated;

drop policy if exists "blocked group authors stay private" on public.app_group_messages;
create policy "blocked group authors stay private" on public.app_group_messages as restrictive
for select to authenticated using(media->>'removed_at' is null and private.captro_group_author_visible(sender_id));
drop policy if exists "blocked group members stay private" on public.app_group_chat_members;
create policy "blocked group members stay private" on public.app_group_chat_members as restrictive
for select to authenticated using(private.captro_group_author_visible(user_id));
-- Old free-text pins have no author identity. The API can redact that field;
-- direct table reads must omit the row when attribution cannot be proven safe.
drop policy if exists "unattributed group pins stay private" on public.app_group_chats;
create policy "unattributed group pins stay private" on public.app_group_chats as restrictive
for select to authenticated using(nullif(metadata->>'pinned_message','') is null or not private.captro_viewer_has_blocks());
