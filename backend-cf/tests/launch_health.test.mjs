import test from 'node:test';
import assert from 'node:assert/strict';
import {assessHealth,inspectHealth,healthSQL,monitorFreshness} from '../../scripts/app-store/launch-health.mjs';
const zero={signins:0,signin_errors:0,uploads:0,upload_errors:0,crash_reports:0,overdue_reports:0};
test('monitor flags failure rates, crashes and report age without pretending silent telemetry is healthy',()=>{
 assert.deepEqual(assessHealth(zero).coverage,{signInObserved:false,uploadObserved:false});
 assert.deepEqual(assessHealth({...zero,signins:20,signin_errors:5,uploads:15,upload_errors:3,crash_reports:1,overdue_reports:1}).alerts,
 ['SIGN_IN_FAILURE_RATE','UPLOAD_FAILURE_RATE','CRASH_DIAGNOSTIC_RECEIVED','REPORTS_OVER_24_HOURS']);
 assert.deepEqual(assessHealth({...zero,signins:100,signin_errors:5,uploads:100,upload_errors:3}).alerts,[]);
 for(const row of [null,{}, {...zero,uploads:-1},{...zero,signin_errors:1},{...zero,crash_reports:'1'}]) assert.throws(()=>assessHealth(row));
});
test('health query is read-only and never selects identities or private content',async()=>{
 assert.doesNotMatch(healthSQL,/select\s+\*|\b(user_id|target_id|body|metadata|email|token)\b/i);
 let calls=0;
 const result=await inspectHealth({SUPABASE_PROJECT_REF:'a'.repeat(20),SUPABASE_ACCESS_TOKEN:'fixture-secret'},async(url,options)=>{
  calls++;assert.equal(options.redirect,'error');assert.ok(options.signal);
  if(calls===1){assert.equal(JSON.parse(options.body).read_only,true);return Response.json([zero]);}
  return new Response('',{status:503});
 });
 assert.deepEqual(result.alerts,['BROWSING_UNAVAILABLE']);assert.equal(calls,2);
 await assert.rejects(inspectHealth({SUPABASE_PROJECT_REF:'a'.repeat(20),SUPABASE_ACCESS_TOKEN:'fixture-secret'},async()=>{throw Error('fixture-secret');}),/could not reach/);
});

test('monitor exposes sample counts and detects stale or missing checks',()=>{
 assert.deepEqual(assessHealth(zero).samples,{signins:0,signinErrors:0,uploads:0,uploadErrors:0});
 const now=Date.parse('2026-12-03T20:00:00Z');
 assert.equal(monitorFreshness('2026-12-03T19:45:00Z',now).stale,false);
 assert.equal(monitorFreshness('2026-12-02T19:45:00Z',now).stale,true);
 assert.equal(monitorFreshness('',now).stale,true);
});
