// Compare media references inside the database. Only counts leave the release job.
import assert from 'node:assert/strict';
import { requiresSignedStoryPlayback } from '../src/story-stream.ts';
const env = process.env;
const query = `
with videos as (
  select s.id,s.user_id,s.media_url, s.visibility <> 'public' or u.is_private is distinct from false
    or s.status <> 'active' or s.expires_at <= now() as restricted
  from public.app_stories s
  left join public.app_users u on u.id=s.user_id
  where s.media_type='video' or s.media_url ~* '(cfstream:|cloudflarestream\\.com|videodelivery\\.net|\\.m3u8)'
), assets as (
  select v.id,v.restricted,a.storage_key as uid,a.id as asset_id,
    (a.user_id=v.user_id and nullif(a.legacy_post_id,'') is null) as owned
  from videos v left join public.app_media_assets a on a.storage_provider='stream'
    and a.storage_key ~ '^[0-9a-f]{32}$' and (v.media_url='cfstream:'||a.storage_key
    or v.media_url=a.public_url or v.media_url like '%/'||a.storage_key||'/%')
)
select uid, count(*)::int as story_count,
  bool_or(restricted) as restricted,
  count(distinct asset_id) = 1 and bool_and(owned is true) and (bool_and(restricted) or not bool_or(restricted)) and
  not exists(select 1 from public.app_media_assets extra where extra.storage_provider='stream' and extra.storage_key=a.uid and
    (nullif(extra.legacy_post_id,'') is not null or extra.id not in (select b.asset_id from assets b where b.uid=a.uid))) and
  not exists(select 1 from public.app_posts p where position(a.uid in p.media::text)>0
    or position(a.uid in p.metadata::text)>0 or position(a.uid in p.editor_data::text)>0
    or position(a.uid in p.media_dimensions::text)>0
    or exists (select 1 from assets b where b.uid=a.uid and
      (position(b.asset_id in p.metadata::text)>0 or position(b.asset_id in p.media::text)>0 or position(b.asset_id in p.media_dimensions::text)>0)))
  and not exists(select 1 from public.app_messages m where position(a.uid in m.media_url)>0 or position(a.uid in m.media::text)>0)
  and not exists(select 1 from public.app_group_messages m where position(a.uid in m.media_url)>0 or position(a.uid in m.media::text)>0)
  and not exists(select 1 from public.app_post_objects o where position(a.uid in o.public_data::text)>0)
  as exclusive
from assets a group by uid`;
async function inventory(){
const response=await fetch(`https://api.supabase.com/v1/projects/${env.SUPABASE_PROJECT_REF}/database/query`,{
  method:'POST',headers:{Authorization:`Bearer ${env.SUPABASE_ACCESS_TOKEN}`,'Content-Type':'application/json'},
  body:JSON.stringify({query,read_only:true}),signal:AbortSignal.timeout(30_000)
});
assert.ok(response.ok, 'Story reference inventory HTTP '+response.status);
return response.json();
}
const rows=await inventory();
const creds={account:env.CLOUDFLARE_ACCOUNT_ID,token:env.CLOUDFLARE_STREAM_TOKEN || env.CLOUDFLARE_MEDIA_API_TOKEN || env.CLOUDFLARE_API_TOKEN};
const counts={stories:0,protected:0,publicOnly:0,sharedPublic:0,exclusiveUnsigned:0,ambiguous:0,providerUnconfirmed:0};
for(const row of rows){
  counts.stories+=row.story_count;
  if(!row.restricted){
    counts.publicOnly++;
    // Public Story-only videos also expire. Public media shared elsewhere must retain its original access.
    if(!row.exclusive){counts.sharedPublic++;continue;}
  }
  if(!row.uid){ counts.ambiguous++; continue; }
  try {
    if(await requiresSignedStoryPlayback(creds,row.uid))counts.protected++;
    else if(row.exclusive && process.argv.includes('--protect')){
      // Refresh the cross-reference check immediately before changing this one asset.
      const fresh=(await inventory()).find(record=>record.uid===row.uid && record.exclusive);
      if(!fresh){counts.ambiguous++; continue;}
      const result=await fetch(`https://api.cloudflare.com/client/v4/accounts/${creds.account}/stream/${row.uid}`,{
        method:'POST',headers:{Authorization:`Bearer ${creds.token}`,'Content-Type':'application/json'},
        body:JSON.stringify({requireSignedURLs:true}),signal:AbortSignal.timeout(15_000),redirect:'error'
      });
      if(!result.ok || !(await result.json()).success || !await requiresSignedStoryPlayback(creds,row.uid)){
        counts.providerUnconfirmed++; continue;
      }
      counts.protected++;
    }else if(row.exclusive)counts.exclusiveUnsigned++;
    else counts.ambiguous++;
  }catch{counts.providerUnconfirmed++;}
}
console.log(JSON.stringify(counts));
if(process.argv.includes('--require-protection'))assert.equal(counts.exclusiveUnsigned+counts.ambiguous+counts.providerUnconfirmed,0,'Existing Story protection remains unconfirmed');
