// Set APNs bindings without rebuilding code, changing any other variables or touching Apple credentials.
import {createPrivateKey} from 'node:crypto';
const expected = process.env.EXPECTED_VERSION;
const source = 'd4b6fd5e681232c91991771d1f57c441c85055b7';
const name = 'flames-up-api';
const account = process.env.CLOUDFLARE_ACCOUNT_ID;
const root = 'https://api.cloudflare.com/client/v4/accounts/'+account+'/workers/';
const path = 'scripts/'+name;
const bindings = ['APNS_BUNDLE_ID','APNS_TEAM_ID','APNS_KEY_ID','APNS_PRIVATE_KEY'];
function check(ok,err) { if (!ok) throw Error(err); }
async function api(route, method='GET', body) {
  const response=await fetch(root+route,{method,headers:{
    authorization:'Bearer '+process.env.CLOUDFLARE_API_TOKEN,
    'content-type':method==='PATCH'?'application/merge-patch+json':'application/json'
  },redirect:'error',body:body && JSON.stringify(body)});
  const result=await response.json().catch(()=>null);
  if (!response.ok || !result?.success) {
    const error=result?.errors?.[0];
    const explanation=String(error?.message||'').replace(/-----[\s\S]*$/,'').replace(/[a-zA-Z0-9+/_=-]{20,}/g,'[redacted]').slice(0,235);
    throw Error('Cloudflare '+method+' HTTP '+response.status+' code '+Number(error?.code)+' '+explanation);
  }
  return result.result;
}
async function liveVersion() {
  const live=(await api(path+'/deployments')).deployments[0].versions;
  check(live.length===1 && live[0].percentage===100,'Expected one active release');
  return live[0].version_id;
}
// The deployment limit counts both plaintext bindings and secrets. These
// explicit defaults are equivalent to the code in the pinned release.
const defaults={
  "CLOUDFLARE_IMAGE_TRANSFORMS_ENABLED": "true",
  "CLOUDFLARE_IMAGE_TRANSFORM_BASE_URL": "https://api.flames-up.com",
  "APP_STORE_BUNDLE_ID": "com.captro.app",
  "MEDIA_BACKUP_MAX_VIDEO_BYTES": "95000000"
};
const summary = v=>v.resources.bindings.filter(b=>!bindings.includes(b.name) && !(b.name in defaults)).map(b=>b.name+':'+b.type).sort().join(',');
const complete = v=>bindings.every(key=>v.resources.bindings.some(b=>b.name===key && b.type==='secret_text'));
const current=await liveVersion();
const prior=await api(path+'/versions/'+current);
check(expected==='05e4d464-32b1-4640-bbed-5cb553419a83' && current===expected,'Production changed');
check(prior.annotations['workers/message'].endsWith(source),'Unexpected code revision');
check(!prior.resources.bindings.some(b=>bindings.includes(b.name)),'Refusing to replace an existing push key');
check((await api(path+'/versions')).items[0].id===expected,'Newer version is pending');
for (const [key,value] of Object.entries(defaults)) {
  const item=prior.resources.bindings.find(b=>b.name===key);
  check(item?.type==='plain_text' && item.text===value,'Unexpected production setting '+key);
}
if (process.env.APPLY!=='true') {
  check(prior.resources?.script?.etag,'Missing Worker script digest');
  console.log('Verified production revision, script digest, latest version and empty APNs bindings');
  process.exit(0);
}
const values={APNS_KEY_ID:'424NW95W59',APNS_TEAM_ID:'56C9MBK53P',APNS_BUNDLE_ID:'com.captro.app',
  APNS_PRIVATE_KEY:process.env.CAPTRO_PUSH_SETUP.trim()};
check(values.APNS_BUNDLE_ID==='com.captro.app' && values.APNS_TEAM_ID==='56C9MBK53P' &&
  /^[A-Z0-9]{10}$/.test(values.APNS_KEY_ID) &&
  createPrivateKey(values.APNS_PRIVATE_KEY).asymmetricKeyDetails?.namedCurve==='prime256v1','Wrong app or key type');
const env=Object.fromEntries(bindings.map(key=>[key,{type:'secret_text',text:values[key]}]));
for(const key of Object.keys(defaults)) env[key]=null;
const annotations={'workers/message':'Configure Captro production notifications '+source};
const created=await api('workers/'+name+'/versions/latest','PATCH',{env,annotations});
const candidate=await api(path+'/versions/'+created.id);
check(!candidate.resources.bindings.some(b=>b.name in defaults),'Defaults were not removed');
check(complete(candidate) && summary(candidate)===summary(prior),'Unexpected bindings');
check(candidate.annotations['workers/message']===annotations['workers/message'],'Check version annotation');
check(candidate.resources.script.etag && candidate.resources.script.etag===prior.resources.script.etag,'Worker code differs');
check(await liveVersion()===expected,'Concurrent deployment');
await api(path+'/deployments','POST',{strategy:'percentage',versions:[{version_id:created.id,percentage:100}],annotations});
check(await liveVersion()===created.id,'Could not confirm live deployment');
console.log(JSON.stringify({version:created.id,code:source,pushBindings:true,unchangedScript:true}));
