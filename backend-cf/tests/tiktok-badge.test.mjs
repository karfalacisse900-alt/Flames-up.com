import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {badgeTikTokConfig, startBadgeConnection, finishBadgeConnection, verifiedBadgeEvidence} from '../src/tiktok-badge.ts';

const settings = {
  TIKTOK_BADGE_ENABLED:'true', TIKTOK_BADGE_CLIENT_KEY:'public-fixture',
  TIKTOK_BADGE_CLIENT_SECRET:'isolated-test-only', TIKTOK_BADGE_REDIRECT_URI:'https://captro-site.pages.dev/verification/tiktok/return'
};
const config = badgeTikTokConfig(settings);
const verifier = 'x'.repeat(64);
const challenge = createHash('sha256').update(verifier).digest('hex');
const actor = 'sample-badge-applicant';
const granted = {access_token:'ephemeral-test-token',refresh_token:'unused-test-refresh',open_id:'provider-test-id',scope:'user.info.basic,user.info.profile'};
const profile = {open_id:granted.open_id,username:'sample.artist',profile_deep_link:'https://www.tiktok.com/@sample.artist'};
function provider(grant=granted,user=profile) {
  const calls=[];
  const send=async (url,req)=>{
    const path = new URL(url).pathname;
    calls.push(path);
    if (path.endsWith('/token/')) return Response.json(grant);
    if (path.endsWith('/revoke/')) return Response.json({});
    assert.equal(req.headers.Authorization,'Bearer '+grant.access_token);
    return Response.json({data:{user},error:{code:'ok'}});
  };
  return {send,calls};
}
test('badge connection stays off unless all release configuration matches',()=>{
  for (const key of Object.keys(settings)) assert.equal(badgeTikTokConfig({...settings,[key]:''}),null);
  assert.equal(badgeTikTokConfig({...settings,TIKTOK_BADGE_REDIRECT_URI:'https://example.com/return'}),null);
});
test('proof is bound to its applicant and PKCE session; the provider receives no Captro account ID',async()=>{
  const {state}=await startBadgeConnection(config,actor,challenge);
  assert.ok(!Buffer.from(state.split('.')[0],'base64url').toString().includes(actor));
  const mock=provider();
  const input={state,verifier,code:'test-callback'};
  await assert.rejects(finishBadgeConnection(config,'other',input,mock.send),/BADGE_INVALID/);
  await assert.rejects(finishBadgeConnection(config,actor,{...input,verifier:'z'.repeat(64)},mock.send),/BADGE_INVALID/);
  await assert.rejects(finishBadgeConnection(config,actor,{...input,code:''},mock.send),/BADGE_INVALID/);
  assert.deepEqual(mock.calls,[]);
  const result=await finishBadgeConnection(config,actor,input,mock.send);
  assert.equal(result.handle,profile.username);
  const evidence=await verifiedBadgeEvidence(config,actor,result.proof);
  assert.deepEqual(evidence,{method:'tiktok_connected',url:profile.profile_deep_link,handle:profile.username});
  assert.doesNotMatch(JSON.stringify({...result,...evidence}),/ephemeral-test-token|unused-test-refresh/);
  await assert.rejects(verifiedBadgeEvidence(config,'other',result.proof),/BADGE_INVALID/);
  await assert.rejects(verifiedBadgeEvidence(config,actor,state),/BADGE_INVALID/);
  assert.equal(mock.calls.at(-1),'/v2/oauth/revoke/');
});
test('partial consent or mismatched returned profile is rejected; a new attempt may select another profile',async()=>{
  const {state}=await startBadgeConnection(config,actor,challenge);
  for(const mock of [provider({...granted,scope:'user.info.basic'}),provider(granted,{...profile,open_id:'different'})]){
    await assert.rejects(finishBadgeConnection(config,actor,{state,verifier,code:'test'},mock.send),/BADGE_INVALID/);
    assert.equal(mock.calls.at(-1),'/v2/oauth/revoke/');
  }
  const again=await startBadgeConnection(config,actor,challenge);
  assert.notEqual(again.state,state);
  const changed=provider(granted,{...profile,username:'another.profile',profile_deep_link:'https://www.tiktok.com/@another.profile'});
  const result=await finishBadgeConnection(config,actor,{...again,verifier,code:'new-test-consent'},changed.send);
  assert.equal(result.handle,'another.profile');
});
