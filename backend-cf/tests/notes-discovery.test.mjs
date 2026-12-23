import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync,writeFileSync} from 'node:fs';
import {Hono} from 'hono';
import {mountTeaConversations} from '../src/tea-conversations.ts';
import {isRegularHomePost} from '../src/home-posts.ts';
import {PGlite} from '@electric-sql/pglite';
import {notesDiscovery,openCallInput,readOpenCall,resolvedTag,workSample} from '../src/notes-discovery.ts';
import {teaPage} from '../src/tea.ts';
import {chatOperationID,interestAttachment,interestMessagePayload,sameChatOperation} from '../src/chat-idempotency.ts';
import {retiredPostInputError} from '../src/retired-posting.ts';
import {publicListingAudience,validateListingSchedule} from '../src/listing-lifecycle.ts';

const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
const sql=name=>readFileSync(new URL('../../supabase/migrations/'+name,import.meta.url),'utf8');
const future=new Date(Date.now()+86400000).toISOString();
const past=new Date(Date.now()-86400000).toISOString();
const call={role:'Illustrator',deadline:future,spots:1,paid:false,time_zone:'America/New_York'};
const input={title:'Poster collaboration',content:'Create a neighborhood print.',post_type:'open_call',open_call:call};
const bronx={lat:40.813,lng:-73.922,city:'Bronx',region:'NY'};
const harlem={lat:40.797,lng:-73.935,city:'Manhattan',region:'NY'};
const queens={lat:40.747,lng:-73.869,city:'Queens',region:'NY'};
const place=(name,point)=>({...point,provider:'apple_mapkit',id:'mapkit-id',name});
const venue={venueName:'Mott Haven Studio',address:'350 East 140th Street, Bronx, NY',city:'Bronx',startsAt:new Date().toISOString(),endsAt:future,timeZone:'America/New_York'};

test('Open Call creation requires a public, complete, future-dated single role; Meetup still requires its venue',()=>{
  assert.equal(retiredPostInputError(input,0),null);
  assert.equal(isRegularHomePost(input),false);
  assert.equal(publicListingAudience({visibility:'private'}),false);
  assert.equal(openCallInput(input).spots,1);
  for(const key of ['role','spots','paid','deadline']) assert.throws(()=>openCallInput({...input,open_call:{...call,[key]:null}}));
  for(const patch of [{role:['editor']},{spots:1.2},{spots:0},{deadline:past},{paid:'yes'},{pay_details:'money'}])
    assert.throws(()=>openCallInput({...input,open_call:{...call,...patch}}));
  assert.equal(openCallInput({...input,open_call:{...call,paid:true,pay_details:'$100',when:future}}).payDetails,'$100');
  assert.throws(()=>validateListingSchedule('meetup',{...venue,address:'Bronx'}));
  assert.doesNotThrow(()=>validateListingSchedule('meetup',venue));
  assert.equal(resolvedTag({place_name:'Bronx'}),false);
});

test('Notes SQL, Worker hydration, private replies and keyset pagination use two isolated accounts',async t=>{
  const db=new PGlite();
  t.after(()=>db.close());
  const query=async (s,args=[]) => (await db.query(s,args)).rows;
  await db.exec(`create role anon;create role authenticated;create role service_role bypassrls;
    create table app_users(id text primary key,supabase_user_id uuid,full_name text,username text,avatar_url text,is_private boolean default false,metadata jsonb default '{}');
    create table app_blocks(blocker_id text,blocked_id text);
    create table app_follows(app_follower_id text,app_following_id text,status text);
    create table app_posts(id uuid primary key,legacy_post_id text,app_user_id text,user_id uuid,
      title text,content text,post_type text,status text default 'active',visibility text default 'public',
      metadata jsonb,editor_data jsonb default '{}',media jsonb default '[]',created_at timestamptz default now()-interval '1 min',updated_at timestamptz);
    create table app_post_objects(post_id uuid primary key,kind text,public_data jsonb);
    create table app_purchasables(id uuid,post_id uuid,creator_id uuid,creator_app_user_id text,content_type text,visibility text,
      audience text,status text,expires_at timestamptz,starts_at timestamptz,ends_at timestamptz,address text,created_at timestamptz,title text);
    create table app_notifications(id text primary key,user_id text,from_user_id text,type text,title text,body text,content text,reference_id text,data jsonb,is_read boolean,created_at timestamptz,updated_at timestamptz);
    create table app_messages(id text primary key, sender_id text,receiver_id text,body text,media jsonb);
    insert into app_users(id,supabase_user_id,full_name,metadata) values
      ('creator','${id(100)}','Creator One','{"city":"Manhattan"}'),('reader','${id(101)}','Reader','{}');
    grant all on all tables in schema public to service_role;`);
  await db.exec(sql('20261114230954_tea_conversations.sql'));
  await db.exec(sql('20261222012412_notes_open_calls_nearby.sql'));
  await db.exec(sql('20261223175423_notes_nearby_alerts.sql'));
  assert.equal((await query("select has_table_privilege('authenticated','captro_nearby_preferences','SELECT') as ok"))[0].ok,false);
  // The deployed client sends window=100. The deployed API handles this via captro_tea_read.
  await db.exec('set role service_role');
  const insert=async(n,type,metadata={},details=null)=>query(`insert into app_posts
    (id,legacy_post_id,app_user_id,user_id,title,content,post_type,metadata,notes_call)
    values ($1,$2,'creator',$3,$4,$5,$6,$7,$8)`,[id(n),id(1000+n),id(100),type+' '+n,input.content,type,metadata,details]);
  await insert(1,'meetup',{place:place('Mott Haven',bronx),creator_event:venue});
  await insert(2,'open_call',{place:place('Fordham',bronx)},openCallInput(input));
  await insert(3,'club',{place:place('Queens',queens)});
  await query(`insert into app_purchasables(id,post_id,creator_id,creator_app_user_id,content_type,visibility,audience,status,created_at,title)
    values($1,$2,$3,'creator','club','public','anyone','active',now()-interval '1 min','Queens club')`,[id(103),id(3),id(100)]);
  await insert(4,'deal',{creator_event:{expiresAt:future}});
  await insert(5,'open_call',{place:place('Bronx',bronx)},{...call,deadline:past});
  await insert(6,'general');
  await insert(60,'meetup',{place:place('Mott Haven',bronx),creator_event:{...venue,endsAt:past}});
  await insert(61,'meetup',{place:place('Mott Haven',bronx),creator_event:{...venue,endsAt:'broken'}});
  await insert(7,'club',{place:place('Queens',queens)});
  await insert(8,'club',{place:place('Mott Haven',bronx)});
  await query("update app_posts set visibility='private' where id=$1",[id(7)]);
  await query("update app_posts set status='removed' where id=$1",[id(8)]);
  await query("insert into app_tea_conversations(id,author_id,title,body,created_at) values($1,'creator','Untagged','Walk?',now()-interval '1 min')",[id(9)]);
  const batch=()=>query('select public.captro_nearby_batch(5) as delivery');
  const reset=async(kinds)=>query("update captro_nearby_preferences set since=now()-interval '2 hours',due=now()-interval '10 min',kinds=$1 where user_id='reader'",[kinds]);
  assert.equal((await batch()).length,0);
  for(const user of ['creator','reader']) await query("insert into captro_nearby_preferences(user_id,area,kinds,since) values($1,$2,array['club','open_call','meetup','note'],now()-interval '2 hours')",[user,bronx]);
  await query("insert into app_blocks values ('reader','creator')");
  assert.equal((await batch()).length,0,'own posts or blocked');
  await query('delete from app_blocks');
  await reset(['club']);
  assert.equal((await batch()).length,0,'distant clubs, removed or private');
  await reset(['open_call','meetup']);
  const delivered=await batch();
  assert.equal(delivered.length,1);
  assert.equal(delivered[0].delivery.userId,'reader');
  assert.match(delivered[0].delivery.body,/1 more nearby/);
  assert.equal((await batch()).length,0,'rate limit and retry');
  const [notice]=await query('select * from app_notifications');
  assert.equal(notice.is_read,false);
  assert.ok([id(1),id(2)].includes(notice.data.target_id));
  assert.doesNotMatch(JSON.stringify(notice.data),/lat|lng|Bronx/);
  await reset(['open_call','meetup']);
  assert.equal((await batch()).length,0,'opt-in changes do not bypass frequency cap');
  await query("update app_notifications set created_at=now()-interval '4 hours'");
  await reset([notice.data.kind]);
  assert.equal((await batch()).length,0,'duplicate or expired');
  await reset(['note']);
  assert.equal((await batch()).length,0,'untagged');
  await query("update app_tea_conversations set notes_place=$1 where id=$2",[place('Campus',bronx),id(9)]);
  await reset(['note']);
  assert.equal((await batch()).length,1,'explicit note area');
  await query("update app_tea_conversations set notes_place=null where id=$1",[id(9)]);
  const users=await query('select * from app_users');
  const owners=new Map(users.flatMap(u=>[[u.id,u],[u.supabase_user_id,u]]));
  const deps={
    isActiveUser:()=>true,
    async query(table,{filters}) {
      if (table==='app_businesses') return [];
      const rows=await query('select * from '+table);
      if(filters.or) return rows.filter(r=>filters.or.includes(r.id)||filters.or.includes(r.legacy_post_id));
      if(filters.id) return rows.filter(r=>filters.id.includes(r.id));
      return rows;
    },
    async access() {
      const posts=await query('select * from app_posts');
      return {owners,blocked:new Set(),posts:new Map(posts.map(p=>[p.id,p]))};
    }
  };
  const read=async args=>(await query('select captro_notes_discovery($1,$2,$3,$4,$5,$6,$7,$8,$9) as result',Object.values(args)))[0].result;
  const page=(area,kind='all',cursor,radius,viewer='reader')=>notesDiscovery(deps,'notes-local-testing-secret',viewer,{area,kind,cursor},read,async rows=>rows,radius);
  const labels=p=>p.items.map(r=>(r.section==='farther'?'far ':'')+(r.listing?.kind??'note'));
  const fordham={lat:40.862,lng:-73.898,city:'Bronx',region:'NY'};
  const distant={lat:41.765,lng:-72.673,city:'Hartford',region:'CT'};
  // Build 963.1 sends independent listing and written-Note requests. Use the
  // original paths, public activity payloads and cursors on the migrated schema.
  const secret='notes-local-testing-secret';
  const api=new Hono();
  const auth=async (c,next)=>next();
  mountTeaConversations(api,{
    optionalAuth:auth,auth,limit:async()=>null,viewer:async()=>'reader',
    rpc:async(_,name,args)=>{
      assert.ok(['captro_tea_read','captro_tea_refresh_window'].includes(name));
      const params=Object.values(args);
      return (await query('select '+name+'('+params.map((_,i)=>'$'+(i+1)).join(',')+') as result',params))[0].result;
    }
  });
  const legacyNotes=await api.request('/tea/conversations',{}, {JWT_SECRET:secret}).then(r=>r.json());
  const wide=await api.request('/tea/conversations?window=100',{}, {JWT_SECRET:secret}).then(r=>r.json());
  assert.equal(legacyNotes.items[0].title,'Untagged');
  assert.deepEqual(wide,legacyNotes);
  const oldDeps={...deps,query:async(table,options)=>{
    if(table==='app_posts') {
      assert.equal(options.filters.listing,'is.null');
      assert.doesNotMatch(options.filters.and,/open_call/);
      return [];
    }
    return deps.query(table,options);
  }};
  const legacy=await teaPage(oldDeps,secret,'reader',{includePosts:true});
  assert.deepEqual(legacy.items.map(x=>x.kind),['club']);
  const legacyDM=interestMessagePayload({body:'Re: Previous deal\nhttps://captro.app/post/'+id(1004)+'\nHello',
    media:{interest:interestAttachment(id(1004),'Previous deal')}});
  assert.equal(legacyDM.post_id,id(1004));
  if(process.env.CAPTRO_TEST_CONTRACT_OUTPUT) {
    writeFileSync(process.env.CAPTRO_TEST_CONTRACT_OUTPUT,JSON.stringify({
      legacy,legacyNotes,legacyDM,discovery:await page(null)
    }));
  }
  const before=await query('select * from app_users');
  const deal=await query('select * from app_posts where id=$1',[id(4)]);
  for(const area of [bronx,harlem]) {
    const p=await page(area);
    assert.deepEqual(labels(p).sort(),['far club','meetup','note','open_call']);
    assert.doesNotMatch(JSON.stringify(p),/"(lat|lng|latitude|longitude|rank|providerPlaceId)"|40\.813/);
    assert.deepEqual(labels(await page(area,'club')),['far club']);
    assert.deepEqual(labels(await page(area,'open_call')),['open_call']);
    assert.deepEqual(labels(await page(area,'meetup')),['meetup']);
  }
  assert.deepEqual(labels(await page(queens)).sort(),['club','far meetup','far open_call','note']);
  assert.deepEqual(labels(await page(null)).sort(),['club','meetup','note','open_call']);
  assert.deepEqual(labels(await page(harlem,'meetup',null,'0.2')),['far meetup']);
  for (const actor of ['', 'reader']) {
    const emptyLocal=await page(fordham,'all',undefined,undefined,actor);
    assert.deepEqual(emptyLocal.items.map(r=>r.section),['farther','farther','farther','all_places']);
    assert.equal(emptyLocal.items[2].placeLabel,'Queens');
    assert.equal(emptyLocal.items[3].note.title,'Untagged');
    const onlyGeneral=await page(distant,'all',undefined,undefined,actor);
    assert.deepEqual(onlyGeneral.items, (await page(null,'all',undefined,undefined,actor)).items);
    assert.ok(onlyGeneral.items.every(r=>r.section==='all_places' && r.cityFallback===false));
    const interstate=await page({city:'Fort Lee',region:'NJ',lat:40.85,lng:-73.97},'meetup');
    assert.equal(interstate.items[0].section,'farther');
    assert.equal(interstate.items[0].placeLabel,'Bronx');
  }
  assert.deepEqual(await query('select * from app_users'),before);
  await assert.rejects(page(null,'deal'));await assert.rejects(page(null,'event'));
  await db.exec("insert into app_blocks values('reader','creator')");
  assert.equal((await page(null)).items.length,0);
  await db.exec("delete from app_blocks");
  const spots=async(actor,n,value)=>(await query('select captro_notes_set_spots($1,$2,$3) as ok',[actor,id(n),value]))[0].ok;
  assert.equal(await spots('reader',2,0),false);
  assert.equal(await spots('creator',2,2),true);
  assert.equal(await spots('creator',5,2),false);
  const link=await readOpenCall(deps,id(1002),'reader');
  assert.equal(link.item.call.spots,2);
  const send=async(n,key)=>{
    const attachment={...interestAttachment(id(n+1000),'Call'),call_id:id(n)};
    const request=await chatOperationID('reader','interest','post:'+id(n),key);
    return query("insert into app_messages values($1,'reader','creator',$2,$3) on conflict do nothing",
      [request,'Re: Call\n'+attachment.url+'\nHello',{interest:attachment}]);
  };
  await send(2,'retry');await send(2,'retry');
  assert.equal((await readOpenCall(deps,id(2),'reader')).item.call.spots,2);
  assert.equal(await spots('creator',2,0),true);
  assert.equal(await spots('creator',2,2),false);
  assert.equal((await readOpenCall(deps,id(1002),'reader')).item.status,'filled');
  assert.equal((await readOpenCall(deps,id(5),'reader')).item.status,'expired');
  await assert.rejects(send(2,'new'),/TEA_CALL_CLOSED/);
  await assert.rejects(send(5,'expired'),/TEA_CALL_CLOSED/);
  assert.deepEqual(labels(await page(null,'open_call')),[]);
  assert.equal((await query('select * from app_messages')).length,1);
  await query(`update app_posts set media='[{"url":"photo"}]' where id=$1`,[id(6)]);
  await assert.rejects(workSample(deps,'reader',id(6)));
  assert.equal(await workSample(deps,'creator',id(6)),'https://captro.app/post/'+id(6));
  for(let i=10;i<55;i++) await insert(i,'club',{place:place('Selected',i<20?bronx:queens)});
  const sufficient=await page(queens);
  const localTail=await page(queens,'all',sufficient.nextCursor);
  assert.ok(localTail.nextCursor);
  assert.deepEqual(localTail.items.map(r=>r.section),[...Array(16).fill('nearby'),...Array(4).fill('farther')]);
  const first=await page(bronx);
  assert.equal(first.items.length,20);
  await assert.rejects(page(queens,'all',first.nextCursor));
  await assert.rejects(page(bronx,'club',first.nextCursor));
  await assert.rejects(page(bronx,'all',first.nextCursor,undefined,'creator'));
  let all=first.items,cursor=first.nextCursor;
  while(cursor) {
    const next=await page(bronx,'all',cursor);
    all=all.concat(next.items);cursor=next.nextCursor;
    assert.ok(all.length<=48);
  }
  assert.equal(new Set(all.map(r=>(r.listing??r.note).id)).size,48);
  assert.equal(all.length,48);
  assert.deepEqual(all.map(r=>r.section),[...Array(11).fill('nearby'),...Array(36).fill('farther'),'all_places']);
  assert.equal((await page(fordham,'open_call')).items.length,0);
  for(let i=110;i<156;i++) {
    const tag=i<123?fordham:i<143?queens:i<150?distant:null;
    await insert(i,'open_call',tag?{place:place('Test place',tag)}:{},openCallInput(input));
  }
  const calls=[];
  let c;
  do {
    const chunk=await page(fordham,'open_call',c);
    calls.push(...chunk.items);
    assert.ok(calls.length<=46);
    c=chunk.nextCursor;
  } while(c);
  assert.equal(new Set(calls.map(r=>r.listing.id)).size,46);
  assert.ok(calls.every(r=>r.listing.kind==='open_call' && r.listing.call.spots===1));
  assert.deepEqual(calls.map(r=>r.section),[...Array(13).fill('nearby'),...Array(20).fill('farther'),...Array(13).fill('all_places')]);
  assert.ok(calls.slice(0,13).every(r=>r.placeLabel==='Bronx'));
  assert.ok(calls.slice(13,33).every(r=>r.placeLabel==='Queens'));
  assert.deepEqual(await query('select * from app_posts where id=$1',[id(4)]),deal);
});

test('Work samples keep a verified link in the same private thread, and cannot change on retry',()=>{
  const attachment={...interestAttachment(id(9),'Print'),call_id:id(1),sample_id:id(2)};
  const row={body:'Re: Print\n'+attachment.url+'\nHello\nWork sample: https://captro.app/post/'+id(2),media:{interest:attachment}};
  assert.equal(interestMessagePayload(row).sample_id,id(2));
  assert.equal(interestMessagePayload(row).message,'Hello');
  assert.equal(sameChatOperation(row,row),row);
  assert.throws(()=>sameChatOperation(row,{...row,body:row.body.replace(id(2),id(3))}),/CHAT_REQUEST_ID_CONFLICT/);
});
