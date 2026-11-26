-- Manual snapshot for an approved archive. Deduplicate by event ID on import.
-- Excludes free text, JSON, credentials, message contents and request headers.
copy (
  select id, created_at, actor_admin_user_id, actor_role, action_type, target_type, target_id
  from public.app_audit_logs
  order by created_at, id
) to stdout with (format csv, header true);
