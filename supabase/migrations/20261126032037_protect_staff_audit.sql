-- Ordinary app roles have no access. The Worker may record and read audit events.
revoke all privileges on table public.app_audit_logs from public, anon, authenticated, service_role;
grant select, insert on table public.app_audit_logs to service_role;
