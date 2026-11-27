import test from 'node:test';
import assert from 'node:assert/strict';
import { baseline, precedingVersion, teaRepairFiles, verifyTeaSource } from '../scripts/verify-tea-release.mjs';
const before={changed:teaRepairFiles,version:precedingVersion,annotations:{'workers/message':'Professional application retirement '+baseline}};
test('Tea repair release binds the reviewed production version, source and exact two-file scope',()=>{
  assert.doesNotThrow(()=>verifyTeaSource(before));
  assert.throws(()=>verifyTeaSource({...before,changed:[...teaRepairFiles,'backend-cf/src/creator-support.ts']}));
  assert.throws(()=>verifyTeaSource({...before,version:'unexpected'}));
  assert.throws(()=>verifyTeaSource({...before,annotations:{'workers/message':'unreviewed'}}));
  assert.throws(()=>verifyTeaSource({...before,expectedVersion:'different-inspection'}));
});
test('Tea repair post-deployment check requires the exact candidate source',()=>{
  const candidate='a'.repeat(40),after={...before,after:true,candidate,annotations:{'workers/message':'Home video and soundtrack '+candidate}};
  assert.doesNotThrow(()=>verifyTeaSource(after));
  assert.throws(()=>verifyTeaSource({...after,candidate:'b'.repeat(40)}));
  assert.throws(()=>verifyTeaSource({...after,candidate:''}));
  assert.throws(()=>verifyTeaSource({...after,changed:[]}));
});
