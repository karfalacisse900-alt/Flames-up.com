import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
const baseline='80400a6aed22a82d4ab82df88ab5916765a756ef';
const git=(...args)=>execFileSync('git',args,{encoding:'utf8'}).trim();
const paths=['backend-cf/src','backend-cf/wrangler.toml','backend-cf/package.json','backend-cf/package-lock.json'];
assert.deepEqual(git('diff','--name-only',baseline,'HEAD','--',...paths).split('\n'),[
  'backend-cf/src/chat-idempotency.ts',
  'backend-cf/src/feed-pagination.ts',
  'backend-cf/src/home-posts.ts',
  'backend-cf/src/index.ts',
  'backend-cf/src/listing-lifecycle.ts',
  'backend-cf/src/notes-discovery.ts',
  'backend-cf/src/retired-posting.ts',
  'backend-cf/src/tea-conversations.ts',
  'backend-cf/src/tea.ts',
]);
const base=`https://api.cloudflare.com/client/v4/accounts/${process.env.CLOUDFLARE_ACCOUNT_ID}/workers/scripts/flames-up-api`;
async function read(path){const r=await fetch(base+path,{headers:{Authorization:'Bearer '+process.env.CLOUDFLARE_API_TOKEN}});assert.equal(r.status,200);const b=await r.json();assert.equal(b.success,true);return b.result;}
const deployment=(await read('/deployments')).deployments[0];
assert.equal(deployment.versions.length,1);assert.equal(deployment.versions[0].percentage,100);
const version=deployment.versions[0].version_id;
const metadata=await read('/versions/'+version);
const message=metadata.annotations?.['workers/message'] || '';
const source=message.match(/[a-f0-9]{40}$/)?.[0];assert.ok(source,'Deployed source annotation missing');
if(process.argv.includes('--after'))assert.equal(source,process.env.GITHUB_SHA);
else assert.equal(git('diff','--name-only',source,baseline,'--',...paths),'','Production differs from reviewed baseline');
if(process.env.EXPECTED_VERSION && !process.argv.includes('--after'))assert.equal(version,process.env.EXPECTED_VERSION);
console.log(JSON.stringify({version,source,scope:'Notes Open Calls, Nearby and private interest replies'}));
