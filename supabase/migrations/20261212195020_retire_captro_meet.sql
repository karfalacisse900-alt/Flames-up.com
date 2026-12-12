-- Retire social Meet only. The historical tables stay in place for account
-- deletion. Scheduled Meetups, direct conversations and posts are separate.
drop function if exists public.captro_meet(text,text,jsonb,text[]);
drop function if exists public.captro_meet_visible(text,text[]);
drop function if exists public.captro_meet_photos(text,text[]);
drop function if exists public.captro_meet_gallery(text,text[],text);

alter table public.app_meet_profiles enable row level security;
alter table public.app_meet_invitations enable row level security;
revoke all privileges on public.app_meet_profiles, public.app_meet_invitations
  from public, anon, authenticated, service_role;

-- Account erasure filters on these IDs and uses return=minimal. The service
-- cannot list profile contents, read invite details, create or change records.
grant select (user_id), delete on public.app_meet_profiles to service_role;
grant select (sender_id, recipient_id), delete on public.app_meet_invitations to service_role;
