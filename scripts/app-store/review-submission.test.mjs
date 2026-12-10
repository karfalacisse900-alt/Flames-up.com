import test from 'node:test';
import assert from 'node:assert/strict';
import { inspect, submit } from './review-submission.mjs';

const versionID = '2c9fde3d-7976-45ce-b950-656a3eb5a5f6';
const candidate = '999.1', sdk = '24A123';
const controls = { pause: async () => {}, report: () => {} };
function fixture(overrides = {}) {
  const db = { versionState: 'REJECTED', selected: '908.1', reviewState: 'UNRESOLVED_ISSUES',
    items: ['REJECTED'], audience: 'APP_STORE_ELIGIBLE', imageState: 'COMPLETE', sdk, ...overrides };
  const writes = [];
  async function request(path, method = 'GET', data) {
    const endpoint = path.split('?')[0];
    if (method !== 'GET') {
      writes.push([endpoint, method, data]);
      if (endpoint.endsWith('/relationships/build')) {
        assert.equal(data.id, 'build-id');
        db.selected = candidate;
      } else if (endpoint === 'reviewSubmissions') {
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
    const version = { id: versionID, attributes: { platform: 'IOS', versionString: '1.0.1', releaseType: 'MANUAL', appStoreState: db.versionState } };
    switch (endpoint) {
      case 'apps': return { data: [{ id: '6777888591', attributes: { bundleId: 'com.captro.app' } }] };
      case 'apps/6777888591/appStoreVersions': return { data: [version] };
      case 'appStoreVersions/' + versionID: return { data: version };
      case 'appStoreVersions/' + versionID + '/build': return { data: { attributes: { version: db.selected } } };
      case 'apps/6777888591/reviewSubmissions': return { data: db.reviewState ? [{ id: 'review', attributes: { state: db.reviewState } }] : [] };
      case 'reviewSubmissions/review/items': return { data: db.items.map((state, i) => ({ id: 'item' + i, attributes: { state },
        relationships: i ? {} : { appStoreVersion: { data: { id: versionID } } } })) };
      case 'builds': return { data: [{ id: 'build-id', attributes: { version: candidate, expired: false,
        processingState: 'VALID', usesNonExemptEncryption: false, buildAudienceType: db.audience } }],
        included: [{ type: 'buildBundles', attributes: { bundleId: 'com.captro.app', sdkBuild: db.sdk } }] };
      case 'apps/6777888591/buildUploads': return { data: db.missingUpload ? [] : [{ attributes: { platform: 'IOS',
        cfBundleShortVersionString: '1.0.1', cfBundleVersion: candidate, state: { state: 'COMPLETE', warnings: db.warnings ?? [] } } }] };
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
