import assert from 'node:assert/strict';
import {readFile,writeFile,mkdir} from 'node:fs/promises';
import {resolve,join} from 'node:path';
import {randomUUID,randomBytes,createHash} from 'node:crypto';
import {spawn,execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {setTimeout as sleep} from 'node:timers/promises';
const ref='ylytxuvabfsqmaimdbte',base=`https://${ref}.supabase.co`,api='http://127.0.0.1:8788/api';
assert.equal(process.env.GITHUB_ACTIONS,'true');
const evidence=[],users=[];let worker,service,anon;
const badgeRequestID=randomUUID();
async function req(url,init={},statuses=[200]) {
 const r=await fetch(url,{...init,signal:AbortSignal.timeout(60000)});const body=await r.json().catch(()=>null);
 if(!statuses.includes(r.status))throw Error(`${new URL(url).pathname}: HTTP ${r.status} ${String(body?.code??body?.error_code??'').slice(0,80)}`);
 return body;
}
const management=(path,body)=>req(`https://api.supabase.com/v1/projects/${ref}/${path}`,{method:body?'POST':'GET',headers:{Authorization:'Bearer '+process.env.SUPABASE_ACCESS_TOKEN,'Content-Type':'application/json'},...(body?{body:JSON.stringify(body)}:{})},[200,201]);
const sql=query=>management('database/query',{query});
const headers=token=>({apikey:anon,Authorization:'Bearer '+token,'Content-Type':'application/json'});
const admin=()=>({...headers(service),apikey:service,Prefer:'return=representation'});
const insert=(table,body)=>req(base+'/rest/v1/'+table,{method:'POST',headers:admin(),body:JSON.stringify(body)},[201]);
const call=(path,token,method='GET',body,statuses=[200])=>req(api+path,{method,headers:headers(token??anon),...(body?{body:JSON.stringify(body)}:{})},statuses);
async function check(name,fn){await fn();evidence.push(name);console.log('PASS '+name);}
const profileOnly = process.argv.includes('--profile-avatar');
const homePhotoOnly = process.argv.includes('--home-photo') || profileOnly;
async function run() {
try {
 // The Home submission probe uses the existing staging application schema via REST.
 if (!homePhotoOnly) {
  const [state]=await sql("select count(*)::int n from pg_tables where schemaname='public'");
  if(state.n===0){
   let schema=await readFile(join(process.env.RUNNER_TEMP,'captro-schema.sql'),'utf8');
   assert.ok(schema.includes('app_messages')&&schema.includes('captro_tea_club'));
   assert.ok(!/^COPY |^INSERT INTO /m.test(schema),'Schema only, never production rows');
   schema=schema.replace(/^\\.*$/gm,'').replace(/CREATE SCHEMA ("?\w+"?);/g,'CREATE SCHEMA IF NOT EXISTS $1;');
   await sql('begin;'+schema+'commit;');console.log('Initialized empty staging with production DDL only.');
  }
  await sql(await readFile(new URL('../../supabase/migrations/20261121172516_tea_report_and_block_safety.sql',import.meta.url),'utf8'));
  await sql(await readFile(new URL('../../supabase/migrations/20261121190047_club_block_read_boundary.sql',import.meta.url),'utf8'));
  await check('staging service role can append audit events but cannot mutate or truncate them', async () => {
   await sql(await readFile(new URL('../../supabase/migrations/20261127002206_restrict_admin_audit_to_append.sql',import.meta.url),'utf8'));
   const [grants] = await sql("select has_table_privilege('service_role','public.app_audit_logs','INSERT') allowed, has_any_column_privilege('service_role','public.app_audit_logs','UPDATE') or has_table_privilege('service_role','public.app_audit_logs','DELETE, TRUNCATE') mutable");
   assert.equal(grants.allowed,true); assert.equal(grants.mutable,false);
  });
 }
 const keys=await management('api-keys');service=keys.find(k=>k.name==='service_role')?.api_key;anon=keys.find(k=>k.name==='anon')?.api_key;
 assert.ok(service&&anon,'Staging legacy API keys required');
 const dir=join(process.env.RUNNER_TEMP,'captro-staging-worker');await mkdir(dir,{recursive:true});
 const imagesConfig = await readFile(new URL('../wrangler.toml',import.meta.url),'utf8');
 const deliveryHash = imagesConfig.match(/^CLOUDFLARE_IMAGES_ACCOUNT_HASH\s*=\s*"([^"]+)"/m)?.[1];
 if(homePhotoOnly) assert.ok(deliveryHash,'Image delivery account is configured');
 const config={name:'captro-staging-security',main:resolve('src/index.ts'),compatibility_date:'2024-12-01',compatibility_flags:['nodejs_compat'],
  ...(homePhotoOnly || !process.env.STAGING_MODERATION_KEY ? {ai:{binding:'AI',remote:true}} : {}),
  d1_databases:[{binding:'DB',database_name:'ephemeral-security',database_id:'00000000-0000-0000-0000-000000000001'}],
  r2_buckets:[{binding:'MEDIA_BACKUP',bucket_name:'fixture-backups'}],
  kv_namespaces:[{binding:'KV',id:'00000000000000000000000000000001'}],
  vars:{ENVIRONMENT:'test',DATABASE_PRIMARY:'supabase_postgres',SUPABASE_URL:base,STRIPE_MODE:'test',FRONTEND_URL:'https://captro-site.pages.dev',CAPTRO_ACCOUNT_CLEANUP_MANIFEST:'blocked'}};
 await writeFile(join(dir,'wrangler.json'),JSON.stringify(config));
 await writeFile(join(dir,'.dev.vars'),Object.entries({SUPABASE_ANON_KEY:anon,SUPABASE_SERVICE_ROLE_KEY:service,...(homePhotoOnly ? {
    CLOUDFLARE_ACCOUNT_ID:process.env.CLOUDFLARE_ACCOUNT_ID,CLOUDFLARE_IMAGES_TOKEN:process.env.CLOUDFLARE_API_TOKEN,CLOUDFLARE_IMAGES_ACCOUNT_HASH:deliveryHash
  } : {}),...(!homePhotoOnly && process.env.STAGING_MODERATION_KEY ? {OPENAI_API_KEY:process.env.STAGING_MODERATION_KEY} : {}),JWT_SECRET:randomBytes(32).toString('hex')}).map(([k,v])=>`${k}=${JSON.stringify(v)}`).join('\n'),{mode:0o600});
 worker=spawn(process.execPath,[resolve('node_modules/wrangler/bin/wrangler.js'),'dev','--config',join(dir,'wrangler.json'),'--ip','127.0.0.1','--port','8788'],{stdio:['ignore','pipe','pipe'],env:{...process.env,WRANGLER_SEND_METRICS:'false'}});
 // Only report allowlisted diagnostic codes, never request text, keys, or headers.
 for (const stream of [worker.stdout, worker.stderr]) stream.on('data', chunk => {
  const diagnostic = String(chunk).match(/STORY_AI_(?:HTTP_\d{3}|INVALID_OUTPUT|REQUEST_FAILED|BINDING_MISSING)|authentication error|permission denied/i);
  if (diagnostic) console.warn('Staging classifier: '+diagnostic[0]);
 });
 let ready=false;for(let i=0;i<60;i++){ready=await fetch(api,{signal:AbortSignal.timeout(1000)}).then(r=>r.ok).catch(()=>false);if(ready)break;await sleep(1000);}assert.ok(ready,'Local candidate Worker starts');
 for(const label of ['a','b']) {
  const email=`captro-readiness-${randomUUID()}@example.com`,password=randomBytes(24).toString('hex');
  const u=await req(base+'/auth/v1/admin/users',{method:'POST',headers:admin(),body:JSON.stringify({email,password,email_confirm:true})},[200,201]);users.push({...u,email,password});
  const session=await req(base+'/auth/v1/token?grant_type=password',{method:'POST',headers:{apikey:anon,'Content-Type':'application/json'},body:JSON.stringify({email,password})});
  users.at(-1).token=session.access_token;
  await call('/auth/supabase',null,'POST',{access_token:session.access_token,terms_version:'2026-07-03',terms_accepted_at:new Date().toISOString(),full_name:'Captro staging '+label});
 }
 if (profileOnly) {
  const [owner,reader]=users;
  let assetKey;
  try {
   const bytes=await readFile(new URL('../../ios_native/MIRA/Sources/MIRANative/Resources/CaptroAvatars.xcassets/01-rust-knit.imageset/image.png',import.meta.url));
   const intent=await call('/media/upload-intent',owner.token,'POST',{filename:'staging-avatar.png',media_type:'image',mime_type:'image/png',file_size:bytes.length,width:512,height:512},[201]);
   const [asset]=await req(base+'/rest/v1/app_media_assets?select=storage_key&id=eq.'+intent.media_id,{headers:admin()});
   assetKey=asset.storage_key;
   const form=new FormData();form.set('file',new Blob([bytes],{type:'image/png'}),'staging-avatar.png');
   assert.ok((await fetch(intent.upload_url,{method:'POST',body:form,signal:AbortSignal.timeout(60000)})).ok);
   const complete=await call('/media/complete',owner.token,'POST',{media_id:intent.media_id,width:512,height:512,file_size:bytes.length},[200,202]);
   assert.ok(complete.public_url,'Avatar screening must approve the uploaded PNG');
   await call('/users/me',owner.token,'PUT',{profile_image:complete.public_url});
   const peer=await call('/users/'+owner.id,reader.token);
   assert.equal(peer.profile_image,complete.public_url);
   const own=await call('/auth/me',owner.token);
   assert.equal(own.profile_image,complete.public_url);
   console.log('PASS supplied PNG uploaded, saved, reopened and read by a second ordinary account');
   const trending=await call('/music/audius/trending?limit=1',owner.token);
   const track=trending.tracks[0];assert.ok(track?.id);
   await call('/music/audius/favorites',owner.token,'POST',track);
   const session=await req(base+'/auth/v1/token?grant_type=password',{method:'POST',headers:{apikey:anon,'Content-Type':'application/json'},body:JSON.stringify({email:owner.email,password:owner.password})});
   const favorites=await call('/music/audius/favorites',session.access_token);
   assert.ok(favorites.tracks.some(t=>t.id===track.id));
   const other=await call('/music/audius/favorites',reader.token);assert.equal(other.tracks.length,0);
   await call('/music/audius/favorites/'+encodeURIComponent(track.id),session.access_token,'DELETE');
   assert.equal((await call('/music/audius/favorites',session.access_token)).tracks.length,0);
   console.log('PASS music favorite survives a new session, remains private, and can be removed');
  } finally {
   if(assetKey) {
    const response=await fetch('https://api.cloudflare.com/client/v4/accounts/'+process.env.CLOUDFLARE_ACCOUNT_ID+'/images/v1/'+encodeURIComponent(assetKey),{method:'DELETE',headers:{Authorization:'Bearer '+process.env.CLOUDFLARE_API_TOKEN}});
    assert.ok(response.ok,'Remove only this run’s uploaded avatar fixture');
   }
   await fetch(base+'/rest/v1/app_favorite_sounds?user_id=eq.'+owner.id,{method:'DELETE',headers:admin()});
  }
  return;
 }
 if (homePhotoOnly) {
  const [author, privateAuthor] = users;
  await check('guest Story rail returns only live public personal Stories from public accounts', async () => {
    await req(base+'/rest/v1/app_users?id=eq.'+privateAuthor.id, {method:'PATCH', headers:admin(),
      body:JSON.stringify({is_private:true})}, [200,204]);
    const active = {user_id:author.id, visibility:'public', status:'active', content:'Staging Story',
      media_type:'text', metadata:{}, expires_at:new Date(Date.now()+3600000).toISOString()};
    const variants = [{}, {visibility:'private'}, {visibility:'followers'}, {metadata:{club_id:randomUUID()}},
      {user_id:privateAuthor.id}, {expires_at:new Date(Date.now()-1000).toISOString()}];
    const fixtures = variants.map(v=>({...active,...v,id:randomUUID()}));
    await insert('app_stories',fixtures);
    const groups = await req(api+'/statuses/public');
    const ids = groups.flatMap(g=>g.statuses.map(s=>s.id));
    assert.deepEqual(fixtures.filter(s=>ids.includes(s.id)).map(s=>s.id),[fixtures[0].id]);
    await req(api+'/statuses',{},[401]);
  });
  await check('Story viewer actions use the linked post, private reply, heart and owner viewers', async () => {
    const post = randomUUID(), story = randomUUID(), link = randomUUID();
    await insert('app_posts',{id:post,legacy_post_id:post,app_user_id:author.id,user_id:author.id,
      post_type:'club',status:'active',visibility:'public',title:'Staging club'});
    await insert('app_stories',{id:story,user_id:author.id,visibility:'public',status:'active',content:'Club update',
      media_type:'text',metadata:{linked_item:{type:'club',id:link,post_id:post,title:'Staging club'}},
      expires_at:new Date(Date.now()+3600000).toISOString()});
    const peer = privateAuthor.token, path = '/statuses/'+story;
    const groups = await call('/statuses',peer);
    const item = groups.flatMap(group=>group.statuses).find(item=>item.id===story);
    assert.equal(item?.linked_item?.post_id,post);
    const linked = await call('/posts/'+item.linked_item.post_id,peer);
    assert.equal((linked.post ?? linked).id,post);
    await call(path+'/view',peer,'POST',{});
    const seen = await call(path+'/viewers',author.token);
    assert.ok(seen.viewers.some(row=>row.id===privateAuthor.id));
    await call(path+'/viewers',peer,'GET',null,[404]);
    for (const liked of [true,false]) {
      assert.equal((await call(path+'/like',peer,'POST',{liked})).liked,liked);
    }
    const sent = await call(path+'/reply',peer,'POST',{body:'Staging private reply'});
    assert.ok(sent.sent && sent.message_id);
    const messages = await call('/messages/'+privateAuthor.id,author.token);
    assert.ok((messages.messages ?? messages).some(row=>row.id===sent.message_id));
    await req(api+path+'/reply',{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'},[401]);
    await call(path,peer,'DELETE',null,[403]);
    await call(path,author.token,'DELETE');
    await call(path+'/view',peer,'POST',{},[404]);
  });
  await check('paid activities decline before reserving inventory and tip links cannot initiate checkout',async()=>{
    for (const commerceClass of ['digital','outside_app']) {
      const post=randomUUID(), item=randomUUID(), price=randomUUID();
      await insert('app_posts',{id:post,legacy_post_id:post,app_user_id:author.id,user_id:author.id,
        post_type:'club',title:'Payment availability fixture',content:'Staging',status:'active',visibility:'public'});
      await insert('app_purchasables',{id:item,post_id:post,creator_id:author.id,creator_app_user_id:author.id,
        content_type:'club',fulfillment_type:'membership',payment_model:'paid',commerce_class:commerceClass,title:'Payment availability fixture',
        public_data:commerceClass==='outside_app'?{organizerCollectionTime:'at the door'}:{}});
      await insert('app_prices',{id:price,purchasable_id:item,label:'Admission',unit_amount:1500,currency:'USD'});
      const tea=await call('/tea',privateAuthor.token);
      const listing=tea.items.find(entry=>entry.destination.id===item);
      assert.ok(listing,'Viewer can discover the staged paid club');
      const detail=await call('/tea/activity/'+item,privateAuthor.token);
      assert.equal(detail.commerce.lowestPrice.unitAmount,1500);
      if(commerceClass==='outside_app') {
        assert.equal(listing.collectionPrice,1500);
        assert.equal(listing.collectionCurrency,'USD');
        assert.equal(detail.commerce.publicData.organizerCollectionTime,'at the door');
      } else {
        assert.equal(listing.onlineUnavailable,true);
        assert.equal(listing.collectionPrice,undefined);
      }
      for(const path of ['/commerce/purchases','/payments/create','/checkout/create-payment-intent']) {
        const response=await call(path,privateAuthor.token,'POST',{contentId:post,selectedPriceId:price,idempotencyKey:randomUUID()},[409]);
        assert.equal(response.code,'COMMERCE_PAYMENTS_UNAVAILABLE');
      }
      const holds=await req(base+'/rest/v1/app_purchases?select=id&purchasable_id=eq.'+item,{headers:admin()});
      assert.equal(holds.length,0);
      const [inventory]=await req(base+'/rest/v1/app_purchasables?select=quantity_committed&id=eq.'+item,{headers:admin()});
      assert.equal(inventory.quantity_committed,0);
    }
    for(const path of ['/creator-support/handoffs','/creator-support/web/checkout','/creator-support/web/session']){
      const result=await call(path,privateAuthor.token,'POST',{},[503]);
      assert.equal(result.code,'CAPTRO_SUPPORT_UNAVAILABLE');
    }
  });
  // Schema-only staging lacks the single environment row used by the existing free-access RPC.
  // This fixture has no Stripe keys. Never switch a provisioned database between modes.
  const modes=await req(base+'/rest/v1/app_payment_environment?select=stripe_mode',{headers:admin()});
  if (!modes.length) await insert('app_payment_environment',{id:true,stripe_mode:'test'});
  else assert.equal(modes[0].stripe_mode,'test');
  await check('free meetup grants its existing access; pending paid checkout stays closed and readable',async()=>{
    const post=randomUUID(),item=randomUUID(),price=randomUUID();
    await insert('app_posts',{id:post,legacy_post_id:post,user_id:author.id,app_user_id:author.id,title:'Staging meetup',
      status:'active',visibility:'public',post_type:'meetup'});
    await insert('app_purchasables',{id:item,post_id:post,creator_id:author.id,creator_app_user_id:author.id,
      content_type:'meetup',fulfillment_type:'attendance',payment_model:'free',title:'Staging meetup'});
    await insert('app_prices',{id:price,purchasable_id:item,unit_amount:0,currency:'USD'});
    const result=await call('/commerce/purchases',privateAuthor.token,'POST',{contentId:post,selectedPriceId:price,idempotencyKey:randomUUID()});
    assert.equal(result.purchase.status,'confirmed');assert.equal(result.checkoutUrl,null);assert.equal(result.paymentSheet,null);
    const history=await call('/payments/purchases/'+result.purchase.id,privateAuthor.token);
    assert.equal(history.purchase.status,'confirmed');
    const pending=randomUUID();
    await insert('app_purchases',{id:pending,buyer_id:privateAuthor.id,buyer_app_user_id:privateAuthor.id,creator_id:author.id,
      post_id:post,purchasable_id:item,price_id:price,content_type:'meetup',fulfillment_type:'attendance',item_title:'Historical staging order',
      price_label:'Admission',quantity:1,unit_amount:1500,total_amount:1500,currency:'USD',status:'payment_pending',idempotency_key:randomUUID()});
    const denied=await call('/commerce/purchases/'+pending+'/checkout',privateAuthor.token,'POST',{},[409]);
    assert.equal(denied.code,'COMMERCE_PAYMENTS_UNAVAILABLE');
    const saved=await call('/payments/purchases/'+pending,privateAuthor.token);
    assert.equal(saved.purchase.status,'payment_pending');
  });
  const assetID = randomUUID();
  const image = 'https://example.invalid/staging-home-photo.jpg';
  const requestID = randomUUID();
  const body = {post_type:'general', content:'NYC have my heart', images:[image], media_types:['image'],
    media_asset_ids:[assetID], visibility:'public', client_request_id:requestID};
  const stored = () => req(base+'/rest/v1/app_posts?select=id,content&metadata->>client_request_id=eq.'+requestID,
    {headers:admin()});
  await insert('app_media_assets',{id:assetID,user_id:author.id,media_type:'image',storage_provider:'test',
    storage_key:assetID,public_url:image,upload_status:'uploaded',moderation_status:'pending'});
  await check('Home caption fallback still blocks a pending photo', async()=>{
    const denied = await call('/posts',author.token,'POST',body,[409]);
    assert.match(denied.code,/^MEDIA_/);
    assert.equal((await stored()).length,0);
  });
  // Exercise the post-submit boundary with a disposable approved-media fixture.
  // No production media or third-party image hosting is involved.
  await req(base+'/rest/v1/app_media_assets?id=eq.'+assetID,{method:'PATCH',headers:admin(),
    body:JSON.stringify({moderation_status:'approved'})},[200,204]);
  await check('Home photo and caption publish once through real fallback screening on retry',async()=>{
    const created = await call('/posts',author.token,'POST',body,[200,201]);
    const replay = await call('/posts',author.token,'POST',body,[200,201]);
    assert.ok(created.id); assert.equal(replay.id,created.id); assert.equal(replay.idempotent_replay,true);
    const rows=await stored(); assert.equal(rows.length,1); assert.equal(rows[0].content,body.content);
  });
  const assets = [];
  try {
    for (const [name,width,height] of [['portrait',180,320],['square',240,240],['landscape',360,240]]) {
      const bytes=await readFile(new URL('../tests/fixtures/photo-framing/'+name+'.jpg',import.meta.url));
      const intent=await call('/media/upload-intent',author.token,'POST',{filename:name+'.jpg',media_type:'image',
        mime_type:'image/jpeg',file_size:bytes.length,width,height},[201]);
      const [asset]=await req(base+'/rest/v1/app_media_assets?select=storage_key&id=eq.'+intent.media_id,{headers:admin()});
      const fixture={id:intent.media_id,key:asset.storage_key,width,height};
      assets.push(fixture);
      const form=new FormData();form.set('file',new Blob([bytes],{type:'image/jpeg'}),name+'.jpg');
      const upload=await fetch(intent.upload_url,{method:'POST',body:form,signal:AbortSignal.timeout(60000)});
      assert.ok(upload.ok,'Fixture byte upload HTTP '+upload.status);
      const complete=await call('/media/complete',author.token,'POST',{media_id:intent.media_id,width,height,file_size:bytes.length},[200,202]);
      fixture.url=complete.public_url;
      console.log('Uploaded '+name+' JPEG; moderation: '+complete.moderation_status);
    }
    assert.ok(assets.every(a=>a.url),'Staging image moderation and public delivery must approve every fixture before publishing');
    for (const [index,slides] of [...assets.map(a=>[a]),[assets[0]],assets].entries()) {
      const dimensions=slides.map(a=>({width:a.width,height:a.height,original_width:a.width,original_height:a.height,
        original_aspect_ratio:a.width/a.height,source_orientation:a===assets[0]?6:1,type:'image',framing:{version:2,
          mediaId:createHash('sha256').update(a.url.split('?')[0]).digest('hex'),sourceAspectRatio:a.width/a.height,displayAspectRatio:index===3?1:a.width/a.height,cropX:0.5,cropY:index===3?0.8:0.5}}));
      const posted=await call('/posts',author.token,'POST',{post_type:'general',content:'Framing fixture',visibility:'public',
        client_request_id:randomUUID(),images:slides.map(a=>a.url),media_asset_ids:slides.map(a=>a.id),
        media_types:slides.map(()=>'image'),media_dimensions:dimensions},[200,201]);
      const read=await call('/posts/'+posted.id,privateAuthor.token);
      const post=read.post ?? read;
      if(index===4) {
        const seen=new Set();
        for(const [i,slide] of slides.entries()) {
          for(const url of [slide.url,post.feed_media_urls?.[i],post.thumbnail_urls?.[i]].filter(Boolean)) {
            if(seen.has(url))continue;seen.add(url);
            const parsed=new URL(url);
            assert.equal(parsed.hostname,'imagedelivery.net');assert.ok(parsed.pathname.includes('/'+slide.key+'/'));
            const response=await fetch(url,{headers:{Accept:'image/jpeg'},signal:AbortSignal.timeout(30000)});
            assert.ok(response.ok,'CDN fixture GET HTTP '+response.status);
            const file=join(dir,'cdn-'+i+'-'+seen.size+'.jpg');
            await writeFile(file,Buffer.from(await response.arrayBuffer()));
            const {stdout}=await promisify(execFile)('convert',[file,'-auto-orient','-format','%w %h','info:']);
            const [w,h]=stdout.trim().split(' ').map(Number);
            assert.ok(Math.abs(w/h-slide.width/slide.height)<0.01,'Delivery preserves upright aspect ratio');
          }
        }
        console.log('PASS original and returned CDN variants preserve upright dimensions');
      }
      const saved=post.media_dimensions;
      assert.deepEqual(saved.map(d=>d.framing.mediaId),dimensions.map(d=>d.framing.mediaId));
      assert.deepEqual(saved.map(d=>[d.framing.displayAspectRatio,d.framing.cropY]),dimensions.map(d=>[d.framing.displayAspectRatio,d.framing.cropY]));
    }
    console.log('PASS published portrait, square, landscape, crop and mixed carousel framing');
    await check('published Home music survives feed and detail reads for a second account', async () => {
      const { tracks } = await call('/music/audius/trending?limit=5', author.token);
      const track = tracks.find(item => item.track_id && item.title && item.artist);
      assert.ok(track, 'Audius returned a selectable track');
      const resolved = await call('/music/audius/stream/'+encodeURIComponent(track.track_id), author.token);
      const audio = await fetch(resolved.stream_url, {headers:{Range:'bytes=0-511'},signal:AbortSignal.timeout(15000)});
      assert.ok(audio.ok && audio.headers.get('content-type')?.startsWith('audio/'), 'Audius stream returns audio');
      await audio.body.cancel();
      const selection = {audio_provider:'audius',audio_track_id:track.track_id,audio_title:track.title,
        audio_artist:track.artist,audio_stream_url:resolved.stream_url,audio_start_time:5,audio_duration:30};
      // The video fixture represents a previously uploaded and approved asset. This
      // exercises publishing and hydration without provisioning a live Stream asset.
      const video = {id:randomUUID(),url:'https://media.w3.org/2010/05/sintel/trailer.mp4'};
      const original = await fetch(video.url,{headers:{Range:'bytes=0-1023'},signal:AbortSignal.timeout(15000)});
      assert.ok(original.ok && original.headers.get('content-type')?.startsWith('video/mp4'));
      const sample = Buffer.from(await original.arrayBuffer());
      assert.ok(sample.includes(Buffer.from('ftyp')), 'Staging fixture has an MP4 file header');
      await insert('app_media_assets',{id:video.id,user_id:author.id,media_type:'video',storage_provider:'test',
        storage_key:video.id,public_url:video.url,upload_status:'uploaded',moderation_status:'approved'});
      const cases = [
        [[assets[0],video,assets[1]],['image','video','image'],selection],
        [[assets[0]],['image'],{...selection,audio_start_time:0,audio_duration:3}],
        [[video],['video'],selection],
        [[video],['video'],{}]
      ];
      for (const [slides,types,music] of cases) {
        const posted = await call('/posts',author.token,'POST',{post_type:'general',visibility:'public',
          content:'Soundtrack fixture',client_request_id:randomUUID(),media_asset_ids:slides.map(media=>media.id),
          media_types:types,images:slides.map(media=>media.url),...music},[200,201]);
        const detail = await call('/posts/'+posted.id,privateAuthor.token);
        const feed = await call('/posts/feed?pagination=v2&limit=50',privateAuthor.token);
        for (const saved of [detail.post ?? detail,feed.posts.find(item=>item.id===posted.id)]) {
          assert.ok(saved,'Published post appears on both surfaces');
          assert.equal(saved.audio_track_id || '', music.audio_track_id || '');
          assert.equal(saved.audio_artist || '', music.audio_artist || '');
          assert.equal(saved.audio_title || '', music.audio_title || '');
          assert.equal(saved.audio_start_time || 0,music.audio_start_time || 0);
          assert.equal(saved.audio_duration || 0,music.audio_duration || 0);
          assert.deepEqual(saved.media_types,types);
          assert.deepEqual(saved.images,slides.map(media=>media.url));
        }
      }
    });
  } finally {
    for (const asset of assets) {
      assert.ok(asset.key && !asset.key.includes('/'));
      const response=await fetch('https://api.cloudflare.com/client/v4/accounts/'+process.env.CLOUDFLARE_ACCOUNT_ID+'/images/v1/'+encodeURIComponent(asset.key),
        {method:'DELETE',headers:{Authorization:'Bearer '+process.env.CLOUDFLARE_API_TOKEN}});
      assert.ok(response.ok || response.status===404,'Fixture cleanup HTTP '+response.status);
    }
  }
  return;
 }
 const [a,b]=users,note=randomUUID(),reply=randomUUID(),message=randomUUID(),media=randomUUID();
 await check('ordinary account submits its own badge application independently of professional enrollment',async()=>{
  const body={id:badgeRequestID,version:0,display_name:'Disposable badge applicant',reason:'Isolated release verification.',links:[]};
  await call('/verification/apply',a.token,'POST',body);
  const state=await call('/verification/me',a.token);
  assert.equal(state.application?.status,'under_review'); assert.equal(state.is_verified,false);
  assert.equal((await call('/verification/me',b.token)).application,null);
 });
 await insert('app_tea_conversations',{id:note,author_id:a.id,title:'Disposable security fixture',body:'Private test evidence.',links:[]});
 await insert('app_tea_replies',{id:reply,conversation_id:note,author_id:a.id,body:'Exact reply evidence.'});
 await insert('app_messages',{id:message,sender_id:a.id,receiver_id:a.id,body:'Only account A may read this.'});
 await insert('app_media_assets',{id:media,user_id:a.id,media_type:'image',storage_provider:'test',storage_key:'fixture-only',private_url:'https://example.invalid/private-test'});
 await check('signed-out and unrelated account cannot read DMs or private media',async()=>{
  for(const token of [anon,b.token])for(const [table,id] of [['app_messages',message],['app_media_assets',media]]) {
   const r=await fetch(base+'/rest/v1/'+table+'?select=id&id=eq.'+id,{headers:headers(token)});const value=await r.json();
   assert.ok([401,403].includes(r.status)||(r.ok&&Array.isArray(value)&&value.length===0),table+' denied');
  }
 });
 await check('private attachment bytes are readable by the participant and denied after removal',async()=>{
  const objectId=randomUUID(), messageId=randomUUID();
  const bytes=Buffer.from('disposable attachment bytes');
  const fixturePath=join(dir,'fixture.bin');
  await writeFile(fixturePath,bytes);
  const local=(args)=>promisify(execFile)(process.execPath,[resolve('node_modules/wrangler/bin/wrangler.js'),...args,'--local','--config',join(dir,'wrangler.json')]);
  const run=statement=>local(['d1','execute','DB','--command',statement]);
  await run('CREATE TABLE IF NOT EXISTS posts(id TEXT PRIMARY KEY)');
  const mediaUrl=api+'/media/'+objectId;
  assert.equal((await fetch(mediaUrl)).status,404); // Initializes the same backup schema as a normal read.
  await local(['r2','object','put','fixture-backups/'+objectId,'--file',fixturePath]);
  await run("CREATE TABLE IF NOT EXISTS messages (id TEXT PRIMARY KEY,sender_id TEXT,receiver_id TEXT)");
  await run(`INSERT INTO messages(id,sender_id,receiver_id) VALUES('${messageId}','${a.id}','${a.id}')`);
  await run(`INSERT INTO media_backups(id,user_id,message_id,media_kind,provider,r2_key,created_at,updated_at)
    VALUES('${objectId}','${a.id}','${messageId}','image','fixture','${objectId}',CURRENT_TIMESTAMP,CURRENT_TIMESTAMP)`);
  const permitted=await fetch(mediaUrl,{headers:headers(a.token)});
  assert.equal(permitted.status,200);
  assert.deepEqual(Buffer.from(await permitted.arrayBuffer()),bytes);
  assert.match(permitted.headers.get('cache-control'),/no-store/);
  for(const authHeaders of [{},headers(b.token)])assert.equal((await fetch(mediaUrl,{headers:authHeaders})).status,404);
  await run(`DELETE FROM messages WHERE id='${messageId}'`);
  assert.equal((await fetch(mediaUrl,{headers:headers(a.token)})).status,404);
 });
 await check('Note ownership and admin endpoints reject unrelated and signed-out actors',async()=>{
  for(const token of [null,b.token]) {
   await call('/admin/reports',token,'GET',null,[401,403]);
   await call('/tea/conversations/'+note,token,'PUT',{title:'Unauthorized',body:'Changed',links:[],version:1},[401,403,404]);
  }
  const [row]=await req(base+'/rest/v1/app_tea_conversations?id=eq.'+note,{headers:admin()});assert.equal(row.title,'Disposable security fixture');
 });
 await check('public 290.1 bookmark routes preserve existing saves and collections with current Favorites',async()=>{
  const post=randomUUID();
  await insert('app_posts',{legacy_post_id:post,app_user_id:a.id,user_id:a.id,
   title:'Disposable upgrade fixture',content:'No production content.',visibility:'public',status:'active',post_type:'media',
   media:[{type:'image',url:'https://example.invalid/upgrade-fixture.jpg'}]});
  // These are the exact save/read routes used by public source 6d4cb9e.
  await call('/library/save/'+post,a.token,'POST',{collection:'Legacy Travel'});
  const first=await call('/favorites',a.token);
  assert.ok(first.entries.some(e=>e.id===post));
  const travel=first.collections.find(c=>c.name==='Legacy Travel');assert.ok(travel);
  assert.equal((await call('/favorites',a.token)).collections.filter(c=>c.name==='Legacy Travel').length,1);
  assert.ok((await call('/library/saved?collection=Legacy%20Travel',a.token)).some(p=>p.id===post));
  assert.equal((await call('/favorites',b.token)).entries.length,0);
  await call('/library/save/'+post,a.token,'DELETE');
  assert.ok(!(await call('/favorites',a.token)).entries.some(e=>e.id===post));
  assert.equal((await req(base+'/rest/v1/app_posts?legacy_post_id=eq.'+post,{headers:admin()})).length,1);
 });
 await check('reports retain the exact Note and reply in the existing queue',async()=>{
  for(const [type,id] of [['tea_note',note],['tea_reply',reply]]) {
   const result=await call('/reports',b.token,'POST',{target_type:type,target_id:id,reason:'harassment',details:'Disposable staging report',hide_content:false});
   assert.ok(result.id);const [row]=await req(base+'/rest/v1/app_reports?id=eq.'+result.id,{headers:admin()});assert.equal(row.target_id,id);assert.equal(row.target_owner_user_id,a.id);
  }
 });
 await check('moderator sees exact reported evidence and removes it',async()=>{
  await insert('app_admin_roles',{user_id:b.id,role:'moderator'});
  const [report]=await req(base+'/rest/v1/app_reports?target_id=eq.'+reply,{headers:admin()});
  const detail=await call('/admin/reports/'+report.id,b.token);assert.ok(JSON.stringify(detail).includes('Exact reply evidence.'));
  const operation={id:randomUUID(),action:'remove_reported_content',target:report.id,version:report.admin_version,reason:'Staging removal test'};
  const removed=await call('/admin/console/operations',b.token,'POST',operation);assert.equal(removed.ok,true);
  assert.deepEqual(await call('/admin/console/operations',b.token,'POST',operation),removed);
  await call('/admin/console/operations',b.token,'POST',{...operation,id:randomUUID()},[409]);
  const [row]=await req(base+'/rest/v1/app_tea_replies?id=eq.'+reply,{headers:admin()});assert.equal(row.status,'removed');
  await req(base+'/rest/v1/app_admin_roles?user_id=eq.'+b.id,{method:'DELETE',headers:admin()},[200,204]);
 });
 await check('ordinary group members cannot bypass blocks via direct REST or legacy pins',async()=>{
  const group=randomUUID();
  await insert('app_group_chats',{id:group,created_by:a.id,name:'Disposable group',metadata:{pinned_message:'Unattributed private fixture'}});
  await insert('app_group_chat_members',[{id:randomUUID(),group_id:group,user_id:a.id},{id:randomUUID(),group_id:group,user_id:b.id}]);
  await insert('app_group_messages',{id:randomUUID(),group_id:group,sender_id:a.id,body:'Block protected fixture'});
  const messages=()=>req(base+'/rest/v1/app_group_messages?group_id=eq.'+group,{headers:headers(b.token)});
  assert.equal((await messages()).length,1);
  for(const [blocker,blocked] of [[a.id,b.id],[b.id,a.id]]) {
   await insert('app_blocks',{id:randomUUID(),blocker_id:blocker,blocked_id:blocked});
   assert.equal((await messages()).length,0);
   assert.equal((await req(base+'/rest/v1/app_group_chats?id=eq.'+group,{headers:headers(b.token)})).length,0);
   assert.equal((await req(base+'/rest/v1/app_group_chat_members?group_id=eq.'+group,{headers:headers(b.token)})).length,1);
   await req(base+'/rest/v1/app_blocks?blocker_id=eq.'+blocker+'&blocked_id=eq.'+blocked,{method:'DELETE',headers:admin()},[200,204]);
  }
 });
 await check('a real Club message report reaches the moderator queue and removes only that message',async()=>{
  const group=randomUUID(),club=randomUUID(),messageId=randomUUID(),otherId=randomUUID();
  const [post]=await insert('app_posts',{legacy_post_id:randomUUID(),app_user_id:a.id,user_id:a.id,
   title:'Disposable Club fixture',visibility:'public',status:'active',post_type:'club'});
  await insert('app_group_chats',{id:group,created_by:a.id,name:'Disposable Club'});
  await insert('app_group_chat_members',[{id:randomUUID(),group_id:group,user_id:a.id,role:'owner'},
   {id:randomUUID(),group_id:group,user_id:b.id,role:'member'}]);
  await insert('app_purchasables',{id:club,post_id:post.id,creator_id:a.id,creator_app_user_id:a.id,
   content_type:'club',fulfillment_type:'membership',payment_model:'free',status:'active',title:'Disposable Club',private_config:{group_chat_id:group}});
  await insert('app_group_messages',[{id:messageId,group_id:group,sender_id:a.id,body:'Exact Club message fixture'},
   {id:otherId,group_id:group,sender_id:a.id,body:'Unreported message fixture'}]);
  const created=await call('/reports',b.token,'POST',{target_type:'club_message',target_id:messageId,reason:'harassment',hide_content:false});
  const [report]=await req(base+'/rest/v1/app_reports?id=eq.'+created.id,{headers:admin()});
  assert.equal(report.target_id,messageId);assert.equal(report.target_owner_user_id,a.id);
  await insert('app_admin_roles',{user_id:b.id,role:'moderator'});
  const detail=await call('/admin/reports/'+report.id,b.token);assert.ok(JSON.stringify(detail).includes('Exact Club message fixture'));
  await call('/admin/console/operations',b.token,'POST',{id:randomUUID(),action:'remove_reported_content',
   target:report.id,version:report.admin_version,reason:'Staging exact Club removal'});
  const visible=await req(base+'/rest/v1/app_group_messages?group_id=eq.'+group,{headers:headers(b.token)});
  assert.deepEqual(visible.map(m=>m.id),[otherId]);
  await req(base+'/rest/v1/app_admin_roles?user_id=eq.'+b.id,{method:'DELETE',headers:admin()},[200,204]);
 });
 await check('rate limits reject spam on Notes, replies, messages and uploads before any content is written',async()=>{
  await req(base+'/rest/v1/app_users?id=eq.'+b.id,{method:'PATCH',headers:admin(),body:JSON.stringify({phone_verified:true})},[200,204]);
  for(const [path,count] of [['/posts',35],['/tea/conversations',25],['/tea/conversations/'+note+'/replies',25],['/messages',50],['/media/upload-intent',85]]) {
   // Keep the burst in one fixed-minute window; straddling resets the counter.
   const second=Date.now()%60000;
   if(second>30000) await sleep(60000-second+250);
   const rateWindow=Math.floor(Date.now()/60000);
   const statuses=[];
   for(let start=0;start<count;start+=10) statuses.push(...await Promise.all(Array.from({length:Math.min(10,count-start)},async()=>{
    const r=await fetch(api+path,{method:'POST',headers:headers(b.token),body:'{}',signal:AbortSignal.timeout(30000)});await r.text();return r.status;
   })));
   assert.equal(Math.floor(Date.now()/60000),rateWindow,'Rate probe crossed its window; evidence inconclusive');
   assert.ok(statuses.includes(429),path+' throttles spam: '+JSON.stringify(statuses));
   assert.ok(statuses.every(status=>[400,403,404,429].includes(status)),path+' fails safely: '+JSON.stringify(statuses));
  }
 });
 await check('a disposable recovery token resets the password and rejects the previous password',async()=>{
  const link=await req(base+'/auth/v1/admin/generate_link',{method:'POST',headers:admin(),body:JSON.stringify({type:'recovery',email:b.email})});
  const recovery=await req(base+'/auth/v1/verify',{method:'POST',headers:headers(anon),body:JSON.stringify({type:'recovery',token_hash:link.hashed_token})});
  const password=randomBytes(24).toString('hex');
  await call('/auth/password/reset/confirm',null,'POST',{access_token:recovery.access_token,refresh_token:recovery.refresh_token,password});
  const login=p=>req(base+'/auth/v1/token?grant_type=password',{method:'POST',headers:headers(anon),body:JSON.stringify({email:b.email,password:p})},p===password?[200]:[400]);
  await login(b.password);
  const session=await login(password); b.token=session.access_token;b.password=password;
 });
 let publicationError;
 await check('non-admin publishes the four listed activity types through the API', async () => {
  const capabilities = await call('/posts/creation-capabilities', a.token);
  const titles = [], failures = [];
  for (const kind of ['club','deal','event','meetup']) {
   assert.ok(capabilities.structured_types.includes(kind));
   const title = {club:'Neighborhood photo club', deal:'Saturday bakery deal', event:'Open studio evening', meetup:'Sunday photo walk'}[kind];
   const body = {title, post_type:kind, content:'Disposable activity description.', visibility:'public', client_request_id:randomUUID()};
   if (['event','meetup'].includes(kind)) body.event = {timeZone:'America/New_York',startsAt:new Date(Date.now()+86400000).toISOString()};
   body.commerce={enabled:true,content_type:kind,title,description:body.content,payment_model:'free',commerce_class:'outside_app',currency:'USD'};
   let result;
   try { result=await call('/posts',a.token,'POST',body,[200,201]); }
   catch (error) { failures.push(kind+' '+error.message); continue; }
   const replay = await call('/posts',a.token,'POST',body,[200,201]);
   assert.equal(replay.id,result.id);
   titles.unshift(title);
  }
  assert.deepEqual(failures,[],'Each eligible activity submit must succeed: '+failures.join(', '));
  const feed = await call('/tea?include_posts=1',b.token);
  // Limit evidence to the disposable author's own public records.
  const published = feed.items.filter(item=>titles.includes(item.name) && item.creatorName === 'Captro staging a');
  assert.deepEqual(published.map(item=>item.name),titles);
  for (const item of published) {
   assert.equal(item.summary, 'Disposable activity description.');
   const resource = item.destination.source === 'activity' ? 'app_purchasables' : 'app_posts';
   const ownerField = resource === 'app_purchasables' ? 'creator_id' : 'user_id';
   assert.match(item.destination.id, /^[a-f0-9-]{36}$/);
   const days = item.kind === 'club' ? 14 : 30;
   const edited = await req(base+'/rest/v1/'+resource+'?id=eq.'+item.destination.id+'&'+ownerField+'=eq.'+a.id,
    {method:'PATCH',headers:admin(),body:JSON.stringify({created_at:new Date(Date.now()-days*86400000).toISOString()})});
   assert.equal(edited.length,1);
  }
  const noteIDs=[];
  for (const [title,body,days] of [['Weekend plans','Where are people meeting this weekend?',0],['Local studios','Which studios have open hours?',3]]) {
   const id=randomUUID(); noteIDs.push(id);
   await insert('app_tea_conversations',{id,author_id:a.id,title,body,links:[],created_at:new Date(Date.now()-days*86400000).toISOString()});
  }
  const listings=(await call('/tea?include_posts=1',b.token)).items.filter(item=>published.some(p=>p.id===item.id));
  const notes=(await call('/tea/conversations',b.token)).items.filter(item=>noteIDs.includes(item.id));
  assert.equal(listings.length,4); assert.equal(new Set(listings.map(item=>item.id)).size,4);
  assert.equal(notes.length,2);
  await writeFile(join(process.env.RUNNER_TEMP,'ranked-staging.json'), JSON.stringify({notes,listings}));

 }).catch(error => { publicationError = error; });
 await check('deletion requires reauthentication, hides content and denies the old session',async()=>{
  await call('/account/delete',a.token,'POST',{confirmation:'DELETE'},[401]);
  const result=await call('/account/delete',a.token,'POST',{confirmation:'DELETE',password:a.password});assert.equal(result.deletion_pending,true);
  await call('/tea/conversations/'+note,b.token,'GET',null,[403,404]);
  await call('/conversations',a.token,'GET',null,[401,403]);
 });
 console.log(JSON.stringify({passed:evidence,notVerified:['physical iPhone','permanent scheduled cleanup (production gate remains blocked)','external CDN delivery','live payments','new Stream upload']}));
 if (publicationError) throw publicationError;
} finally {
 worker?.kill('SIGTERM');
 if(service && homePhotoOnly && users.length === 2) {
   const buyer=users[1].id;
   const rights=await req(base+'/rest/v1/app_entitlements?select=id&holder_id=eq.'+buyer,{headers:admin()});
   const remove=(table,key,id)=>req(base+'/rest/v1/'+table+'?'+key+'=eq.'+id,{method:'DELETE',headers:admin()},[200,204]);
   for(const e of rights) {
     await remove('app_commerce_access_events','entitlement_id',e.id);
     await remove('app_commerce_attendance','entitlement_id',e.id);
     await remove('app_entitlements','id',e.id);
   }
   await remove('app_purchases','buyer_id',buyer);
 }
 if(service)for(const u of users){
  // This fixture-only badge record references its disposable identity. The Worker
  // has no delete grant on badge history. Remove only our request on the fixed QA project.
  if (!homePhotoOnly && u === users[0] && /^[0-9a-f-]{36}$/i.test(u.id)) {
   await sql("begin; delete from public.app_badge_audit where id='"+badgeRequestID+"' and actor_id='"+u.id+"' and target_id='"+u.id+"'; delete from public.app_badge_applications where user_id='"+u.id+"'; commit;")
     .catch(()=>console.warn('Could not clear disposable badge fixture'));
  }
  // Only this run's disposable staging identities and content. Never production.
  for(const [table,filter] of [['app_stories','user_id'],['app_group_messages','sender_id'],['app_group_chat_members','user_id'],['app_group_chats','created_by'],['app_blocks','blocker_id'],['app_blocks','blocked_id'],['app_admin_roles','user_id'],['app_reports','reporter_id'],['app_reports','target_owner_user_id'],['app_tea_replies','author_id'],['app_tea_conversations','author_id'],['app_messages','sender_id'],['app_media_assets','user_id'],['app_post_interactions','app_user_id'],['app_posts','app_user_id']])await fetch(base+`/rest/v1/${table}?${filter}=eq.${u.id}`,{method:'DELETE',headers:admin()});
  await fetch(base+'/rest/v1/app_users?id=eq.'+u.id,{method:'DELETE',headers:admin()});
  await fetch(base+'/auth/v1/admin/users/'+u.id,{method:'DELETE',headers:admin()});
 }
}

}
await run();
