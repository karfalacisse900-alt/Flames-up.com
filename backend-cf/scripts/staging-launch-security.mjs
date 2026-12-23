import assert from 'node:assert/strict';
import {readFile,writeFile,mkdir} from 'node:fs/promises';
import {resolve,join} from 'node:path';
import {randomUUID,randomBytes} from 'node:crypto';
import {spawn} from 'node:child_process';
import {setTimeout as sleep} from 'node:timers/promises';
const isolated=process.argv.includes('--isolated-meet');
const local=isolated?JSON.parse(await readFile(join(process.env.RUNNER_TEMP,'supabase-status.json'),'utf8')):null;
if(isolated){
 assert.ok(process.argv.includes('--notes-publishing'));
 assert.match(local.API_URL,/^http:\/\/(127\.0\.0\.1|localhost):\d+$/);
}
const ref='ylytxuvabfsqmaimdbte',base=isolated?local.API_URL:`https://${ref}.supabase.co`,api='http://127.0.0.1:8788/api';
assert.equal(process.env.GITHUB_ACTIONS,'true');
const evidence=[],users=[];let worker,service,anon;
async function req(url,init={},statuses=[200]) {
 const r=await fetch(url,{...init,signal:AbortSignal.timeout(60000)});const body=await r.json().catch(()=>null);
 if(!statuses.includes(r.status))throw Error(`${new URL(url).pathname}: HTTP ${r.status} ${String(body?.code??body?.error_code??'').slice(0,80)} ${/^([a-z_]+)([0-9]{3})?$/.test(body?.reason??'')?body.reason:''}`);
 return body;
}
const management=(path,body)=>req(`https://api.supabase.com/v1/projects/${ref}/${path}`,{method:body?'POST':'GET',headers:{Authorization:'Bearer '+process.env.SUPABASE_ACCESS_TOKEN,'Content-Type':'application/json'},...(body?{body:JSON.stringify(body)}:{})},[200,201]);
const sql=query=>management('database/query',{query});
const headers=token=>({apikey:anon,Authorization:'Bearer '+token,'Content-Type':'application/json'});
const admin=()=>({...headers(service),apikey:service,Prefer:'return=representation'});
const insert=(table,body)=>req(base+'/rest/v1/'+table,{method:'POST',headers:admin(),body:JSON.stringify(body)},[201]);
const call=(path,token,method='GET',body,statuses=[200])=>req(api+path,{method,headers:headers(token??anon),...(body?{body:JSON.stringify(body)}:{})},statuses);
async function check(name,fn){await fn();evidence.push(name);console.log('PASS '+name);}
const notesOnly = process.argv.includes('--notes-publishing');
const badgeOnly = process.argv.includes('--badge-link');
const storyOnly = process.argv.includes('--private-story');
const videoSoundOnly = process.argv.includes('--home-video-sound');
const retirementOnly = process.argv.includes('--professional-retirement');
async function run() {
try {
 if (!notesOnly && !retirementOnly && !videoSoundOnly && !storyOnly && !badgeOnly) {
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
 }
 if(isolated){ service=local.SERVICE_ROLE_KEY;anon=local.ANON_KEY; } else {
 const keys=await management('api-keys');service=keys.find(k=>k.name==='service_role')?.api_key;anon=keys.find(k=>k.name==='anon')?.api_key;
 }
 assert.ok(service&&anon,'Staging legacy API keys required');
 const dir=join(process.env.RUNNER_TEMP,'captro-staging-worker');await mkdir(dir,{recursive:true});
 const config={name:'captro-staging-security',main:resolve('src/index.ts'),compatibility_date:'2024-12-01',compatibility_flags:['nodejs_compat'],
  ...(notesOnly ? {ai:{binding:'AI',remote:true}} : {}),
  d1_databases:[{binding:'DB',database_name:'ephemeral-security',database_id:'00000000-0000-0000-0000-000000000001'}],
  kv_namespaces:[{binding:'KV',id:'00000000000000000000000000000001'}],
  vars:{ENVIRONMENT:'test',DATABASE_PRIMARY:'supabase_postgres',SUPABASE_URL:base,STRIPE_MODE:'test',FRONTEND_URL:'https://captro-site.pages.dev',CAPTRO_ACCOUNT_CLEANUP_MANIFEST:'blocked'}};
 await writeFile(join(dir,'wrangler.json'),JSON.stringify(config));
 await writeFile(join(dir,'.dev.vars'),Object.entries({SUPABASE_ANON_KEY:anon,SUPABASE_SERVICE_ROLE_KEY:service,...(storyOnly ? {CLOUDFLARE_ACCOUNT_ID:process.env.CLOUDFLARE_ACCOUNT_ID,CLOUDFLARE_STREAM_TOKEN:process.env.CLOUDFLARE_STREAM_TOKEN} : {}),JWT_SECRET:randomBytes(32).toString('hex')}).map(([k,v])=>`${k}=${JSON.stringify(v)}`).join('\n'),{mode:0o600});
 worker=spawn(process.execPath,[resolve('node_modules/wrangler/bin/wrangler.js'),'dev','--config',join(dir,'wrangler.json'),'--ip','127.0.0.1','--port','8788'],{stdio:['ignore','ignore','ignore'],env:{...process.env,WRANGLER_SEND_METRICS:'false'}});
 let ready=false;for(let i=0;i<60;i++){ready=await fetch(api,{signal:AbortSignal.timeout(1000)}).then(r=>r.ok).catch(()=>false);if(ready)break;await sleep(1000);}assert.ok(ready,'Local candidate Worker starts');
 for(const label of ['a','b']) {
  const email=`captro-readiness-${randomUUID()}@example.com`,password=randomBytes(24).toString('hex');
  const u=await req(base+'/auth/v1/admin/users',{method:'POST',headers:admin(),body:JSON.stringify({email,password,email_confirm:true})},[200,201]);users.push({...u,email,password});
  const session=await req(base+'/auth/v1/token?grant_type=password',{method:'POST',headers:{apikey:anon,'Content-Type':'application/json'},body:JSON.stringify({email,password})});
  users.at(-1).token=session.access_token;
  await call('/auth/supabase',null,'POST',{access_token:session.access_token,terms_version:'2026-07-03',terms_accepted_at:new Date().toISOString(),full_name:'Captro staging '+label});
 }
 if (notesOnly) {
  const [owner,reader]=users;
  const payload={title:'Staging draft recovery check',body:'Anyone interested in a weekend sketch walk? Bring a notebook.',links:[],request_id:randomUUID()};
  await check('ordinary account publishes through real backup moderation',async()=>{
   const created=await call('/tea/conversations',owner.token,'POST',payload);
   assert.ok(created.id);
   const retry=await call('/tea/conversations',owner.token,'POST',payload);
   assert.equal(retry.id,created.id);
   const visible=await call('/tea/conversations/'+created.id,reader.token);
   assert.equal(visible.id,created.id);
   const rows=await req(base+'/rest/v1/app_tea_conversations?author_id=eq.'+owner.id+'&select=id',{headers:admin()});
   assert.equal(rows.length,1);
   const updated=await call('/tea/conversations/'+created.id,owner.token,'PUT',{title:'Updated staging draft',body:payload.body,links:payload.links,version:created.version});
   assert.equal(updated.title,'Updated staging draft');
  });
  if(isolated) await check('two real sessions opt in and require consent for Meet chat',async()=>{
   await call('/meet',null,'GET',undefined,[401]);
   const optIn=(user,borough)=>call('/meet/profile',user.token,'PUT',{borough,photoIds:[]});
   const a=await optIn(owner,'Brooklyn');
   const b=await optIn(reader,'Queens');
   assert.ok(b.profiles.some(profile=>profile.id===a.me.id));
   const id=randomUUID();
   const invitation={id,recipientId:b.me.id,activity:'Sketch walk',place:'New York Public Library',
    address:'476 Fifth Avenue, New York, NY 10018',startsAt:new Date(Date.now()+86400000).toISOString()};
   const path='/meet/invitations';
   await call(path,owner.token,'POST',{...invitation,address:'NYC'},[400,422]);
   await call(path,owner.token,'POST',invitation);
   const pending=(await call('/meet',reader.token)).invitations.find(item=>item.id===id);
   assert.equal(pending.status,'pending');
   await call(path+'/'+id+'/chat',owner.token,'GET',undefined,[404]);
   await call(path+'/'+id,reader.token,'POST',{action:'accept',revision:pending.revision});
   await call(path+'/'+id+'/chat',owner.token);
   await optIn(reader,null);
   assert.equal((await call('/meet',owner.token)).profiles.length,0);
  });
  if(isolated) await check('public listing creation and private Interested sends across two real sessions',async()=>{
   // Only disposable logins and rows on the loopback Supabase instance. Exercise
   // production handlers and the remote screening binding, never bypass moderation.
   const publish=(body,statuses)=>call('/posts',owner.token,'POST',body,statuses);
   const send=(body,statuses,token=reader.token)=>call('/tea/interest',token,'POST',body,statuses);
   const club={post_type:'club',title:'Saturday sketch circle',content:'Bring a pencil and sketchbook.',
    visibility:'public',client_request_id:randomUUID()};
   const rejected=await publish({...club,visibility:'followers'},[400]);
   assert.equal(rejected.code,'LISTING_PUBLIC_REQUIRED');
   const starts=new Date(Date.now()+86400000).toISOString();
   const ends=new Date(Date.now()+90000000).toISOString();
   const meetup={post_type:'meetup',title:'Library sketch hour',content:'Meet outside the library.',
    visibility:'public',client_request_id:randomUUID(),event:{starts_at:starts,ends_at:ends,time_zone:'America/New_York',
     venue_name:'New York Public Library',city:'New York',address:'476 Fifth Avenue, New York, NY'}};
   await publish({...meetup,event:{...meetup.event,address:'NYC'}},[400]);
   const deal={post_type:'deal',title:'Free sketch pads',content:'Pick up one pad while supplies last.',
    visibility:'public',client_request_id:randomUUID(),commerce:{content_type:'deal',payment_model:'free',
     audience:'anyone',ends_at:ends,timezone:'America/New_York'}};
   await publish({...deal,commerce:{...deal.commerce,audience:'friends'}},[400]);
   const ids=new Map();
   for(const draft of [club,meetup,deal]){
    const created=await publish(draft);
    assert.ok(created.id);
    assert.equal((await publish(draft)).id,created.id);
    ids.set(draft.title,created.id);
   }
   const page=await call('/tea?include_posts=1',reader.token);
   const expected=new Map();
   const attempts=[];
   const conversation=async(user,peer)=>{
    const matches=(await call('/conversations',user.token)).filter(row=>row.other_user?.id===peer.id);
    assert.equal(matches.length,1,'One direct conversation for this pair');
    return matches[0];
   };
   const notices=async user=>(await call('/notifications',user.token)).filter(item=>item.type==='message'&&expected.has(item.data?.message_id));
   for(const [draft,source] of [[club,'post'],[meetup,'post'],[deal,'activity']]){
    const matches=page.items.filter(row=>row.name===draft.title&&row.creatorID===owner.id);
    assert.equal(matches.length,1);
    const {destination}=matches[0];
    assert.equal(destination.source,source);
    const body={source,id:destination.id,message:'Can a friend come too?',client_request_id:randomUUID()};
    await send({...body,receiver_id:reader.id},[400]);
    await send(body,[404],owner.token);
    // Close the first response without reading the acknowledgement. Replay the exact
    // same operation as an iPhone with a lost connection, then check server state.
    const lost=await fetch(api+'/tea/interest',{method:'POST',headers:headers(reader.token),
      body:JSON.stringify(body),signal:AbortSignal.timeout(60000)});
    await lost.body?.cancel();
    assert.equal(lost.status,200,'First send must commit');
    attempts.push(body);
    const sent=await send(body);
    assert.ok(sent.sent&&sent.message_id&&sent.receiver_id===owner.id);
    assert.equal((await send(body)).message_id,sent.message_id);
    await send({...body,message:'Changed after sending'},[409]);
    expected.set(sent.message_id,{title:draft.title,message:body.message,post_id:ids.get(draft.title)});
   }
   assert.equal((await conversation(owner,reader)).unread_count,3);
   assert.equal((await conversation(reader,owner)).unread_count,0);
   const alerts=await notices(owner);
   assert.equal(alerts.length,3,'One notification per committed send');
   assert.equal(new Set(alerts.map(a=>a.data.message_id)).size,3);
   assert.equal((await notices(reader)).length,0);
   for(const item of alerts){
    assert.equal(item.is_read,false);
    assert.ok(item.data.sender_id===reader.id,'Notification opens the sender thread');
    assert.ok(!JSON.stringify(item).includes('Can a friend'),'No private text in a notification');
   }
   await call('/notifications/mark-read',owner.token,'POST',{ids:alerts.map(a=>a.id)});
   const open=alerts[0].data.sender_id;
   for(const messages of [await call('/messages/'+open,owner.token),await call('/messages/'+owner.id,reader.token)]){
    assert.equal(messages.length,3);
    for(const message of messages){
     assert.ok(message.sender_id===reader.id&&message.receiver_id===owner.id);
     const context=expected.get(message.id);
     assert.ok(context&&message.interest?.message===context.message,'Private reply text retained');
     assert.ok(message.interest.title===context.title&&message.interest.post_id===context.post_id,'Original title and post id retained');
     assert.ok(message.interest.url==='https://captro.app/post/'+context.post_id,'Captro link points to the original post');
    }
   }
   for(const context of expected.values()){
    assert.equal((await call('/posts/'+context.post_id,reader.token)).id,context.post_id);
   }
   await send(attempts[0]);
   assert.equal((await conversation(owner,reader)).unread_count,0);
   const readBack=await notices(owner);
   assert.ok(readBack.length===3&&readBack.every(item=>item.is_read===true),'Retry keeps cleared notifications read');
   console.log('PASS lost confirmation, one private thread, title and link on both sides, one unread notification per message');
   const found=page.items.find(row=>row.name===deal.title&&row.creatorID===owner.id);
   const reply={...found.destination,message:'Is this still available?',client_request_id:randomUUID()};
   await send({...reply,id:randomUUID()},[404]);
   const blockId=randomUUID();
   await insert('app_blocks',{id:blockId,blocker_id:owner.id,blocked_id:reader.id});
   try { await send(reply,[403,404]); }
   finally { await req(base+'/rest/v1/app_blocks?id=eq.'+blockId,{method:'DELETE',headers:admin()},[200,204]); }
   const scoped=base+'/rest/v1/app_purchasables?id=eq.'+found.destination.id+'&creator_id=eq.'+owner.id;
   const expired=await req(scoped,{method:'PATCH',headers:admin(),
    body:JSON.stringify({ends_at:new Date(Date.now()-60000).toISOString()})});
   assert.equal(expired.length,1);
   await send(reply,[404]);
   assert.equal((await call('/messages/'+reader.id,owner.token)).length,3);
   const response=await call('/messages',owner.token,'POST',{receiver_id:reader.id,content:'Yes, see you there.',client_request_id:randomUUID()});
   assert.ok(response.id);
   assert.equal((await conversation(reader,owner)).unread_count,1);
   for(const rows of [await call('/messages/'+owner.id,reader.token),await call('/messages/'+reader.id,owner.token)]){
    assert.equal(rows.length,4);
    assert.ok(rows.some(row=>row.id===response.id&&row.content==='Yes, see you there.'&&!row.interest));
   }
   console.log('PASS creator reply visible on both accounts in the existing thread');
   const area={city:'Bronx',region:'NY',lat:40.813,lng:-73.922};
   const discover=(kind='all',area=null)=>call('/tea/discovery',reader.token,'POST',{kind,area});
   const openCall={post_type:'open_call',notes_origin:true,title:'Library poster illustrator',content:'Help illustrate a neighborhood poster.',
    client_request_id:randomUUID(),visibility:'public',place_provider:'apple_mapkit',place_provider_id:'test-mott-haven',
    place_name:'Mott Haven',place_city:'Bronx',place_region:'NY',place_neighborhood:'Mott Haven',place_lat:40.81,place_lng:-73.92,
    open_call:{role:'Illustrator',spots:1,deadline:ends,paid:false,time_zone:'America/New_York'}};
   const createdCall=await publish(openCall);
   assert.ok(createdCall.id);
   assert.equal((await publish(openCall)).id,createdCall.id);
   const active=await discover();
   assert.ok(active.items.some(r=>r.listing?.name===club.title));
   assert.ok(active.items.some(r=>r.listing?.name===meetup.title));
   assert.equal(active.items.filter(r=>r.listing?.kind==='open_call').length,1);
   assert.ok(!active.items.some(r=>r.listing?.name===deal.title));
   const nearby=await discover('open_call',area);
   assert.equal(nearby.items.length,1);
   assert.equal(nearby.items[0].cityFallback,false);
   assert.equal(nearby.items[0].listing.name,openCall.title);
   assert.doesNotMatch(JSON.stringify(nearby),/"(lat|lng|rank|latitude|longitude)"/);
   const fordham={city:'Bronx',region:'NY',lat:40.862,lng:-73.898};
   const remote={city:'Hartford',region:'CT',lat:41.765,lng:-72.673};
   // Replay the body and required decoder keys used by 970.1, with and
   // without a user session. Verify public fallback on the same live handler.
   const guest=body=>req(api+'/tea/discovery',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});
   for(const load of [guest,body=>call('/tea/discovery',reader.token,'POST',body)]) {
     const first=await load({kind:'all'});
     assert.ok(first.items.some(r=>r.note?.title==='Updated staging draft'));
     assert.ok(first.items.every(r=>typeof r.cityFallback==='boolean' && r.section==='all_places'));
     const local=await load({kind:'all',area});
     assert.equal(local.items[0].listing.name,openCall.title);
     assert.equal(local.items[0].section,'nearby');
     const further=await load({kind:'all',area:fordham});
     assert.equal(further.items[0].section,'farther');
     assert.equal(further.items[0].placeLabel,'Mott Haven');
     assert.ok(further.items.some(r=>r.note && r.section==='all_places'));
     const global=await load({kind:'all',area:remote});
     assert.ok(global.items.every(r=>r.section==='all_places'));
     assert.deepEqual(global.items.map(r=>(r.listing||r.note).id),first.items.map(r=>(r.listing||r.note).id));
     assert.doesNotMatch(JSON.stringify(global),/"(lat|lng|rank|latitude|longitude)"/);
     for(const kind of ['club','meetup','open_call']) {
       const result=await load({kind,area:fordham});
       assert.equal(result.items.length,1);
       assert.equal(result.items[0].listing.kind,kind);
     }
   }
   assert.ok((await call('/tea/conversations',reader.token)).items.some(n=>n.title==='Updated staging draft'));
   console.log('PASS guest and authenticated 970.1 requests, local, farther, global, untagged, filters and legacy Notes');
   const target=nearby.items[0].listing.destination;
   const settings='/notifications/nearby';
   assert.equal((await call(settings,reader.token)).enabled,false);
   await call(settings,reader.token,'PUT',{enabled:true,area,kinds:['deal']},[400]);
   const prefs=await call(settings,reader.token,'PUT',{enabled:true,area:{...area,label:'Mott Haven'},kinds:['note','open_call']});
   assert.equal(prefs.area.lat,40.81);
   assert.equal((await call(settings,owner.token)).enabled,false);
   assert.deepEqual((await call(settings,reader.token)).kinds,['note','open_call']);
   const tagged={...payload,request_id:randomUUID(),title:'Campus art group',place:{label:'University campus',lat:40.813,lng:-73.922}};
   const published=await call('/tea/conversations',owner.token,'POST',tagged);
   assert.equal((await call('/tea/conversations',owner.token,'POST',tagged)).id,published.id);
   const taggedResult=(await discover('all',area)).items.find(row=>row.note?.id===published.id);
   assert.equal(taggedResult?.section,'nearby');
   assert.doesNotMatch(JSON.stringify(taggedResult),/"(lat|lng|notes_place)"/);
   // Move only the disposable clock and publication time, leaving a real opted-in user and real post.
   const earlier=new Date(Date.now()-120000).toISOString();
   const backdate=(path,body)=>req(base+'/rest/v1/'+path,{method:'PATCH',headers:admin(),body:JSON.stringify(body)});
   await backdate('captro_nearby_preferences?user_id=eq.'+reader.id,{since:new Date(Date.now()-180000).toISOString()});
   await backdate('app_posts?id=eq.'+target.id,{created_at:earlier});
   const flush=()=>req(base+'/rest/v1/rpc/captro_nearby_batch',{method:'POST',headers:admin(),body:JSON.stringify({p_radius:5})});
   const count=async()=> (await call('/notifications/unread-count',reader.token)).count;
   const before=await count();
   const results=await Promise.all([flush(),flush()]);
   assert.equal(results.flat().length,1);
   const alert=results.flat()[0];
   assert.equal(alert.userId,reader.id);
   assert.equal(await count(),before+1);
   const history=await call('/notifications',reader.token);
   assert.equal(history.filter(n=>n.id===alert.id && n.type==='nearby_activity').length,1);
   const route='/notifications/open/'+alert.id;
   await call(route,owner.token,'GET',null,[404]);
   assert.equal((await call(route,reader.token)).entry.destination.id,target.id);
   await call('/notifications/mark-read',reader.token,'POST',{ids:[alert.id]});
   assert.equal(await count(),before);
   await call(settings,reader.token,'PUT',{enabled:false});
   assert.equal((await call(settings,reader.token)).enabled,false);
   console.log('PASS opt-in, public campus Note, grouped nearby inbox, unread, overlap, private routing and disable');
   const path='/tea/calls/'+target.id;
   await call(path,reader.token,'PUT',{spots:0},[404]);
   const note={...target,open_call:true,message:'I draw neighborhood scenes.',client_request_id:randomUUID()};
   const sent=await send(note);
   assert.ok(sent.sent&&sent.message_id&&sent.receiver_id===owner.id);
   assert.equal((await send(note)).message_id,sent.message_id);
   const notice=(await call('/notifications',owner.token)).filter(row=>row.data?.message_id===sent.message_id);
   assert.equal(notice.length,1);
   assert.equal(notice[0].data.conversation_id,reader.id);
   assert.equal((await call('/notifications/open/'+notice[0].id,owner.token)).peer,reader.id);
   assert.equal((await call(path,reader.token)).item.call.spots,1);
   assert.equal((await call(path,owner.token,'PUT',{spots:0})).item.status,'filled');
   assert.equal((await discover('open_call',area)).items.length,0);
   await send({...note,client_request_id:randomUUID()},[404]);
   assert.equal((await send(note)).message_id,sent.message_id);
   for(const rows of [await call('/messages/'+owner.id,reader.token),await call('/messages/'+reader.id,owner.token)]){
    assert.equal(rows.filter(r=>r.id===sent.message_id&&r.interest?.title===openCall.title).length,1);
   }
   const second=await publish({...openCall,title:'Second illustration',client_request_id:randomUUID()});
   const other=(await discover('open_call')).items[0].listing;
   assert.equal(other.name,'Second illustration');
   const expiredCall=await req(base+'/rest/v1/app_posts?id=eq.'+other.destination.id+'&app_user_id=eq.'+owner.id,{method:'PATCH',headers:admin(),
    body:JSON.stringify({notes_call:{...other.call,deadline:new Date(Date.now()-60000).toISOString()}})});
   assert.equal(expiredCall.length,1);
   assert.equal((await call('/tea/calls/'+second.id,reader.token)).item.status,'expired');
   await send({...note,id:other.destination.id,client_request_id:randomUUID()},[404]);
   assert.equal((await discover('open_call')).items.length,0);
   assert.deepEqual((await guest({kind:'open_call',area:remote})).items,[]);
   await call(route,reader.token,'GET',null,[404]);
   const sample=randomUUID();
   await insert('app_posts',{legacy_post_id:sample,app_user_id:owner.id,user_id:owner.id,
     title:'Save check',content:'Isolated example',visibility:'public',status:'active',post_type:'media',
     media:[{type:'image',url:'https://example.invalid/isolated.jpg'}]});
   const saves='/favorites/posts/'+sample;
   const creatorNoticeCount=async()=> (await call('/notifications',owner.token)).length;
   const original=await creatorNoticeCount();
   for(const saved of [true,false]){
     const state=(await call(saves,reader.token)).state;
     const body={saved,collection_ids:[],expected_revision:state.revision,request_id:randomUUID()};
     assert.equal((await call(saves,reader.token,'PUT',body)).state.saved,saved);
     assert.equal((await call(saves,reader.token)).state.saved,saved);
   }
   assert.equal(await creatorNoticeCount(),original);
   console.log('PASS silent save and remove with no creator notice');
   console.log('PASS real Open Call create, local discovery, retry, notification and both inboxes, owner-only closing, expiry');
  });
  return;
 }
 if (badgeOnly) {
  const [owner,other]=users;
  const data={id:randomUUID(),version:0,display_name:'Staging sample',reason:'Public profile submitted for review.',links:['https://example.com/portfolio']};
  await call('/verification/apply',owner.token,'POST',data);
  const result=await call('/verification/me',owner.token);
  assert.equal(result.application?.status,'under_review');
  assert.equal(result.is_verified,false);
  assert.equal((await call('/verification/me',other.token)).application,null);
  console.log('PASS staging public-link application from iOS payload: under review, no badge issued, unrelated account has no request.');
  return;
 }
 if (storyOnly) {
  const [owner,other] = users;
  const uid=process.env.STORY_FIXTURE_UID;
  assert.match(uid,/^[a-f0-9]{32}$/);
  const url='https://videodelivery.net/'+uid+'/manifest/video.m3u8';
  await insert('app_media_assets',{id:randomUUID(),user_id:owner.id,storage_provider:'stream',storage_key:uid,
    media_type:'video',upload_status:'uploaded',moderation_status:'approved',public_url:url,metadata:{upload_context:'story'}});
  const story=await call('/statuses',owner.token,'POST',{image:url,visibility:'private',media_type:'video',duration:15});
  assert.ok(story.id && story.image && story.image!==url);
  const storyFor=groups=>groups.flatMap(group=>group.statuses).find(row=>row.id===story.id);
  const visible=storyFor(await call('/statuses',owner.token));
  assert.ok(visible && visible.image!==url);
  const manifest=await fetch(visible.image);
  assert.ok(manifest.ok && (await manifest.text()).startsWith('#EXTM3U'),'Owner cannot play fixture');
  assert.ok(!storyFor(await call('/statuses',other.token)));
  assert.ok(!storyFor(await req(api+'/statuses/public')));
  const publicStory=await call('/statuses',owner.token,'POST',{image:url,visibility:'public',media_type:'video',duration:15});
  const guestGroups=await req(api+'/statuses/public');
  const publicRow=guestGroups.flatMap(group=>group.statuses).find(row=>row.id===publicStory.id);
  assert.ok(publicRow && publicRow.image!==url);
  const guestManifest=await fetch(publicRow.image);
  assert.ok(guestManifest.ok && (await guestManifest.text()).startsWith('#EXTM3U'));
  console.log('PASS staging public Story: guest rail returns playable signed URL for the synthetic public fixture.');
  console.log('PASS staging private Story: publish approved fixture, owner rail and signed playback, excluded from other and guest rails.');
  return;
 }
 if (videoSoundOnly) {
  // The fixture is an approved media record on the isolated staging project.
  // The real candidate Worker must bind that record and persist the clip via /posts.
  const owner = users[0];
  for (const [type, assetSeconds, requested, expected] of [
    ['video',180,180,180], ['video',80,180,80], ['video',80.4,81,80], ['video',0.6,1,0], ['video',180,2,2], ['image',null,2,5], ['image',null,180,30]
  ]) {
   await check(type+' '+assetSeconds+'s, requested '+requested+'s'+(expected ? ', saved 45s + '+expected+'s' : ', rejected music and published silently'), async () => {
    const mediaId=randomUUID(), key=randomUUID().replaceAll('-','');
    const url=type==='video'?'cfstream:'+key:'https://example.invalid/'+key+'.jpg';
    await insert('app_media_assets',{id:mediaId,user_id:owner.id,media_type:type,storage_provider:type==='video'?'stream':'images',
      storage_key:key,private_url:url,public_url:url,upload_status:'uploaded',moderation_status:'approved',duration_seconds:assetSeconds});
    const body={post_type:'general',images:[url],media_types:[type],media_asset_ids:[mediaId],
      visibility:'private',client_request_id:randomUUID(),audio_provider:'audius',audio_track_id:'staging-sound',
      audio_title:'Staging clip',audio_start_time:45,audio_duration:requested};
    if (expected === 0) {
     const rejected=await call('/posts',owner.token,'POST',body,[400]);
     assert.equal(rejected.code,'VIDEO_TOO_SHORT_FOR_SOUNDTRACK');
     for (const field of Object.keys(body)) if (field.startsWith('audio_')) delete body[field];
    }
    const published=await call('/posts',owner.token,'POST',body,[200,201]);
    assert.ok(published.id);
    const saved=await call('/posts/'+encodeURIComponent(published.id),owner.token);
    assert.equal(saved.audio_start_time,expected ? 45 : 0);
    assert.equal(saved.audio_duration,expected);
    if (expected === 0) assert.equal(saved.audio_track_id,'');
   });
  }
  return;
 }
 if (retirementOnly) {
  const [visitor, owner] = users;
  const fields = { displayName: 'Staging workspace', category: 'artist', description: 'Private test fixture', links: [], area: '', pickup: false, portfolioPostIds: [] };
  await insert('app_professional_roles', {user_id:owner.id, role:'creator', status:'active', public_data:fields});
  await insert('app_professional_applications', {user_id:owner.id, role:'business', status:'needs_changes', public_data:fields, version:2});
  await check('existing approved access and retained application records survive refused submissions', async () => {
   const read = () => call('/professional/me', owner.token);
   const before = await read();
   assert.ok(before.roles.some(r => r.role === 'creator' && r.status === 'active'));
   assert.ok(before.applications.some(r => r.role === 'business' && r.status === 'needs_changes'));
   for (const role of ['creator','business']) for (const action of ['save','submit']) {
    const path = '/professional/'+role+'/'+action;
    await call(path,null,'POST',{},[401]);
    for (const [account,version] of [[visitor,0],[owner,2]]) {
     const response = await call(path,account.token,'POST',{id:randomUUID(),version,public:fields},[410]);
     assert.equal(response.code,'PROFESSIONAL_APPLICATIONS_CLOSED');
    }
   }
   const after = await read();
   assert.deepEqual(after.roles,before.roles);
   assert.deepEqual(after.applications,before.applications);
   const ordinary = await call('/professional/me',visitor.token);
   assert.deepEqual(ordinary.roles,[]);
   assert.deepEqual(ordinary.applications,[]);
  });
  await check('verification badge remains independently submittable and account-scoped', async () => {
   const body = {id:randomUUID(),version:0,display_name:'Staging review fixture',reason:'Disposable badge submission verification',links:[]};
   const result = await call('/verification/apply',visitor.token,'POST',body);
   assert.equal(result.ok,true);
   const badge = await call('/verification/me',visitor.token);
   assert.equal(badge.application.status,'under_review');
   assert.equal((await call('/verification/me',owner.token)).application,null);
  });
  return;
 }
 const [a,b]=users,note=randomUUID(),reply=randomUUID(),message=randomUUID(),media=randomUUID();
 await insert('app_tea_conversations',{id:note,author_id:a.id,title:'Disposable security fixture',body:'Private test evidence.',links:[]});
 await insert('app_tea_replies',{id:reply,conversation_id:note,author_id:a.id,body:'Exact reply evidence.'});
 await insert('app_messages',{id:message,sender_id:a.id,receiver_id:a.id,body:'Only account A may read this.'});
 await insert('app_media_assets',{id:media,user_id:a.id,media_type:'image',storage_provider:'test',storage_key:'fixture-only',private_url:'https://example.invalid/private-test'});
 await check('signed-out and unrelated account cannot read DMs or private media',async()=>{
  for(const token of [anon,b.token])for(const table of ['app_messages','app_media_assets']) {
   const r=await fetch(base+`/rest/v1/${table}?select=*`,{headers:headers(token)});const value=await r.json();
   assert.ok([401,403].includes(r.status)||(r.ok&&Array.isArray(value)&&value.length===0),table+' denied');
  }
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
 await check('rate limits reject spam on Notes, replies, messages and uploads before any content is written',async()=>{
  await req(base+'/rest/v1/app_users?id=eq.'+b.id,{method:'PATCH',headers:admin(),body:JSON.stringify({phone_verified:true})},[200,204]);
  for(const [path,count] of [['/posts',35],['/tea/conversations',25],['/tea/conversations/'+note+'/replies',25],['/messages',50],['/media/upload-intent',85]]) {
   const statuses=[];
   for(let start=0;start<count;start+=10) statuses.push(...await Promise.all(Array.from({length:Math.min(10,count-start)},async()=>{
    const r=await fetch(api+path,{method:'POST',headers:headers(b.token),body:'{}',signal:AbortSignal.timeout(30000)});await r.text();return r.status;
   })));
   assert.ok(statuses.includes(429),path+' throttles spam: '+JSON.stringify(statuses));
   assert.ok(statuses.every(status=>[400,403,404,429].includes(status)),path+' fails safely: '+JSON.stringify(statuses));
  }
 });
 await check('deletion requires reauthentication, hides content and denies the old session',async()=>{
  await call('/account/delete',a.token,'POST',{confirmation:'DELETE'},[401]);
  const result=await call('/account/delete',a.token,'POST',{confirmation:'DELETE',password:a.password});assert.equal(result.deletion_pending,true);
  await call('/tea/conversations/'+note,b.token,'GET',null,[403,404]);
  await call('/conversations',a.token,'GET',null,[401,403]);
 });
 console.log(JSON.stringify({passed:evidence,notVerified:['physical iPhone','permanent scheduled cleanup (production gate remains blocked)','private media byte delivery','live payments','new Stream upload']}));
} finally {
 worker?.kill('SIGTERM');
 if(service)for(const u of users){
  if (badgeOnly) {
   // Preserve the append-only staging badge review record; remove the disposable login.
   await req(base+'/auth/v1/admin/users/'+u.id,{method:'DELETE',headers:admin()});
   continue;
  }
  if (videoSoundOnly || storyOnly) {
   assert.match(u.id,/^[a-f0-9-]{36}$/i);
   for (const [table,column] of [['app_stories','user_id'],['app_media_assets','user_id'],['app_posts','app_user_id'],['app_users','id']]) {
    await req(base+'/rest/v1/'+table+'?'+column+'=eq.'+u.id,{method:'DELETE',headers:admin()},[200,204]);
   }
   await req(base+'/auth/v1/admin/users/'+u.id,{method:'DELETE',headers:admin()},[200,204]);
   continue;
  }
  if (retirementOnly) {
   // Remove only the synthetic role and revision created by this process. Preserve
   // the badge submission's append-only audit and its synthetic subject on staging.
   assert.match(u.id,/^[0-9a-f-]{36}$/i);
   await sql("delete from public.app_professional_roles where user_id='"+u.id+"'; delete from public.app_professional_applications where user_id='"+u.id+"';");
   if (u !== users[0]) await req(base+'/rest/v1/app_users?id=eq.'+u.id,{method:'DELETE',headers:admin()},[200,204]);
   await req(base+'/auth/v1/admin/users/'+u.id,{method:'DELETE',headers:admin()},[200,204]);
   continue;
  }
  // Only this run's disposable staging identities and content. Never production.
  for(const [table,filter] of [['app_group_messages','sender_id'],['app_group_chat_members','user_id'],['app_group_chats','created_by'],['app_blocks','blocker_id'],['app_blocks','blocked_id'],['app_admin_roles','user_id'],['app_reports','reporter_id'],['app_reports','target_owner_user_id'],['app_tea_replies','author_id'],['app_tea_conversations','author_id'],['app_messages','sender_id'],['app_media_assets','user_id'],['app_post_interactions','app_user_id'],['app_posts','app_user_id']])await fetch(base+`/rest/v1/${table}?${filter}=eq.${u.id}`,{method:'DELETE',headers:admin()});
  await fetch(base+'/rest/v1/app_users?id=eq.'+u.id,{method:'DELETE',headers:admin()});
  await fetch(base+'/auth/v1/admin/users/'+u.id,{method:'DELETE',headers:admin()});
 }
}
}
await run();
