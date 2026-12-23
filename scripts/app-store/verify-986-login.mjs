import { appleClient } from './review-submission.mjs';
import { checkDemo,syncListing } from './notes-listing.mjs';
function requireOK(value) { if (!value) throw Error('Unexpected version, build, metadata or reviewer access'); }
const app='6777888591', version='2c9fde3d-7976-45ce-b950-656a3eb5a5f6';
const key=process.env.CAPTRO_DEMO_UPDATE_KEY;
requireOK(key?.includes('BEGIN PRIVATE KEY') && /^[A-Z0-9]{10}$/.test(process.env.APP_STORE_CONNECT_API_KEY_ID));
process.env.APP_STORE_CONNECT_API_KEY_BASE64=Buffer.from(key).toString('base64');
const client=appleClient();
const request=async(path,method='GET',data)=>{
  if(method!=='GET') {
    requireOK(method==='PATCH' && path==='appStoreReviewDetails/30dc41c8-81d1-4836-849c-f2e33182e925' &&
      Object.keys(data.attributes).every(k=>['demoAccountRequired','demoAccountName','demoAccountPassword'].includes(k)));
  }
  return client(path,method,data);
};
const state=await request('appStoreVersions/'+version);
requireOK(state.data.attributes.versionString==='1.0.1' && state.data.attributes.appStoreState==='PREPARE_FOR_SUBMISSION');
const selected=(await request('appStoreVersions/'+version+'/build')).data;
requireOK(selected.id==='ddfe0592-722c-40e5-af53-e9a53042e944' && selected.attributes.version==='986.2');
const listing=await syncListing(request,app,version);
requireOK(listing.categoryMatch && listing.subtitleMatch && listing.versionCopyMatch);
const apply=await checkDemo(request,version);
requireOK(apply);
await apply();
const detail=(await request('appStoreVersions/'+version+'/appStoreReviewDetail')).data.attributes;
requireOK(detail.demoAccountRequired && detail.demoAccountName===process.env.CAPTRO_REVIEW_EMAIL && detail.demoAccountPassword===process.env.CAPTRO_REVIEW_PASSWORD);
console.log('PASS Apple contains the verified ordinary review login on 986.2');
