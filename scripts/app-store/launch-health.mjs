import {appendFileSync} from 'node:fs';
import {pathToFileURL} from 'node:url';

// Aggregate-only. Never fetch IDs, message/report bodies, URLs or credentials.
export const healthSQL = `
with recent as (
 select event_name,status from public.app_client_events
 where created_at >= now()-interval '15 minutes'
 and event_name in ('auth_sign_in','media_upload')
)
select
 (select count(*)::int from recent where event_name='auth_sign_in') as signins,
 (select count(*)::int from recent where event_name='auth_sign_in' and status='error') as signin_errors,
 (select count(*)::int from recent where event_name='media_upload') as uploads,
 (select count(*)::int from recent where event_name='media_upload' and status='error') as upload_errors,
 (select count(*)::int from public.app_client_events where event_name='app_crash_summary'
   and created_at >= now()-interval '1 hour') as crash_reports,
 (select count(*)::int from public.app_reports
   where status in ('open','pending','under_review','in_review','escalated')
   and created_at < now()-interval '24 hours') as overdue_reports;
`;
const fields=['signins','signin_errors','uploads','upload_errors','crash_reports','overdue_reports'];
export function assessHealth(row) {
 if (!row || fields.some(k=>!Number.isSafeInteger(row[k])||row[k]<0)
   || row.signin_errors>row.signins || row.upload_errors>row.uploads) throw Error('Invalid aggregate health evidence');
 const alerts=[];
 if(row.signin_errors>=5 && row.signin_errors/row.signins>=0.25) alerts.push('SIGN_IN_FAILURE_RATE');
 if(row.upload_errors>=3 && row.upload_errors/row.uploads>=0.2) alerts.push('UPLOAD_FAILURE_RATE');
 if(row.crash_reports>0) alerts.push('CRASH_DIAGNOSTIC_RECEIVED');
 if(row.overdue_reports>0) alerts.push('REPORTS_OVER_24_HOURS');
 return {alerts, samples:{signins:row.signins,signinErrors:row.signin_errors,uploads:row.uploads,uploadErrors:row.upload_errors}, coverage:{signInObserved:row.signins>0,uploadObserved:row.uploads>0},
   crashCoverage:'MetricKit reports are delayed and best-effort; silence is not crash-free evidence'};
}
export async function inspectHealth(env=process.env, request=fetch) {
 const ref=env.SUPABASE_PROJECT_REF, token=env.SUPABASE_ACCESS_TOKEN;
 if(!/^[a-z]{20}$/.test(ref??'')||!token)throw Error('Health monitor credentials unavailable');
 let response;
 try {
  response=await request(`https://api.supabase.com/v1/projects/${ref}/database/query`,{
   method:'POST',headers:{Authorization:`Bearer ${token}`,'Content-Type':'application/json'},
   body:JSON.stringify({query:healthSQL,read_only:true}),redirect:'error',signal:AbortSignal.timeout(20000)});
 } catch { throw Error('Health monitor could not reach the database'); }
 if(!response.ok) throw Error(`Health monitor returned HTTP ${response.status}`);
 let rows;try {rows=await response.json();}catch{throw Error('Health monitor returned invalid evidence');}
 if(!Array.isArray(rows)||rows.length!==1)throw Error('Health monitor returned invalid evidence');
 const result=assessHealth(rows[0]);
 result.checkedAt=new Date().toISOString();
 result.sampleWindowMinutes=15;
 try {
  const api=await request('https://flames-up-api.karfalacisse900.workers.dev/api/tea/conversations',
   {redirect:'error',signal:AbortSignal.timeout(15000)});
  // Do not log or retain the public feed body.
  result.notesHTTPStatus=api.status;
  await api.body?.cancel(); if(!api.ok)result.alerts.push('BROWSING_UNAVAILABLE');
 } catch { result.notesHTTPStatus=null; result.alerts.push('BROWSING_UNAVAILABLE'); }
 return result;
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 try {
  const result=await inspectHealth();
  console.log(JSON.stringify(result));
  if(process.env.GITHUB_STEP_SUMMARY)appendFileSync(process.env.GITHUB_STEP_SUMMARY,
   `Captro launch monitor: ${result.alerts.length?result.alerts.join(', '):'no thresholds exceeded'}.\n\n`+
   'Aggregate-only check. No message content, account IDs, tokens or report details were read.\n\n'+
   'No recent telemetry is a coverage gap, not proof of healthy sign-in/uploads. MetricKit crash delivery is delayed.\n');
  for(const alert of result.alerts)console.error(`::error title=Captro launch health::${alert}. Check the private admin console and the launch runbook.`);
  if(result.alerts.length)process.exitCode=1;
 } catch { console.error('::error title=Captro monitoring unavailable::Launch monitoring failed; investigate credentials or service availability.');process.exitCode=1; }
}

// A separate observer can apply this to workflow timestamps without client logging.
export function monitorFreshness(lastCheck, now=Date.now()) {
 const timestamp=Date.parse(lastCheck);
 const age=now-timestamp;
 return {stale:!Number.isFinite(age)||age<0||age>45*60*1000, ageMinutes:Number.isFinite(age)?Math.floor(age/60000):null};
}
