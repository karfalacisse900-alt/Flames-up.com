import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

const worker = readFileSync(new URL('../src/index.ts', import.meta.url), 'utf8');
const native = readFileSync(new URL('../../ios_native/MIRA/Sources/MIRANative/Screens/ConversationNativeView.swift', import.meta.url), 'utf8');
const home = readFileSync(new URL('../../ios_native/MIRA/Sources/MIRANative/Screens/MainFeedView.swift', import.meta.url), 'utf8');

test('club member context remains behind group membership authorization', () => {
  const route = worker.slice(worker.indexOf("api.get('/group-chats/:groupId/messages'"), worker.indexOf("api.post('/group-chats/:groupId/messages'"));
  assert.match(route, /requireGroupMember\(c, groupId, userId\)/);
  assert.match(route, /member_count: members\.length/);
  assert.match(route, /members: memberProfiles/);
  assert.match(route, /active_count: presence \?/);
  assert.match(route, /safeMediaReference\(profile\.avatar_url\)/);
});

test('club room keeps live message transport and only shows supplied activity', () => {
  const header = native.split('private var clubContextHeader: some View')[1].split('private var chatHeader')[0];
  assert.match(header, /chatHeader/);
  assert.doesNotMatch(header, /ClubChatHeader|ClubChatActivityCard|ClubChatMemberStrip/);
  assert.match(header, /pinnedMessage/);
  assert.match(native, /Button\("Members"/);
  assert.match(native, /if let activity = model\.groupInfo\?\.activity/);
  assert.match(native, /\/group-chats\/\\\(groupId\)\/messages/);
  assert.match(native, /ClubChatLinkMessage\(url: link, api: model\.api\)/);
});

test('Home status rail is API-backed, neutral, and masked by fixed controls', () => {
  assert.ok(home.includes('try await model.api.getFresh(isGuest ? "/statuses/public" : "/statuses")'));
  assert.ok(home.includes('if !isGuest, let cached = await MIRAAppCacheStore.shared.loadDiscoverStories()'));
  assert.ok(home.includes('.accessibilityIdentifier("home.fixed.controls")'));
  assert.match(home, /\.clipped\(\)\s*\.accessibilityIdentifier\("home\.story\.rail"\)/);
  const header = home.slice(home.indexOf('private var homeTopBar'), home.indexOf('private func homeStoryAvatar'));
  assert.doesNotMatch(header, /home\.feed\.selector|frame\(width: 96, alignment: \.leading\)/);
  assert.match(header, /home\.create\.post/);
  assert.match(header, /frame\(width: 44, height: 44\)/);
  assert.ok(home.includes('RemoteAvatar(url: url, size: 64)'));
  assert.doesNotMatch(home.slice(home.indexOf('private var homeTopBar'), home.indexOf('private func homeStoryAvatar')), /linearGradient|AngularGradient|rainbow/i);
});
