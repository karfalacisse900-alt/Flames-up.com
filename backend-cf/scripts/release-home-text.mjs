import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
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
  'backend-cf/wrangler.toml',
], 'Only the reviewed Home publishing and feed source may change');
const oldConfig = git('show', baseline + ':backend-cf/wrangler.toml');
const currentConfig = readFileSync(root + '/backend-cf/wrangler.toml', 'utf8').replace(/\r\n/g, '\n').trim();
const absentFromLive = [
  'CLOUDFLARE_IMAGE_TRANSFORMS_ENABLED',
  'CLOUDFLARE_IMAGE_TRANSFORM_BASE_URL',
  'MEDIA_BACKUP_MAX_VIDEO_BYTES',
  'APP_STORE_BUNDLE_ID',
];
const [configPrefix, productionConfig] = oldConfig.split('[env.production.vars]\n');
assert.ok(productionConfig, 'Production config missing');
let expectedConfig = productionConfig;
for (const name of absentFromLive) {
  const line = new RegExp(`^${name} = .*\\n`, 'm');
  assert.match(expectedConfig, line);
  expectedConfig = expectedConfig.replace(line, '');
}
assert.equal(currentConfig, (configPrefix + '[env.production.vars]\n' + expectedConfig).trim(),
  'Production config may only omit the four bindings absent from the live Worker');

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
const settings = await read('/settings');
const bindings = settings.bindings || [];
const names = new Set(bindings.map(({ name }) => name));
assert.equal(bindings.filter(({ type }) => type === 'secret_text' || type === 'plain_text').length, 64,
  'Production variable count changed');
assert.ok(absentFromLive.every((name) => !names.has(name)),
  'A removed config variable now exists in production');
const configuredNames = currentConfig.split('[env.production.vars]\n')[1].split('\n[')[0]
  .split('\n').map((line) => line.match(/^([A-Z][A-Z0-9_]*) = /)?.[1]).filter(Boolean);
assert.ok(configuredNames.every((name) => names.has(name)),
  'Config contains a variable absent from production');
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
