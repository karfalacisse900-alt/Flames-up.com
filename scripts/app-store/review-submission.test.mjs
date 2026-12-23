import test from 'node:test';
import assert from 'node:assert/strict';
import { syncListing, listing } from './notes-listing.mjs';
import { inspect, submit } from './review-submission.mjs';

const versionID = '2c9fde3d-7976-45ce-b950-656a3eb5a5f6';
const candidate = '999.1', sdk = '24A123';
const controls = { pause: async () => {}, report: () => {} };
function fixture(overrides = {}) {
  const db = { versionState: 'REJECTED', selected: '908.1', reviewState: 'UNRESOLVED_ISSUES',
    buildID: 'build-id', build: candidate, reviewID: 'review', releaseType: 'MANUAL',
    items: ['REJECTED'], audience: 'APP_STORE_ELIGIBLE', imageState: 'COMPLETE', sdk, ...overrides };
  const writes = [];
  async function request(path, method = 'GET', data) {
    const endpoint = path.split('?')[0];
    if (method !== 'GET') {
      writes.push([endpoint, method, data]);
      if (endpoint.endsWith('/relationships/build')) {
        assert.equal(data.id, db.buildID);
        db.selected = db.build;
      } else if (endpoint === 'reviewSubmissions/' + db.reviewID && data.attributes.canceled) {
        db.reviewState = 'CANCELING';
      } else if (endpoint === 'reviewSubmissions') {
        db.reviewID = 'review';
        db.reviewState = 'READY_FOR_REVIEW';
      } else if (endpoint === 'reviewSubmissionItems') {
        db.items.push('READY_FOR_REVIEW');
      } else if (endpoint === 'reviewSubmissionItems/item0' && data.attributes.resolved) {
        db.items[0] = 'READY_FOR_REVIEW';
      } else if (endpoint === 'reviewSubmissions/review' && data.attributes.submitted) {
        db.versionState = db.reviewState = 'WAITING_FOR_REVIEW';
      } else { assert.fail('Unexpected write to ' + endpoint); }
      return { data: { id: 'review' } };
    }
    const version = { id: versionID, attributes: { platform: 'IOS', versionString: '1.0.1', releaseType: db.releaseType, earliestReleaseDate: db.earliestReleaseDate, appStoreState: db.versionState } };
    switch (endpoint) {
      case 'apps': return { data: [{ id: '6777888591', attributes: { bundleId: 'com.captro.app' } }] };
      case 'apps/6777888591/appStoreVersions': return { data: [version] };
      case 'appStoreVersions/' + versionID: return { data: version };
      case 'appStoreVersions/' + versionID + '/build': return { data: { attributes: { version: db.selected } } };
      case 'apps/6777888591/reviewSubmissions': return { data: db.reviewState ? [{ id: db.reviewID, attributes: { state: db.reviewState } }] : [] };
      case 'reviewSubmissions/' + db.reviewID + '/items': return { data: db.items.map((state, i) => ({ id: db.itemID ?? 'item' + i, attributes: { state },
        relationships: i ? {} : { appStoreVersion: { data: { id: versionID } } } })) };
      case 'builds': return { data: [{ id: db.buildID, attributes: { version: db.build, expired: false,
        processingState: 'VALID', usesNonExemptEncryption: false, buildAudienceType: db.audience } }],
        included: [{ type: 'buildBundles', attributes: { bundleId: 'com.captro.app', sdkBuild: db.sdk } }] };
      case 'apps/6777888591/buildUploads': return { data: db.missingUpload ? [] : [{ attributes: { platform: 'IOS',
        cfBundleShortVersionString: '1.0.1', cfBundleVersion: db.build, state: { state: 'COMPLETE', warnings: db.warnings ?? [] } } }] };
      case 'appStoreVersions/' + versionID + '/appStoreVersionLocalizations': return { data: [{ id: 'en', attributes: {
        locale: 'en-US', description: 'Description', keywords: 'keyword', whatsNew: 'Update', supportUrl: 'https://example.com/' } }] };
      case 'appStoreVersionLocalizations/en/appScreenshotSets': return { data: [{ id: 'screens', attributes: { screenshotDisplayType: 'APP_IPHONE_67' } }] };
      case 'appScreenshotSets/screens/appScreenshots': return { data: [{ attributes: { assetDeliveryState: { state: db.imageState } } }] };
      case 'appStoreVersions/' + versionID + '/appStoreReviewDetail': return { data: { attributes: { contactFirstName: 'private-field',
        contactLastName: 'private-field', contactPhone: 'private-field', contactEmail: 'private-field', demoAccountRequired: true,
        demoAccountName: 'private-field', demoAccountPassword: 'private-field' } } };
      default: assert.fail('Unexpected read from ' + endpoint);
    }
  }
  return { request, writes, db };
}

test('preflight is read-only and never includes reviewer credentials', async () => {
  const { request, writes } = fixture();
  const state = await inspect(request, candidate, sdk);
  assert.deepEqual(state.blockers, []);
  assert.equal(state.state, 'REJECTED');
  assert.doesNotMatch(JSON.stringify(state), /private-field/);
  assert.equal(writes.length, 0);
});

test('resolves only the rejected version item, resubmits the existing review and verifies the selected build', async () => {
  const { request, writes } = fixture();
  const result = await submit(request, candidate, sdk, controls);
  assert.equal(result.selected, candidate);
  assert.equal(result.state, 'WAITING_FOR_REVIEW');
  assert.deepEqual(writes.map(w => w[0]), ['appStoreVersions/' + versionID + '/relationships/build', 'reviewSubmissionItems/item0', 'reviewSubmissions/review']);
  assert.deepEqual(writes[1][2].attributes, { resolved: true });
  assert.deepEqual(writes[2][2].attributes, { submitted: true });
  await submit(request, candidate, sdk, controls);
  assert.equal(writes.length, 3, 'retry after acknowledgment loss is idempotent');
});

test('retains other review items and does not pull a build already in review', async () => {
  for (const options of [{ items: ['REJECTED', 'ACCEPTED'] }, { versionState: 'IN_REVIEW', reviewState: 'IN_REVIEW' },
    { selected: '777.1' }, { audience: 'INTERNAL_ONLY' }, { sdk: '23F12' },
    { imageState: 'FAILED' }, { warnings: [{ code: '90725' }] }, { missingUpload: true },
    { versionState: 'WAITING_FOR_REVIEW', reviewState: 'WAITING_FOR_REVIEW', items: ['READY_FOR_REVIEW'] }]) {
    const { request, writes } = fixture(options);
    await assert.rejects(submit(request, candidate, sdk, controls));
    assert.equal(writes.length, 0);
  }
});

test('can submit an editable standalone draft, preserving release type', async () => {
  const { request, writes } = fixture({ versionState: 'PREPARE_FOR_SUBMISSION', reviewState: null, items: [] });
  const result = await submit(request, candidate, sdk, controls);
  assert.equal(result.selected, candidate);
  assert.equal(result.releaseType, 'MANUAL');
  assert.deepEqual(writes.map(w => w[1]), ['PATCH', 'POST', 'POST', 'PATCH']);
});

test('selection alone verifies the new build and leaves review resolution and submission untouched', async () => {
  const { request, writes } = fixture();
  const result = await submit(request, candidate, sdk, { ...controls, selectOnly: true });
  assert.equal(result.selected, candidate);
  assert.equal(result.state, 'REJECTED');
  assert.deepEqual(writes.map(w => w[0]), ['appStoreVersions/' + versionID + '/relationships/build']);
  assert.equal(result.submissions[0].items[0].state, 'REJECTED');
});

test('reviews the en-US copy read-only, then writes only the requested text and categories to an unlocked version', async () => {
  const info = { id: 'info', attributes: { appStoreState: 'WAITING_FOR_REVIEW' }, relationships: {} };
  const localized = { id: 'us', attributes:{locale:'en-US', name:'Captroo'} };
  const version = { id: 'version', attributes:{locale:'en-US',supportUrl:'support'} };
  const writes = [];
  const request = async (path,method,data) => {
    if (!method) return {data:path.includes('/appInfos?') ? [info] : path.includes('/appInfoLocalizations') ? [localized] : [version]};
    assert.equal(method,'PATCH');
    writes.push(path);
    if(path==='appInfos/info') info.relationships=data.relationships;
    else if(path==='appInfoLocalizations/us') Object.assign(localized.attributes,data.attributes);
    else if(path==='appStoreVersionLocalizations/version') Object.assign(version.attributes,data.attributes);
    else assert.fail(path);
  };
  await syncListing(request,'app',versionID);
  await assert.rejects(syncListing(request,'app',versionID,true),/locked/);
  assert.equal(writes.length,0);
  info.attributes.appStoreState='DEVELOPER_REJECTED';
  await syncListing(request,'app',versionID,true);
  await syncListing(request,'app',versionID,true);
  assert.equal(writes.length,3);
  assert.equal(info.relationships.secondaryCategory.data.id,'LIFESTYLE');
  const {subtitle,...fields}=listing;
  assert.deepEqual(localized.attributes,{locale:'en-US',name:'Captroo',subtitle});
  assert.deepEqual(version.attributes,{locale:'en-US',supportUrl:'support',...fields});
});

const waiting = {
  selected: '963.1', build: '986.2', sdk: '24A94232', buildID: 'ddfe0592-722c-40e5-af53-e9a53042e944',
  reviewID: '2e3e76c5-e0ee-4874-84f6-5c2ac2f75eda', itemID: 'MmUzZTc2YzUtZTBlZS00ODc0LTg0ZjYtNWMyYWMyZjc1ZWRhfDZ8ODk2ODMyOTc4',
  versionState: 'WAITING_FOR_REVIEW', reviewState: 'WAITING_FOR_REVIEW', items: ['READY_FOR_REVIEW'], releaseType: 'SCHEDULED',
  earliestReleaseDate: '2026-12-14T15:00:00-08:00',
};

test('replaces the sole waiting build only on explicit request and waits for Apple to unlock the version', async () => {
  const { request, writes, db } = fixture(waiting);
  await assert.rejects(submit(request, waiting.build, waiting.sdk, controls));
  assert.equal(writes.length, 0);
  let polls = 0;
  const options = { ...controls, replaceWaiting: true, pause: async () => {
    assert.equal(writes.length, 1);
    if (++polls === 2) Object.assign(db, { reviewState: null, versionState: 'DEVELOPER_REJECTED', items: [] });
  } };
  const result = await submit(request, waiting.build, waiting.sdk, options);
  assert.equal(result.state, 'WAITING_FOR_REVIEW');
  assert.equal(result.selected, waiting.build);
  assert.equal(result.releaseType, 'SCHEDULED');
  assert.equal(result.earliestReleaseDate, waiting.earliestReleaseDate);
  assert.equal(result.submissions.length, 1);
  assert.deepEqual(writes[0][2].attributes, { canceled: true });
  assert.deepEqual(writes[4][2].attributes, { submitted: true });
  await submit(request, waiting.build, waiting.sdk, options);
  assert.equal(writes.length, 5);
});

test('never cancels an unexpected submission or a build in review, and never replaces with an unverified candidate', async () => {
  for (const diff of [{ selected: '937.1' }, { buildID: 'another' }, { reviewID: 'other' }, { itemID: 'other' },
    { reviewState: 'IN_REVIEW' }, { versionState: 'IN_REVIEW' }, { items: ['READY_FOR_REVIEW', 'READY_FOR_REVIEW'] },
    { releaseType: 'MANUAL' }, { releaseType: 'AFTER_APPROVAL' }, { earliestReleaseDate: null },
    { imageState: 'FAILED' }, { reviewState: 'UNRESOLVED_ISSUES', versionState: 'REJECTED' }]) {
    const { request, writes } = fixture({ ...waiting, ...diff });
    await assert.rejects(submit(request, waiting.build, waiting.sdk, { ...controls, replaceWaiting: true }));
    assert.equal(writes.length, 0);
  }
});

test('rechecks the queue before cancellation and stops if review just started', async () => {
  const { request, writes, db } = fixture(waiting);
  const changing = async (...args) => {
    if (args[0].includes('appStoreReviewDetail')) db.reviewState = 'IN_REVIEW';
    return request(...args);
  };
  await assert.rejects(submit(changing, waiting.build, waiting.sdk, { ...controls, replaceWaiting: true }), /Queue changed/);
  assert.equal(writes.length, 0);
});

test('a slow cancellation never sends a second cancellation or prematurely changes the build', async () => {
  const { request, writes } = fixture(waiting);
  await assert.rejects(submit(request, waiting.build, waiting.sdk, { ...controls, replaceWaiting: true }), /editable draft/);
  assert.equal(writes.length, 1);
});
