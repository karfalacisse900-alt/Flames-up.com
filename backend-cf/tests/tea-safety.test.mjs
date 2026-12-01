import test from 'node:test';
import assert from 'node:assert/strict';
import {resolveTeaReport,screenTeaWrite} from '../src/tea-safety.ts';
import {validAgeConsent} from '../src/age-consent.ts';
test('exact Tea report identity and server-resolved owner; unavailable items fail closed',async()=>{
 for(const type of ['tea_note','tea_reply','club_message']) {
  const result=await resolveTeaReport(async(name,p)=>{
   assert.equal(name,'captro_tea_report_target');assert.deepEqual(p,{p_actor:'reader',p_type:type,p_id:'exact-item'});
   return {targetOwnerUserId:'author',contentId:'parent'};
  },'reader',type,'exact-item');
  assert.deepEqual(result,{ok:true,targetOwnerUserId:'author',contentId:'parent'});
  await assert.rejects(resolveTeaReport(async()=>{throw Error('UNAVAILABLE');},'reader',type,'private'),/UNAVAILABLE/);
  await assert.rejects(resolveTeaReport(async()=>({targetOwnerUserId:'reader'}),'reader',type,'own'),/FORBIDDEN/);
 }
});
test('Tea filtering blocks objectionable content and provider outages before writes',async()=>{
 const c={json:(body,status)=>({body,status})};
 assert.equal(await screenTeaWrite(c,'Draft','note',async()=> 'allow'),null);
 assert.equal((await screenTeaWrite(c,'Draft','reply',async()=> 'review')).status,422);
 assert.equal((await screenTeaWrite(c,'Draft','club_message',async()=> 'unavailable')).status,503);
});
test('16+ consent requires the current attestation and a valid nonfuture time',()=>{
 assert.equal(validAgeConsent('2026-07-03','2026-11-21T12:00:00Z'),true);
 for(const [version,time] of [[null,null],['old','2026-11-20'],['2026-07-03','bad'],['2026-07-03','2030-01-01'],['2026-07-03','2020-01-01']]) assert.equal(validAgeConsent(version,time),false);
});

test('Tea only retries unavailable screening and never overrides a rejection',async()=>{
 const c={json:(body,status)=>({body,status})}; let calls=0;
 const fallback=async()=>{calls++;return 'allow'};
 assert.equal(await screenTeaWrite(c,'Synthetic note','tea_create',async()=> 'unavailable',fallback),null);
 assert.equal(calls,1);
 assert.equal((await screenTeaWrite(c,'Synthetic note','tea_create',async()=> 'review',fallback)).status,422);
 assert.equal(calls,1);
 assert.equal((await screenTeaWrite(c,'Synthetic note','tea_edit',async()=> 'unavailable',async()=> 'review')).status,422);
 assert.equal((await screenTeaWrite(c,'Synthetic note','tea_reply',async()=> 'unavailable',async()=> 'unavailable')).status,503);
});
