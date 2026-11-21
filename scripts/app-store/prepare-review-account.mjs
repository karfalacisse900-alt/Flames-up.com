// Explicit preparation only; no admin role, public content, payments, or store submission.
import assert from 'node:assert/strict';
const ref='cclgvxukwccvtgrbcwie',base=`https://${ref}.supabase.co`;
const email=process.env.CAPTRO_REVIEW_EMAIL,password=process.env.CAPTRO_REVIEW_PASSWORD;
assert.equal(process.env.GITHUB_ACTIONS,'true');assert.ok(email&&password&&password.length>=24);
async function request(url,init={}) {const r=await fetch(url,{...init,signal:AbortSignal.timeout(30000)});const b=await r.json().catch(()=>null);if(!r.ok)throw Error('Review preparation HTTP '+r.status+' at '+new URL(url).pathname);return b;}
const keys=await request(`https://api.supabase.com/v1/projects/${ref}/api-keys`,{headers:{Authorization:'Bearer '+process.env.SUPABASE_ACCESS_TOKEN}});
const service=keys.find(k=>k.name==='service_role')?.api_key,anon=keys.find(k=>k.name==='anon')?.api_key;assert.ok(service&&anon);
const admin={apikey:service,Authorization:'Bearer '+service,'Content-Type':'application/json'};
const existing=await request(base+'/rest/v1/app_users?select=id&email=eq.'+encodeURIComponent(email),{headers:admin});
if(!existing.length) await request(base+'/auth/v1/admin/users',{method:'POST',headers:admin,body:JSON.stringify({email,password,email_confirm:true,user_metadata:{full_name:'Captro App Review',app_review_account:true}})});
const session=await request('https://api.flames-up.com/api/auth/login',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({email,password,termsVersion:'2026-07-03',termsAcceptedAt:new Date().toISOString()})});
assert.ok(session.access_token);
const auth=await request(base+'/auth/v1/user',{headers:{apikey:anon,Authorization:'Bearer '+session.access_token}});
const users=await request(base+'/rest/v1/app_users?select=id&supabase_user_id=eq.'+encodeURIComponent(auth.id),{headers:admin});
assert.equal(users.length,1);
const roles=await request(base+'/rest/v1/app_admin_roles?select=role&user_id=eq.'+encodeURIComponent(users[0].id),{headers:admin});assert.equal(roles.length,0);
const denied=await fetch('https://api.flames-up.com/api/admin/reports',{headers:{Authorization:'Bearer '+session.access_token},signal:AbortSignal.timeout(20000)});assert.equal(denied.status,403);
console.log(JSON.stringify({reviewAccount:'prepared',role:'ordinary',adminAccess:'denied',publicSubmission:false,credentials:'existing private release secrets; never logged'}));
