// Read-only service evidence. Never print tokens, media URLs, or customer data.
import {createPrivateKey, sign, createHash} from 'node:crypto';
import {findApp} from './find-app.mjs';
const report = {};
let workerBindings=[],streamSample=[];
async function check(name, fn) { try { report[name] = await fn(); } catch(e) { report[name] = {error:e.message}; } }
async function json(url, token) {
 const r=await fetch(url,{headers:{Authorization:'Bearer '+token},signal:AbortSignal.timeout(30000)});
 const j=await r.json().catch(()=>({})); if(!r.ok)throw Error('HTTP '+r.status+' '+(j.errors?.[0]?.code??'')); return j;
}
const cf=path=>json('https://api.cloudflare.com/client/v4/accounts/'+process.env.CLOUDFLARE_ACCOUNT_ID+path,process.env.CLOUDFLARE_API_TOKEN);
await check('workerBaseline',async()=>{
 const root='/workers/scripts/flames-up-api';const deployments=(await cf(root+'/deployments')).result.deployments;
 const version=deployments[0].versions[0].version_id;
 const metadata=(await cf(root+'/versions/'+version)).result;
 const settings=(await cf(root+'/settings')).result;
 const bindings=settings.bindings;workerBindings=bindings;
 return {version,annotations:metadata.annotations,configurationHash:createHash('sha256').update(JSON.stringify(bindings.slice().sort((a,b)=>a.name.localeCompare(b.name)))).digest('hex'),
  readiness:bindings.filter(b=>b.type==='plain_text'&&['CAPTRO_CREATOR_SUPPORT','CAPTRO_ACCOUNT_CLEANUP_MANIFEST','CAPTRO_BUSINESS_TEST_CHECKOUT','CAPTRO_PAYMENT_RECOVERY_ACTIONS','STRIPE_MODE'].includes(b.name)).map(b=>({name:b.name,value:b.text}))};
});
await check('streamSubscriptions',async()=>{
 const j=await cf('/subscriptions'); return (j.result??[]).map(s=>({product:s.rate_plan?.public_name??s.rate_plan?.id,status:s.state,currentPeriodEnd:s.current_period_end,canceled:s.canceled_on}));
});
await check('streamPlayback',async()=>{
 const j=await cf('/stream?limit=5'); const clips=j.result??[];streamSample=clips;
 return Promise.all(clips.map(async c=>{
  const url=c.playback?.hls;let manifestStatus=null,segmentStatus=null,mediaSegmentStatus=null;
  if(url){const r=await fetch(url,{signal:AbortSignal.timeout(20000)});manifestStatus=r.status;
   if(r.ok){const text=await r.text();const child=text.split('\n').find(l=>l.trim()&&!l.startsWith('#'));
    if(child){const s=await fetch(new URL(child,url),{signal:AbortSignal.timeout(20000)});segmentStatus=s.status;
      if(s.ok){const playlist=await s.text();const segment=playlist.split('\n').find(l=>l.trim()&&!l.startsWith('#'));
       if(segment){const bytes=await fetch(new URL(segment,s.url),{headers:{Range:'bytes=0-1023'},signal:AbortSignal.timeout(20000)});mediaSegmentStatus=bytes.status;await bytes.body?.cancel();}}
    }}
  }
  return {ready:c.readyToStream,status:c.status?.state,created:c.created,manifestStatus,playlistStatus:segmentStatus,mediaSegmentStatus};
 }));
});
await check('videoBackupInventory',async()=>{
 const db=workerBindings.find(b=>b.type==='d1'&&b.name==='DB');if(!db)throw Error('D1 inventory binding unavailable');
 async function query(sql,params=[]) {
  const r=await fetch('https://api.cloudflare.com/client/v4/accounts/'+process.env.CLOUDFLARE_ACCOUNT_ID+'/d1/database/'+db.id+'/query',{method:'POST',headers:{Authorization:'Bearer '+process.env.CLOUDFLARE_API_TOKEN,'Content-Type':'application/json'},body:JSON.stringify({sql,params}),signal:AbortSignal.timeout(30000)});
  const j=await r.json();if(!r.ok||!j.success)throw Error('Backup inventory HTTP '+r.status);return j.result?.[0]?.results??[];
 }
 const inventory=await query("SELECT provider,backup_status,count(*) AS records FROM media_backups WHERE media_kind='video' GROUP BY provider,backup_status");
 const ids=streamSample.map(c=>c.uid);const sample=ids.length?await query('SELECT count(distinct provider_id) AS backed_sample FROM media_backups WHERE provider_id IN ('+ids.map(()=>'?').join(',')+") AND backup_status='stored' AND length(r2_key)>0",ids):[];
 return {inventory,sampledClips:ids.length,sampleWithStoredBackupRecord:sample[0]?.backed_sample??0,objectsVerified:false,completeCoverageVerified:false};
});
await check('appStore',async()=>{
 const now=Math.floor(Date.now()/1000),enc=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
 const input=enc({alg:'ES256',kid:process.env.APP_STORE_CONNECT_API_KEY_ID,typ:'JWT'})+'.'+enc({iss:process.env.APP_STORE_CONNECT_API_ISSUER_ID,iat:now,exp:now+600,aud:'appstoreconnect-v1'});
 const key=createPrivateKey(Buffer.from(process.env.APP_STORE_CONNECT_API_KEY_BASE64,'base64'));
 const token=input+'.'+sign('sha256',Buffer.from(input),{key,dsaEncoding:'ieee-p1363'}).toString('base64url');
 const get=path=>json('https://api.appstoreconnect.apple.com/v1/'+path,token);
 const app=await findApp(get,'com.captro.app');
 const infos=await get(`apps/${app.id}/appInfos`);const out=[];
 for(const i of infos.data??[]){const rating=await get(`appInfos/${i.id}/ageRatingDeclaration`);out.push({state:i.attributes?.appStoreState,ageRating:rating.data?.attributes});}
 const versions=await get(`apps/${app.id}/appStoreVersions?filter[platform]=IOS&limit=3`);
 const localizations=[];for(const v of versions.data??[]){
  const loc=await get(`appStoreVersions/${v.id}/appStoreVersionLocalizations`);
  let build;try {const b=await get(`appStoreVersions/${v.id}/build`);build=b.data?{number:b.data.attributes.version,uploaded:b.data.attributes.uploadedDate,minimumOS:b.data.attributes.minOsVersion}:null;}catch(e){build={unverified:e.message};}
  localizations.push({version:v.attributes.versionString,state:v.attributes.appStoreState,build,urls:loc.data.map(l=>({locale:l.attributes.locale,marketing:l.attributes.marketingUrl,support:l.attributes.supportUrl}))});
 }
 const privacy=[];for(const i of infos.data??[]){const loc=await get(`appInfos/${i.id}/appInfoLocalizations`);privacy.push(...loc.data.map(l=>({locale:l.attributes.locale,url:l.attributes.privacyPolicyUrl})));}
 return {ratings:out,localizations,privacy};
});
for(const url of ['https://captro.app','https://captro-site.pages.dev','https://captro-site.pages.dev/support/','https://captro-site.pages.dev/legal/privacy/','https://captro-site.pages.dev/legal/terms/'])await check(url,async()=>{const r=await fetch(url,{signal:AbortSignal.timeout(20000)});return {status:r.status,finalURL:r.url};});
console.log(JSON.stringify(report,null,2));
