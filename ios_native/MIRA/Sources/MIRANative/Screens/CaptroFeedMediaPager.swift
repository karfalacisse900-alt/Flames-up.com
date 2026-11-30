import Foundation
import SwiftUI
import UIKit

struct CaptroMediaPager: View {
  let post: MIRAPost
  let api: MIRAAPIClient
  let isVideoActive: Bool
  var isPostActive = true
  @Binding var selectedMediaIndex: Int
  let onOpenPost: () -> Void
  let onSave: () -> Void
  let showsCoverMediaOnly: Bool
  var frameSize: CGSize? = nil
  @Binding var stampReading: CaptroFeedStampReadingState

  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  private var reduceMotion: Bool {
#if DEBUG
    // Exercise manual framing with the same Reduce Motion rules, separately
    // from the auto-advance test. Slow XCTest snapshots otherwise race its timer.
    if ProcessInfo.processInfo.arguments.contains("--captro-visual-reduce-motion") { return true }
#endif
    return systemReduceMotion
  }
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .body) private var normalReadingBudget: CGFloat = 250
  @Environment(\.scenePhase) private var scenePhase
  @State private var decodedSlides: Set<String> = []
  @State private var automaticPageTurns = 0
  @State private var dueSlide: String?
  @State private var showsSound = false
  @State private var previews: [String: UIImage] = [:]
  @State private var interacting = false
  @State private var isHoldingStamp = false
  @State private var suppressTapAfterStampPeek = false
  @State private var stampTapResetTask: Task<Void, Never>?
  @State private var failedCandidates: Set<Int> = []
  @State private var connected = MIRAMediaNetworkPolicy.shared.current.connected
  private var pagerSpace: String { "home.carousel." + post.id }
  private var currentMediaID: String {
    post.mediaIdentity(at: selectedMediaIndex) ?? ""
  }
  private var isVideoPaused: Bool {
    get { stampReading.pausedMediaIDs.contains(currentMediaID) }
    nonmutating set {
      if newValue { stampReading.pausedMediaIDs.insert(currentMediaID) }
      else { stampReading.pausedMediaIDs.remove(currentMediaID) }
    }
  }
  private var muteKey: String { post.hasAudio ? "music:" + post.id : currentMediaID }
  private var soundBinding: Binding<Bool> { Binding(get: { isVideoMuted }, set: { isVideoMuted = $0 }) }
  private var isVideoMuted: Bool {
    get { stampReading.mutedMediaIDs.contains(muteKey) }
    nonmutating set {
      if newValue { stampReading.mutedMediaIDs.insert(muteKey) }
      else { stampReading.mutedMediaIDs.remove(muteKey) }
    }
  }

  // Cover coordinates refer to the source, not a provider's pre-cropped feed
  // variant. Downsample the source in the existing image cache; crop once here.
  private var mediaURLs: [String] { post.mediaURLs.isEmpty ? post.feedMediaURLs : post.mediaURLs }
  private struct Slide: Identifiable {
    let id: String
    let index: Int
    let url: String
  }
  private var slides: [Slide] {
    // Compute each immutable identity once, not all identities once per slide.
    mediaURLs.enumerated().map { Slide(id: MIRAPost.mediaIdentity($0.element), index: $0.offset, url: $0.element) }
  }
  private var naturalMediaHeightToWidthRatio: CGFloat {
      post.feedFrameHeightToWidthRatio
  }
  private var mediaHeightToWidthRatio: CGFloat {
    naturalMediaHeightToWidthRatio
  }
  private var showsStampOnCurrentSlide: Bool {
    showsCoverMediaOnly || selectedMediaIndex == 0 || post.hasAudio
  }

  var body: some View {
#if CAPTRO_PERFORMANCE_REVIEW
    let work = CaptroScrollWorkMetrics.begin()
    defer { CaptroScrollWorkMetrics.end("pagerBody", start: work) }
#endif
    return advancingMedia
      .captroSoundtrack(track: CaptroPostSoundtrack(post), api: api,
        active: isPostActive && !showsSound && !isVideoMuted,
        videoSource: currentMediaIsVideo ? mediaURLs[showsCoverMediaOnly ? 0 : selectedMediaIndex] : nil)
#if DEBUG
      .overlay(alignment: .topLeading) {
        if CaptroCarouselTraceRecorder.isEnabled {
          CaptroCarouselTraceSnapshot(surface: "home", postID: post.id)
            .frame(width: 2, height: 2).allowsHitTesting(false)
        }
      }
#endif
      .sheet(isPresented: $showsSound) { CaptroSoundSheet(post: post, api: api) }
      .contentShape(Rectangle())
      .accessibilityElement(children: .contain)
      .onChange(of: mediaURLs) { _, urls in
        if selectedMediaIndex >= urls.count { selectedMediaIndex = max(0, urls.count - 1) }
        failedCandidates.removeAll()
        let ids = urls.map { MIRAPost.mediaIdentity($0) }
        decodedSlides.formIntersection(ids)
        previews = previews.filter { ids.contains($0.key) }
      }
      .onChange(of: selectedMediaIndex) { _, _ in
        dueSlide = nil
        failedCandidates.removeAll()
        let keep = [selectedMediaIndex - 1, selectedMediaIndex, selectedMediaIndex + 1]
          .compactMap { post.mediaIdentity(at: $0) }
        previews = previews.filter { keep.contains($0.key) }
      }
      .onReceive(NotificationCenter.default.publisher(for: MIRAMediaNetworkPolicy.didChange)) { _ in
        let nowConnected = MIRAMediaNetworkPolicy.shared.current.connected
        if nowConnected && !connected { failedCandidates.removeAll() }
        connected = nowConnected
      }
      .onChange(of: isHoldingStamp) { _, isHidden in
        updateStampPeekTapSuppression(isHidden: isHidden)
      }
      .onDisappear {
        previews.removeAll()
        stampTapResetTask?.cancel()
        isHoldingStamp = false
        suppressTapAfterStampPeek = false
      }
  }

  private var schedule: CaptroCarouselSchedule {
    CaptroCarouselSchedule(index: selectedMediaIndex, count: mediaURLs.count,
      active: isPostActive && !showsSound && !showsCoverMediaOnly && !reduceMotion && scenePhase == .active,
      interacting: interacting || isHoldingStamp, video: currentMediaIsVideo, paused: isVideoPaused)
  }

  private var photoTimerKey: String? {
    schedule.startsPhotoClock(rendered: decodedSlides.contains(currentMediaID)) ? currentMediaID : nil
  }

  private var nextIndex: Int? { schedule.nextCandidate(skipping: failedCandidates) }

  private var destination: Int? {
    guard let next = nextIndex, let id = post.mediaIdentity(at: next) else { return nil }
    return schedule.destination(due: dueSlide == currentMediaID, candidate: next, hasPreview: previews[id] != nil)
  }

  private struct PreviewRequest: Equatable {
    let current: String
    let index: Int
    let source: String
    let due: Bool
    let scope: String
  }

  private var previewRequest: PreviewRequest? {
    guard let next = nextIndex, let id = post.mediaIdentity(at: next), previews[id] == nil else { return nil }
    return PreviewRequest(current: currentMediaID, index: next, source: mediaURLs[next],
      due: dueSlide == currentMediaID, scope: MIRALocalJSONCache.currentScopeIdentifier)
  }

  private var advancingMedia: some View {
    sizedMedia
      .background {
        if schedule.enabled {
          CaptroCarouselInteractionMonitor { busy in
            interacting = busy
            if busy && !currentMediaIsVideo { dueSlide = nil }
          }
        }
      }
      .task(id: photoTimerKey) {
        guard let id = photoTimerKey else { return }
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        guard !Task.isCancelled, photoTimerKey == id else { return }
        dueSlide = id
      }
      .task(id: previewRequest) {
        guard let request = previewRequest else { return }
        await prepareNext(request)
      }
      .onChange(of: destination) { _, next in
        guard let next, destination == next else { return }
        dueSlide = nil
        if next == selectedMediaIndex + 1 { automaticPageTurns += 1 }
        selectedMediaIndex = next
      }
      .onChange(of: schedule.enabled) { _, enabled in
        if !enabled {
          dueSlide = nil
          interacting = false
          failedCandidates.removeAll()
          if !isPostActive { previews.removeAll() }
        }
      }
  }

  @ViewBuilder
  private var sizedMedia: some View {
    if let frameSize, post.isCoverPost || post.mediaWriting(at: 0)?.showsStamp == false {
      mediaLayers.frame(width: frameSize.width, height: frameSize.height).clipped()
        .overlay(alignment: .bottomLeading) {
          if post.hasAudio {
            CaptroSoundLabel(title: post.audioDisplayTitle ?? "Music", open: openSound)
              .padding(.horizontal, 8).background(MIRATheme.Color.surface).padding(.leading, 20).padding(.bottom, 64)
          }
        }
    } else if let frameSize, post.captroMediaFeedCardContent.hasHomeStampContent == false, !post.hasAudio {
      // A media-only post has no creator-only label. Its creator remains in Details.
      mediaLayers.frame(width: frameSize.width, height: frameSize.height).clipped()
    } else if let frameSize {
      let visible = fittedMediaRect(in: frameSize)
      CaptroMediaStampLayout(mediaSize: frameSize,
        stampWidth: CaptroFeedStampGeometry.stampWidth(mediaWidth: visible.width,
          accessibility: dynamicTypeSize.isAccessibilitySize),
        clearance: mediaURLs.contains(where: \.isVideoURL) || (mediaURLs.count > 1 && !showsCoverMediaOnly) ? 64 : 20,
        reading: stampReading, minimumStampTop: writingClearance(in: frameSize), visibleMediaRect: visible) {
        mediaLayers.frame(width: frameSize.width, height: frameSize.height).clipped()
        feedStamp(readingBudget: dynamicTypeSize.isAccessibilitySize ? normalReadingBudget
          : min(normalReadingBudget, frameSize.height * 0.55),
          stampWidth: CaptroFeedStampGeometry.stampWidth(mediaWidth: visible.width,
            accessibility: dynamicTypeSize.isAccessibilitySize))
      }
    } else {
      mediaLayers.aspectRatio(CGSize(width: 1, height: mediaHeightToWidthRatio), contentMode: .fit)
    }
  }

  private var mediaLayers: some View {
    GeometryReader { proxy in
      ZStack {
        MIRATheme.Color.mediaPlaceholder
        mediaContent
          .frame(width: proxy.size.width, height: proxy.size.height)
          .contentShape(Rectangle())
          .onTapGesture(perform: handleMediaTap)
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier("home.post.media")
          .accessibilityLabel(mediaAccessibilityLabel)
          .accessibilityHint("Opens the post detail screen")
          .accessibilityAction(named: "Open post") { openPostUnlessPeeking() }

        if mediaURLs.count > 1 && !showsCoverMediaOnly {
          CaptroCarouselCounter(current: selectedMediaIndex + 1, total: mediaURLs.count)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }

        if currentMediaIsVideo || post.hasAudio {
          CaptroVideoControls(
            isPaused: Binding(get: { isVideoPaused }, set: { isVideoPaused = $0 }),
            isMuted: soundBinding, surface: "home", showsPlay: currentMediaIsVideo, hasMusic: post.hasAudio)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }

        if mediaURLs.count > 1 && !showsCoverMediaOnly {
          CaptroCarouselDots(
            total: mediaURLs.count,
            current: selectedMediaIndex,
            reduceMotion: reduceMotion
          )
          .padding(.bottom, 12)
          .frame(maxHeight: .infinity, alignment: .bottom)
          .allowsHitTesting(false)
        }
        if !showsCoverMediaOnly {
          CaptroFavoriteButton(post: post, api: api)
            .padding(.trailing, 14)
            // Playback controls now have their own upper-left area on every video.
            .padding(.bottom, dynamicTypeSize.isAccessibilitySize ? 0 : 38)
            .padding(.top, dynamicTypeSize.isAccessibilitySize ? 68 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
              alignment: dynamicTypeSize.isAccessibilitySize ? .topTrailing : .bottomTrailing)
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
    }
  }

  @ViewBuilder
  private var mediaContent: some View {
    if let url = mediaURLs.first, showsCoverMediaOnly || mediaURLs.count == 1 {
      mediaView(url: url, index: 0)
    } else {
      // Manual pans and automatic turns move the same native scroll offset.
      // Keep image and player updates outside the scroll animation.
      GeometryReader { page in
        ScrollView(.horizontal) {
          LazyHStack(spacing: 0) {
            ForEach(slides) { slide in
              mediaView(url: slide.url, index: slide.index)
                .transaction { $0.animation = nil }
                .frame(width: page.size.width, height: page.size.height)
                .background(CaptroCarouselDirectionGateInstaller())
                .id(slide.index)
            }
          }
          .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: Binding<Int?>(
          get: { selectedMediaIndex },
          set: { index in
            if let index, mediaURLs.indices.contains(index), selectedMediaIndex != index {
              selectedMediaIndex = index
            }
          }), anchor: .center)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: automaticPageTurns)
      }
      .coordinateSpace(name: pagerSpace)
    }
  }

  private func mediaView(url: String, index: Int) -> some View {
    GeometryReader { geometry in
    let isVideo = post.homeSlideIsVideo(at: index)
    // Render the prepared frame throughout the swipe. Activating AVPlayer and
    // the audio session mid-pan can consume the entire horizontal animation.
    let shouldPlay = isVideo && isVideoActive && !isVideoPaused && !showsSound &&
      (showsCoverMediaOnly || mediaURLs.count == 1 ||
        (selectedMediaIndex == index && abs(geometry.frame(in: .named(pagerSpace)).minX) <= 1))
    CaptroPostMediaView(url: url, geometry: post.homeMediaGeometry(at: index), size: geometry.size,
      isVideo: isVideo, placeholderURL: isVideo ? mediaPlaceholderURL(for: index, mediaURL: url) : nil,
      shouldPlay: shouldPlay,
      muted: post.suppressesOriginalAudio || isVideoMuted, writing: post.mediaWriting(at: index), caption: post.caption ?? post.content,
      maxPixelSize: post.homeMediaGeometry(at: index).feedPixelTarget,
      imageDelivery: post.imageDelivery(at: index, dataSaver: false),
      preparedPreview: previews[MIRAPost.mediaIdentity(url)],
      onDecodedPreview: { image in
        let id = MIRAPost.mediaIdentity(url)
        if mediaURLs.count > 1 {
          decodedSlides.insert(id)
          if isPostActive && (nextIndex == index || index == selectedMediaIndex), previews[id] == nil {
            previews[id] = image
          }
        }
      },
      onMediaFailure: {
        if schedule.enabled && index == selectedMediaIndex &&
            (currentMediaIsVideo || !decodedSlides.contains(currentMediaID)) { dueSlide = currentMediaID }
      },
      onVideoEnded: {
        if schedule.enabled && selectedMediaIndex == index { dueSlide = MIRAPost.mediaIdentity(url) }
      }
    )
#if DEBUG
    .background {
      if CaptroCarouselTraceRecorder.isEnabled {
        CaptroCarouselTraceProbe(surface: "home", postID: post.id,
          mediaID: MIRAPost.mediaIdentity(url), selected: selectedMediaIndex == index)
      }
    }
#endif
    }
  }

  private func writingClearance(in size: CGSize) -> CGFloat {
    let floor: CGFloat = mediaURLs.contains(where: \.isVideoURL) ? 64 : 0
    // Keep published writing fixed. Move only the stamp/real continuation, not
    // the image or artwork, if the creator deliberately chose a low position.
    let bottom = post.mediaWriting(at: 0).map { post.homeMediaGeometry(at: 0).applying(to: $0).textRect(in: size, fill: true).maxY } ?? 0
    return max(floor, bottom > 0 ? bottom + (mediaURLs.contains(where: { $0.isVideoURL }) ? 64 : 12) : 0)
  }

  private var declaredCoverHeightToWidthRatio: CGFloat? {
    post.mediaDimensions?.values.first?.heightToWidthRatio
  }

  private func boundedHomeMediaRatio(_ ratio: CGFloat) -> CGFloat {
    MIRAMediaSizing.supportedPostHeightToWidthRatio(ratio)
  }

  private func feedStamp(readingBudget: CGFloat, stampWidth: CGFloat) -> some View {
    VStack(spacing: 0) {
      CaptroFeedMediaStamp(content: post.captroMediaFeedCardContent,
        readingBudget: readingBudget, stampWidth: stampWidth,
        maxCaptionLines: [.club, .event, .meetup, .deal].contains(post.captroMediaFeedCardContent.type) ? 3 : 5,
        soundTitle: post.hasAudio ? post.audioDisplayTitle ?? "Music" : nil,
        onSound: openSound, onOpen: openPostUnlessPeeking)
    }
    .background(MIRATheme.Color.surface)
    .overlay(Rectangle().strokeBorder(MIRATheme.Color.textPrimary, lineWidth: 1))
    .opacity(showsStampOnCurrentSlide && !isHoldingStamp ? 1 : 0)
    .allowsHitTesting(showsStampOnCurrentSlide)
    .accessibilityHidden(!showsStampOnCurrentSlide)
    .animation(stampPeekAnimation, value: isHoldingStamp)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("home.post.stamp")
    .contentShape(Rectangle())
    .background {
      if showsStampOnCurrentSlide { CaptroStampPeekGesture(isHolding: $isHoldingStamp) }
    }
  }

  private func openSound() {
    CaptroStampMusicPlayback.stopActive()
    showsSound = true
  }

  private var stampPeekAnimation: Animation? {
    guard !reduceMotion else { return nil }
    return isHoldingStamp
      ? .easeOut(duration: 0.20)
      : .easeInOut(duration: 0.24)
  }

  private func openPostUnlessPeeking() {
    guard !suppressTapAfterStampPeek else { return }
    onOpenPost()
  }

  private var currentMediaIsVideo: Bool {
    let index = showsCoverMediaOnly ? 0 : selectedMediaIndex
    return post.homeSlideIsVideo(at: index)
  }

  private func fittedMediaRect(in frame: CGSize) -> CGRect {
    // The feed stamp is only visible on the cover slide, so its placement
    // must not depend on a different carousel item's dimensions.
    CGRect(origin: .zero, size: frame)
  }

  private func handleMediaTap() {
    guard !suppressTapAfterStampPeek else { return }
    // Playback has dedicated controls. Bare video posts still need the same
    // Details/creator destination as photos, even without a caption or stamp.
    onOpenPost()
  }

  private func updateStampPeekTapSuppression(isHidden: Bool) {
    stampTapResetTask?.cancel()
    if isHidden {
      suppressTapAfterStampPeek = true
      return
    }

    guard suppressTapAfterStampPeek else { return }
    stampTapResetTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 220_000_000)
      guard !Task.isCancelled, !isHoldingStamp else { return }
      suppressTapAfterStampPeek = false
    }
  }

  private var mediaAccessibilityLabel: String {
    let kind = currentMediaIsVideo ? "video" : "photo"
    var label = mediaURLs.count > 1 && !showsCoverMediaOnly
      ? "Post \(kind) \(min(selectedMediaIndex + 1, mediaURLs.count)) of \(mediaURLs.count)" : "Post \(kind)"
    if let text = post.mediaWriting(at: selectedMediaIndex)?.text,
       text.trimmingCharacters(in: .whitespacesAndNewlines) != (post.caption ?? post.content)?.trimmingCharacters(in: .whitespacesAndNewlines) {
      label += ". " + text
    }
    return label
  }

  private func mediaPlaceholderURL(for index: Int, mediaURL: String) -> String? {
    let posters = post.posterMediaURLs
    let thumbnails = post.thumbnailMediaURLs
    let poster = posters.indices.contains(index) ? posters[index] : nil
    let thumbnail = thumbnails.indices.contains(index) ? thumbnails[index] : nil
    let candidate = post.homeSlideIsVideo(at: index) ? (poster ?? thumbnail) : (thumbnail ?? poster)
    let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let trimmed, !trimmed.isEmpty, trimmed != mediaURL else { return nil }
    return trimmed
  }

  @MainActor private func prepareNext(_ request: PreviewRequest) async {
    let source = request.source
    let index = request.index
    let id = MIRAPost.mediaIdentity(source)
    let budget = MIRAMediaNetworkPolicy.shared.current
    guard request.due || budget.permitsPrefetch else { return }
    // Speculation may be cancelled/denied. Once the slide is due it is a visible
    // request and uses the same bounded pipeline and variants as its renderer.
    let priority: MIRAImageLoadAdmission.Priority = request.due ? .visible : .prefetch
    let target = post.homeMediaGeometry(at: index).feedPixelTarget
    let fullPixels = budget.reducesData ? min(target, budget.imagePixelLimit) : target
    func image(_ path: String?, pixels: CGFloat) async throws -> UIImage? {
      guard !Task.isCancelled, let path, let url = URL(string: path) else { return nil }
      switch await MIRAImageLoadPipeline.shared.outcome(for: url, maxPixelSize: pixels,
        expectedScope: request.scope, priority: priority) {
      case .loaded(let result): return result.image
      case .failed(let failure) where !failure.permitsFallback: throw failure
      default: return nil
      }
    }
    // A stalled network decode must not permanently block later playable slides.
    // Cancellation / a new selection invalidates both the request and its deadline.
    let deadline = Task { @MainActor in
      guard request.due else { return }
      do { try await Task.sleep(for: .seconds(30)) } catch { return }
      guard request == previewRequest, previews[id] == nil else { return }
      failedCandidates.insert(index)
    }
    defer { deadline.cancel() }

    var preview: UIImage?
    do {
      if post.homeSlideIsVideo(at: index) {
        preview = try await image(mediaPlaceholderURL(for: index, mediaURL: source), pixels: fullPixels)
        if preview == nil, !Task.isCancelled {
          var videoURL = URL(string: source)
          if source.lowercased().hasPrefix("cfstream:") {
            let uid = String(source.dropFirst("cfstream:".count))
            var info = MIRAVideoPrewarmManager.shared.streamInfo(for: source)
            if info == nil { info = try? await MIRAStreamPlaybackResolver.playbackInfo(for: uid).info }
            preview = try await image(info?.thumbnail, pixels: fullPixels)
            videoURL = info?.hls.flatMap { URL(string: $0) }
          }
          if preview == nil, !Task.isCancelled, let videoURL {
            preview = await MIRAResolvedVideoPlayer.generateVideoThumbnail(for: videoURL)
          }
        }
      } else {
        let delivery = post.imageDelivery(at: index, dataSaver: false)
        let display = delivery?.display ?? source
        var visited = Set<String>()
        for path in [delivery?.preview, display, source, delivery?.fallback].compactMap({ $0 }) {
          guard visited.insert(path).inserted else { continue }
          let pixels = path == delivery?.preview && !budget.reducesData ? min(520, fullPixels) : fullPixels
          preview = try await image(path, pixels: pixels)
          if preview != nil || Task.isCancelled { break }
        }
      }
    } catch { /* Access denied: do not try alternate sources. */ }
    guard !Task.isCancelled, request == previewRequest, request.scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    if let preview {
      previews[id] = preview
      decodedSlides.insert(id)
    } else if request.due {
      // Manual swiping still exposes each original slide and its Retry. Foreground
      // demand can try the next item; returning/reconnecting resets this decision.
      failedCandidates.insert(index)
    }
  }
}

extension MIRAPost {
  func homeSlideIsVideo(at index: Int) -> Bool {
    let urls = mediaURLs.isEmpty ? feedMediaURLs : mediaURLs
    guard urls.indices.contains(index) else { return false }
    let types = mediaTypes?.values ?? []
    let declared = types.count == urls.count ? types[index] : nil
    return CaptroCarouselSchedule.isVideo(declared: declared, urlIsVideo: urls[index].isVideoURL)
  }
}

/// Native long-press recognizes only inside the visible stamp and never owns a
/// drag. Parent scrolling and child buttons keep their normal gesture handling.
private struct CaptroStampPeekGesture: UIViewRepresentable {
  @Binding var isHolding: Bool

  func makeCoordinator() -> Coordinator { Coordinator(isHolding: $isHolding) }
  func makeUIView(context: Context) -> Marker {
    let marker = Marker()
    marker.isUserInteractionEnabled = false
    marker.onWindowChange = { [weak coordinator = context.coordinator] marker in
      coordinator?.attach(to: marker)
    }
    return marker
  }
  func updateUIView(_ view: Marker, context: Context) {
    context.coordinator.isHolding = $isHolding
    context.coordinator.attach(to: view)
  }
  static func dismantleUIView(_ view: Marker, coordinator: Coordinator) { coordinator.detach() }

  final class Marker: UIView {
    var onWindowChange: ((Marker) -> Void)?
    override func didMoveToWindow() { super.didMoveToWindow(); onWindowChange?(self) }
  }
  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var isHolding: Binding<Bool>
    weak var marker: Marker?
    private var recognizer: UILongPressGestureRecognizer?
    init(isHolding: Binding<Bool>) { self.isHolding = isHolding }
    func attach(to marker: Marker) {
      guard recognizer?.view !== marker.window || self.marker !== marker else { return }
      detach()
      self.marker = marker
      guard let window = marker.window else { return }
      let gesture = UILongPressGestureRecognizer(target: self, action: #selector(changed(_:)))
      gesture.minimumPressDuration = 0.25
      gesture.allowableMovement = 10
      gesture.cancelsTouchesInView = false
      gesture.delaysTouchesBegan = false
      gesture.delaysTouchesEnded = false
      gesture.delegate = self
      window.addGestureRecognizer(gesture)
      recognizer = gesture
    }
    func detach() {
      if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
      recognizer = nil
    }
    @objc private func changed(_ gesture: UILongPressGestureRecognizer) {
      isHolding.wrappedValue = gesture.state == .began || gesture.state == .changed
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      guard let marker, marker.window != nil, marker.bounds.contains(touch.location(in: marker)) else { return false }
      var ancestor: UIView? = marker
      while let view = ancestor {
        if view.isHidden || (view.clipsToBounds && !view.bounds.contains(touch.location(in: view))) { return false }
        ancestor = view.superview
      }
      return true
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
  }
}

private struct CaptroCarouselDirectionGateInstaller: UIViewRepresentable {
  func makeUIView(context: Context) -> UIView {
    let marker = UIView(frame: .zero)
    marker.isUserInteractionEnabled = false
    DispatchQueue.main.async {
      installDirectionGate(from: marker)
    }
    return marker
  }

  func updateUIView(_ uiView: UIView, context: Context) {
    DispatchQueue.main.async {
      installDirectionGate(from: uiView)
    }
  }

  private func installDirectionGate(from marker: UIView) {
    guard let scrollView = pagingScrollView(above: marker) else { return }
    scrollView.isDirectionalLockEnabled = true

    if scrollView.gestureRecognizers?.contains(where: { $0 is CaptroVerticalIntentGestureRecognizer }) == true {
      return
    }

    let directionGate = CaptroVerticalIntentGestureRecognizer(threshold: 10)
    scrollView.addGestureRecognizer(directionGate)
    scrollView.panGestureRecognizer.require(toFail: directionGate)
  }

  private func pagingScrollView(above marker: UIView) -> UIScrollView? {
    var ancestor = marker.superview
    while let view = ancestor {
      if let scrollView = view as? UIScrollView {
        let hasHorizontalContent = scrollView.contentSize.width > scrollView.bounds.width + 1
        if scrollView.isPagingEnabled || scrollView.alwaysBounceHorizontal || hasHorizontalContent {
          return scrollView
        }
      }
      ancestor = view.superview
    }
    return nil
  }
}

private final class CaptroVerticalIntentGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
  private let threshold: CGFloat
  private var initialPoint: CGPoint?

  init(threshold: CGFloat) {
    self.threshold = threshold
    super.init(target: nil, action: nil)
    delegate = self
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesBegan(touches, with: event)
    guard touches.count == 1, let touch = touches.first, let view else {
      state = .failed
      return
    }
    initialPoint = touch.location(in: view)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesMoved(touches, with: event)
    guard state == .possible,
          let touch = touches.first,
          let view,
          let initialPoint else { return }

    let point = touch.location(in: view)
    let horizontalDistance = abs(point.x - initialPoint.x)
    let verticalDistance = abs(point.y - initialPoint.y)
    guard max(horizontalDistance, verticalDistance) >= threshold else { return }

    // Vertical intent blocks the pager; failing releases its existing horizontal pan.
    state = verticalDistance >= horizontalDistance ? .began : .failed
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesEnded(touches, with: event)
    switch state {
    case .began, .changed:
      state = .ended
    case .possible:
      state = .failed
    default:
      break
    }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesCancelled(touches, with: event)
    state = .cancelled
  }

  override func reset() {
    initialPoint = nil
    super.reset()
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    true
  }
}

private struct CaptroCarouselCounter: View {
  let current: Int
  let total: Int

  var body: some View {
    Text("\(min(max(current, 1), max(total, 1))) / \(max(total, 1))")
      .font(.caption.weight(.semibold))
      .foregroundStyle(Color.black.opacity(0.78))
      .padding(.horizontal, 9)
      .frame(height: 28)
      .background(Color.white.opacity(0.90))
      .clipShape(Capsule())
      .overlay(Capsule().stroke(Color.white.opacity(0.72), lineWidth: 1))
      .accessibilityLabel("Photo \(current) of \(total)")
  }
}

private struct CaptroCarouselDots: View {
  let total: Int
  let current: Int
  let reduceMotion: Bool

  private var visibleIndices: [Int] {
    guard total > 7 else { return Array(0..<total) }
    let start = min(max(current - 3, 0), total - 7)
    return Array(start..<(start + 7))
  }

  var body: some View {
    HStack(spacing: 5) {
      ForEach(visibleIndices, id: \.self) { index in
        Circle()
          .fill(index == current ? Color.white : Color.white.opacity(0.48))
          .frame(width: index == current ? 7 : 5, height: index == current ? 7 : 5)
          .shadow(color: .black.opacity(0.18), radius: 1, x: 0, y: 1)
      }
    }
    .animation(CaptroMotion.feedChromeAnimation(reduceMotion: reduceMotion), value: current)
    .accessibilityHidden(true)
  }
}


// Listen to UIKit touches without recognizing a competing gesture. Observe the enclosing
// feed as well as the native page scroll so a drag starting outside this row also pauses it.
private struct CaptroCarouselInteractionMonitor: UIViewRepresentable {
  let changed: (Bool) -> Void

  func makeUIView(context: Context) -> Marker { Marker() }
  func updateUIView(_ view: Marker, context: Context) {
    view.changed = changed
    view.install()
  }
  static func dismantleUIView(_ view: Marker, coordinator: ()) { view.detach() }

  final class Marker: UIView {
    var changed: ((Bool) -> Void)?
    private weak var feed: UIScrollView?
    private weak var page: UIScrollView?
    private var settling: Task<Void, Never>?
    private lazy var touches = Listener(target: nil, action: nil)

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil { install() } else { detach() }
    }
    func install() {
      guard window != nil else { return }
      var ancestor = superview
      while let view = ancestor {
        if let scroll = view as? UIScrollView {
          guard feed !== scroll else { return }
          detach()
          feed = scroll
          touches.cancelsTouchesInView = false
          touches.delaysTouchesBegan = false
          touches.delaysTouchesEnded = false
          touches.update = { [weak self] down, target in self?.touchChanged(down, target: target) }
          scroll.addGestureRecognizer(touches)
          scroll.panGestureRecognizer.addTarget(self, action: #selector(feedPanChanged(_:)))
          if scroll.isTracking || scroll.isDecelerating || scroll.isDragging {
            Task { @MainActor [weak self] in self?.changed?(true); self?.waitForIdle() }
          }
          return
        }
        ancestor = view.superview
      }
    }
    func detach() {
      settling?.cancel()
      feed?.panGestureRecognizer.removeTarget(self, action: #selector(feedPanChanged(_:)))
      feed?.removeGestureRecognizer(touches)
      feed = nil
      page = nil
    }
    @objc private func feedPanChanged(_ recognizer: UIPanGestureRecognizer) {
      switch recognizer.state {
      case .began:
        settling?.cancel()
        changed?(true)
      case .ended, .cancelled, .failed:
        waitForIdle()
      default: break
      }
    }
    private func touchChanged(_ down: Bool, target: UIView?) {
      settling?.cancel()
      if down {
        var view = target
        while let candidate = view, candidate !== feed {
          if let scroll = candidate as? UIScrollView { page = scroll; break }
          view = candidate.superview
        }
        changed?(true)
      } else { waitForIdle() }
    }
    private func waitForIdle() {
      settling?.cancel()
      settling = Task { @MainActor [weak self] in
        repeat {
          do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
          guard let self, self.window != nil else { return }
          if ![self.feed, self.page].compactMap({ $0 }).contains(where: { $0.isTracking || $0.isDragging || $0.isDecelerating }) {
            self.page = nil
            self.changed?(false)
            return
          }
        } while !Task.isCancelled
      }
    }
  }

  final class Listener: UIGestureRecognizer {
    var update: ((Bool, UIView?) -> Void)?
    private var fingers = Set<UITouch>()
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
      fingers.formUnion(touches)
      update?(true, touches.first?.view)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
      fingers.subtract(touches)
      if fingers.isEmpty { update?(false, nil); state = .failed }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
      touchesEnded(touches, with: event)
    }
    override func reset() {
      // UIKit may reset a passive recognizer when a scroll/presentation takes
      // ownership without first delivering touchesEnded. Never latch "busy".
      let hadTouches = !fingers.isEmpty
      fingers.removeAll()
      super.reset()
      if hadTouches { update?(false, nil) }
    }
  }
}
