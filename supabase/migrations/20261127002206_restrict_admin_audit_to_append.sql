-- Deploy the insert-only Worker audit writers before applying this migration.
-- Moderation procedures and historical records stay on the same table.
begin;

revoke all privileges on public.app_audit_logs from public, anon, authenticated, service_role;
grant select, insert on public.app_audit_logs to service_role;

-- Fail atomically if inherited/column privileges or table ownership defeat this boundary.
do $$
begin
  if has_any_column_privilege('service_role', 'public.app_audit_logs', 'UPDATE')
     or has_table_privilege('service_role', 'public.app_audit_logs', 'DELETE, TRUNCATE, TRIGGER') then
    raise exception 'Unexpected inherited write privileges on app_audit_logs';
  end if;
end;
$$;

commit;
