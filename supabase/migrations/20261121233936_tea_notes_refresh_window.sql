begin;
-- Wide refresh for an already paginated client. Keep the old RPC signature and page size.
create function public.captro_tea_refresh_window(p_viewer text,p_before timestamptz,p_boundary uuid,p_snapshot timestamptz)
returns jsonb language sql stable security invoker set search_path='' as $$
  select coalesce(jsonb_agg(public.captro_tea_post_json(q,p_viewer) order by q.created_at desc,q.id desc),'[]'::jsonb)
  from (select p.* from public.app_tea_conversations p
        where p.status='active' and p.created_at<=p_snapshot
          and (p_before is null or (p.created_at,p.id)<(p_before,p_boundary))
          and public.captro_tea_author_visible(p_viewer,p.author_id)
        order by p.created_at desc,p.id desc limit 101) q
$$;
revoke all on function public.captro_tea_refresh_window(text,timestamptz,uuid,timestamptz) from public,anon,authenticated;
grant execute on function public.captro_tea_refresh_window(text,timestamptz,uuid,timestamptz) to service_role;
commit;
