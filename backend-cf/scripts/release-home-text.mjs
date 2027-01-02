import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const baseline = 'd4b6fd5e681232c91991771d1f57c441c85055b7';
const root = fileURLToPath(new URL('../..', import.meta.url));
const git = (...args) => execFileSync('git', ['-C', root, ...args], { encoding: 'utf8' }).trim();
const changed = git('diff', '--name-only', baseline, 'HEAD', '--',
  'backend-cf/src', 'backend-cf/wrangler.toml', 'backend-cf/package.json',
  'backend-cf/package-lock.json', 'supabase/migrations').split('\n');
assert.deepEqual(changed, [
  'backend-cf/src/home-posts.ts',
  'backend-cf/src/index.ts',
  'backend-cf/src/retired-posting.ts',
], 'Only the reviewed Home publishing and feed source may change');

const { CLOUDFLARE_ACCOUNT_ID: account, CLOUDFLARE_API_TOKEN: token } = process.env;
assert.equal(account, '2ca88b3551321681a5f9434814f38ec8');
assert.ok(token, 'Cloudflare credential unavailable');
const base = `https://api.cloudflare.com/client/v4/accounts/${account}/workers/scripts/flames-up-api`;
async function read(path) {
  const response = await fetch(base + path, {
    headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(20_000),
  });
  assert.equal(response.status, 200, `Cloudflare ${path} lookup failed`);
  const body = await response.json();
  assert.equal(body.success, true);
  return body.result;
}
const deployment = (await read('/deployments')).deployments[0];
assert.equal(deployment.versions.length, 1);
assert.equal(deployment.versions[0].percentage, 100);
const version = deployment.versions[0].version_id;
const metadata = await read('/versions/' + version);
if (process.argv.includes('--inspect-bindings')) {
  const settings = await read('/settings');
  const bindings = (settings.bindings || []).map(({ name, type }) => ({ name, type }));
  console.log(JSON.stringify({ bindingCount: bindings.length, bindings }));
}
const message = metadata.annotations?.['workers/message'] || '';
const source = message.match(/[a-f0-9]{40}$/)?.[0];
assert.ok(source, 'Deployed source annotation missing');
if (process.argv.includes('--after')) {
  assert.equal(source, process.env.GITHUB_SHA, 'Wrong source deployed');
} else {
  assert.equal(source, baseline, 'Production Worker changed since the reviewed baseline');
  if (process.env.EXPECTED_VERSION) assert.equal(version, process.env.EXPECTED_VERSION);
}
console.log(JSON.stringify({ version, source, scope: 'Home text posts; no schema or secret change' }));
