import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { Hono } from 'hono';
import ts from 'typescript';
import { PGlite } from '@electric-sql/pglite';
import { requireRecentAdminMFA } from '../src/admin-console.ts';
import { chatOperationID, persistChatOperation, sameChatOperation, interestAttachment, interestMessagePayload } from '../src/chat-idempotency.ts';
import { compositionCharacterCount } from '../src/creation-intent.ts';
import { readOpenCall, workSample } from '../src/notes-discovery.ts';
import { teaInterestTarget, TeaUnavailable, TeaInputError } from '../src/tea.ts';

// Execute the actual production functions/handlers with isolated storage. No
// network calls, real user records, credentials or production mutations.
const source = readFileSync(new URL('../src/index.ts', import.meta.url), 'utf8');
const ast = ts.createSourceFile('index.ts', source, ts.ScriptTarget.Latest, true);
function fn(name) {
  const node = ast.statements.find(n => ts.isFunctionDeclaration(n) && n.name?.text === name);
  assert.ok(node, `active function ${name}`);
  return node.getText(ast);
}
function handler(method, path) {
  for (const n of ast.statements) {
    if (!ts.isExpressionStatement(n) || !ts.isCallExpression(n.expression)) continue;
    const call = n.expression;
    if (call.expression.getText(ast) === `api.${method}` && call.arguments[0]?.text === path)
      return `const handler = ${call.arguments.at(-1).getText(ast)};`;
  }
  throw new Error(`Missing active route ${path}`);
}
const clean = value => String(value ?? '').trim();
function run(code, bindings = {}, name = 'handler') {
  const js = ts.transpileModule(code, { compilerOptions: { target: ts.ScriptTarget.ES2022 } }).outputText;
  return vm.runInNewContext(`${js}\n${name}`, {
    URL, Headers, Response, console: { warn() {}, error() {} },
    publicId: clean, cleanText: clean, cleanMultilineText: clean,
    postgrestEqFilter: v => `eq.${v}`, getErrorCode: () => 'TEST_FAILURE',
    ...bindings,
  });
}
test('old Meet app routes return a non-cacheable 404 without reading profiles, invitations or chats', async () => {
  const api = new Hono();
  const routes = ast.statements.filter(n => ts.isExpressionStatement(n) && ts.isCallExpression(n.expression) &&
    n.expression.expression.getText(ast) === 'api.all' && n.expression.arguments[1]?.getText(ast) === 'retiredMeet');
  run([fn('retiredMeet'), ...routes.map(n => n.getText(ast))].join('\n'), { api }, 'api');
  api.all('*', c => c.text('Other route'));
  for (const [method, path] of [['GET','/meet'], ['GET','/meet?version=2'], ['PUT','/meet/profile'],
    ['POST','/meet/invitations'], ['POST','/meet/invitations/old'], ['GET','/meet/invitations/old/chat']]) {
    const response = await api.request(path, { method });
    assert.equal(response.status, 404);
    assert.match(response.headers.get('cache-control'), /no-store/);
    const body = await response.json();
    assert.equal(body.code, 'MEET_RETIRED');
    assert.deepEqual(Object.keys(body).sort(), ['code','detail']);
  }
  for (const path of ['/meetups', '/conversations', '/tea/conversations']) {
    assert.equal(await (await api.request(path)).text(), 'Other route');
  }
});

test('retired Meet photo and video contexts stop before upload allocation, other contexts continue', async () => {
  for (const path of ['/media/upload-intent', '/upload/image-direct', '/upload/video-direct']) {
    let checks = 0;
    const post = run([fn('retiredMeet'), fn('isMeetUpload'), handler('post', path)].join('\n'), {
      getUserId: () => 'synthetic', requireSupabasePrimaryDatabase: () => null,
      rejectLargeRequest: () => null, enforceRateLimit: () => null,
      validatePrePublishUploadInput: () => { checks++; return { ok:false, status:400 }; },
      cloudflareAccountId: () => { checks++; return ''; },
      cloudflareStreamToken: () => '', cloudflareImagesToken: () => '',
    });
    const request = body => post({ req: {json: async () => body}, header() {}, json: (data, status) => ({data, status}) });
    for (const body of [{upload_context:'meet'}, {uploadContext:'Meet'}, {upload_context:'meet_profile'},
      {upload_context:'story',uploadContext:'meet'}]) {
      const result = await request(body);
      assert.equal(result.status,404);
      assert.equal(result.data.code,'MEET_RETIRED');
    }
    assert.equal(checks, 0);
    for (const context of ['meetup', 'story', 'home_post', undefined]) {
      await request({upload_context:context});
    }
    assert.equal(checks,4);
  }
});

test('Story create and read preserve selected audio for eligible viewers only', async () => {
  // Use the real handlers and serializers with disposable in-memory rows. No provider calls.
  const rows = [];
  const assets = [
    { user_id: 'author', media_type: 'image', public_url: 'https://example.invalid/still.jpg' },
    { user_id: 'author', media_type: 'video', public_url: 'cfstream:abc', storage_provider: 'stream', storage_key: 'abc' },
  ];
  const bindings = {
    getUserId: c => c.user, requirePhoneVerified: () => null, requireSupabasePrimaryDatabase: () => null,
    enforceRateLimit: () => null, now: () => new Date().toISOString(), uuid: () => 'story-' + rows.length,
    safeMediaReference: clean, normalizeVisibility: clean, publicUsernameFor: user => user.username,
    supabaseAudiusTrackIsHidden: (_, track) => track === 'removed',
    supabaseUsersByAnyIds: () => new Map([['author', { username: 'author', is_private: false }]]),
    supabaseUserIsActive: () => true, supabaseFollowingUserIds: () => new Set(),
    supabaseBlockedUserIds: (_, viewer) => viewer === 'blocked' ? new Set(['author']) : new Set(),
    supabaseAdminQueryRows: (_, table) => ({ app_stories: rows, app_media_assets: assets })[table] ?? [],
    supabaseAdminUpsert: (_, table, data) => { assert.equal(table, 'app_stories'); rows.push(...data); },
    isVideoMediaUrl: value => value.startsWith('cfstream:') || value.endsWith('.m3u8'),
    mediaAssetPublicUrl: (_, asset) => asset.public_url, storyStreamCredentials: () => ({}),
    cloudflareStreamUid: value => value === 'cfstream:abc' ? 'abc' : null,
    requiresSignedStoryPlayback: () => true, signStoryPlayback: () => 'https://example.invalid/signed',
    streamPlaybackUrl: clean, postgrestInFilter: ids => ids, parseJsonObject: value => value || {},
  };
  const helpers = ['clampNumber', 'normalizeStoryDurationSeconds', 'supabaseStoryIsVisibleToViewer',
    'supabaseReadVisibleStories', 'supabaseStoryToStatusRow', 'groupStatusRows', 'visibleStoryResponse'].map(fn).join('\n');
  const create = run(helpers + handler('post', '/statuses'), bindings);
  const read = run(helpers + handler('get', '/statuses'), bindings);
  const context = (user, body) => ({ user, env: {}, req: { json: async () => body }, header() {},
    json: (data, status = 200) => ({ data, status }) });
  const photo = { image: assets[0].public_url, media_type: 'image', visibility: 'public',
    audio_provider: 'audius', audio_track_id: 'sample', audio_start_time: 7, audio_duration: 2,
    audio_stream_url: 'https://example.invalid/untrusted' };
  const video = { ...photo, image: assets[1].public_url, media_type: 'video', duration: 60,
    audio_start_time: 45, audio_duration: 52 };
  for (const body of [photo, video, { ...photo, visibility: 'private' }]) {
    const result = await create(context('author', body));
    assert.equal(result.status, 200);
    assert.equal(result.data.audio_start_time, body.audio_start_time);
    assert.equal(result.data.audio_duration, body.audio_duration);
    assert.equal(result.data.audio_stream_url, '');
  }
  assert.equal((await create(context('author', { ...photo, audio_track_id: 'removed' }))).status, 400);
  assert.equal((await create(context('author', { ...photo, audio_track_id: '../bad' }))).status, 400);
  assert.equal(rows.length, 3);
  assert.equal(JSON.stringify(rows).includes('untrusted'), false);
  const visible = (await read(context('reader'))).data[0].statuses;
  assert.equal(visible.length, 2);
  for (const [index, body] of [photo, video].entries()) {
    const received = visible[index];
    assert.equal(received.audio_provider, 'audius');
    assert.equal(received.audio_track_id, body.audio_track_id);
    assert.equal(received.audio_start_time, body.audio_start_time);
    assert.equal(received.audio_duration, body.audio_duration);
    assert.equal(received.audio_stream_url, '');
    assert.equal(received.media_type, body.media_type);
  }
  assert.equal((await read(context('blocked'))).data.length, 0);
});

const roles = ['viewer', 'support', 'moderator', 'admin', 'owner'];
const roleCode = fn('normalizeAdminRole') + fn('getAdminContext') + fn('requireOwnerOrAdmin');
function adminResolver(profile, assignments, extra = {}) {
  return run(roleCode, {
    ADMIN_ROLE_ORDER: roles, getUserId: () => 'alice',
    supabasePrimaryConfigured: () => true,
    getSupabaseAppUserRowByAnyId: async () => profile,
    supabaseAppUserToLegacyUser: row => ({ ...row, status: row.metadata?.status || 'active' }),
    isUuidText: () => 'alice-auth', postgrestInFilter: ids => ids,
    supabaseAdminQueryRows: async () => assignments,
    // These deliberately model malicious, previously trusted profile values.
    isOwnerUsername: () => true, isOwnerEmail: () => true, parseJsonObject: v => v,
    ...extra,
  }, 'getAdminContext');
}

test('forged profile admin flags and owner names/emails grant no privileges', async () => {
  for (const metadata of [{ admin_role: 'owner' }, { role: 'admin' }, { is_admin: true }, { is_admin: '1' }]) {
    assert.equal(await adminResolver({ id: 'alice', metadata }, [])({}), null);
  }
});
test('role lookup failure, foreign assignment, conflict and disabled account fail closed', async () => {
  const profile = { id: 'alice', metadata: { admin_role: 'owner' } };
  assert.equal(await adminResolver(profile, [], { supabaseAdminQueryRows: async () => { throw Error('offline'); } })({}), null);
  for (const assignments of [[{ user_id: 'mallory', role: 'owner' }],
    [{ user_id: 'alice', role: 'support' }, { user_id: 'alice-auth', role: 'owner' }]]) {
    assert.equal(await adminResolver(profile, assignments)({}), null);
  }
  for (const status of ['banned', 'suspended', 'deleted', 'deletion_pending'])
    assert.equal(await adminResolver({ id: 'alice', metadata: { status } }, [{ user_id: 'alice', role: 'owner' }])({}), null);
  assert.equal((await adminResolver(profile, [{ user_id: 'alice', role: 'support' }])({})).role, 'support');
});
test('legacy write routes check specific permissions before changing anything', async () => {
  for (const [path, required] of [['/admin/make-admin/:userId', 'roles:write'], ['/admin/remove-post/:postId', 'content:write']]) {
    const route = run(handler('post', path), { requireAdminRole: async (_, permission) => {
      assert.equal(permission, required); throw Error('FORBIDDEN');
    } });
    await assert.rejects(route({}), /FORBIDDEN/);
  }
});
test('reported-message review never fetches surrounding private conversation', async () => {
  const queries = [];
  const route = run(fn('readReportedPrivateTarget') + fn('adminReportDetail') + handler('get', '/admin/messages/reported/:reportId'), {
    requireAdminRole: async () => ({ userId: 'moderator' }),
    getAdminReportRow: async () => ({ id:'report-1', target_id: 'reported' }), reportTargetType: () => 'message',
    supabasePrimaryConfigured: () => true,
    supabaseAdminQueryRows: async (c, table, query) => {
      if (table === 'app_moderation_actions') return [];
      queries.push(query); assert.equal(table, 'app_messages');
      assert.equal(query.filters.id, 'eq.reported'); assert.equal(query.limit, 1);
      return [{ id: 'reported', sender_id: 'alice', receiver_id: 'bob', body: 'Selected report only' }];
    },
    writeAdminAuditLog: async () => {}, adminReportSummary: () => ({}), parseJsonObject: () => ({}),
    getAdminContext: async () => ({role:'moderator'}), adminCan: (_role, permission) => permission === 'messages:reported:read',
    adminReportedMessageContextPayload: row => row,
    governanceError: (_, error) => { throw error; },
  });
  const result = await route({ req: { param: () => 'report-1' }, json: value => value });
  assert.equal(queries.length, 1); assert.equal(result.context.length, 1);
  assert.equal(result.context[0].id, 'reported');
});
test('private backup signing checks uploader ownership even for existing forged messages', async () => {
  let signed = 0;
  const sign = run(fn('mediaBackupIdFromReference') + fn('messageMediaOwnedBy') + fn('signedMessageMediaReference'), {
    signedMediaDeliveryUrl: async () => { signed++; return 'authorized-download'; },
  }, 'signedMessageMediaReference');
  const context = { env: { DB: { prepare: () => ({ bind: () => ({ first: async () => ({ user_id: 'alice' }) }) }) } } };
  const url = '/api/media/private-backup-123';
  assert.equal(await sign(context, url, 'mallory'), '');
  assert.equal(await sign(context, `https://untrusted.example${url}`, 'mallory'), '');
  assert.equal(signed, 0);
  assert.equal(await sign(context, url, 'alice'), 'authorized-download');
  assert.equal(signed, 1);
});

test('private attachment full and range responses override public storage cache metadata', async () => {
  const serve = run(fn('parseByteRange') + fn('serveMediaBackup'), {
    ensureMediaBackupSchema: async () => {}, hasValidMediaAccessToken: async () => true,
    getOptionalUserId: async () => 'alice', enforceRateLimit: async () => null,
  }, 'serveMediaBackup');
  for (const range of [undefined, 'bytes=0-3']) {
    const c = {
      req: { method: 'GET', param: () => 'backup', header: () => range },
      json: (body, status) => Response.json(body, { status }),
      env: {
        DB: { prepare: () => ({ bind: () => ({ first: async () => ({ id: 'backup', r2_key: 'private' }) }) }) },
        MEDIA_BACKUP: {
          head: async () => ({ size: 4, httpEtag: 'etag' }),
          get: async () => ({ body: new Uint8Array([1,2,3,4]), size: 4,
            writeHttpMetadata: h => h.set('cache-control', 'public, max-age=31536000') }),
        },
      },
    };
    const response = await serve(c);
    assert.equal(response.status, range ? 206 : 200);
    assert.equal(response.headers.get('cache-control'), 'private, no-store, max-age=0');
    assert.equal(response.headers.get('cdn-cache-control'), 'no-store');
    assert.equal(response.headers.get('cloudflare-cdn-cache-control'), 'no-store');
    assert.equal(response.headers.get('vary'), 'Authorization, Cookie');
  }
});

test('unattached private media is not visible through an administrator override', async () => {
  const serve = run(fn('serveMediaBackup'), {
    ensureMediaBackupSchema: async () => {}, hasValidMediaAccessToken: async () => false,
    getOptionalUserId: async () => 'administrator', enforceRateLimit: async () => null,
    logSecurityEvent: async () => {},
  }, 'serveMediaBackup');
  const c = {
    req: { param: () => 'backup' }, json: (body, status) => ({ body, status }),
    env: {
      DB: { prepare: sql => {
        assert.match(sql, /^SELECT \* FROM media_backups/);
        return { bind: () => ({ first: async () => ({ id: 'backup', user_id: 'alice' }) }) };
      } },
      MEDIA_BACKUP: { head: () => assert.fail('must not read private object') },
    },
  };
  assert.equal((await serve(c)).status, 404);
});

test('database failures never echo private message rows into error output', async () => {
  const upsert = run(fn('supabaseStorageFailure') + fn('supabaseAdminUpsert'), {
    getSupabaseUrl: () => 'https://database.invalid', getSupabaseServiceRoleKey: () => 'test-only',
    fetch: async () => new Response(JSON.stringify({ code: '23514', message: 'constraint failed',
      details: 'Failing row: private medical conversation', hint: 'private details' }), { status: 400 }),
  }, 'supabaseAdminUpsert');
  for (const table of ['app_messages', 'app_group_messages']) {
    await assert.rejects(upsert({}, table, [{ body: 'private medical conversation' }], 'id'), error => {
      assert.equal(error.message, `SUPABASE_UPSERT_FAILED:${table}:400:23514`); return true;
    });
  }
});
test('Interested reuses private DM gates, sends the edited message once, and never joins, claims or buys', async () => {
  const route = ast.statements.find(n => ts.isExpressionStatement(n) && ts.isCallExpression(n.expression) &&
    n.expression.expression.getText(ast) === 'api.post' && n.expression.arguments[0]?.text === '/tea/interest');
  assert.equal(route.expression.arguments[1].getText(ast), 'authMiddleware');
  const listing = {id:'00000000-0000-4000-8000-000000000001', content_type:'deal', title:'Sketchbooks',
    post_id:'p', creator_id:'user-auth', status:'active', visibility:'public', audience:'anyone',
    payment_model:'paid', expires_at:'2098-01-01T00:00:00Z'};
  const owner = {id:'creator',supabase_user_id:'user-auth',is_private:false};
  const post = {id:'p', legacy_post_id:'original-post', title:'Original title', app_user_id:owner.id, user_id:owner.supabase_user_id, status:'active', visibility:'public'};
  const blocked = new Set(), stored = new Map(), notices = new Map(), tasks = [], pushes = [];
  let messageFailure = false, noticeFailure = false, loseInsertResponse = false;
  let restricted = false, rateLimited = false, peerBlocked = false, crossEndTime = false;
  const body = {source:'activity',id:listing.id,message:'Can I bring my friend?',client_request_id:'req-1'};
  const call = {...post,id:'00000000-0000-4000-8000-000000000003',post_type:'open_call',
    legacy_post_id:'00000000-0000-4000-8000-000000000004',notes_call:{spots:1,deadline:'2098-01-01T00:00:00Z'}};
  const sample = {...post,id:'sample',legacy_post_id:'sample',post_type:'social',app_user_id:'reader',media:[{url:'cleared'}]};
  const deps = {
    query: async(table,query) => {
      if (table==='app_posts') return [query.filters.app_user_id ? sample : call];
      assert.equal(table,'app_purchasables');
      assert.equal(query.filters.id,'eq.'+listing.id);
      return [listing];
    },
    access: async() => ({owners:new Map([[listing.creator_id,owner],[owner.id,owner],['reader',{id:'reader',is_private:false}]]),posts:new Map([[post.id,post]]),blocked}),
    isActiveUser: () => true,
  };
  const send = run([fn('rejectUnknownFields'),fn('sendDirectMessage'),fn('insertNotificationOnce'),
    fn('scrubLogMetadata'),fn('safeNotificationData'),handler('post','/tea/interest')].join('\n'), {
    chatOperationID, sameChatOperation, persistChatOperation, compositionCharacterCount, interestAttachment,
    teaInterestTarget, readOpenCall, workSample, TeaUnavailable, TeaInputError, teaDependencies:()=>deps,
    Date: class extends Date {
      static now() { return crossEndTime ? Date.parse(listing.expires_at) : Date.now(); }
    },
    getUserId:()=> 'reader', requireSupabasePrimaryDatabase:()=>null, rejectLargeRequest:()=>null,
    enforceRateLimit:async(_,name)=>{ assert.ok(['message_send','message_send_daily'].includes(name)); return rateLimited?{status:429}:null; },
    enforceUserRestriction:async(_,user,scope)=>{ assert.equal(scope,'messaging'); return restricted?{status:403}:null; },
    validateDirectMessagePeer:async(_,sender,recipient)=>{
      assert.equal(sender,'reader'); assert.equal(recipient,'creator'); return peerBlocked?{status:403}:null;
    },
    safeMediaReference:()=>'', normalizedMediaReferenceForStorage:()=>'', messageMediaOwnedBy:()=>true,
    supabasePrimaryConfigured:()=>true, preferredNotificationLanguage:async()=> 'en',
    localizedNotificationCopy:(_,__,title,body)=>({title,body}),
    supabaseAdminQueryRows:async(_,table,query)=>{
      assert.ok(!JSON.stringify(query).includes(body.message));
      if (table==='app_notifications') {
        const row=notices.get(query.filters.id.slice(3));
        return row&&query.filters.user_id==='eq.'+row.user_id&&query.filters.reference_id==='eq.'+row.reference_id?[row]:[];
      }
      assert.equal(table,'app_messages');
      if (!query.filters.id) return [...stored.values()];
      return [stored.get(query.filters.id.slice(3))].filter(Boolean);
    },
    supabaseAdminInsertRows:async(_,table,[row])=>{
      if (table==='app_notifications') {
        if (noticeFailure) throw Error('notification unavailable');
        if (notices.has(row.id)) throw Error('duplicate');
        notices.set(row.id,row);
        return [row];
      }
      assert.equal(table,'app_messages');
      if (messageFailure) return [];
      if (stored.has(row.id)) throw Error('duplicate');
      stored.set(row.id,row);
      if (loseInsertResponse) throw Error('message response lost');
      return [row];
    },
    now:()=>new Date().toISOString(), setSupabasePrimaryTyping:async()=>{}, logSecurityEvent:async()=>{},
    runBackgroundTask:(_,name,task)=>tasks.push(task()), supabaseUserByAnyId:async()=>({username:'Reader'}),
    sendAlertPushForNotification:async(_,data)=>{pushes.push(data);return 'sent';},
  });
  const request = (patch = {}) => send({ req:{json:async()=>({...body,...patch})},
    json:(data,status=200)=>({status,data}), header:(key,value)=>assert.match(value,/no-store/) });
  for (const patch of [{message:''},{message:' '.repeat(30)}, {message:'a'.repeat(501)}, {message:7}, {client_request_id:''},
    {receiver_id:'forged'}, {content:'forged'}, {title:'forged'}, {media_url:'forged'}, {source:'business'}]) {
    assert.equal((await request(patch)).status,400);
  }
  assert.equal(stored.size,0);
  crossEndTime=true;
  assert.equal((await request()).status,404);
  assert.equal(stored.size,0);
  crossEndTime=false;
  messageFailure=true;
  assert.equal((await request()).status,503);
  assert.equal(notices.size,0);
  assert.equal(stored.size,0);
  messageFailure=false;
  noticeFailure=true;
  loseInsertResponse=true;
  assert.equal((await request()).status,503);
  assert.equal(stored.size,1);
  assert.equal(notices.size,0);
  loseInsertResponse=false;
  noticeFailure=false;
  // Retry after a lost commit and an interrupted notification. Concurrent
  // clients must reconcile to exactly one in-app alert, even after a rename.
  post.title='New title';
  const attempts=await Promise.all(Array.from({length:5},()=>request()));
  const [result] = attempts;
  assert.ok(attempts.every(response=>response.status===200&&response.data.message_id===result.data.message_id));
  assert.equal(result.data.sent,true);
  assert.equal(result.data.receiver_id,owner.id);
  assert.equal((await request()).data.message_id,result.data.message_id);
  assert.equal((await request({message:'Edited after send'})).status,409);
  post.title='Original title';
  assert.equal((await request({client_request_id:'req-2'})).status,429);
  await Promise.all(tasks);
  assert.equal(notices.size,1);
  const [notice]=notices.values();
  assert.equal(notice.user_id,owner.id);
  assert.equal(notice.reference_id,result.data.message_id);
  assert.equal(notice.data.sender_id,'reader');
  assert.equal(notice.data.conversation_id,'reader');
  assert.equal(notice.data.message_id,result.data.message_id);
  assert.equal(notice.is_read,false);
  assert.equal(pushes.length,1);
  assert.ok(!JSON.stringify([notice,pushes]).includes(body.message));
  assert.ok(!JSON.stringify([notice,pushes]).includes('Original title'));
  const saved=stored.get(result.data.message_id);
  assert.equal(saved.body,'Re: Original title\nhttps://captro.app/post/original-post\n'+body.message);
  const legacy = run(fn('supabaseMessageToLegacy'), {parseJsonObject:v=>v,safeMediaReference:clean,interestMessagePayload}, 'supabaseMessageToLegacy');
  assert.deepEqual(legacy(saved).interest, {post_id:post.legacy_post_id,title:post.title,
    url:'https://captro.app/post/original-post',message:body.message});
  assert.equal(legacy({...saved,media:{}}).interest,undefined,'typing the same body in a regular DM cannot forge the attachment');
  assert.equal(legacy({...saved,media:{interest:{...saved.media.interest,url:'https://example.invalid'}}}).interest,undefined);
  assert.equal(saved.is_read,false);
  notice.is_read=true;
  saved.is_read=true;
  await request();
  assert.equal(notices.size,1);
  assert.equal(stored.size,1);
  assert.equal([...notices.values()][0].is_read,true);
  assert.equal(stored.get(saved.id).is_read,true);
  assert.equal(saved.sender_id,'reader');
  assert.equal(saved.receiver_id,owner.id);
  assert.equal(saved.media_url,null);
  restricted=true;assert.equal((await request()).status,403);restricted=false;
  rateLimited=true;assert.equal((await request()).status,429);rateLimited=false;
  peerBlocked=true;assert.equal((await request()).status,403);peerBlocked=false;
  blocked.add(owner.id);assert.equal((await request()).status,404);blocked.clear();
  listing.expires_at='2020-01-01T00:00:00Z';
  assert.equal((await request()).status,404);
  assert.equal(stored.size,1);

  const reply={source:'post',id:call.id,open_call:true,work_sample_id:'sample',
    message:'Here is my print.',client_request_id:'call-test'};
  sample.visibility='private';
  assert.equal((await request(reply)).status,400);
  sample.visibility='public';
  noticeFailure=true;
  assert.equal((await request(reply)).status,503);
  noticeFailure=false;
  const confirmed=await request(reply);
  assert.equal(confirmed.status,200);
  assert.equal((await request(reply)).data.message_id,confirmed.data.message_id);
  const interested=stored.get(confirmed.data.message_id);
  assert.equal(interested.media.interest.call_id,call.id);
  assert.equal(legacy(interested).interest.sample_id,'sample');
  assert.equal(legacy(interested).interest.message,reply.message);
  assert.equal(legacy(interested).interest.post_id,call.legacy_post_id);
  assert.equal(interested.receiver_id,'creator');
  assert.equal(interested.is_read,false);
  assert.equal(notices.size,2);
  assert.equal(stored.size,2);
  const alert=[...notices.values()].find(n=>n.reference_id===interested.id);
  assert.equal(alert.user_id,'creator');
  assert.equal(alert.data.conversation_id,'reader');
  assert.equal(alert.is_read,false);
  assert.equal(call.notes_call.spots,1);
  call.notes_call.spots=0;
  assert.equal((await request({...reply,client_request_id:'filled'})).status,404);
  assert.equal((await request(reply)).data.message_id,interested.id);
  call.notes_call.spots=1;
  call.notes_call.deadline='2020-01-01T00:00:00Z';
  assert.equal((await request({...reply,client_request_id:'expired'})).status,404);
  assert.equal(notices.size,2);
  assert.equal(stored.size,2);
});

test('duplicate detection works without putting private text into a PostgREST URL', async () => {
  for (const path of ['/messages', '/group-chats/:groupId/messages']) {
    const secretText = 'Private text that must not enter the query URL';
    let queries = 0;
    const route = run(fn('sendDirectMessage') + handler('post', path), {
      getClientRequestId: () => '', uuid: () => 'legacy-new-message',
      getUserId: () => 'alice', requireSupabasePrimaryDatabase: () => null,
      enforceRateLimit: async () => null, enforceUserRestriction: async () => null,
      rejectLargeRequest: () => null, rejectUnknownFields: () => null,
      safeMediaReference: () => '', normalizedMediaReferenceForStorage: () => '',
      messageMediaOwnedBy: async () => true, validateDirectMessagePeer: async () => null,
      requireGroupMember: async () => true,
      supabaseAdminQueryRows: async (c, table, query) => {
        if (table === 'app_purchasables') return [];
        queries++; assert.equal(JSON.stringify(query).includes(secretText), false);
        assert.equal(query.filters.body, undefined);
        return [{ id: 'duplicate', body: secretText }];
      },
      logSecurityEvent: async () => {},
    });
    const result = await route({ req: { param: () => 'room', json: async () => ({ content: secretText, receiver_id: 'bob' }) },
      json: (body, status) => ({ body, status }) });
    assert.equal(result.status, 429); assert.equal(queries, 1);
  }
});
test('private Story replies retain authorization but are not sent to cloud AI', async () => {
  let stored;
  const route = run(handler('post', '/statuses/:statusId/reply'), {
    getUserId: () => 'alice', requireSupabasePrimaryDatabase: () => null,
    enforceRateLimit: async () => null, enforceUserRestriction: async () => null,
    supabaseGetVisibleStory: async () => ({ user_id: 'bob' }), validateDirectMessagePeer: async () => null,
    screenCaptroText: () => assert.fail('private conversation sent to AI'),
    uuid: () => 'new-message', now: () => '2026-10-06T00:00:00Z',
    supabaseAdminUpsert: async (c, table, rows) => { assert.equal(table, 'app_messages'); stored = rows[0]; },
    logSecurityEvent: async () => {}, runBackgroundTask: () => {},
  });
  const result = await route({ req: { param: () => 'story', json: async () => ({ body: 'Private reply' }) }, json: v => v });
  assert.equal(result.sent, true); assert.equal(stored.receiver_id, 'bob');
  assert.equal(stored.body, 'Replied to your status\nPrivate reply');
});

test('optional viewer authorization cannot reuse a server-revoked session', async () => {
  let setIdentity = false;
  const optionalUser = run(fn('getOptionalUserId'), {
    supabasePrimaryConfigured: () => true,
    resolveSupabaseSessionUser: async () => ({ userId: 'alice',
      payload: { iat: 100 }, user: { status: 'active', session_revoked_at: new Date(200_000).toISOString() } }),
    canonicalSupabaseRequestPayload: () => assert.fail('must not authorize revoked identity'),
  }, 'getOptionalUserId');
  const result = await optionalUser({ req: { header: () => 'Bearer test-only' }, set: () => { setIdentity = true; } });
  assert.equal(result, ''); assert.equal(setIdentity, false);
});

const migration = readFileSync(new URL('../../supabase/migrations/20261006012846_security_backend_write_boundary.sql', import.meta.url), 'utf8');
const baseline = readFileSync(new URL('../../supabase/migrations/20260612090211_captro_rls_policies.sql', import.meta.url), 'utf8');
const mediaBoundary = readFileSync(new URL('../../supabase/migrations/20261013154326_security_media_approval_boundary.sql', import.meta.url), 'utf8');
const pushBoundary = readFileSync(new URL('../../supabase/migrations/20261013154328_single_owner_push_registration.sql', import.meta.url), 'utf8');
test('SQL: unrelated accounts, self-enrollment, forged roles and message rewriting are denied; revocation preserves history', async () => {
  const db = new PGlite();
  try {
    await db.exec(`create role anon; create role authenticated; create role service_role bypassrls;
      create schema auth; create schema private;
      grant usage on schema public, private, auth to authenticated, service_role;
      create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('test.uid', true), '')::uuid$$;
      create table app_users(id text primary key, supabase_user_id uuid, metadata jsonb default '{}');
      create table app_admin_roles(user_id text primary key, role text);
      create table app_posts(id text); create table post_comments(id text);
      create table app_messages(id text, sender_id text, receiver_id text, body text);
      create table app_blocks(blocker_id text, blocked_id text);
      create table app_group_chats(id text, created_by text);
      create table app_group_chat_members(id text, group_id text, user_id text, role text);
      create table app_group_messages(id text, group_id text, sender_id text, body text);
      create table app_media_assets(id text, user_id text, moderation_status text, upload_status text, metadata jsonb);
      grant all on all tables in schema public to anon, authenticated, service_role;
      grant update (moderation_status, metadata) on app_media_assets to authenticated;
      grant insert (id, user_id, moderation_status) on app_media_assets to authenticated;
      insert into app_media_assets values ('asset', 'alice', 'pending_moderation', 'uploaded', '{}');
      insert into app_users values ('alice','00000000-0000-0000-0000-000000000001','{}'),
        ('bob','00000000-0000-0000-0000-000000000002','{}'), ('mallory','00000000-0000-0000-0000-000000000003','{}');
      insert into app_messages values ('dm','alice','bob','preserved history');
      insert into app_group_chats values ('room','alice');
      insert into app_group_chat_members values ('membership','room','alice','member');
      insert into app_group_messages values ('gm','room','alice','preserved group history');
      alter table app_messages enable row level security;
      alter table app_group_chats enable row level security;
      alter table app_group_chat_members enable row level security;
      alter table app_group_messages enable row level security;`);
    // Use the repository's real existing DM read policy and helper, not an
    // equivalent policy invented just for this test.
    await db.exec(migration);
    await db.exec(mediaBoundary);
    await db.exec(mediaBoundary); // Safe to retry after an unknown rollout outcome.
    const helper = baseline.match(/create or replace function private\.captro_users_not_blocked[\s\S]*?\$\$;/)[0];
    await db.exec(helper);
    await db.exec(baseline.slice(baseline.indexOf('drop policy if exists "users can read own direct messages"'), baseline.indexOf('drop policy if exists "users can create own direct messages"')));
    await db.exec("alter table app_group_messages add column media jsonb default '{}';alter table app_group_chats add column metadata jsonb default '{}'");
    const teaSafety=readFileSync(new URL('../../supabase/migrations/20261121172516_tea_report_and_block_safety.sql',import.meta.url),'utf8');
    await db.exec(teaSafety.slice(0,teaSafety.indexOf('create or replace function public.captro_tea_club(')));
    await db.exec(readFileSync(new URL('../../supabase/migrations/20261121190047_club_block_read_boundary.sql',import.meta.url),'utf8'));
    const asUser = async id => {
      await db.exec('reset role');
      await db.query("select set_config('test.uid', $1, false)", [`00000000-0000-0000-0000-00000000000${id}`]);
      await db.exec('set role authenticated');
    };
    await asUser(3);
    await assert.rejects(db.exec('select * from app_users'), /permission denied/);
    await assert.rejects(db.exec('select * from app_admin_roles'), /permission denied/);
    assert.equal((await db.query('select * from app_messages')).rows.length, 0);
    assert.equal((await db.query('select * from app_group_messages')).rows.length, 0);
    await assert.rejects(db.exec("insert into app_group_chat_members values ('attack','room','mallory','owner')"), /permission denied/);
    await assert.rejects(db.exec("update app_users set metadata = '{\"admin_role\":\"owner\"}' where id='mallory'"), /permission denied/);
    await assert.rejects(db.exec("insert into app_admin_roles values ('mallory','owner')"), /permission denied/);
    await asUser(2);
    assert.equal((await db.query('select * from app_messages')).rows.length, 1);
    await assert.rejects(db.exec("update app_messages set sender_id='mallory', body='forged' where id='dm'"), /permission denied/);
    for (const table of ['app_users','app_messages','app_group_chat_members','app_posts','post_comments'])
      await assert.rejects(db.exec(`truncate ${table}`), /permission denied/);
    await asUser(1);
    await assert.rejects(db.exec("update app_media_assets set moderation_status='approved' where id='asset'"), /permission denied/);
    await assert.rejects(db.exec("update app_media_assets set metadata='{\"approved\":true}' where id='asset'"), /permission denied/);
    await assert.rejects(db.exec("insert into app_media_assets (id,user_id,moderation_status) values ('forged','alice','approved')"), /permission denied/);
    assert.equal((await db.query('select * from app_group_messages')).rows.length, 1);
    assert.equal((await db.query('select * from app_group_chat_members')).rows.length, 1);
    await db.exec("reset role; insert into app_group_chat_members(id,group_id,user_id,role) values('bob-member','room','bob','member');insert into app_group_messages(id,group_id,sender_id,body) values('bob-message','room','bob','blocked body');update app_group_chats set metadata='{\"pinned_message\":\"unattributed old text\"}';insert into app_blocks values('bob','alice');set role authenticated");
    assert.equal((await db.query('select * from app_group_messages')).rows.length,1);
    assert.equal((await db.query('select * from app_group_chat_members')).rows.length,1);
    assert.equal((await db.query('select * from app_group_chats')).rows.length,0);
    await db.exec("reset role;delete from app_blocks;insert into app_blocks values('alice','00000000-0000-0000-0000-000000000002');set role authenticated");
    assert.equal((await db.query('select * from app_group_messages')).rows.length,1);
    await db.exec("reset role;delete from app_blocks;update app_group_messages set media='{\"removed_at\":\"2026-11-21\"}' where id='bob-message';set role authenticated");
    assert.equal((await db.query('select * from app_group_messages')).rows.length,1);
    assert.equal((await db.query('select * from app_group_chats')).rows.length,1);
    // Same database connection remains open through server-side revocation.
    await db.exec("reset role; set role service_role; delete from app_group_chat_members where user_id='alice'; reset role; set role authenticated;");
    assert.equal((await db.query('select * from app_group_messages')).rows.length, 0);
    await db.exec("reset role; insert into app_blocks values ('bob','alice'); set role authenticated;");
    assert.equal((await db.query('select * from app_messages')).rows.length, 0);
    await db.exec("reset role; delete from app_blocks; update app_users set metadata='{\"status\":\"banned\"}' where id='alice'; set role authenticated;");
    assert.equal((await db.query('select * from app_messages')).rows.length, 0);
    await db.exec('reset role; set role service_role');
    await db.exec("update app_media_assets set moderation_status='approved' where id='asset'");
    assert.equal((await db.query('select moderation_status from app_media_assets')).rows[0].moderation_status, 'approved');
    assert.equal((await db.query('select body from app_messages')).rows[0].body, 'preserved history');
    assert.equal((await db.query('select body from app_group_messages')).rows[0].body, 'preserved group history');
    await db.exec('reset role; set role anon');
    await assert.rejects(db.exec("update app_messages set body='anonymous'"), /permission denied/);
  } finally { await db.close(); }
});

test('push registration uses authenticated identity and one atomic server operation', async () => {
  let request;
  const route = run(handler('post', '/notifications/device-token'), {
    getUserId: () => 'current-account', requireSupabasePrimaryDatabase: () => null,
    enforceRateLimit: async () => null, rejectLargeRequest: () => null,
    sha256Hex: async value => `hash-${value}`, supabaseAdminRpc: async (_, name, body) => {
      assert.equal(name, 'captro_register_push_token'); request = body;
    },
  });
  const result = await route({ env: {}, req: { json: async () => ({ token: 'a'.repeat(64), user_id: 'forged' }) }, json: value => value });
  assert.equal(result.ok, true);
  assert.equal(request.p_user_id, 'current-account');
});

test('SQL: push takeover, delayed old logout, duplicate registration and client denial', async () => {
  const db = new PGlite();
  try {
    await db.exec(`create role anon; create role authenticated; create role service_role bypassrls;
      create table app_push_tokens(id text primary key, user_id text, token_hash text, token text,
        device_id text, bundle_id text, environment text, platform text, is_active boolean,
        last_seen_at timestamptz, updated_at timestamptz, unique(user_id, token_hash));
      grant all on app_push_tokens to anon, authenticated, service_role;
      insert into app_push_tokens(id,user_id,token_hash,is_active,last_seen_at) values
        ('old','alice','hash',true,'2026-10-01'),('new','bob','hash',true,'2026-10-02');`);
    await db.exec(pushBoundary);
    await db.exec(pushBoundary);
    assert.equal((await db.query('select count(*)::int as n from app_push_tokens where is_active')).rows[0].n, 0);
    await db.exec('set role authenticated');
    await assert.rejects(db.exec("select * from app_push_tokens"), /permission denied/);
    await assert.rejects(db.exec("select captro_register_push_token('mallory','attack','hash','test-only','','','production')"), /permission denied/);
    await db.exec('reset role; set role service_role');
    const register = user => db.query('select captro_register_push_token($1,$2,$3,$4,$5,$6,$7)',
      [user, `${user}-id`, 'hash', 'test-only', 'device', 'app', 'production']);
    await register('alice'); await register('bob'); await register('bob');
    // Logout from A must not unregister B after ownership has changed.
    await db.exec("update app_push_tokens set is_active=false where user_id='alice' and token_hash='hash'");
    assert.deepEqual((await db.query('select user_id from app_push_tokens where is_active')).rows, [{ user_id: 'bob' }]);
    assert.equal((await db.query('select count(*)::int as n from app_push_tokens')).rows[0].n, 2);
    // Unique constraint is defense in depth for any older server direct writer.
    await assert.rejects(db.exec("update app_push_tokens set is_active=true where user_id='alice'"), /duplicate key/);
  } finally { await db.close(); }
});

test('manual refunds, recovery and payout release all stop before querying a transaction without fresh MFA', async () => {
  for (const [path,permission] of [
    ['/admin/commerce/purchases/:purchaseId/refund','payments:refund'],
    ['/admin/finance/recovery/:purchaseId/resolve','payments:refund'],
    ['/admin/commerce/purchases/:purchaseId/release','payments:release'],
  ]) {
    const route = run(handler('post',path), {
      requireAdminRole: async (_, actual) => { assert.equal(actual,permission); return {role:'owner'}; },
      requireRecentAdminMFA,
    });
    const result = await route({get:()=>({aal:'aal1'}),json:(body,status)=>({body,status})});
    assert.equal(result.status,403); assert.equal(result.body.code,'STEP_UP_REQUIRED');
  }
});

test('general private evidence and dedicated message context require permission and a durable access record', async () => {
  for (const type of ['message', 'club_message']) {
    const report = {id:'report', target_type:type, target_id:'reported'};
    const calls = [];
    let allowed = false, auditAvailable = true;
    const read = run(fn('readReportedPrivateTarget'), {
      reportTargetType: row => row.target_type, getAdminContext: async () => ({role:'moderator'}),
      adminCan: (_, permission) => allowed && permission === 'messages:reported:read',
      writeAdminAuditLog: async (_, admin, entry) => {
        calls.push('audit'); assert.equal(entry.targetId, 'reported');
        assert.equal(entry.targetType, type); assert.equal(entry.note, 'Report report');
        if (!auditAvailable) throw Error('audit unavailable');
      },
      supabasePrimaryConfigured: () => true, teaReportTables: {club_message:'club_messages'},
      supabaseAdminQueryRows: async (_, table, query) => {
        calls.push('read'); assert.equal(query.filters.id,'eq.reported'); assert.equal(query.limit,1);
        assert.equal(table, type === 'message' ? 'app_messages' : 'club_messages');
        return [{id:'reported',body:'example'}];
      }, adminReportedMessageContextPayload: row => ({id:row.id,content:row.body}),
    }, 'readReportedPrivateTarget');
    assert.equal((await read({},report)).restricted,true);
    assert.deepEqual(calls,[]);
    allowed = true; auditAvailable = false;
    await assert.rejects(read({},report), /audit unavailable/);
    assert.deepEqual(calls,['audit']);
    calls.length=0; auditAvailable=true;
    const result=await read({},report);
    assert.equal(result.body ?? result.message.content,'example');
    assert.deepEqual(calls,['audit','read']);
  }
});

test('prior audit records survive ACL migration and the Worker can append but cannot mutate history', async () => {
  const db = new PGlite();
  try {
    await db.exec("create role anon; create role authenticated; create role service_role bypassrls; create table app_audit_logs(id text primary key); insert into app_audit_logs values ('old'); grant all on app_audit_logs to public,anon,authenticated,service_role");
    await db.exec(readFileSync(new URL('../../supabase/migrations/20261127002206_restrict_admin_audit_to_append.sql',import.meta.url),'utf8'));
    await db.exec("set role service_role; insert into app_audit_logs values ('new')");
    assert.equal((await db.query('select count(*)::int as n from app_audit_logs')).rows[0].n,2);
    for (const sql of ["update app_audit_logs set id='changed' where id='old'","delete from app_audit_logs where id='old'",'truncate app_audit_logs']) {
      await assert.rejects(db.exec(sql), /permission denied/);
    }
    await db.exec('reset role; set role authenticated');
    await assert.rejects(db.exec('select id from app_audit_logs'), /permission denied/);
  } finally { await db.close(); }
});
