import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { join, relative } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));
const native = join(root, 'ios_native', 'MIRA');

function matchingTextFiles(directory, extensions) {
  const files = [];
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) files.push(...matchingTextFiles(path, extensions));
    else if (entry.isFile() && extensions.test(entry.name)) files.push(path);
  }
  return files;
}

test('shipping app sources cannot present or call the cash withdrawal and payout setup flows', () => {
  const manifest = readFileSync(join(native, 'Package.swift'), 'utf8');
  assert.doesNotMatch(manifest, /stripe-ios|StripeConnect|StripeIdentity/);
  const sourceFiles = ['AppTarget', 'Sources'].flatMap(dir =>
    matchingTextFiles(join(native, dir), /\.(?:swift|m|mm|cpp|h|plist|strings|xcstrings|storyboard|html|js)$/i));
  const retired = [
    /CaptroWithdrawView|CaptroPayoutOnboardingCoordinator|CaptroSellerIdentityCoordinator|\bquotePayout\b|\bwithdraw\s*\(/,
    /\/creator\/payouts\b|\/commerce\/payout-account\b|\/commerce\/seller-identity\b|\/rewards\/withdrawals\b/i,
    /(?:Button|Label|NavigationLink|navigationTitle|accessibilityLabel)\s*\(\s*"\s*(?:withdraw(?! invitation")|cash[ -]?out|confirm payout)(?:["\s])/i,
  ];
  const matches = sourceFiles.filter(path => {
    const source = readFileSync(path, 'utf8');
    return retired.some(pattern => pattern.test(source));
  });
  assert.deepEqual(matches.map(path => relative(root, path)), []);
});

test('Captro public website has no withdrawal form, link, or client route', () => {
  const site = join(root, 'captro-site');
  const retired = /\/creator\/payouts\b|\/commerce\/payout-account\b|\/rewards\/withdrawals\b|(?:href|action)\s*=\s*["'][^"']*(?:\/withdraw(?:al)?|\/cash-?out|\/payouts?)(?:[/?#"']|$)/i;
  for (const path of matchingTextFiles(site, /(?:\.(?:js|html)|^_redirects)$/i)) {
    assert.doesNotMatch(readFileSync(path, 'utf8'), retired, relative(root, path));
  }
});
