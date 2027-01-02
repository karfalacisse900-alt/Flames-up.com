// Keep the U.S. listing and the demo login in separate stores. Never log reviewer data.
export const listing = {
  "subtitle": "Photos, videos & notes",
  "description": "Captro is a place to share what you're making and find people to do it with.\n\nShare photos and videos from your day, your work, or something you're starting. On Notes, you can share an idea, create a Club, post an Open Call, or host a Meetup.\n\nFind a photographer for your first shoot. Share the opening of your new shop. Start a running club in your neighborhood, organize a campus meetup, or invite people to your free salsa classes every Friday.\n\nDiscover what people nearby are working on, find opportunities to get involved, and connect directly through private messages.\n\nWhether you're an artist, student, model, entrepreneur, or simply looking to meet new people, you don't need a big following to get started.\n\nShare what you're starting. Find someone who wants to be part of it.",
  "promotionalText": "Share what you're working on, discover people nearby, start a club, post an Open Call, or bring people together for a Meetup.",
  "keywords": "community,creators,meetup,clubs,local,photography,collab,casting,networking,friends,activities",
  "whatsNew": "Home and post details now show full-width photos at their original proportions. You can also delete your Home posts and save a post's song to Music Favorites from the Sound sheet."
};
const {subtitle, ...fields} = listing;
const desired = {primaryCategory:'SOCIAL_NETWORKING', secondaryCategory:'LIFESTYLE'};
const eligible = new Set(['PREPARE_FOR_SUBMISSION','WAITING_FOR_REVIEW','DEVELOPER_REJECTED','REJECTED','METADATA_REJECTED','READY_FOR_REVIEW']);
const en = rows => {
  const localized = rows.filter(row=>row.attributes.locale==='en-US');
  if (localized.length!==1) throw Error('Could not identify one U.S. localization');
  return localized[0];
};
export function validateListing() {
  if (subtitle.length>30 || fields.description.length>4000 || fields.promotionalText.length>170 ||
      Buffer.byteLength(fields.keywords)>100 || fields.whatsNew.length>4000 ||
      Object.values(listing).some(value=>!value.trim())) throw Error('Invalid listing length');
}
export async function checkDemo(request, versionID) {
  const detail=(await request('appStoreVersions/'+versionID+'/appStoreReviewDetail')).data;
  if(!detail.attributes.demoAccountRequired) return;
  const useApple=process.env.VERIFY_CURRENT_APPLE_DEMO==='1';
  const email=useApple?detail.attributes.demoAccountName:process.env.CAPTRO_REVIEW_EMAIL;
  const password=useApple?detail.attributes.demoAccountPassword:process.env.CAPTRO_REVIEW_PASSWORD;
  if(!email || !password) throw Error('Missing dedicated review login in release secrets.');
  if (useApple) {
    const hidden= /redact|^\*+$|^•+$/i;
    const masked=hidden.test(email) || hidden.test(password);
    console.log(JSON.stringify({demoAccess:{masked,emailFormat:email.includes('@'),matchesAddress:email.trim().toLowerCase()===process.env.CAPTRO_REVIEW_EMAIL.trim().toLowerCase(),matchesPassword:password.trim()===process.env.CAPTRO_REVIEW_PASSWORD.trim()}}));
    if (masked || !email.includes('@')) return;
  }
  const api='https://flames-up-api.karfalacisse900.workers.dev/api';
  const response=await fetch(api+'/auth/login',{method:'POST',headers:{'Content-Type':'application/json'},
    body:JSON.stringify({email,password}),redirect:'error',signal:AbortSignal.timeout(25000)});
  if(!response.ok) throw Error('Demo login HTTP '+response.status);
  const session=await response.json();
  if(!session.access_token || session.user?.username_required || session.user?.onboarding_required)
    throw Error('Incomplete App Review login');
  const headers={Authorization:'Bearer '+session.access_token,'Content-Type':'application/json'};
  for (const [path,options,status] of [['/auth/me',{},200],['/tea/discovery',{method:'POST',body:'{"kind":"all"}'},200],['/admin/reports',{},403]]) {
    const check=await fetch(api+path,{...options,headers,redirect:'error',signal:AbortSignal.timeout(20000)});
    if(check.status!==status) throw Error('Review account access check failed for '+path+' HTTP '+check.status);
    if(path==='/auth/me') {
      const user=await check.json();
      if(!user.id) throw Error('Review profile has no account ID');
      const posts=await fetch(api+'/users/'+encodeURIComponent(user.id)+'/posts',{headers,redirect:'error',signal:AbortSignal.timeout(20000)});
      if(!posts.ok) throw Error('Review profile posts HTTP '+posts.status);
      const rows=await posts.json();
      if(!Array.isArray(rows)) throw Error('Review profile posts contract mismatch');
      console.log(JSON.stringify({reviewProfilePosts:true,count:rows.length}));
    }
  }
  const matches=detail.attributes.demoAccountName===email && detail.attributes.demoAccountPassword===password;
  console.log(JSON.stringify({verifiedDemo:true,configuredLoginMatched:matches,usernameMatched:detail.attributes.demoAccountName===email}));
  return async () => {
    const current=(await request('appStoreVersions/'+versionID+'/appStoreReviewDetail')).data;
    if(current.id!==detail.id || !current.attributes.demoAccountRequired) throw Error('Review login requirements changed.');
    const notes=current.attributes.notes || '';
    const updatedNotes=notes
      .replaceAll('submitted build is 1009.1','submitted build is 1028.1')
      .replaceAll('submitted build is 1018.1','submitted build is 1028.1')
      .replace('Build 1009.1 also allows multiple photos per Home or Story camera session, keeps Story video captions visible, and updates Notifications and the Notes header.',
        'Build 1028.1 keeps full-width Home photos at their source proportions, collapses the Stories row while scrolling down, and refines music, save, and post spacing. It retains multiple-photo capture, Story caption visibility, and the Notifications and Notes header updates.')
      .replace('Build 1018.1 shows full-width Home and detail photos at their source proportions, adds owner deletion for Home posts, Music Favorites in the Sound sheet, and a quiet paging footer. It also retains multiple-photo capture, Story caption visibility, and the Notifications and Notes header updates.',
        'Build 1028.1 keeps full-width Home photos at their source proportions, collapses the Stories row while scrolling down, and refines music, save, and post spacing. It retains multiple-photo capture, Story caption visibility, and the Notifications and Notes header updates.');
    if (matches && notes===updatedNotes) return;
    const attributes={};
    if (!matches) Object.assign(attributes,{demoAccountRequired:true,demoAccountName:email,demoAccountPassword:password});
    if (notes!==updatedNotes) attributes.notes=updatedNotes;
    await request('appStoreReviewDetails/'+detail.id,'PATCH',{type:'appStoreReviewDetails',id:detail.id,attributes});
    const saved=(await request('appStoreVersions/'+versionID+'/appStoreReviewDetail')).data;
    if (!saved.attributes.demoAccountRequired || saved.attributes.demoAccountName!==email || (saved.attributes.notes||"")!==updatedNotes)
      throw Error('Review account update not confirmed');
    console.log(JSON.stringify({verifiedDemo:true,loginUpdated:!matches,notesUpdated:notes!==updatedNotes}));
  };
}

export async function syncListing(request,appID,versionID,write=false) {
  validateListing();
  const infoList=(await request('apps/'+appID+'/appInfos?include=primaryCategory,secondaryCategory')).data;
  const infos=infoList.filter(info=>eligible.has(info.attributes.appStoreState) || (!write && info.attributes.appStoreState==='IN_REVIEW'));
  if(infos.length!==1) throw Error('No single candidate app info. States '+infoList.map(i=>i.attributes.appStoreState).join(', '));
  const info=infos[0];
  const locale=en((await request('appInfos/'+info.id+'/appInfoLocalizations')).data);
  const ver=en((await request('appStoreVersions/'+versionID+'/appStoreVersionLocalizations')).data);
  const categories=Object.fromEntries(Object.keys(desired).map(key=>[key,info.relationships?.[key]?.data?.id ?? null]));
  const matches=Object.keys(fields).every(k=>ver.attributes[k]===fields[k]);
  const categoryMatch=Object.keys(desired).every(key=>categories[key]===desired[key]);
  const status={categoryMatch,categories,infoState:info.attributes.appStoreState,subtitleMatch:locale.attributes.subtitle===subtitle,versionCopyMatch:matches};
  if(!write) return status;
  if(status.infoState==='WAITING_FOR_REVIEW') throw Error('App information is still locked');
  if(!categoryMatch) {
    const relationships=Object.fromEntries(Object.entries(desired).map(([key,id])=>[key,{data:{type:'appCategories',id}}]));
    await request('appInfos/'+info.id,'PATCH',{type:'appInfos',id:info.id,relationships});
  }
  if(!status.subtitleMatch) await request('appInfoLocalizations/'+locale.id,'PATCH',{type:'appInfoLocalizations',id:locale.id,attributes:{subtitle}});
  if(!matches) await request('appStoreVersionLocalizations/'+ver.id,'PATCH',{type:'appStoreVersionLocalizations',id:ver.id,attributes:fields});
  const after=await syncListing(request,appID,versionID);
  if(!after.categoryMatch || !after.subtitleMatch || !after.versionCopyMatch) throw Error('App Store listing read-back did not match.');
  return after;
}
