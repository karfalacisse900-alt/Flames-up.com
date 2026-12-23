import { createPrivateKey, sign } from 'node:crypto';
import { parseArgs } from 'node:util';
import { pathToFileURL } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import { syncListing, checkDemo } from './notes-listing.mjs';
import { findApp } from './find-app.mjs';

const appID = '6777888591';
const bundleID = 'com.captro.app';
const versionID = '2c9fde3d-7976-45ce-b950-656a3eb5a5f6';
const versionString = '1.0.1';
const previousBuild = '908.1';
// Approval to replace a queued submission is specific to this pair of builds and review.
const replacement = {
  from: '963.1', to: '986.2', sdk: '24A94232', candidateID: 'ddfe0592-722c-40e5-af53-e9a53042e944',
  reviewID: '2e3e76c5-e0ee-4874-84f6-5c2ac2f75eda',
  itemID: 'MmUzZTc2YzUtZTBlZS00ODc0LTg0ZjYtNWMyYWMyZjc1ZWRhfDZ8ODk2ODMyOTc4',
};
const base = 'https://api.appstoreconnect.apple.com/v1/';
const editable = new Set(['PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'READY_FOR_REVIEW', 'REJECTED', 'METADATA_REJECTED']);
const activeStates = ['READY_FOR_REVIEW', 'WAITING_FOR_REVIEW', 'IN_REVIEW', 'UNRESOLVED_ISSUES', 'CANCELING', 'COMPLETING'];
const query = (path, fields) => path + '?' + new URLSearchParams(fields);
const resource = (type, id) => ({ type, id });
const relationship = (type, id) => ({ data: resource(type, id) });
const present = value => typeof value === 'string' && value.trim().length > 0;

export function appleClient() {
  const key = createPrivateKey(Buffer.from(process.env.APP_STORE_CONNECT_API_KEY_BASE64, 'base64'));
  const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
  return async (path, method = 'GET', data) => {
    const url = new URL(path, base);
    if (!url.href.startsWith(base)) throw Error('Invalid Apple API URL');
    const now = Math.floor(Date.now() / 1000);
    const input = encode({ alg: 'ES256', kid: process.env.APP_STORE_CONNECT_API_KEY_ID, typ: 'JWT' })
      + '.' + encode({ iss: process.env.APP_STORE_CONNECT_API_ISSUER_ID, iat: now, exp: now + 600, aud: 'appstoreconnect-v1' });
    const token = input + '.' + sign('sha256', Buffer.from(input), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
    const response = await fetch(url, {
      method, headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
      body: data ? JSON.stringify({ data }) : undefined, signal: AbortSignal.timeout(30000),
    });
    const result = await response.json().catch(() => ({}));
    if (!response.ok) {
      // Review detail responses can contain credentials and personal contact details.
      const codes = (result.errors ?? []).map(e => [e.code, e.source?.pointer].filter(Boolean).join(' '));
      throw Object.assign(Error(method + ' ' + url.pathname + ' HTTP ' + response.status + ' ' + codes.join(', ')), { status: response.status });
    }
    return result;
  };
}

async function all(request, path) {
  const rows = [];
  while (path) {
    const page = await request(path);
    rows.push(...page.data);
    path = page.links?.next;
  }
  return rows;
}

async function activeReviews(request) {
  const path = query('apps/' + appID + '/reviewSubmissions', {
    'filter[platform]': 'IOS', 'filter[state]': activeStates.join(','), limit: '200',
  });
  const reviews = [];
  for (const r of await all(request, path)) {
    const items = await all(request, query('reviewSubmissions/' + r.id + '/items', { include: 'appStoreVersion', limit: '200' }));
    reviews.push({ id: r.id, state: r.attributes.state, submittedDate: r.attributes.submittedDate ?? null,
      items: items.filter(i => i.attributes?.state !== 'REMOVED').map(i => ({
        id: i.id, state: i.attributes?.state, version: i.relationships?.appStoreVersion?.data?.id ?? null,
      })) });
  }
  return reviews;
}

async function selectedBuild(request) {
  return (await request('appStoreVersions/' + versionID + '/build')).data?.attributes?.version ?? null;
}

export async function inspect(request, build, sdkBuild) {
  const app = await findApp(request, bundleID);
  if (app.id !== appID) throw Error('Unexpected app ID');
  const versions = await all(request, query('apps/' + appID + '/appStoreVersions', { 'filter[platform]': 'IOS', 'filter[versionString]': versionString }));
  const version = versions.find(v => v.id === versionID && v.attributes.platform === 'IOS' && v.attributes.versionString === versionString);
  if (!version || versions.length !== 1) throw Error('Cannot identify the existing Captro 1.0.1 draft');
  const selected = await selectedBuild(request);
  const submissions = await activeReviews(request);
  const found = await request(query('builds', { 'filter[app]': appID, 'filter[version]': build,
    'filter[preReleaseVersion.version]': versionString, 'filter[preReleaseVersion.platform]': 'IOS',
    include: 'buildBundles', 'fields[buildBundles]': 'bundleId,sdkBuild', limit: '2' }));
  const candidate = found.data.length === 1 && found.data[0].attributes.version === build ? found.data[0] : null;
  const related = found.included ?? [];
  const sdk = related.find(v => v.type === 'buildBundles' && v.attributes.bundleId === bundleID)?.attributes.sdkBuild;
  const uploads = await all(request, query('apps/' + appID + '/buildUploads', {
    'filter[cfBundleShortVersionString]': versionString, 'filter[cfBundleVersion]': build, 'filter[platform]': 'IOS',
    'fields[buildUploads]': 'platform,cfBundleShortVersionString,cfBundleVersion,state', limit: '2' }));
  const exact = uploads.filter(({ attributes: a }) => a.platform === 'IOS' && a.cfBundleShortVersionString === versionString &&
    a.cfBundleVersion === build);
  const upload = exact.length === 1 ? exact[0].attributes.state : undefined;
  const blockers = [];
  if (!candidate || candidate.attributes.processingState !== 'VALID' || candidate.attributes.expired ||
    candidate.attributes.buildAudienceType !== 'APP_STORE_ELIGIBLE') blockers.push('Candidate must be valid, unexpired and eligible for App Store distribution.');
  if (!sdkBuild || !sdk || sdk !== sdkBuild) blockers.push('Main app SDK build must match the verified iOS 27+ release archive.');
  if (upload?.state !== 'COMPLETE' || upload.errors?.length ||
      upload.warnings?.some(w => String(w.code).endsWith('90725'))) blockers.push('Apple delivery is unconfirmed, has errors, or still reports ITMS-90725.');
  if (candidate && candidate.attributes.usesNonExemptEncryption == null) blockers.push('Export compliance is unanswered for this build.');

  const localizations = await all(request, 'appStoreVersions/' + versionID + '/appStoreVersionLocalizations');
  const screens = [];
  for (const loc of localizations) {
    const sets = await all(request, 'appStoreVersionLocalizations/' + loc.id + '/appScreenshotSets');
    for (const set of sets) {
      const images = await all(request, query('appScreenshotSets/' + set.id + '/appScreenshots', { 'fields[appScreenshots]': 'assetDeliveryState' }));
      screens.push({ locale: loc.attributes.locale, display: set.attributes.screenshotDisplayType, count: images.length,
        ready: images.filter(i => i.attributes.assetDeliveryState?.state === 'COMPLETE').length });
    }
  }
  const en = localizations.find(l => l.attributes.locale === 'en-US')?.attributes ?? {};
  const metadata = Object.fromEntries(['description', 'keywords', 'whatsNew', 'supportUrl'].map(k => [k, present(en[k])]));
  if (Object.values(metadata).includes(false)) blockers.push('Required U.S. version metadata is missing.');
  if (!screens.some(s => s.locale === 'en-US' && s.display?.startsWith('APP_IPHONE') && s.ready > 0) ||
    screens.some(s => s.count !== s.ready)) blockers.push('U.S. iPhone screenshots are missing or some screenshot uploads are unfinished.');
  const review = (await request(query('appStoreVersions/' + versionID + '/appStoreReviewDetail', {
    'fields[appStoreReviewDetails]': 'contactFirstName,contactLastName,contactEmail,contactPhone,demoAccountRequired,demoAccountName,demoAccountPassword',
  }))).data?.attributes ?? {};
  const reviewer = { contact: ['contactFirstName', 'contactLastName', 'contactPhone', 'contactEmail'].every(k => present(review[k])),
    demoRequired: review.demoAccountRequired, demoProvided: present(review.demoAccountName) && present(review.demoAccountPassword) };
  if (!reviewer.contact || (reviewer.demoRequired && !reviewer.demoProvided)) blockers.push('Reviewer contact or required demo credentials are missing.');
  return { state: version.attributes.appStoreState, releaseType: version.attributes.releaseType,
    earliestReleaseDate: version.attributes.earliestReleaseDate ?? null, version: versionString, selected,
    build, candidateID: candidate?.id, audience: candidate?.attributes.buildAudienceType, sdk, delivery: upload?.state,
    metadata, screens, reviewer, submissions, blockers };
}

function soleTarget(review) {
  return review?.items.length === 1 && review.items[0].version === versionID;
}

function checkReplacement(state) {
  if (state.build !== replacement.to || state.sdk !== replacement.sdk || state.candidateID !== replacement.candidateID ||
      state.releaseType !== 'SCHEDULED' || state.earliestReleaseDate !== '2026-12-14T15:00:00-08:00' ||
      state.submissions.length > 1 ||
      ![null, replacement.from, replacement.to].includes(state.selected)) throw Error('Unexpected replacement target.');
}

export async function submit(request, build, sdkBuild, { selectOnly = false, replaceWaiting = false, updateListing = false, pause = delay, report = console.log } = {}) {
  if (replaceWaiting && selectOnly) throw Error('Replacing a queued build requires submission.');
  let state = await inspect(request, build, sdkBuild);
  report(JSON.stringify(state));
  if (state.blockers.length) throw Error(state.blockers.join(' '));
  if (replaceWaiting) checkReplacement(state);
  const { releaseType, earliestReleaseDate } = state;
  const reread = async () => {
    state = await inspect(request, build, sdkBuild);
    if (replaceWaiting) checkReplacement(state);
    if (state.releaseType !== releaseType || state.earliestReleaseDate !== earliestReleaseDate || state.blockers.length) throw Error('Release or candidate details changed during submission');
  };
  if (state.submissions.length > 1) throw Error('Multiple active iOS reviews.');
  let review = state.submissions[0];
  if (state.selected === build && ['WAITING_FOR_REVIEW', 'IN_REVIEW'].includes(state.state) && soleTarget(review)) return state;
  let syncDemo;
  if (updateListing && replaceWaiting) {
    report(JSON.stringify({listing:await syncListing(request,appID,versionID)}));
    syncDemo=await checkDemo(request,versionID);
  }
  if (replaceWaiting && state.state === 'WAITING_FOR_REVIEW') {
    if (state.selected !== replacement.from || review?.id !== replacement.reviewID || !soleTarget(review) ||
        review.state !== 'WAITING_FOR_REVIEW' || review.items[0].id !== replacement.itemID ||
        review.items[0].state !== 'READY_FOR_REVIEW') throw Error('Waiting submission changed.');
    // Inspecting screenshots can take several seconds. Check the queue again immediately before cancellation.
    if (await selectedBuild(request) !== replacement.from ||
        JSON.stringify(await activeReviews(request)) !== JSON.stringify(state.submissions)) throw Error('Queue changed during verification.');
    await request('reviewSubmissions/' + review.id, 'PATCH', {
      ...resource('reviewSubmissions', review.id), attributes: { canceled: true },
    });
    for (let n = 0; n < 30; n++) {
      await pause(4000);
      await reread();
      review = state.submissions[0];
      if (editable.has(state.state) && (!review || review.state === 'READY_FOR_REVIEW')) break;
      if (review && (review.id !== replacement.reviewID || !['CANCELING', 'WAITING_FOR_REVIEW'].includes(review.state))) break;
    }
    report(JSON.stringify(state));
  }
  if (replaceWaiting && (!['DEVELOPER_REJECTED', 'READY_FOR_REVIEW', 'PREPARE_FOR_SUBMISSION'].includes(state.state) ||
      (review && review.state !== 'READY_FOR_REVIEW'))) throw Error('Replacement requires an editable draft without unresolved issues.');
  if (!editable.has(state.state)) throw Error('Version state requires review before proceeding: ' + state.state);
  const unresolvedTarget = review?.state === 'UNRESOLVED_ISSUES' && soleTarget(review) &&
    ['REJECTED', 'READY_FOR_REVIEW'].includes(review.items[0].state);
  if (state.submissions.length > 1 || (review && !unresolvedTarget && (review.state !== 'READY_FOR_REVIEW' || (review.items.length && !soleTarget(review))))) {
    throw Error('An existing review contains other items or is no longer editable.');
  }
  if (![null, replaceWaiting ? replacement.from : previousBuild, build].includes(state.selected)) throw Error('Unexpected currently selected build: ' + state.selected);
  if (updateListing && replaceWaiting) {
    report(JSON.stringify({listing:await syncListing(request,appID,versionID,true)}));
    await syncDemo?.();
    await reread();
  }
  if (state.selected !== build) {
    await request('appStoreVersions/' + versionID + '/relationships/build', 'PATCH', resource('builds', state.candidateID));
    if (await selectedBuild(request) !== build) throw Error('Build selection was not confirmed.');
  }
  if (selectOnly) return { ...state, selected: build };
  if (!review) {
    const created = await request('reviewSubmissions', 'POST', { type: 'reviewSubmissions', attributes: { platform: 'IOS' },
      relationships: { app: relationship('apps', appID) } });
    review = { id: created.data.id, items: [] };
  }
  if (unresolvedTarget && review.items[0].state === 'REJECTED') {
    const id = review.items[0].id;
    await request('reviewSubmissionItems/' + id, 'PATCH', { ...resource('reviewSubmissionItems', id), attributes: { resolved: true } });
  } else if (review.items.length === 0) {
    await request('reviewSubmissionItems', 'POST', { type: 'reviewSubmissionItems', relationships: {
      reviewSubmission: relationship('reviewSubmissions', review.id), appStoreVersion: relationship('appStoreVersions', versionID) } });
  }
  await reread();
  if (state.selected !== build || state.submissions.length !== 1 || state.submissions[0].id !== review.id ||
      !['READY_FOR_REVIEW', 'UNRESOLVED_ISSUES'].includes(state.submissions[0].state) || !soleTarget(state.submissions[0]) ||
      state.submissions[0].items[0].state !== 'READY_FOR_REVIEW') throw Error('Could not confirm exact build and single resolved review item.');
  await request('reviewSubmissions/' + review.id, 'PATCH', { ...resource('reviewSubmissions', review.id), attributes: { submitted: true } });
  for (let n = 0; n < 12; n++) {
    await reread();
    if (state.selected === build && ['WAITING_FOR_REVIEW', 'IN_REVIEW'].includes(state.state) && soleTarget(state.submissions.find(r => r.id === review.id))) return state;
    await pause(5000);
  }
  throw Error('Apple has not yet confirmed the review transition. Recheck before retrying.');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { values } = parseArgs({ options: { build: { type: 'string' }, 'sdk-build': { type: 'string' },
    apply: { type: 'boolean' }, 'select-only': { type: 'boolean' }, 'replace-waiting': { type: 'boolean' } } });
  if (!/^\d+\.\d+$/.test(values.build ?? '')) throw Error('Provide the exact candidate using --build.');
  if (values.apply && values['select-only']) throw Error('Choose one submission mode.');
  if (values['replace-waiting'] && !values.apply) throw Error('Replacing a queued build requires --apply.');
  const mutate = values.apply || values['select-only'];
  if (mutate && !/^[0-9]{2}[A-Z][0-9]+[a-z]?$/.test(values['sdk-build'] ?? '')) throw Error('Provide the verified archive SDK build.');
  const request = appleClient();
  if (process.env.CAPTRO_NOTES_LISTING === '1' && !mutate) {
    console.log(JSON.stringify({listing:await syncListing(request,appID,versionID)}));
    process.env.VERIFY_CURRENT_APPLE_DEMO='1';
    await checkDemo(request,versionID);
  }
  const result = mutate ? await submit(request, values.build, values['sdk-build'], { updateListing: process.env.CAPTRO_NOTES_LISTING === '1', selectOnly: values['select-only'], replaceWaiting: values['replace-waiting'] })
    : await inspect(request, values.build, values['sdk-build']);
  console.log(JSON.stringify(result));
}
