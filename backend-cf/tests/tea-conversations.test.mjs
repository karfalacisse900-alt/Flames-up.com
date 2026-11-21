import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { PGlite } from '@electric-sql/pglite';
import { Hono } from 'hono';
import { discussionLinks, discussionInput, discussionSentences, discussionTargetMatches, mountTeaConversations } from '../src/tea-conversations.ts';

const id = n => '00000000-0000-4000-8000-' + String(n).padStart(12,'0');
const draft = (extra={}) => ({request_id:id(1),title:'Which intro works?',body:'Tell me what you think.',links:[],...extra});

test('sentence references survive reflow and preserve edited quotes without attaching to replacement text',async()=>{
  const {db,write,read}=await database(); try {
    const body='I filmed 🎬 on my phone. The hardest part was finding a location.';
    const sentences=discussionSentences(body,1);
    assert.equal(sentences.length,2);assert.equal(sentences[1].quote,'The hardest part was finding a location.');
    assert.equal(discussionSentences('Dr. Chen arrived. Then we filmed.',1).at(-1).quote,'Then we filmed.');
    await write('a','create',id(1),draft({body}));
    const start=sentences[1].start+4,end=start+12;
    const target={version:1,start,end,id:`1:${start}:${end}`,quote:[...body].slice(start,end).join('')};
    assert.equal(discussionTargetMatches(body,target),true);
    assert.equal(discussionTargetMatches(body,{...target,quote:body}),false);
    const payload=discussionInput('reply',{request_id:id(40),body:'Where?',target});
    await write('b','reply',id(1),payload);await write('b','reply',id(1),payload);
    await write('b','reply',id(1),{requestID:id(41),body:'General reply'});
    const replies=await read('b','replies',id(1));assert.equal(replies.length,2);
    assert.deepEqual(replies[0].target,target);assert.equal(replies[1].target,null);
    assert.equal((await read('b','detail',id(1))).replyTargets[0].count,1);
    await write('a','edit',id(1),draft({body:'Replacement caption.',version:1}));
    assert.deepEqual((await read('b','replies',id(1)))[0].target,target);
    await write('b','reply',id(1),payload); // A lost success response still reconciles after an edit.
    await assert.rejects(write('b','reply',id(1),{...payload,requestID:id(42)}),/CONFLICT/);
    await assert.rejects(write('b','reply',id(1),{...payload,target:null}),/CONFLICT/);
    await write('a','create',id(2),draft({body:'Other post.'}));
    await assert.rejects(write('b','reply',id(2),{...payload,requestID:id(43)}),/CONFLICT/);
    await db.exec("update app_users set is_private=true where id='a'");
    await assert.rejects(db.query('select captro_tea_reply_revision($1,$2,$3)',['b',id(1),1]),/UNAVAILABLE/);
    await db.exec('set role authenticated');
    await assert.rejects(db.query('select * from app_tea_revisions'),/permission denied/);
    await assert.rejects(db.query('select captro_tea_reply_revision($1,$2,$3)',['a',id(1),1]),/permission denied/);
  } finally {await db.close();}
});
test('links are bounded HTTPS destinations, preserve queries and reject ambiguous or forged payloads',()=>{
  assert.deepEqual(discussionLinks(['https://youtube.com/watch?v=a&token=private','https://example.com/a']),['https://youtube.com/watch?v=a&token=private','https://example.com/a']);
  assert.deepEqual(discussionLinks(['https://youtube.com/a','https://youtube.com/a']),['https://youtube.com/a']);
  for(const url of ['http://example.com','javascript:alert(1)','https://user:pass@example.com','https://localhost/a','https://127.0.0.1','https://[::1]','https://example.com:8080','https://example.com\n']) assert.throws(()=>discussionLinks([url]));
  assert.throws(()=>discussionLinks(Array(4).fill('https://example.com')));
  for(const patch of [{author_id:'other'},{status:'approved'},{authorUpdate:true},{links:['bad']},{title:''}]) assert.throws(()=>discussionInput('create',draft(patch)));
  assert.throws(()=>discussionInput('edit',{title:'a',body:'b',links:[],version:0}));
});

test('long sentence threads paginate independently from general replies and other sentences',async()=>{
  const {db,write}=await database();try {
    const body='First sentence. Second sentence.';
    const targets=discussionSentences(body,1);
    await write('a','create',id(1),draft({body}));
    for(let n=1;n<=25;n++) {
      await write('b','reply',id(1),{requestID:id(300+n),body:'General '+n});
      await write('b','reply',id(1),{requestID:id(400+n),body:'Target '+n,target:targets[0]});
    }
    await write('c','reply',id(1),{requestID:id(500),body:'Other sentence',target:targets[1]});
    const readTarget=async(target,before=null,boundary=null)=>(await db.query('select captro_tea_target_replies($1,$2,$3,$4,$5) r',['b',id(1),target,before,boundary])).rows[0].r;
    const first=await readTarget(targets[0].id);assert.equal(first.length,21);
    const last=first[19];const second=await readTarget(targets[0].id,last.createdAt,last.id);
    const complete=[...first.slice(0,20),...second];assert.equal(new Set(complete.map(r=>r.id)).size,25);
    assert.ok(complete.every(r=>r.target.id===targets[0].id));
    assert.equal((await readTarget(targets[1].id)).length,1);
    assert.ok((await readTarget('general')).every(r=>r.target===null));
    await db.exec("insert into app_blocks values('b','a')");
    await assert.rejects(readTarget(targets[0].id),/UNAVAILABLE/);
  }finally{await db.close();}
});

async function database() {
  const db=new PGlite();
  await db.exec(`create role anon;create role authenticated;create role service_role bypassrls;
    create table app_users(id text primary key,supabase_user_id uuid,full_name text,username text,is_private boolean default false,metadata jsonb default '{}');
    create table app_blocks(blocker_id text,blocked_id text);
    create table app_follows(app_follower_id text,app_following_id text,status text);
    insert into app_users(id,supabase_user_id,full_name,username) values('a','${id(100)}','Artist','artist'),('b','${id(101)}','Reader','reader'),('c','${id(102)}','Other','other');
    grant select,update on app_users to service_role; grant select on app_blocks,app_follows to service_role;`);
  await db.exec(readFileSync(new URL('../../supabase/migrations/20261114230954_tea_conversations.sql',import.meta.url),'utf8'));
  await db.exec(readFileSync(new URL('../../supabase/migrations/20261115014511_tea_sentence_replies.sql',import.meta.url),'utf8'));
  await db.exec(readFileSync(new URL('../../supabase/migrations/20261120164319_tea_inline_sentence_threads.sql',import.meta.url),'utf8'));
  const write=async(actor,action,post,data)=>(await db.query('select captro_tea_write($1,$2,$3,$4) value',[actor,action,post,JSON.stringify(data)])).rows[0].value;
  const read=async(actor,kind,post=null,before=null,boundary=null,snapshot=new Date(Date.now()+60000).toISOString())=>(await db.query('select captro_tea_read($1,$2,$3,$4,$5,$6) value',[actor,kind,post,before,boundary,snapshot])).rows[0].value;
  return {db,write,read};
}

test('persisted post/reply/follow lifecycle, ownership, stale edits and duplicate response recovery',async()=>{
  const {db,write,read}=await database(); try {
    const created=await write('a','create',id(1),draft());
    assert.equal(created.isAuthor,true);assert.deepEqual(created.links,[]);
    assert.deepEqual(await write('a','create',id(1),draft()),created);
    await assert.rejects(write('b','create',id(1),draft()),/FORBIDDEN/);
    await assert.rejects(write('b','edit',id(1),draft({version:1,links:['https://example.com']})),/FORBIDDEN/);
    const edited=await write('a','edit',id(1),draft({version:1,links:['https://example.com']}));
    assert.equal(edited.version,2);
    assert.equal((await write('a','edit',id(1),draft({version:1,links:['https://example.com']}))).version,2);
    await assert.rejects(write('a','edit',id(1),draft({version:1,body:'Stale overwrite'})),/CONFLICT/);
    await write('b','follow',id(1),{following:true}); await write('b','follow',id(1),{following:true});
    assert.equal((await read('b','detail',id(1))).following,true);
    assert.equal((await read('c','detail',id(1))).following,false);
    await write('b','follow',id(1),{following:false});assert.equal((await read('b','detail',id(1))).following,false);
    const reply={requestID:id(2),body:'Try the second one.'};
    await write('b','reply',id(1),reply); await write('b','reply',id(1),reply);
    assert.equal((await read('a','replies',id(1))).length,1);
    await assert.rejects(write('c','reply',id(1),reply),/CONFLICT/);
    assert.deepEqual(Object.keys((await read('b','detail',id(1))).author).sort(),['id','name','username']);
    await db.exec('set role authenticated');
    for(const table of ['app_tea_conversations','app_tea_replies','app_tea_follows']) await assert.rejects(db.query('select * from '+table),/permission denied/);
    await assert.rejects(read('a','detail',id(1)),/permission denied/);
    await assert.rejects(write('a','edit',id(1),draft({version:2})),/permission denied/);
    await db.exec('reset role; set role service_role');
    assert.equal((await read('a','detail',id(1))).id,id(1));
    await write('b','follow',id(1),{following:true});
    await db.exec("update app_users set full_name=null,username=null where id='a'");
    assert.equal((await read('b','detail',id(1))).author.name,'Captro member');
    // The existing durable account cleanup can remove this new content without
    // leaving child foreign keys or retaining another user's private reply text.
    await db.query('delete from app_tea_conversations where author_id=$1',['a']);
    assert.equal((await db.query('select count(*)::int n from app_tea_replies')).rows[0].n,0);
    assert.equal((await db.query('select count(*)::int n from app_tea_follows')).rows[0].n,0);
  } finally {await db.close();}
});

test('direct detail/replies/follow deny private, blocked, removed and suspended content; page is stable',async()=>{
  const {db,write,read}=await database(); try {
    for(let n=1;n<=23;n++) await write('a','create',id(n),draft());
    const first=await read('','list');assert.equal(first.length,21);
    const last=first[19];const next=await read('','list',null,last.createdAt,last.id);
    assert.equal(new Set([...first.slice(0,20),...next].map(p=>p.id)).size,23);
    await db.exec("update app_users set is_private=true where id='a'");
    assert.equal((await read('','list')).length,0);
    await assert.rejects(read('b','detail',id(1)),/UNAVAILABLE/);
    await db.exec("insert into app_follows values('b','a','active')");
    assert.equal((await read('b','detail',id(1))).id,id(1));
    await db.exec(`insert into app_blocks values('${id(100)}','${id(101)}')`);
    await assert.rejects(read('b','replies',id(1)),/UNAVAILABLE/);
    await assert.rejects(write('b','follow',id(1),{following:true}),/UNAVAILABLE/);
    await db.exec("update app_users set metadata='{\"status\":\"suspended\"}' where id='a'");
    await assert.rejects(write('a','create',id(50),draft()),/FORBIDDEN/);
    assert.equal((await read('a','list')).length,0);
    await db.exec("update app_users set metadata='{}' where id='a'; update app_tea_conversations set status='removed' where id='"+id(1)+"'");
    await assert.rejects(read('a','detail',id(1)),/UNAVAILABLE/);
  } finally {await db.close();}
});

test('real HTTP routes enforce auth, restrictions, canonical actor, HTTPS validation and cursor binding',async()=>{
  const {db,write,read}=await database();try {
    const app=new Hono(); let restricted=false;
    mountTeaConversations(app,{
      auth:async(c,next)=>c.req.header('Authorization')==='Bearer fixture'?next():c.json({detail:'Sign in'},401),
      optionalAuth:async(c,next)=>next(), viewer:async c=>c.req.header('Authorization')?'a':'',
      limit:async()=>null,restriction:async c=>restricted?c.json({detail:'Restricted'},403):null,
      rpc:async(c,name,b)=>{
        if(name==='captro_tea_write')return write(b.p_actor,b.p_action,b.p_id,b.p_data);
        if(name==='captro_tea_reply_revision')return (await db.query('select captro_tea_reply_revision($1,$2,$3) v',[b.p_viewer,b.p_id,b.p_version])).rows[0].v;
        if(name==='captro_tea_target_replies')return (await db.query('select captro_tea_target_replies($1,$2,$3,$4,$5,$6) v',[b.p_viewer,b.p_id,b.p_target,b.p_before,b.p_boundary,b.p_snapshot])).rows[0].v;
        return read(b.p_viewer,b.p_kind,b.p_id,b.p_before,b.p_boundary,b.p_snapshot??undefined);
      },
    });
    const request=(path,method='GET',body,auth=true)=>app.request('https://fixture.test'+path,{method,headers:{...(auth?{Authorization:'Bearer fixture'}:{}),'Content-Type':'application/json'},...(body?{body:JSON.stringify(body)}:{})},{JWT_SECRET:'isolated-fixture-secret-not-production'});
    assert.equal((await request('/tea/conversations','POST',draft(),false)).status,401);
    assert.equal((await request('/tea/conversations','POST',draft({links:['http://example.com']}))).status,400);
    restricted=true;assert.equal((await request('/tea/conversations','POST',draft())).status,403);restricted=false;
    for(let n=1;n<=23;n++) assert.equal((await request('/tea/conversations','POST',draft({request_id:id(n)}))).status,200);
    const nativeReply={request_id:id(1000),body:'A reply encoded by the native snake-case contract.'};
    const replyPath='/tea/conversations/'+id(1)+'/replies';
    assert.equal((await request(replyPath,'POST',nativeReply)).status,200);
    assert.equal((await request(replyPath,'POST',nativeReply)).status,200);
    assert.equal((await (await request(replyPath)).json()).items.length,1);
    const page=await (await request('/tea/conversations')).json();assert.equal(page.items.length,20);assert.ok(page.nextCursor);
    assert.equal((await request('/tea/conversations?cursor='+page.nextCursor,'GET',null,false)).status,400);
    assert.equal((await request('/tea/conversations/'+id(1)+'/replies?cursor='+page.nextCursor)).status,400);
    assert.equal((await request('/tea/conversations/'+id(1),'PUT',draft({version:1,author_id:'b'}))).status,400);
    assert.equal((await (await request('/tea/conversations/'+id(1))).json()).author.id,'a');
    const target=discussionSentences(draft().body,1)[0];
    assert.equal((await request(replyPath,'POST',{request_id:id(1001),body:'Target reply',target})).status,200);
    const part={...target,id:'1:0:4',end:4,quote:'Tell'};
    assert.equal((await request(replyPath,'POST',{request_id:id(1003),body:'Selected part only',target:part})).status,200);
    assert.equal((await (await request(replyPath+'?target=general')).json()).items.length,1);
    const thread=await (await request(replyPath+'?target='+target.id)).json();assert.equal(thread.items.length,1);assert.deepEqual(thread.items[0].target,target);
    const combined=await (await request(replyPath+'?target=sentence:'+target.id)).json();assert.equal(combined.items.length,2);
    for(let n=0;n<8;n++) await request(replyPath,'POST',{request_id:id(1100+n),body:'Additional reply',target:part});
    const combinedPage=await (await request(replyPath+'?target=sentence:'+target.id)).json();
    assert.equal(combinedPage.items.length,5);assert.ok(combinedPage.nextCursor);
    assert.equal((await request(replyPath+'?target='+target.id+'&cursor='+combinedPage.nextCursor)).status,400);
    for(const invalid of ['sentence:1:20:2','sentence:1:0:999999999999','sentence:1:0:x'])
      assert.equal((await request(replyPath+'?target='+invalid)).status,400);
    assert.equal((await request(replyPath,'POST',{request_id:id(1002),body:'Forged',target:{...target,id:'1:0:4',end:4,quote:'Fake'}})).status,400);
  } finally {await db.close();}
});

test('inline sentence query deduplicates overlapping excerpts and preserves historical quotes',async()=>{
  const {db,write}=await database();try {
    const body='Where now? Looking for a good vibe and a chill crowd.';
    await write('a','create',id(1),draft({body}));
    const sentence=discussionSentences(body,1)[1];
    const excerpt=quote=>{const start=body.indexOf(quote),end=start+quote.length;return {id:`1:${start}:${end}`,version:1,start,end,quote};};
    const targets=[excerpt('a good vibe and a chill crowd.'),excerpt('chill crowd.')];
    for(let n=0;n<12;n++) await write('b','reply',id(1),{requestID:id(800+n),body:'Reply '+n,target:targets[n%2]});
    await write('b','reply',id(1),{requestID:id(900),body:'General'});
    const query=async(target,before=null,boundary=null)=>(await db.query('select captro_tea_target_replies($1,$2,$3,$4,$5) r',['b',id(1),target,before,boundary])).rows[0].r;
    let rows=await query('sentence:'+sentence.id);assert.equal(rows.length,6);
    const all=[];
    while(rows.length){all.push(...rows.slice(0,5));if(rows.length<=5)break;const last=rows[4];rows=await query('sentence:'+sentence.id,last.createdAt,last.id);}
    assert.equal(all.length,12);assert.equal(new Set(all.map(r=>r.id)).size,12);
    assert.deepEqual(new Set(all.map(r=>r.target.quote)),new Set(targets.map(t=>t.quote)));
    assert.equal((await query(targets[0].id)).length,6,'Legacy exact-target reads stay compatible');
    await write('a','edit',id(1),draft({body:'Where now? Entirely replaced.',version:1}));
    assert.equal((await query('sentence:2:'+sentence.start+':'+sentence.end)).length,0);
    assert.equal((await query(targets[0].id)).length,6,'Historical quote remains readable');
    await db.exec("insert into app_blocks values('b','a')");
    await assert.rejects(query('sentence:'+sentence.id),/UNAVAILABLE/);
    await db.exec('set role authenticated');await assert.rejects(query('sentence:'+sentence.id),/permission denied/);
  }finally{await db.close();}
});


test('wide refresh preserves visibility and retains the 101st record for a cursor',async()=>{
 const {db}=await database();try{
  await db.exec(readFileSync(new URL('../../supabase/migrations/20261121233936_tea_notes_refresh_window.sql',import.meta.url),'utf8'));
  await db.exec("insert into app_tea_conversations(id,author_id,title,body) select gen_random_uuid(),'a','Note','text' from generate_series(1,120)");
  const page=async()=>(await db.query("select captro_tea_refresh_window('b',null,null,now()) page")).rows[0].page;
  assert.equal((await page()).length,101);
  await db.exec("update app_users set is_private=true where id='a'");
  assert.equal((await page()).length,0);
  await db.exec('set role authenticated');
  await assert.rejects(page,/permission denied/);
 }finally{await db.close();}
});
