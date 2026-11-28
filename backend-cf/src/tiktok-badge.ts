import { discussionLinks } from './tea-conversations.ts';

// Login Kit is used once as private application evidence. The server never stores OAuth tokens.
const redirect = 'https://captro-site.pages.dev/verification/tiktok/return';
export const badgeScopes = ['user.info.basic', 'user.info.profile'];
type Settings = { TIKTOK_BADGE_ENABLED?: string; TIKTOK_BADGE_CLIENT_KEY?: string;
  TIKTOK_BADGE_CLIENT_SECRET?: string; TIKTOK_BADGE_REDIRECT_URI?: string };
type Config = { key: string; secret: string; redirect: string };
export function badgeTikTokConfig(env: Settings | undefined): Config | null {
  if (env?.TIKTOK_BADGE_ENABLED !== 'true' || env.TIKTOK_BADGE_REDIRECT_URI !== redirect ||
      !env.TIKTOK_BADGE_CLIENT_KEY || !env.TIKTOK_BADGE_CLIENT_SECRET) return null;
  return {key:env.TIKTOK_BADGE_CLIENT_KEY, secret:env.TIKTOK_BADGE_CLIENT_SECRET, redirect};
}
const utf8 = new TextEncoder();
function b64(bytes: Uint8Array) {
  return btoa(String.fromCharCode(...bytes)).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
}
function decode(value: string) {
  return Uint8Array.from(atob(value.replaceAll('-','+').replaceAll('_','/')), c=>c.charCodeAt(0));
}
async function key(config: Config) {
  return crypto.subtle.importKey('raw',utf8.encode(config.secret),{name:'HMAC',hash:'SHA-256'},false,['sign','verify']);
}
async function ticket(config: Config, actor: string, purpose: string, data: object) {
  const body = b64(utf8.encode(JSON.stringify({until:Date.now()+600000,...data})));
  const sig = await crypto.subtle.sign('HMAC',await key(config),utf8.encode(JSON.stringify(['captro.badge',actor,purpose,body])));
  return body+'.'+b64(new Uint8Array(sig));
}
async function readTicket(config: Config, actor: string, purpose: string, value: unknown) {
  try {
    if (typeof value!=='string'||value.length>6000) throw Error();
    const [body,sig,extra] = value.split('.');
    if (extra!==undefined || !sig || !await crypto.subtle.verify('HMAC',await key(config),decode(sig),utf8.encode(JSON.stringify(['captro.badge',actor,purpose,body])))) throw Error();
    const data=JSON.parse(new TextDecoder().decode(decode(body)));
    if(!Number.isSafeInteger(data.until) || data.until<=Date.now()) throw Error();
    return data;
  } catch { throw Error('BADGE_INVALID'); }
}
export async function startBadgeConnection(config:Config, actor:string, challenge:unknown) {
  if(typeof challenge!=='string'||!/^[a-f0-9]{64}$/.test(challenge)) throw Error('BADGE_INVALID');
  return {state:await ticket(config,actor,'connect',{challenge,nonce:crypto.randomUUID()})};
}
export async function finishBadgeConnection(config:Config, actor:string, input:any, send:typeof fetch=fetch) {
  const state=await readTicket(config,actor,'connect',input?.state);
  if(typeof input.verifier!=='string'||!/^[A-Za-z0-9._~-]{43,128}$/.test(input.verifier)||
     typeof input.code!=='string'||!input.code||input.code.length>2048) throw Error('BADGE_INVALID');
  const digest=new Uint8Array(await crypto.subtle.digest('SHA-256',utf8.encode(input.verifier)));
  if(Array.from(digest,b=>b.toString(16).padStart(2,'0')).join('')!==state.challenge) throw Error('BADGE_INVALID');
  const base='https://open.tiktokapis.com/v2/';
  const credentials={client_key:config.key,client_secret:config.secret};
  const post=(path:string,fields:Record<string,string>)=>send(base+path,{method:'POST',redirect:'error',
    signal:AbortSignal.timeout(12000),body:new URLSearchParams({...credentials,...fields})});
  const exchange=await post('oauth/token/',{grant_type:'authorization_code',code:input.code,code_verifier:input.verifier,redirect_uri:config.redirect});
  if(!exchange.ok) throw Error('BADGE_INVALID');
  const grant:any=await exchange.json();
  if(typeof grant.access_token!=='string'||!grant.access_token) throw Error('BADGE_INVALID');
  try {
    if(!badgeScopes.every(s=>String(grant.scope??'').split(',').includes(s))) throw Error('BADGE_INVALID');
    const res=await send(base+'user/info/?fields=open_id,username,profile_deep_link',{redirect:'error',signal:AbortSignal.timeout(12000),
      headers:{Authorization:'Bearer '+grant.access_token}});
    if(!res.ok) throw Error('BADGE_PROVIDER');
    const result:any=await res.json(), user=result.data?.user;
    if(result.error?.code!=='ok'||!user?.open_id||user.open_id!==grant.open_id||typeof user.username!=='string'||
        !/^[\w.]{1,24}$/.test(user.username)) throw Error('BADGE_INVALID');
    const [link] = discussionLinks([user.profile_deep_link]);
    const host=new URL(link).hostname;
    if(host!=='tiktok.com'&&!host.endsWith('.tiktok.com')) throw Error('BADGE_INVALID');
    return {handle:user.username,profile_url:link,proof:await ticket(config,actor,'application',{handle:user.username,url:link})};
  } finally {
    // Do not retain a token for retries. The next attempt requires new consent.
    await post('oauth/revoke/',{token:grant.access_token}).catch(()=>undefined);
  }
}
export async function verifiedBadgeEvidence(config:Config, actor:string, proof:unknown) {
  const {handle,url}=await readTicket(config,actor,'application',proof);
  return {method:'tiktok_connected',handle,url};
}
