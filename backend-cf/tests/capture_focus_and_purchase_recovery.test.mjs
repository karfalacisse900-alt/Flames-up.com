import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { purchaseFailureMessage } from '../src/purchase-errors.ts';
const native = (path) => readFileSync(new URL('../../ios_native/MIRA/Sources/MIRANative/' + path, import.meta.url), 'utf8');
const viewer = native('Screens/DiscoverNativeView.swift').split('struct StoryViewerNativeView: View')[1];
const focus = native('Components/CaptroCaptureFocusView.swift');
test('capture navigation is capture-by-capture and identifies groups by stable ID', () => {
  assert.match(viewer, /onPrevious: goToPreviousStory/);
  assert.match(viewer, /onNext: goToNextStory/);
  assert.match(viewer, /\$0\.id == activeGroup\.id/);
  assert.doesNotMatch(viewer, /\$0\.userId == activeGroup\.userId/);
  assert.doesNotMatch(viewer, /storyProgressValue|private var storyProgress:/);
  assert.match(viewer, /order\.adjacent\(to: id, forward: forward\)/);
  assert.match(viewer, /else if forward \{ closeStoryViewer\(\) \}/);
  assert.match(viewer, /activeGroupOverride = account/);
  assert.match(viewer, /ForEach\(Array\(order\.owners\.enumerated\(\)\)/);
});
test('only the Story media handles previous/next, holds pause, and own Stories retain Viewers', () => {
  assert.match(focus, /DragGesture\(minimumDistance: 0\)/);
  assert.match(focus, /swipe\.location\.x < width \/ 2 \{ onPrevious\(\) \} else \{ onNext\(\) \}/);
  assert.match(focus, /onHold\(down\)/);
  assert.match(focus, /if y > 110.*onClose\(\)/);
  assert.doesNotMatch(focus, /hidden\.toggle\(\)|AVPlayer|\.pause\(/);
  assert.doesNotMatch(focus + viewer, /Reply privately/);
  assert.match(focus + viewer, /Viewers/);
  assert.match(viewer, /Report/);
});
test('linked details never confuse attachment IDs and post IDs', () => {
  const details = native('Components/CaptroCaptureDetailsSheet.swift');
  assert.match(details, /story\?\.linkedItem\?\.destinationPostID/);
  assert.match(viewer, /openLinkedItem\(currentStory\?\.linkedItem\?\.destinationPostID\)/);
  const links = native('Models/CaptroStoryPresentation.swift');
  assert.match(links, /if let postId, !postId\.isEmpty \{ return postId \}/);
  assert.match(links, /\["post", "moment", "place"\]\.contains\(type\.lowercased\(\)\) && !id\.isEmpty \? id : nil/);
});
test('purchase recovery identifies ownership, inventory and seller setup without fake success', () => {
  assert.match(purchaseFailureMessage('CAPTRO_CREATOR_CANNOT_PURCHASE'), /You own this item/);
  assert.match(purchaseFailureMessage('CAPTRO_ITEM_EXPIRED'), /expired/);
  assert.match(purchaseFailureMessage('CAPTRO_CAPACITY_REACHED'), /no places left/);
  assert.match(purchaseFailureMessage('CAPTRO_PAYOUTS_NOT_READY'), /seller setup/);
  assert.doesNotMatch(purchaseFailureMessage('sk_live_private'), /sk_live_private/);
});
test('Profile restores payment access and invalid checkout has an explicit error', () => {
  assert.match(native('Screens/ProfileChatVerificationStudio.swift'), /accessibilityLabel: "Settings",\s*destination: settingsDestination/);
  assert.match(native('Screens/ProfileChatVerificationStudio.swift'), /private var settingsDestination: some View\s*\{\s*SettingsNativeView\(/);
  assert.match(native('Screens/ProfileChatVerificationStudio.swift'), /navigationDestination\(isPresented: \$openSettingsFromLink\) \{ settingsDestination \}/);
  assert.match(native('Screens/SettingsNativeView.swift'), /title: "Payments & payouts"[\s\S]{0,100}destination: paymentsDestination/);
  assert.match(native('Screens/CaptroPaymentSheetView.swift'), /Secure checkout could not be verified/);
});
