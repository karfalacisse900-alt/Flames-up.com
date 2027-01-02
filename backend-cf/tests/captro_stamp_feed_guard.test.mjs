import {homeMediaPresentation} from "./helpers/home-media-presentation.mjs";
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const readIOS = (path) => readFileSync(
  new URL(`../../ios_native/MIRA/Sources/MIRANative/${path}`, import.meta.url),
  'utf8',
);

const rootView = readIOS('App/MIRANativeRootView.swift');
const mainFeed = readIOS('Screens/MainFeedView.swift');
const postView = readIOS('Screens/CaptroFeedPostView.swift');
const mediaPager = readIOS('Screens/CaptroFeedMediaPager.swift');
const stamps = readIOS('Screens/CaptroFeedPostOverlays.swift');
const editorialCard = readIOS('Components/CaptroEditorialOverlayCard.swift');
const mediaStamp = readIOS('Components/CaptroFeedMediaStamp.swift');
const composer = readIOS('Screens/NotificationLibrarySearchCreateViews.swift');
const mediaSizing = readIOS('Components/MIRAComponents.swift');
const mediaModels = readIOS('Models/MIRAModels.swift');
const mediaUpload = readIOS('Services/MIRAMediaUploadService.swift');
const mediaEditor = readIOS('Services/MIRANativeMediaEditor.swift');
const mediaEditorView = readIOS('Screens/MIRANativeMediaEditorView.swift');
const worker = readFileSync(new URL('../src/index.ts', import.meta.url), 'utf8');

test('guest Home reads only the public feed and keeps an isolated cache', () => {
  assert.match(rootView, /isGuest: authSession\.isGuest/);
  assert.match(mainFeed, /private let publicFeedCacheKey = "native\.main\.public\.feed\.v1"/);
  assert.match(mainFeed, /func configureGuestMode\(_ isGuest: Bool\)/);
  assert.match(mainFeed, /let endpoint = isGuestFeedMode \? "\/posts\/world-board" : "\/posts\/feed"/);
  assert.match(mainFeed, /pagination=v2&limit=/);
  assert.match(mainFeed, /showsFeedControls: false/);
  assert.match(mainFeed, /canFollowAuthor: !isGuest/);
});

test('Home post uses an author header and a caption beneath the media', () => {
  assert.match(postView, /CaptroMediaPager\(/);
  assert.match(postView, /homeHeader\s*if !post\.feedMediaURLs\.isEmpty \{\s*mediaPager\s*\}\s*if let caption = homeCaption/);
  assert.match(postView, /RemoteAvatar\(url: post\.userProfileImage, size: 32\)/);
  assert.match(postView, /CaptroFavoriteButton\(post: post, api: api\)/);
  assert.doesNotMatch(postView, /CaptroExpandableCaption/);
  assert.doesNotMatch(postView, /CaptroLocationRow/);
  assert.doesNotMatch(mediaPager.slice(mediaPager.indexOf('private func mediaView'), mediaPager.indexOf('#if DEBUG', mediaPager.indexOf('private func mediaView'))), /feedStamp\(stamp\)/);
  assert.doesNotMatch(mediaPager, /CaptroPostStamp\(/);
  assert.doesNotMatch(mediaPager, /CaptroGuideOverlay|CaptroCapturedStamp/);
});

test('Home keeps one compact white overlay with an optional caption and bounded creator row', () => {
  assert.match(mediaStamp, /caption = coverOnly \|\| text\.isEmpty \? nil : text/);
  assert.match(mediaStamp, /if let caption = stamp\.caption \{\s*Text\(caption\)[\s\S]*?\.lineLimit\(1\)\s*\.truncationMode\(\.tail\)/);
  assert.match(mediaStamp, /username = post\.detailCreatorHandle/);
  assert.match(mediaStamp, /max\(textWidth, footer\)/);
  assert.match(mediaStamp, /let coverOnly = post\.isCoverPost \|\| post\.mediaWriting\(at: 0\)\?\.showsStamp == false/);
  assert.match(mediaStamp, /placement = coverOnly && inlineSound == nil \? \.hidden : \.overlay/);
  assert.match(mediaStamp, /Rectangle\(\)\.fill\(\.white\)/);
  assert.match(mediaStamp, /Rectangle\(\)\.strokeBorder\(\.black, lineWidth: 1\)/);
  assert.doesNotMatch(mediaPager + mediaStamp, /belowSound|belowMedia|\.placement == \.below/);
});

test('Home filters media presentation while retaining stored structured posts and raw pagination', () => {
  assert.doesNotMatch(mainFeed, /photoFeedPosts/);
  homeMediaPresentation(mainFeed);
  assert.match(mainFeed, /startsNewOrder \? await sortedByNativeScore\(loaded\) : loaded/);
  assert.match(mainFeed, /CaptroFeedReconciliation\.background\(existing: posts, fresh: loaded\)/);
  assert.match(mainFeed, /CaptroFeedFormatMixer\.mix\(rankedPosts\)/);
  assert.match(mainFeed, /if post\.feedMediaURLs\.isEmpty \{ return 2 \}/);
  assert.match(mainFeed, /page = try await fetchFeedPage\(skip: skip, continuing: true\)/);
  assert.match(mainFeed, /let loaded = page\.posts/);
  assert.match(mainFeed, /ForEach\(displayedPosts, id: \\.id\)/);
  assert.match(postView, /homeHeader\s*if !post\.feedMediaURLs\.isEmpty \{\s*mediaPager\s*\}\s*if let caption = homeCaption/);

  const readStart = worker.indexOf('async function supabaseReadVisiblePosts');
  const readEnd = worker.indexOf('function postgrestInFilter', readStart);
  const readVisiblePosts = worker.slice(readStart, readEnd);
  assert.ok(readStart >= 0 && readEnd > readStart);
  assert.match(readVisiblePosts, /const photoOnly = options\.photoOnly === true \|\| isDiscoverQuery/);
  assert.match(readVisiblePosts, /ordered\.filter\(post => discoverableListing\(post\)\)/);
  assert.match(readVisiblePosts, /photoOnly \? feedPhotoPostsOnly\(visible\) : visible/);

  const homeStart = worker.indexOf("api.get('/posts/feed'");
  const homeEnd = worker.indexOf("api.get('/posts/world-board'", homeStart);
  const homeRoute = worker.slice(homeStart, homeEnd);
  assert.ok(homeStart >= 0 && homeEnd > homeStart);
  assert.doesNotMatch(homeRoute, /photoOnly:\s*true/);
});

test('Event, Meetup and Deal use one restrained listing hierarchy without changing Moment', () => {
  const listing = editorialCard.slice(
    editorialCard.indexOf('private var listingCard'),
    editorialCard.indexOf('private var legacyCard'),
  );
  const fields = ['content.headline', 'content.scheduleText', 'content.priceText',
    'content.locationText', 'content.summaryText'];
  let previous = -1;
  for (const field of fields) {
    const position = listing.indexOf(field);
    assert.ok(position > previous, field + ' must follow the editorial hierarchy');
    previous = position;
  }
  assert.match(editorialCard, /if \[\.event, \.meetup, \.deal\]\.contains\(content\.type\)/);
  assert.match(editorialCard, /else \{\s*legacyCard/);
  assert.match(listing, /MIRATheme\.Color\.forest/);
  assert.match(listing, /MIRATheme\.Color\.surface/);
  assert.doesNotMatch(listing, /Color\.white|Color\.black/);
  assert.doesNotMatch(listing, /chipPink|LinearGradient|\.shadow\(/);
  const adapter = readIOS('Models/CaptroEditorialCardAdapter.swift');
  assert.match(adapter, /commerce\?\.scheduleLabel/);
  assert.match(adapter, /commerce\?\.listingPrice/);
  assert.match(adapter, /redemptionRules/);
  assert.match(adapter, /Full qualifying conditions in details/);
});
test('Home keeps cover writing while details omit it and duplicate captions', () => {
  const detail = readIOS('Screens/CaptroPostDetailSections.swift');
  const commerce = readIOS('Screens/CaptroCommerceDetailViews.swift');
  const adapter = readIOS('Models/CaptroEditorialCardAdapter.swift');
  const momentDetail = detail.slice(detail.indexOf('private var regularPost'), detail.indexOf('private var eventPost'));
  assert.match(momentDetail, /CaptroEditorialOverlayCard\(content: regularStampContent/);
  assert.match(momentDetail, /expanded: true, showsProfileRow: false/);
  assert.match(momentDetail, /if post\.captroStampKind != \.social/);
  assert.match(detail, /fullDescription[\s\S]*?Group \{/);
  const detailsPager = readIOS('Screens/PostDetailNativeView.swift');
  const postDetails = readIOS('Models/CaptroPostDetails.swift');
  assert.match(mediaPager, /writing: post\.mediaWriting\(at: index\)/);
  assert.match(detailsPager, /CaptroPostMediaView\(/);
  assert.match(detailsPager, /writing: nil/);
  assert.doesNotMatch(detailsPager, /writing: post\.mediaWriting/);
  assert.match(postDetails, /guard !text\.isEmpty else \{ return false \}/);
  assert.match(postDetails, /return repeatsCoverWriting\(value\) \? "" : value/);
  assert.match(momentDetail, /!post\.repeatsCoverWriting\(title\)/);
  assert.match(detail, /if !post\.detailCaption\.isEmpty \{\s*Text\(post\.detailCaption\)/);
  assert.doesNotMatch(commerce, /CaptroEditorialOverlayCard\(/);
  assert.match(postView, /private var homeCaption: String\?/);
  assert.match(postView, /if let caption = homeCaption \{\s*homeCaptionView\(caption\)/);
  assert.match(postView, /homeHeader\s*if !post\.feedMediaURLs\.isEmpty \{\s*mediaPager\s*\}\s*if let caption = homeCaption/);
  assert.doesNotMatch(adapter, /captroTextOnlyCardContent/);
});

test('Home music stamp opens Sound from the creator row and keeps playback separate', () => {
  assert.match(editorialCard, /content\.type == \.moment/);
  assert.match(editorialCard, /!condensed \|\| content\.type == \.moment \|\| expanded/);
  assert.match(postView, /CaptroStampAudio\(post: post, api: api, isActive:/);
  assert.match(mediaStamp, /if let title = stamp\.inlineSound \{\s*CaptroSoundLabel\(title: title, size: stamp\.soundSize, width: stamp\.soundWidth, open: onSound\)/);
  assert.match(mediaStamp, /inlineSound = post\.hasAudio \? post\.audioDisplayTitle \?\? "Music" : nil/);
  assert.doesNotMatch(mediaPager, /CaptroSoundLabel\(/, 'Song belongs inside the stamp, never in a separate row');
  assert.match(mediaPager, /\.sheet\(isPresented: \$showsSound\) \{ CaptroSoundSheet\(post: post, api: api\)/);
  assert.doesNotMatch(mediaPager, /CaptroStampAudio\(/);
  const audio = readIOS('Components/CaptroStampAudio.swift');
  const songLabel = audio.slice(audio.indexOf('struct CaptroSoundLabel:'), audio.indexOf('struct CaptroSoundSheet:'));
  assert.match(songLabel, /Button\(action: open\)[\s\S]*?Image\(systemName: "opticaldisc"\)[\s\S]*?Text\(title\)\.lineLimit\(1\)\.truncationMode\(\.tail\)/);
  assert.match(songLabel, /\.frame\(minHeight: 44\)/);
  assert.doesNotMatch(audio, /CaptroCompactVoicePlayer|CaptroVoicePlaybackCenter/);
  assert.match(audio, /music\/audius\/stream/);
  const profile = readIOS('Screens/ProfileChatVerificationStudio.swift');
  assert.doesNotMatch(profile, /ProfileToolbarDestinationButton\(destination: \.bookmarks/);
});

test('Home preview omits the separate creator and location header', () => {
  const contentStart = postView.indexOf('private var postContent');
  const contentEnd = postView.indexOf('@ViewBuilder', contentStart);
  const content = postView.slice(contentStart, contentEnd);
  assert.ok(contentStart >= 0 && contentEnd > contentStart);
  assert.doesNotMatch(content, /CaptroAuthorHeader|captroFeedHeaderLocation/);
});

test('Home post is a full-width feed section without an outer card', () => {
  const postBodyStart = postView.indexOf('var body: some View');
  const postBodyEnd = postView.indexOf('private var mediaSize');
  const postBody = postView.slice(postBodyStart, postBodyEnd);

  assert.ok(postBodyStart >= 0 && postBodyEnd > postBodyStart);
  assert.match(postBody, /\.frame\(maxWidth: \.infinity, alignment: \.topLeading\)/);
  assert.doesNotMatch(postBody, /pageSize|UIScreen\.main\.bounds|frame\(.*height:.*viewport/);
  assert.doesNotMatch(postBody, /\.background\(MIRATheme\.Color\.surface\)/);
  assert.doesNotMatch(postBody, /\.clipShape\(RoundedRectangle|\.cornerRadius\(|\.shadow\(/);
  assert.doesNotMatch(mainFeed, /\.scrollTargetBehavior\(\.paging\)|horizontalPostPager/);
  assert.doesNotMatch(mainFeed, /\.scrollPosition\(id: \$selectedPostID/);
  assert.match(mainFeed, /CaptroFeedViewportMarker/);
  assert.match(postView, /showsCoverMediaOnly: false/);
  assert.match(mainFeed, /LazyVStack\(spacing: 0\)/);
  assert.match(mainFeed, /contentMargins\(\.bottom, 12, for: \.scrollContent\)/);
  assert.doesNotMatch(mainFeed, /ignoresSafeArea\(\.container, edges: \.bottom\)/);
});

test('Home and Details share a stable crop transform; fullscreen preserves originals', () => {
  assert.match(mediaPager, /post\.homeMediaSize\(at: selectedMediaIndex, width: 1\)\.height/);
  assert.doesNotMatch(mediaPager, /measuredCoverHeightToWidthRatio|onMeasuredRatio:/);
  assert.match(mediaPager, /\.aspectRatio\(CGSize\(width: 1, height: mediaHeightToWidthRatio\), contentMode: \.fit\)/);
  assert.doesNotMatch(mediaPager, /CaptroNaturalMediaLayout/);
  assert.doesNotMatch(mediaPager, /\.aspectRatio\(4\.0 \/ 5\.0/);
  assert.match(mediaPager, /contentMode: \.fit/);
  // Fill moved into the shared source/crop renderer; do not require a second
  // independent crop policy in the pager. Details uses the same stored framing;
  // only deliberate full-screen viewing fits the complete original.
  assert.match(mediaPager, /CaptroPostMediaView\(url: url, geometry: post\.homeMediaGeometry\(at: index\)/);
  const sharedMedia = readIOS('Components/CaptroPostMediaView.swift');
  assert.match(sharedMedia, /geometry\.sourceRect\(in: viewport\)/);
  assert.match(sharedMedia, /contentMode: geometry\.version == 2 && !isVideo \? \.fit : \.fill/);
  assert.match(sharedMedia, /\.offset\(x: source\.minX, y: source\.minY\)/);
  const details = readIOS('Screens/PostDetailNativeView.swift');
  assert.match(details, /CaptroPostMediaView\(url: url, geometry: mediaSnapshot\.geometry\(post: post, index: index\)/);
  assert.match(details, /CaptroFullscreenMediaViewer\(urls: urls, post: post, initialIndex: selectedIndex, api: api, muted: \$isMuted\)/);
  assert.match(readIOS('Screens/CaptroFullscreenMediaViewer.swift'), /contentMode: \.fit/);
  assert.doesNotMatch(mediaPager, /min\(max\(ratio/);
  const mediaBranchStart = postView.indexOf('if !post.feedMediaURLs.isEmpty');
  const mediaBranchEnd = postView.indexOf('homeCaptionView(caption)', mediaBranchStart);
  const mediaBranch = postView.slice(mediaBranchStart, mediaBranchEnd);
  assert.ok(mediaBranchStart >= 0 && mediaBranchEnd > mediaBranchStart);
  assert.match(mediaBranch, /mediaPager/);
  assert.match(postView, /pager\.frame\(width: mediaSize\.width, height: mediaSize\.height\)/);
  assert.match(mediaPager, /mediaLayers\(stamp: stamp\)\.frame\(width: frameSize\.width, height: frameSize\.height\)/);
  assert.doesNotMatch(mediaBranch, /\.padding\(\.horizontal|mediaHorizontalMargin|RoundedRectangle|cornerRadius/);

  const pagerBodyStart = mediaPager.indexOf('var body: some View');
  const pagerBodyEnd = mediaPager.indexOf('@ViewBuilder');
  const pagerBody = mediaPager.slice(pagerBodyStart, pagerBodyEnd);
  assert.ok(pagerBodyStart >= 0 && pagerBodyEnd > pagerBodyStart);
  assert.doesNotMatch(pagerBody, /\.clipped\(\)/, 'Real stamp continuation must not be clipped to media');
  assert.match(mediaPager, /mediaLayers\(stamp: stamp\)\.frame\(width: frameSize\.width, height: frameSize\.height\)\.clipped\(\)/);
  assert.doesNotMatch(pagerBody, /RoundedRectangle|mediaPlaceholder|cornerRadius/);

  const screenWidth = 390;
  const mediaWidth = screenWidth;
  assert.equal(mediaWidth / screenWidth, 1);
  assert.equal(Math.round(mediaWidth * (3 / 4)), 293);
  assert.equal(Math.round(mediaWidth * (1536 / 999)), 600);
  assert.equal(Math.round(mediaWidth * (5 / 4)), 488);
  assert.equal(Math.round(mediaWidth * (4 / 3)), 520);
  assert.equal(Math.round(mediaWidth), 390);

  const swiftRatioStart = mediaModels.indexOf('public enum MIRASupportedPostAspectRatio');
  const swiftRatioEnd = mediaModels.indexOf('public struct MIRAMediaDimension', swiftRatioStart);
  const swiftRatios = mediaModels.slice(swiftRatioStart, swiftRatioEnd);
  assert.ok(swiftRatioStart >= 0 && swiftRatioEnd > swiftRatioStart);
  const expectedRatios = ['16:9', '4:3', '0.65:1', '4:5', '3:4', '1:1'];
  const swiftRatioValues = [...swiftRatios.matchAll(/case\s+\w+\s*=\s*"([^"]+)"/g)].map((match) => match[1]);
  assert.deepEqual(swiftRatioValues, expectedRatios);
  assert.doesNotMatch(swiftRatios, /2:3|1620/);

  const workerRatioStart = worker.indexOf('const SUPPORTED_FEED_MEDIA_RATIOS');
  const workerRatioEnd = worker.indexOf('function supportedFeedMediaVariant', workerRatioStart);
  const workerRatios = worker.slice(workerRatioStart, workerRatioEnd);
  assert.ok(workerRatioStart >= 0 && workerRatioEnd > workerRatioStart);
  const workerRatioValues = [...workerRatios.matchAll(/format:\s*'([^']+)'/g)].map((match) => match[1]);
  assert.deepEqual(workerRatioValues, expectedRatios);
  assert.match(workerRatios, /'4:3'[\s\S]*?1440[\s\S]*?1080/);
  assert.match(workerRatios, /'16:9'[\s\S]*?1920[\s\S]*?1080/);
  assert.match(workerRatios, /'0\.65:1'[\s\S]*?999[\s\S]*?1536/);
  assert.match(workerRatios, /'4:5'[\s\S]*?1080[\s\S]*?1350/);
  assert.match(workerRatios, /'3:4'[\s\S]*?1080[\s\S]*?1440/);
  assert.match(workerRatios, /'1:1'[\s\S]*?1080[\s\S]*?1080/);
  assert.doesNotMatch(workerRatios, /'2:3'|1620/);
  assert.match(mediaSizing, /supportedPostHeightToWidthRatios:[\s\S]*?feedWideLandscapeRatio[\s\S]*?feedLandscapeRatio[\s\S]*?feedTallPortraitRatio[\s\S]*?feedShortPortraitRatio[\s\S]*?feedPreviewRatio[\s\S]*?feedSquareRatio/);
  assert.match(mediaModels, /public var heightToWidthRatio:[\s\S]*?originalWidth[\s\S]*?MIRASupportedPostAspectRatio\.from\(format: format\)/);
  assert.match(worker, /const explicit = SUPPORTED_FEED_MEDIA_RATIOS\.find[\s\S]*?if \(explicit\) return explicit;/);
});

test('media canvas keeps the first slide frame stable and fits extreme height without a More row', () => {
  const sizing = postView.slice(postView.indexOf('private var mediaSize:'), postView.indexOf('private struct CaptroStructuredFeedCard'));
  assert.match(sizing, /post\.homeMediaSize\(at: selectedMediaIndex\.wrappedValue, width: feedWidth\)/);
  assert.doesNotMatch(sizing, /ratios\[selectedMediaIndex\]/);
  assert.match(sizing, /post\.homeMediaSize\(at: selectedMediaIndex\.wrappedValue, width: feedWidth\)/);
  assert.doesNotMatch(sizing, /UIScreen\.main\.bounds\.height/);
  assert.doesNotMatch(postView, /showsMoreButton|Button\("More"|fixedVerticalContent/);
  assert.doesNotMatch(sizing, /availableMediaHeight\s*\/|min\(pageSize\.width/);
  assert.match(postView, /frameSize: mediaSize/);
  const fixedFrame = mediaPager.slice(mediaPager.indexOf('if let frameSize {'), mediaPager.indexOf('} else {', mediaPager.indexOf('if let frameSize {')));
  assert.match(fixedFrame, /mediaLayers\(stamp: stamp\)\.frame\(width: frameSize\.width, height: frameSize\.height\)/);
  assert.doesNotMatch(fixedFrame, /aspectRatio|padding|cornerRadius/);
  assert.match(mainFeed, /feedContent\(size: feedProxy\.size, bottomInset: feedProxy\.safeAreaInsets\.bottom\)/);
});

test('Captro uses a purpose-built family of stamp types and actions', () => {
  for (const kind of ['social', 'place', 'club', 'group', 'meetup', 'event', 'deal', 'localOffer']) {
    assert.match(stamps, new RegExp(`case ${kind}(?:\\s|\\s*=)`));
  }
  assert.match(stamps, /case \.club, \.meetup: return "JOIN"/);
  assert.match(stamps, /case \.event: return "ATTEND"/);
  assert.match(stamps, /case \.deal, \.localOffer: return "CLAIM"/);
  assert.match(stamps, /case \.group: return "ACCESS"/);
  assert.match(editorialCard, /Button\(action: onOpen\)/);
  assert.doesNotMatch(editorialCard, /Button\(action: onAction\)|Button\(action: onSave\)/);
  assert.doesNotMatch(stamps, /LinearGradient|Material|ultraThinMaterial/);
  assert.doesNotMatch(mediaPager, /feedStamp\(lines:|min\(280, max\(68/);
  assert.match(mediaStamp, /CaptroHomeStampTextBudget\.compactWidth/);
  assert.doesNotMatch(mediaStamp, /"Read more"|"Show less"|"More"|reading\.expanded\.toggle/);
  assert.match(mediaStamp, /mediaWidth - leadingInset\(width: mediaWidth\) - 14 - 44 - 8/);
  assert.match(mainFeed, /rowState: rowStates\.state\(for: post.id\)/);
  assert.match(postView, /stampReading: \$rowState\.stampReading/);
  assert.doesNotMatch(mainFeed, /@State[^\n]*stampReadingStates/);
  assert.match(editorialCard, /mediaWidth \* 0\.73/);
  assert.doesNotMatch(composer, /Picker\("Paper style"/);
});

test('holding the Home stamp temporarily reveals the unobstructed photo', () => {
  assert.match(mediaPager, /@State private var isHoldingStamp = false/);
  assert.match(mediaPager, /gesture\.minimumPressDuration = 0\.25/);
  assert.match(mediaPager, /gesture\.allowableMovement = 10/);
  assert.match(mediaPager, /gesture\.cancelsTouchesInView = false/);
  assert.doesNotMatch(mediaPager, /\.sequenced\(before: DragGesture/);
  assert.match(mediaPager, /gesture\.state == \.began \|\| gesture\.state == \.changed/);
  assert.match(
    mediaPager,
    /\.opacity\(isHoldingStamp \? 0 : 1\)[\s\S]*?\.animation\(stampPeekAnimation, value: isHoldingStamp\)/,
  );
  const visibleStamp = mediaPager.slice(mediaPager.indexOf('private func feedStamp('), mediaPager.indexOf('private var stampPeekAnimation'));
  assert.match(visibleStamp, /CaptroStampPeekGesture\(isHolding: \$isHoldingStamp\)/);
  assert.doesNotMatch(mediaPager.slice(mediaPager.indexOf('private func mediaView'), mediaPager.indexOf('#if DEBUG', mediaPager.indexOf('private func mediaView'))), /feedStamp\(stamp\)/);
  assert.doesNotMatch(
    mediaPager,
    /\.frame\(width: proxy\.size\.width, height: proxy\.size\.height\)\s*\.simultaneousGesture\(stampPeekGesture\)/,
  );
  assert.doesNotMatch(mediaPager, /\.allowsHitTesting\(!isHoldingStamp\)/);
  assert.match(mediaPager, /\.onTapGesture\(perform: handleMediaTap\)/);
  assert.match(mediaPager, /private func handleMediaTap\(\) \{\s*guard !suppressTapAfterStampPeek/);
  assert.match(mediaPager, /\.easeOut\(duration: 0\.20\)/);
  assert.match(mediaPager, /\.easeInOut\(duration: 0\.24\)/);
  assert.match(mediaPager, /guard !suppressTapAfterStampPeek else \{ return \}/);
  assert.doesNotMatch(mediaPager, /if !isHoldingStamp \{[\s\S]*CaptroPostStamp/);
});

test('Home keeps the header outside carousel pages and sound available on later slides', () => {
  assert.match(mediaPager, /ScrollView\(\.horizontal\)[\s\S]*?mediaView\(url: slide\.url, index: slide\.index, stamp: stamp\)/);
  assert.match(postView, /homeHeader/);
  assert.match(postView, /showsSound: \$showsSound/);
  assert.match(mediaPager, /let stamp = stampLayout\(in: frameSize\)/);
  assert.doesNotMatch(mediaStamp, /DragGesture|highPriorityGesture/);
});

test('Home carousel locks each touch to horizontal or vertical intent', () => {
  assert.match(mediaPager, /CaptroCarouselDirectionGateInstaller\(\)/);
  assert.match(mediaPager, /CaptroVerticalIntentGestureRecognizer\(threshold: 10\)/);
  assert.match(mediaPager, /axis == \.vertical \? \.began : \.failed/);
  const directionRecognizer = mediaPager.slice(mediaPager.indexOf('class CaptroVerticalIntentGestureRecognizer'), mediaPager.indexOf('struct CaptroCarouselCounter'));
  assert.match(directionRecognizer, /initialPoint = touch\.location\(in: nil\)/);
  assert.match(directionRecognizer, /let point = touch\.location\(in: nil\)/);
  assert.match(mediaPager, /panGestureRecognizer\.require\(toFail: directionGate\)/);
  assert.match(mediaPager, /scrollView\.isDirectionalLockEnabled = true/);
  assert.match(mediaPager, /shouldRecognizeSimultaneouslyWith/);
  assert.match(mediaPager, /cancelsTouchesInView = false/);
  assert.doesNotMatch(mediaPager, /highPriorityGesture/);
});

test('composer reuses structured forms while Tea owns the eligible activity choices', () => {
  assert.match(composer, /@State private var draft = CaptroCompositionDraft/);
  assert.match(composer, /creationIntent: draft\.submittedIntent/);
  assert.match(composer, /stampType: hasSelectedStamp \? selectedStampKind\.rawValue : nil/);
  assert.match(composer, /postType: selectedStampKind\.backendPostType/);
  assert.doesNotMatch(composer, /More ways to create|stampChoiceRows/);
  const tea = readIOS('Screens/CaptroTeaView.swift');
  assert.match(tea, /activityChoices = \[\.club, \.meetup\]\.filter/);
  assert.match(tea, /structuredTypes\.contains\("open_call"\)/);
  assert.doesNotMatch(tea, /Post a Deal|Create a Deal/);
  assert.doesNotMatch(tea.slice(tea.indexOf('struct CaptroTeaRow:'),tea.indexOf('struct TeaIcon:')), /CaptroInterestButton/);
  assert.match(tea, /ForEach\(CaptroNotesFilter\.tabs/);
  assert.doesNotMatch(tea, /CaptroMeetView|"Meet"/);
  assert.match(readIOS('Models/CaptroNotesFilter.swift'), /tabs: \[Self\] = \[\.all, \.clubs, \.openCalls, \.meetups\]/);
  assert.doesNotMatch(mediaUpload, /case meet\b|\.meet\b/);
  assert.doesNotMatch(tea, /"Events"|"Create an Event"/);
  assert.match(composer, /creationCapabilities\?\.structuredTypes\.contains/);
  assert.match(composer, /if activityType == nil \{ homePostFields \} else \{ activityFields \}/);
});

test('single-preview creation preserves native mixed-media picking and original proportions', () => {
  const card = composer.slice(composer.indexOf('private var homePostFields:'), composer.indexOf('private var nameLabel:'));
  assert.match(card, /CaptroCompositionTextView\(text: \$draft\.bodyText/);
  assert.match(card, /TabView\(selection: \$writingMediaIndex\)/);
  assert.doesNotMatch(card, /TextField\(|TextEditor\(|CaptroEditorialOverlayCard/);
  assert.match(composer, /photosPicker\([\s\S]*?matching: \.any\(of: \[\.images, \.videos\]\)/);
  assert.match(composer, /CaptroPickedMediaPreview\(media: item/);
  assert.match(composer, /if next\.kind == \.video, let ratio/);
  assert.match(composer, /CaptroComposerMediaHandoff\.merge\(existing: mediaItems, incoming: prepared\)/);
  assert.match(composer, /var dimensions = await item\.postMediaDimension\(\)/);
  assert.match(composer, /dimensions\.framing\?\.mediaId = MIRAPost\.mediaIdentity\(upload\.url\)/);
  assert.match(composer, /mediaDimensions\.append\(dimensions\)/);
  assert.match(mediaUpload, /if target == \.feedPost \{[\s\S]*?dimensions = await media\.postMediaDimension\(\)/);
  assert.match(mediaEditorView, /case \.post:[\s\S]*?return \[\]/);
});

test('composer exposes quiet tools, native actions, and no Post category', () => {
  const canvas = composer.slice(composer.indexOf('private var mediaFirstPage:'), composer.indexOf('private var audiencePicker:'));
  assert.match(canvas, /safeAreaInset\(edge: \.bottom[\s\S]+mediaTool\("Gallery"[\s\S]+mediaTool\("Camera"[\s\S]+mediaTool\("Edit"[\s\S]+mediaTool\("Add Music"/);
  assert.doesNotMatch(canvas, /Record voice attachment|CaptroVoiceRecorderSheet|composerToolLabel|shadow\(|LinearGradient/);
  assert.match(composer, /Text\(activityType == nil \? "Post" : "Publish"\)/);
  assert.match(composer, /ToolbarItem\(placement: \.confirmationAction\)/);
  assert.match(canvas, /scrollDismissesKeyboard\(\.(interactively|immediately)\)/);
});

test('feed image upload preserves composition and stays within the hosted-image limit', () => {
  const preparation = mediaUpload.slice(mediaUpload.indexOf('func prepareImageUpload('), mediaUpload.indexOf('private static func detectedImageMimeType'));
  assert.match(preparation, /detectedImageMimeType\(media.data\)[\s\S]*?media.data.count <= 10_000_000[\s\S]*?data: media.data/);
  assert.match(preparation, /Task\.detached\(priority: \.utility\)/);
  assert.match(preparation, /CGImageDestinationAddImageFromSource\(destination, source, 0/);
  assert.match(preparation, /candidate.count <= 9_500_000/);
  assert.match(preparation, /throw CaptroImagePreparationError.sourceTooLarge/);
  assert.match(preparation, /preparation.cancel\(\)/);
  assert.match(preparation, /CGImageSourceCreateThumbnailAtIndex\(source, 0, thumbnailOptions as CFDictionary\)/);
  assert.match(preparation, /kCGImageSourceCreateThumbnailWithTransform: true/);
  assert.doesNotMatch(preparation, /image\.draw\(|UIGraphicsImageRenderer/);
  assert.match(mediaUpload, /width: actualWidth,[\s\S]*?height: actualHeight/);
  assert.doesNotMatch(mediaUpload, /let drawOrigin = CGPoint/);
});

test('composer selectors use one lifecycle owner and anchored editorial menus', () => {
  const audience = composer.slice(composer.indexOf('private var audiencePicker'), composer.indexOf('private var timePicker'));
  assert.match(audience, /CaptroEditorialMenu\(title: "Audience"/);
  assert.match(composer, /popover\(isPresented: presentationBinding\(\.audience\)/);
  assert.doesNotMatch(audience, /List\s*\{|listStyle|UserDefaults/);
  assert.match(composer, /sheet\(item: selectionPresentationBinding\)/);
});

test('time directly edits its optional value and Maps search never requests device location on entry', () => {
  const time = composer.slice(composer.indexOf('private var timePicker'), composer.indexOf('private var hasUnsavedPost'));
  const location = composer.slice(composer.indexOf('struct PostLocationPickerSheet'), composer.indexOf('private struct PostPeopleTagSheet'));
  assert.match(time, /datePickerStyle\(\.wheel\)/);
  assert.match(time, /Button\("Save"\)/);
  assert.match(time, /Button\("Cancel"\)/);
  assert.match(location, /MKLocalSearch\(request:/);
  assert.match(location, /onChange\(of: cleanQuery\)[\s\S]*?suggestions\.search\(fragment\)/);
  assert.match(location, /MKLocalSearchCompleter\(\)[\s\S]*?\.resultTypes = \[\.address, \.pointOfInterest\][\s\S]*?\.queryFragment = text/);
  assert.match(location, /completer === active/);
  assert.match(location, /MKLocalSearch\.Request\(completion: completion\)[\s\S]*?activeSearch === operation[\s\S]*?place\.isMeetingSpot[\s\S]*?selectedPlace = place/);
  assert.doesNotMatch(location.slice(location.indexOf('class CaptroPlaceSuggestions')), /isMeetingSpot|subThoroughfare|hasStreet/);
  assert.doesNotMatch(location, /naturalLanguageQuery = (clean|query)/);
  assert.match(location, /clean == cleanQuery/);
  assert.match(location, /withTaskCancellationHandler/);
  assert.doesNotMatch(location, /requestWhenInUseAuthorization|requestLocation|decorative|MIRAEmptyState|Map\(/);
});

test('native Story presentation has no extra canvas fade or delayed dismissal', () => {
  const stories = readIOS('Screens/DiscoverNativeView.swift');
  assert.doesNotMatch(stories, /isCanvasVisible/);
  const start = stories.indexOf('private func closeStoryViewer');
  const close = stories.slice(start, stories.indexOf('private func goToPreviousStory', start));
  assert.match(close, /onClose\(\)/);
  assert.doesNotMatch(close, /asyncAfter|withAnimation|opacity/);
});

test('Stamp audio belongs to the visible post, not only to video activation', () => {
  assert.match(mainFeed, /isPostActive: isCurrent && !isMediaPlaybackSuppressed/);
  assert.match(postView, /isActive: isPostActive/);
  assert.match(postView, /isPostActive: isPostActive/);
  assert.match(mediaPager, /advancingMedia\s*\.captroSoundtrack\(track: CaptroPostSoundtrack\(post\), api: api,\s*active: isPostActive && !showsSound && !isVideoMuted/);
  const audio = readIOS('Components/CaptroStampAudio.swift');
  assert.match(audio, /let requested = active && scenePhase == \.active \? track : nil/);
  assert.match(audio, /\.task\(id: PlaybackRequest\(track: requested, retry: retry\)\)/);
  assert.match(audio, /\.onDisappear \{ music\.stop\(\) \}/);
  assert.doesNotMatch(audio, /CaptroVoicePlaybackCenter/);
});

test('Home restored locations are excluded at submission without erasing the draft',()=>{
 const submit=composer.slice(composer.indexOf('private func submit() async'),composer.indexOf('private func submit() async')+16000);
 assert.match(submit,/let selectedPlace = activityType == nil \? nil : draft.selectedPlace/);
 assert.match(submit,/let shouldPublishBroadLocation = activityType != nil && self.shouldPublishBroadLocation/);
 assert.doesNotMatch(submit,/draft.selectedPlace = nil|self.selectedPlace\?/);
 assert.match(submit,/displayLocationSource: activityType == nil \? nil/);
 assert.match(submit,/displayLocationVisibility: activityType == nil \? nil/);
 const toolbar=composer.slice(composer.indexOf('private var mediaFirstPage:'),composer.indexOf('private var audiencePicker:'));
 assert.doesNotMatch(toolbar,/mediaTool\("Location"/);
});
