import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {mkdtemp, readFile, rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {setTimeout as delay} from 'node:timers/promises';
import {cloudflareTusCreationHeaders,allowedCloudflareDirectUploadUrl} from '../src/media-upload.ts';
import {signStoryPlayback,requiresSignedStoryPlayback} from '../src/story-stream.ts';
const env=process.env;
const credentials={account:env.CLOUDFLARE_ACCOUNT_ID,token:env.CLOUDFLARE_STREAM_TOKEN || env.CLOUDFLARE_MEDIA_API_TOKEN || env.CLOUDFLARE_API_TOKEN};
const base=`https://api.cloudflare.com/client/v4/accounts/${credentials.account}/stream`;
const headers={Authorization:`Bearer ${credentials.token}`};
const dir=await mkdtemp(join(tmpdir(),'captro-private-story-'));
let fixture;
try {
  const file=join(dir,'synthetic.mp4');
  execFileSync('ffmpeg',['-loglevel','error','-f','lavfi','-i','color=c=green:s=160x240:d=1','-c:v','libx264','-pix_fmt','yuv420p','-movflags','+faststart',file]);
  const bytes=await readFile(file);
  const intent=await fetch(base+'?direct_user=true',{method:'POST',headers:cloudflareTusCreationHeaders({
    token:credentials.token,fileSize:bytes.length,maxDurationSeconds:60,requireSignedURLs:true,
    creatorId:'captro-release-fixture',filename:'synthetic.mp4'
  })});
  assert.equal(intent.status,201,'Synthetic Story upload intent HTTP '+intent.status);
  fixture=intent.headers.get('stream-media-id');
  assert.match(fixture,/^[a-f0-9]{32}$/);
  const destination=intent.headers.get('Location');
  assert.ok(allowedCloudflareDirectUploadUrl('stream',destination));
  const upload=await fetch(destination,{method:'PATCH',headers:{'Tus-Resumable':'1.0.0','Upload-Offset':'0','Content-Type':'application/offset+octet-stream'},body:bytes});
  assert.equal(upload.status,204,'Synthetic Story upload HTTP '+upload.status);
  let ready=false;
  for(let i=0;i<30 && !ready;i++){
    const info=await fetch(base+'/'+fixture,{headers}).then(r=>r.json());
    assert.notEqual(info.result?.status?.state,'error','Synthetic encoding failed');
    ready=info.result?.status?.state==='ready';
    if(!ready)await delay(4000);
  }
  assert.ok(ready,'Synthetic encoding timed out');
  assert.ok(await requiresSignedStoryPlayback(credentials,fixture),'Cloudflare did not enforce signed-only upload');
  const signed=await signStoryPlayback(credentials,fixture,Date.now()+300_000);
  for(const path of ['/manifest/video.m3u8','/thumbnails/thumbnail.jpg?time=0s']){
    const privateResponse=await fetch(signed+path,{redirect:'follow',signal:AbortSignal.timeout(15000)});
    assert.equal(privateResponse.status,200,'Signed fixture playback or moderation image unavailable');
    if(path.includes('m3u8'))assert.ok((await privateResponse.text()).startsWith('#EXTM3U'));
    const unsignedResponse=await fetch('https://videodelivery.net/'+fixture+path,{signal:AbortSignal.timeout(15000)});
    assert.ok([401,403,404].includes(unsignedResponse.status),'Fixture accepted an unsigned request, HTTP '+unsignedResponse.status);
  }
  if(process.argv.includes('--staging')){
    execFileSync(process.execPath,['scripts/staging-launch-security.mjs','--private-story'],{
      cwd:new URL('../',import.meta.url),stdio:'inherit',env:{...env,STORY_FIXTURE_UID:fixture}
    });
  }
  console.log('PASS synthetic Story: iOS TUS upload, signed-only origin, signed manifest and moderation sample, unsigned requests denied.');
}finally{
  await rm(dir,{recursive:true,force:true});
  if(fixture && /^[a-f0-9]{32}$/.test(fixture)){
    const cleanup=await fetch(base+'/'+fixture,{method:'DELETE',headers});
    assert.ok(cleanup.ok,'Temporary fixture cleanup HTTP '+cleanup.status);
  }
}
