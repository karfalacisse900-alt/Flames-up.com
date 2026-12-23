import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
const baseline='d4b6fd5e681232c91991771d1f57c441c85055b7';
const git=(...args)=>execFileSync('git',args,{encoding:'utf8'}).trim();
const paths=['backend-cf/src','backend-cf/wrangler.toml','backend-cf/package.json','backend-cf/package-lock.json'];
// Deployed version keeps the same script and uses the built-in defaults to
// reserve four secret bindings. Prevent later runs from adding the defaults back.
assert.equal(git('diff','--name-only',baseline,'HEAD','--',...paths),'backend-cf/wrangler.toml');
assert.equal(git('rev-parse','HEAD:backend-cf/wrangler.toml'),'beb83ee1247bb44335c4a57fa8b706254d0e0a26');
const base=`https://api.cloudflare.com/client/v4/accounts/${process.env.CLOUDFLARE_ACCOUNT_ID}/workers/scripts/flames-up-api`;
async function read(path){const r=await fetch(base+path,{headers:{Authorization:'Bearer '+process.env.CLOUDFLARE_API_TOKEN}});assert.equal(r.status,200);const b=await r.json();assert.equal(b.success,true);return b.result;}
const deployment=(await read('/deployments')).deployments[0];
assert.equal(deployment.versions.length,1);assert.equal(deployment.versions[0].percentage,100);
const version=deployment.versions[0].version_id;
const metadata=await read('/versions/'+version);
const message=metadata.annotations?.['workers/message'] || '';
const source=message.match(/[a-f0-9]{40}$/)?.[0];assert.ok(source,'Deployed source annotation missing');
if(process.argv.includes('--after'))assert.equal(source,process.env.GITHUB_SHA);
else assert.equal(git('diff','--name-only',source,process.env.GITHUB_SHA===source?'HEAD':baseline,'--',...paths),'','Production differs from reviewed baseline');
if(process.env.EXPECTED_VERSION && !process.argv.includes('--after'))assert.equal(version,process.env.EXPECTED_VERSION);
const bindings=new Set((metadata.resources?.bindings||[]).map(b=>b.name));
const needed=['APNS_KEY_ID','APNS_TEAM_ID','APNS_BUNDLE_ID','APNS_PRIVATE_KEY'];
const missingPush=needed.filter(k=>!bindings.has(k));
const pushBindings=missingPush.length===0;
assert.ok(pushBindings,'Apple push settings missing');
console.log(JSON.stringify({bindingCount:bindings.size,missingPush}));
console.log(JSON.stringify({version,source,pushBindings,scope:'Notes Open Calls, Nearby and private interest replies'}));
