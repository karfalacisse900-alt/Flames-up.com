import { readFeedCursor, writeFeedCursor } from './feed-pagination.ts';
import { TeaInputError, TeaUnavailable, openCallEntry, teaNoteListings } from './tea.ts';
import { discussionSentences, hydrateNoteLinks } from './tea-conversations.ts';
import { listingInstant } from './listing-lifecycle.ts';

type Dependencies = Parameters<typeof teaNoteListings>[0];
const canonical = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i;
const text = (value: unknown, max: number) => typeof value === 'string' && value.trim().length <= max ? value.trim() : '';
const coordinates = (lat: unknown, lng: unknown) => typeof lat === 'number' && Math.abs(lat)<=90 &&
  typeof lng === 'number' && Math.abs(lng)<=180;

export function openCallInput(b: any, now = Date.now()) {
  const v = b.open_call;
  if (!text(b.title,160) || !text(b.content,500) || !text(v?.role,100) || typeof v?.paid !== 'boolean' ||
      !Number.isInteger(v.spots) || v.spots<1 || v.spots>9999 || !(listingInstant(v.deadline)>now) ||
      (v.when && !Number.isFinite(listingInstant(v.when))) || (v.pay_details && (!v.paid || !text(v.pay_details,200))) ||
      b.commerce || b.event || b.creation_intent || !text(v.time_zone,80)) throw new TeaInputError();
  try { new Intl.DateTimeFormat('en',{timeZone:v.time_zone}); } catch { throw new TeaInputError(); }
  return { role:v.role.trim(), paid:v.paid, spots:v.spots, deadline:v.deadline, when:v.when || null,
    payDetails:text(v.pay_details,200) || null, timeZone:v.time_zone };
}

export function resolvedTag(b: any) {
  return b.place_provider==='apple_mapkit' && !!text(b.place_provider_id,512) && !!text(b.place_name,180)
    && coordinates(b.place_lat,b.place_lng);
}

export async function readOpenCall(deps: Dependencies, id: string, viewer: string) {
  if (!canonical.test(id)) throw new TeaInputError();
  const [p] = await deps.query('app_posts',{select:'id,legacy_post_id,app_user_id,user_id,status,visibility,post_type,notes_call,title,content,metadata,editor_data,created_at',
    filters:{or:'(id.eq.'+id+',legacy_post_id.eq.'+id+')',post_type:'eq.open_call'},limit:2});
  if (!p?.notes_call || p.post_type!=='open_call' || (p.id!==id && p.legacy_post_id!==id)) throw new TeaUnavailable();
  const access=await deps.access([], [p.app_user_id]);
  const owner=access.owners.get(p.app_user_id);
  if (p.status!=='active' || p.visibility!=='public' || p.metadata?.removed_at || p.metadata?.discover_blocked_at ||
      (p.metadata?.moderation_status ?? 'approved')!=='approved' || (p.editor_data?.moderation?.status ?? 'approved')!=='approved' ||
      !owner || owner.is_private!==false || !deps.isActiveUser(owner) || owner.supabase_user_id!==p.user_id ||
      access.blocked.has(owner.id) || access.blocked.has(owner.supabase_user_id)) throw new TeaUnavailable();
  return {item:openCallEntry(p,owner), viewerId:viewer || null, postId:p.legacy_post_id || p.id};
}

export async function workSample(deps: Dependencies, actor: string, id: unknown) {
  if (typeof id!=='string' || !/^[a-zA-Z0-9_-]{1,120}$/.test(id)) throw new TeaInputError();
  const [p]=await deps.query('app_posts',{select:'id,legacy_post_id,app_user_id,visibility,status,post_type,metadata,editor_data,media',
    filters:{app_user_id:'eq.'+actor, ...(canonical.test(id) ? {or:'(id.eq.'+id+',legacy_post_id.eq.'+id+')'} : {legacy_post_id:'eq.'+id})},limit:1});
  const access=await deps.access([], [actor]);
  const owner=access.owners.get(actor);
  if (!p || p.app_user_id!==actor || (p.legacy_post_id!==id && p.id!==id) || p.status!=='active' || p.visibility!=='public' ||
      !owner || owner.is_private!==false || !deps.isActiveUser(owner) || !Array.isArray(p.media) || !p.media.length ||
      !['media','general','moment','social','photo','video'].includes(p.post_type) || p.metadata?.removed_at ||
      p.metadata?.discover_blocked_at || (p.metadata?.moderation_status ?? 'approved')!=='approved' ||
      (p.editor_data?.moderation?.status ?? 'approved')!=='approved') throw new TeaInputError();
  return 'https://captro.app/post/'+id;
}

// Notification preferences are account-private. Do not persist GPS precision
// or the transient identifiers used by the discovery cache.
export function nearbyPreference(raw: any) {
  if (raw?.enabled === false) return null;
  const area=raw?.area;
  const kinds=raw?.kinds;
  if (raw?.enabled!==true || !Array.isArray(kinds) || !kinds.length || kinds.length>4 ||
      !kinds.every(k=>['note','club','open_call','meetup'].includes(k)) ||
      !coordinates(area?.lat,area?.lng) || typeof area.label!=='string' || !area.label.trim() || area.label.length>160)
    throw new TeaInputError();
  return {area:{label:area.label.trim(),lat:Math.round(area.lat*100)/100,lng:Math.round(area.lng*100)/100},
    kinds:[...new Set<string>(kinds)].sort()};
}

function areaQuery(raw: any) {
  if (raw == null) return null;
  if (!coordinates(raw.lat,raw.lng) || !text(raw.city,80) || typeof raw.region!=='string' || raw.region.length>80) throw new TeaInputError();
  return {lat:Math.round(raw.lat*1000)/1000,lng:Math.round(raw.lng*1000)/1000,city:raw.city.trim(),region:raw.region.trim()};
}

// Hydrate an already ranked window using the same visibility and expiry checks
// as linked listings. Never return coordinates, scores or a raw database record.
export async function notesDiscovery(deps: Dependencies, secret: string, viewer: string, body: any,
    read: (args:Record<string,unknown>)=>Promise<any[]>, authors:(notes:any[])=>Promise<any[]>, radius?:string) {
  const area=areaQuery(body?.area);
  const kind=body?.kind;
  if (!['all','club','open_call','meetup'].includes(kind)) throw new TeaInputError();
  const km=Number(radius)>0 && Number(radius)<=100 ? Number(radius) : 5;
  const cursor=await readFeedCursor(secret,body.cursor,{viewer,scope:'notes-discovery',city:JSON.stringify([area,kind,km])});
  const items:any[]=[];
  let more=false;
  for (let pass=0; pass<4; pass++) {
    const b=cursor.boundary;
    const rows=await read({p_viewer:viewer,p_kind:kind,p_area:area,p_radius:km,p_snapshot:cursor.snapshot,
      p_lane:b?.lane ?? null,p_rank:b?.createdAt ?? null,p_id:b?.id ?? null,p_source:b ? b.source ?? 'note' : null});
    if (!Array.isArray(rows)) throw Error('Invalid Notes page');
    const batch=rows.slice(0,20-items.length);
    const [listings,notes]=await Promise.all([
      teaNoteListings(deps,batch.filter(x=>x.source!=='note').map(x=>(x.source==='post'?'post:':'')+x.id),Date.now(),true),
      hydrateNoteLinks(batch.filter(x=>x.note).map(({note})=>({
        ...note,sentences:discussionSentences(note.body,note.version),
      })),ids=>teaNoteListings(deps,ids)).then(authors),
    ]);
    const byId=new Map(notes.map(n=>[n.id,n]));
    for (const row of batch) {
      cursor.boundary={id:row.id,source:row.source==='note'?undefined:row.source,createdAt:row.rank,legacyCreatedAt:null,lane:row.lane};
      // Keep the required Boolean for 970.1. Its "More in <city>" header
      // cannot describe cross-city results. New clients read section instead.
      const section = row.lane===0 ? 'nearby' : row.lane===1 ? 'farther' : 'all_places';
      const location = {section, cityFallback:false};
      const note=byId.get(row.id);
      if (row.source==='note' && note && kind==='all') items.push({note,...location,placeLabel:row.label});
      const listing=listings.get((row.source==='post'?'post:':'')+row.id);
      if (listing?.state==='active' && listing.entry.kind===row.kind && ['club','open_call','meetup'].includes(row.kind)
          && (kind==='all'||kind===row.kind)) items.push({listing:listing.entry,...location,placeLabel:row.label});
    }
    more=rows.length>batch.length;
    if (!more || items.length===20) break;
  }
  return {items,nextCursor:more ? await writeFeedCursor(secret,cursor) : null};
}
