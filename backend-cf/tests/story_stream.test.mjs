import assert from 'node:assert/strict';
import test from 'node:test';
import { requiresSignedStoryPlayback, signStoryPlayback } from '../src/story-stream.ts';

const credentials = {account:'fixture',token:'test-only'};
const uid = 'a'.repeat(32);

test('Story tokens use a Worker-supported redirect policy and never outlive the Story', async t => {
  const expires = Date.now() + 45_000;
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    assert.equal(options.redirect, 'manual');
    assert.equal(options.method, 'POST');
    assert.ok(url.endsWith('/' + uid + '/token'));
    assert.deepEqual(JSON.parse(options.body), {exp: Math.floor(expires/1000), downloadable:false});
    return Response.json({success:true,result:{token:'header.payload.signature'}});
  });
  assert.equal(await signStoryPlayback(credentials, uid, expires), 'https://videodelivery.net/header.payload.signature');
});

test('refuse new grants for expired Stories and require a confirmed provider privacy flag', async t => {
  const fetch = t.mock.method(globalThis, 'fetch', async () => Response.json({success:true,result:{uid}}));
  await assert.rejects(signStoryPlayback(credentials, uid, Date.now()-1000), /story_expiry/);
  assert.equal(fetch.mock.callCount(), 0);
  await assert.rejects(requiresSignedStoryPlayback(credentials, uid), /stream_privacy/);
  fetch.mock.mockImplementation(async () => new Response(null, {status:302,headers:{Location:'https://example.invalid'}}));
  await assert.rejects(requiresSignedStoryPlayback(credentials, uid), /privacy_http_302/);
});
