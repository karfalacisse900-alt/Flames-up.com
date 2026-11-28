// Prepare the English (US) release listing. Submission requires the explicit --submit option.
import {createHash,createPrivateKey,sign} from 'node:crypto';
import {readFile} from 'node:fs/promises';
import {findApp} from './find-app.mjs';
const directory=new URL('./en-US-1.0.1/',import.meta.url);
const copy=JSON.parse(await readFile(new URL('listing.json',directory),'utf8'));
const versionString='1.0.1';
const candidateBuild=process.env.CAPTRO_REVIEW_BUILD || '';
if (process.argv.includes('--submit') && !/^\d+\.\d+$/.test(candidateBuild)) {
  throw Error('Select the verified TestFlight build before submitting.');
}
const jwtPart=v=>Buffer.from(JSON.stringify(v)).toString('base64url');
function token() {
  const iat=Math.floor(Date.now()/1000);
  const input=jwtPart({alg:'ES256',kid:process.env.APP_STORE_CONNECT_API_KEY_ID,typ:'JWT'})+'.'+jwtPart({iss:process.env.APP_STORE_CONNECT_API_ISSUER_ID,iat,exp:iat+600,aud:'appstoreconnect-v1'});
  const key=createPrivateKey(Buffer.from(process.env.APP_STORE_CONNECT_API_KEY_BASE64,'base64'));
  return input+'.'+sign('sha256',Buffer.from(input),{key,dsaEncoding:'ieee-p1363'}).toString('base64url');
}
async function api(path,method='GET',data) {
  const res=await fetch('https://api.appstoreconnect.apple.com/v1/'+path,{method,headers:{Authorization:'Bearer '+token(),'Content-Type':'application/json'},body:data?JSON.stringify({data}):undefined,signal:AbortSignal.timeout(30000)});
  const reply=await res.json().catch(()=>({}));
  if(!res.ok){const e=Error('Apple HTTP '+res.status+' '+(reply.errors??[]).map(x=>x.code+' '+x.detail).join(', ').slice(0,600));e.status=res.status;throw e}
  return reply;
}
const list=async path=>(await api(path)).data;
const update=(obj,attributes)=>api(obj.type+'/'+obj.id,'PATCH',{type:obj.type,id:obj.id,attributes});
const relation=(obj)=>({data:{type:obj.type,id:obj.id}});
const app=await findApp(api,'com.captro.app');
const versions=await list('apps/'+app.id+'/appStoreVersions?filter[platform]=IOS');
let version=versions.find(v=>v.attributes.versionString===versionString);
if(!version) version=(await api('appStoreVersions','POST',{type:'appStoreVersions',attributes:{versionString,platform:'IOS',releaseType:'AFTER_APPROVAL'},relationships:{app:relation(app)}})).data;
const editable=obj=>['PREPARE_FOR_SUBMISSION','DEVELOPER_REJECTED','REJECTED','METADATA_REJECTED'].includes(obj.attributes.appStoreState??obj.attributes.appVersionState??obj.attributes.state);
if(!editable(version)) throw Error('Store version '+versionString+' is not editable: '+JSON.stringify(version.attributes.appStoreState??version.attributes.state));
console.log('Editable iOS version',versionString,version.id);
async function step(name,fn){try{await fn();console.log('Verified:',name)}catch(e){console.error(name,e.message);process.exitCode=1}}
const infos=await list('apps/'+app.id+'/appInfos');
const info=infos.find(editable);
async function localization(path){const items=await list(path);const en=items.find(v=>v.attributes.locale==='en-US');if(!en)throw Error('en-US localization is missing');return en}
async function patchVerify(obj,attrs) {
  await update(obj,attrs);
  const read=await list(obj.type+'/'+obj.id);
  for (const key of Object.keys(attrs)) {
    if (read.attributes[key] !== attrs[key]) throw Error('Read-back mismatch: '+key);
  }
}
if(info) {
  const loc=await localization('appInfos/'+info.id+'/appInfoLocalizations');
  await step('display name',()=>patchVerify(loc,{name:copy.name}));
  await step('subtitle and privacy URL',()=>patchVerify(loc,{subtitle:copy.subtitle,privacyPolicyUrl:copy.privacyPolicyUrl}));
  await step('16+ age override',async()=>{const rating=await list('appInfos/'+info.id+'/ageRatingDeclaration');await patchVerify(rating,{ageRatingOverrideV2:'SIXTEEN_PLUS',messagingAndChat:true,userGeneratedContent:true,socialMedia:true,datingAndRelationships:false,sharedLocation:true})});
} else {console.error('No editable app information',infos.map(i=>i.attributes.appStoreState));process.exitCode=1}
const loc=await localization('appStoreVersions/'+version.id+'/appStoreVersionLocalizations');
await step('description, release notes, website and support',()=>patchVerify(loc,{description:copy.description,whatsNew:'New Notes are simpler to write. You can include a link and request a verification badge with a public profile or portfolio link.',supportUrl:copy.supportUrl,marketingUrl:copy.marketingUrl}));
if(process.argv.includes('--metadata-only')) process.exit(process.exitCode || 0);
await step('approved screenshots',async()=>{
  const sets=await list('appStoreVersionLocalizations/'+loc.id+'/appScreenshotSets');
  let set=sets.find(s=>s.attributes.screenshotDisplayType==='APP_IPHONE_67');
  if(!set)set=(await api('appScreenshotSets','POST',{type:'appScreenshotSets',attributes:{screenshotDisplayType:'APP_IPHONE_67'},relationships:{appStoreVersionLocalization:relation(loc)}})).data;
  const path='appScreenshotSets/'+set.id+'/appScreenshots';
  const existing=await list(path), ordered=[];
  const names=copy.screenshotFiles;
  if (!Array.isArray(names) || names.length !== 5 || names.some(n=>!/^\d{2}-[a-z-]+\.png$/.test(n)) || new Set(names).size !== names.length) {
    throw Error('Expected the five selected screenshots in listing order.');
  }
  for(const name of names){
    const file=await readFile(new URL(name,directory));const checksum=createHash('md5').update(file).digest('hex');
    let shot=existing.find(s=>s.attributes.sourceFileChecksum===checksum && s.attributes.assetDeliveryState?.state==='COMPLETE')
      || existing.find(s=>s.attributes.fileName===name && s.attributes.assetDeliveryState?.state==='AWAITING_UPLOAD');
    if(!shot)shot=(await api('appScreenshots','POST',{type:'appScreenshots',attributes:{fileName:name,fileSize:file.length},relationships:{appScreenshotSet:relation(set)}})).data;
    if(shot.attributes.assetDeliveryState?.state==='AWAITING_UPLOAD'){
      for(const op of shot.attributes.uploadOperations){const res=await fetch(op.url,{method:op.method,headers:Object.fromEntries(op.requestHeaders.map(h=>[h.name,h.value])),body:file.subarray(op.offset,op.offset+op.length),signal:AbortSignal.timeout(90000)});if(!res.ok)throw Error('Asset transfer HTTP '+res.status)}
      await update(shot,{uploaded:true,sourceFileChecksum:checksum});
    }
    for(let attempt=0;attempt<48;attempt++){
      shot=await list('appScreenshots/'+shot.id);const state=shot.attributes.assetDeliveryState?.state;
      if(state==='COMPLETE')break;
      if(state==='FAILED'||attempt===47)throw Error(name+' '+state+' '+JSON.stringify(shot.attributes.assetDeliveryState?.errors));
      await new Promise(r=>setTimeout(r,5000));
    }
    if(shot.attributes.sourceFileChecksum!==checksum)throw Error('Screenshot checksum mismatch');
    ordered.push({type:'appScreenshots',id:shot.id});
  }
  // Keep the current public version intact; replace only this draft's inherited assets.
  for(const shot of existing)if(!ordered.some(x=>x.id===shot.id))await api('appScreenshots/'+shot.id,'DELETE');
  await api('appScreenshotSets/'+set.id+'/relationships/appScreenshots','PATCH',ordered);
  const restored=await list('appScreenshotSets/'+set.id+'/relationships/appScreenshots');
  if(restored.map(s=>s.id).join()!==ordered.map(s=>s.id).join())throw Error('Screenshot order mismatch');
});

if (process.argv.includes('--submit') && !process.exitCode) {
  const query = new URLSearchParams({
    'filter[app]':app.id, 'filter[version]':candidateBuild, 'filter[preReleaseVersion.version]':versionString,
    'filter[preReleaseVersion.platform]':'IOS', 'filter[expired]':'false', 'filter[processingState]':'VALID',
  });
  const builds = await list('builds?' + query);
  if (builds.length !== 1) throw Error('Apple did not return the selected processed build '+candidateBuild);
  if (builds[0].attributes.buildAudienceType === 'INTERNAL_ONLY') throw Error('Build '+candidateBuild+' is restricted to internal TestFlight distribution.');
  const buildPath = 'appStoreVersions/' + version.id + '/relationships/build';
  await api(buildPath, 'PATCH', {type:'builds',id:builds[0].id});
  if ((await list(buildPath))?.id !== builds[0].id) throw Error('Build assignment was not confirmed.');
  await patchVerify(version, {releaseType:'AFTER_APPROVAL'});

  const drafts = await list('apps/' + app.id + '/reviewSubmissions?filter[platform]=IOS&filter[state]=READY_FOR_REVIEW');
  let submission, empty;
  for (const draft of drafts) {
    const items = await list('reviewSubmissions/' + draft.id + '/items?include=appStoreVersion&limit=200');
    if (items.some(item=>item.relationships?.appStoreVersion?.data?.id===version.id)) {
      if (items.length !== 1) throw Error('This review submission also contains another item. It was left intact.');
      submission = draft;
      break;
    }
    if (!items.length) empty = draft;
  }
  if (!submission) {
    submission = empty || (await api('reviewSubmissions','POST',{
      type:'reviewSubmissions',attributes:{platform:'IOS'},relationships:{app:relation(app)},
    })).data;
    await api('reviewSubmissionItems','POST',{type:'reviewSubmissionItems',relationships:{
      reviewSubmission:relation(submission),appStoreVersion:relation(version),
    }});
  }
  const items = await list('reviewSubmissions/' + submission.id + '/items?include=appStoreVersion&limit=200');
  if (items.length !== 1 || items[0].relationships?.appStoreVersion?.data?.id !== version.id) {
    throw Error('Apple did not confirm 1.0.1 as the sole review item.');
  }
  await update(submission, {submitted:true});
  const current = await list('reviewSubmissions/' + submission.id);
  console.log('Apple review submission', current.id, 'state', current.attributes.state);
}
