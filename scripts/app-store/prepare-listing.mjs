// Draft metadata only: no submission, release, payment, credential, or binary changes.
import {createPrivateKey, sign} from 'node:crypto';
import {findApp} from './find-app.mjs';

const apply = process.argv.includes('--apply');
const now = Math.floor(Date.now()/1000);
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
const input = encode({alg:'ES256',kid:process.env.APP_STORE_CONNECT_API_KEY_ID,typ:'JWT'})+'.'+encode({iss:process.env.APP_STORE_CONNECT_API_ISSUER_ID,iat:now,exp:now+1200,aud:'appstoreconnect-v1'});
const key = createPrivateKey(Buffer.from(process.env.APP_STORE_CONNECT_API_KEY_BASE64,'base64'));
const token = input+'.'+sign('sha256',Buffer.from(input),{key,dsaEncoding:'ieee-p1363'}).toString('base64url');
async function request(path, method='GET', data) {
  if (method !== 'GET' && !apply) throw Error('Mutation requires --apply');
  const response = await fetch('https://api.appstoreconnect.apple.com/v1/'+path, {
    method, headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'},
    body:data ? JSON.stringify({data}) : undefined, signal:AbortSignal.timeout(30000)
  });
  const result = await response.json().catch(()=>({}));
  if (!response.ok) {
    const error = Error(method+' '+path+': HTTP '+response.status+' '+JSON.stringify(result.errors?.map(e=>({code:e.code,detail:e.detail}))));
    error.status=response.status; throw error;
  }
  return result;
}
const app = await findApp(request,'com.captro.app');
if (app.id !== '6777888591') throw Error('Unexpected app ID');
let versions = (await request(`apps/${app.id}/appStoreVersions?filter[platform]=IOS&limit=20`)).data;
console.log('Versions before:',JSON.stringify(versions.map(v=>({id:v.id,...v.attributes}))));
let version = versions.find(v=>v.attributes.versionString === '1.0.1');
if (!apply) {
  const infos=(await request(`apps/${app.id}/appInfos`)).data;
  for (const info of infos) {
    console.log('App info:',JSON.stringify(info));
    console.log('Localization:',JSON.stringify((await request(`appInfos/${info.id}/appInfoLocalizations`)).data));
  }
  process.exit(0);
}
for (const url of ['https://captro-site.pages.dev/','https://captro-site.pages.dev/support/','https://captro-site.pages.dev/legal/privacy/']) {
  const response = await fetch(url,{signal:AbortSignal.timeout(20000)});
  if (!response.ok) throw Error('Listing URL unavailable: '+url);
}
if (!version) {
  const existingDraft=versions.find(v=>v.id==='2c9fde3d-7976-45ce-b950-656a3eb5a5f6' && v.attributes.versionString==='1' && v.attributes.appStoreState==='PREPARE_FOR_SUBMISSION');
  if (existingDraft) {
    const build=(await request(`appStoreVersions/${existingDraft.id}/build`)).data;
    if(build) throw Error('Existing draft now has a build; recheck before renaming');
    version=(await request(`appStoreVersions/${existingDraft.id}`,'PATCH',{type:'appStoreVersions',id:existingDraft.id,attributes:{versionString:'1.0.1',releaseType:'MANUAL'}})).data;
  } else {
    if (versions.some(v=>!['READY_FOR_SALE','READY_FOR_DISTRIBUTION','REPLACED_WITH_NEW_VERSION'].includes(v.attributes.appStoreState))) throw Error('Another draft exists; review it before creating a version');
    version=(await request('appStoreVersions','POST',{type:'appStoreVersions',attributes:{platform:'IOS',versionString:'1.0.1',releaseType:'MANUAL'},relationships:{app:{data:{type:'apps',id:app.id}}}})).data;
  }
}
if (version.attributes.appStoreState !== 'PREPARE_FOR_SUBMISSION') throw Error('Version is not an editable unsubmitted draft');
const infos = (await request(`apps/${app.id}/appInfos`)).data;
const editable = infos.filter(i=>i.attributes.appStoreState === 'PREPARE_FOR_SUBMISSION');
if (editable.length !== 1) throw Error('Expected one editable app info; found '+editable.length);
const info = editable[0];
const localizations = (await request(`appInfos/${info.id}/appInfoLocalizations`)).data;
const english = localizations.find(l=>l.attributes.locale==='en-US');
if (!english) throw Error('Missing English app information');
const infoValues={name:'Captro',subtitle:'Photos, videos & ideas',privacyPolicyUrl:'https://captro-site.pages.dev/legal/privacy/'};
await request(`appInfoLocalizations/${english.id}`,'PATCH',{type:'appInfoLocalizations',id:english.id,attributes:infoValues});
const descriptions = (await request(`appStoreVersions/${version.id}/appStoreVersionLocalizations`)).data;
const description = descriptions.find(l=>l.attributes.locale==='en-US');
const versionValues={description:'Share photos and videos, and show people the things you make. In Notes, ask a question, share an idea, or suggest a plan and see who’s interested.',marketingUrl:'https://captro-site.pages.dev/',supportUrl:'https://captro-site.pages.dev/support/'};
let localizationID=description?.id;
if (description) {
  await request(`appStoreVersionLocalizations/${description.id}`,'PATCH',{type:'appStoreVersionLocalizations',id:description.id,attributes:versionValues});
} else {
  localizationID=(await request('appStoreVersionLocalizations','POST',{type:'appStoreVersionLocalizations',attributes:{locale:'en-US',...versionValues},relationships:{appStoreVersion:{data:{type:'appStoreVersions',id:version.id}}}})).data.id;
}
// Increase the minimum to the owner's stated 16+ audience. Do not invent answers
// about age assurance, location, dating, content rights, or privacy collection.
const rating=(await request(`appInfos/${info.id}/ageRatingDeclaration`)).data;
await request(`ageRatingDeclarations/${rating.id}`,'PATCH',{type:'ageRatingDeclarations',id:rating.id,attributes:{ageRatingOverrideV2:'SIXTEEN_PLUS',messagingAndChat:true,userGeneratedContent:true,socialMedia:true}});
const savedInfo=(await request(`appInfoLocalizations/${english.id}`)).data.attributes;
const savedVersion=(await request(`appStoreVersionLocalizations/${localizationID}`)).data.attributes;
const savedRating=(await request(`appInfos/${info.id}/ageRatingDeclaration`)).data.attributes;
for (const [k,v] of Object.entries(infoValues)) if(savedInfo[k]!==v) throw Error('App info readback mismatch: '+k);
for (const [k,v] of Object.entries(versionValues)) if(savedVersion[k]!==v) throw Error('Version readback mismatch: '+k);
if(savedRating.ageRatingOverrideV2!=='SIXTEEN_PLUS') throw Error('Rating readback mismatch');
console.log(JSON.stringify({verified:true,version:'1.0.1',state:'PREPARE_FOR_SUBMISSION',info:savedInfo,listing:savedVersion,ageRating:savedRating,submitted:false,buildSelectionChanged:false,paymentsChanged:false},null,2));
