import AVFoundation
import AVKit
import Foundation
import SwiftUI
import UIKit

public struct MIRAPrimaryButton: View {
  let title: String
  let systemImage: String?
  let action: () -> Void

  public init(_ title: String, systemImage: String? = nil, action: @escaping () -> Void) {
    self.title = title
    self.systemImage = systemImage
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      HStack(spacing: MIRATheme.Space.xs) {
        if let systemImage {
          Image(systemName: systemImage)
        }
        Text(title).font(.body.weight(.semibold))
      }
      .foregroundStyle(MIRATheme.Color.onPrimary)
      .padding(.vertical, 12)
      .frame(minHeight: 48)
      .padding(.horizontal, MIRATheme.Space.lg)
      .background(MIRATheme.Color.forest)
      .clipShape(RoundedRectangle(cornerRadius: MIRATheme.Radius.small, style: .continuous))
    }
    .buttonStyle(.miraPress)
  }
}

public struct MIRAIconButton: View {
  let systemImage: String
  let action: () -> Void

  public var body: some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(MIRATheme.Color.textPrimary)
        .frame(width: 44, height: 44)
        .background(MIRATheme.Color.surfaceSoft)
        .clipShape(Circle())
    }
    .buttonStyle(.miraPress)
  }
}

public struct MIRAAudioPreviewButton: View {
  public let api: MIRAAPIClient?
  public let trackId: String?
  public let title: String
  public let artist: String
  public let artworkUrl: String?
  public let streamUrl: String?
  public let compact: Bool

  @State private var player: AVPlayer?
  @State private var isPlaying = false
  @State private var isLoading = false

  public init(
    api: MIRAAPIClient? = nil,
    trackId: String?,
    title: String,
    artist: String,
    artworkUrl: String? = nil,
    streamUrl: String? = nil,
    compact: Bool = false
  ) {
    self.api = api
    self.trackId = trackId
    self.title = title
    self.artist = artist
    self.artworkUrl = artworkUrl
    self.streamUrl = streamUrl
    self.compact = compact
  }

  public var body: some View {
    Button {
      Task { await togglePlayback() }
    } label: {
      HStack(spacing: compact ? 9 : 12) {
        artworkView
          .frame(width: compact ? 34 : 44, height: compact ? 34 : 44)
          .clipShape(RoundedRectangle(cornerRadius: compact ? 10 : 12, style: .continuous))

        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(.system(size: compact ? 13 : 15, weight: .semibold))
            .foregroundStyle(MIRATheme.Color.textPrimary)
            .lineLimit(1)
          Text(artist)
            .font(.system(size: compact ? 11 : 12, weight: .medium))
            .foregroundStyle(MIRATheme.Color.textSecondary)
            .lineLimit(1)
        }

        Spacer(minLength: 8)

        ZStack {
          if isLoading {
            ProgressView()
              .scaleEffect(0.76)
              .tint(MIRATheme.Color.forest)
          } else {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
              .font(.system(size: compact ? 11 : 13, weight: .bold))
              .foregroundStyle(.white)
          }
        }
        .frame(width: compact ? 28 : 34, height: compact ? 28 : 34)
        .background(MIRATheme.Color.forest)
        .clipShape(Circle())
      }
      .padding(.leading, compact ? 8 : 10)
      .padding(.trailing, compact ? 8 : 10)
      .frame(height: compact ? 46 : 58)
      .background(MIRATheme.Color.forestSoft.opacity(0.72))
      .clipShape(RoundedRectangle(cornerRadius: compact ? 14 : 18, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.miraPress)
    .onDisappear { stopPlayback() }
  }

  @ViewBuilder
  private var artworkView: some View {
    if let artworkUrl, !artworkUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      RemoteMediaView(url: artworkUrl, isVideo: false)
    } else {
      ZStack {
        MIRATheme.Color.forestSoft
        Image(systemName: "music.note")
          .font(.system(size: compact ? 15 : 18, weight: .semibold))
          .foregroundStyle(MIRATheme.Color.forest)
      }
    }
  }

  @MainActor
  private func togglePlayback() async {
    if isPlaying {
      stopPlayback()
      return
    }

    isLoading = true
    defer { isLoading = false }
    guard let urlString = await resolveStreamURL(), let url = URL(string: urlString) else { return }
    let nextPlayer = AVPlayer(url: url)
    player = nextPlayer
    nextPlayer.play()
    isPlaying = true
  }

  private func resolveStreamURL() async -> String? {
    let cleanStream = streamUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !cleanStream.isEmpty { return cleanStream }
    guard
      let api,
      let encoded = trackId?.trimmingCharacters(in: .whitespacesAndNewlines)
        .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
      !encoded.isEmpty
    else {
      return nil
    }
    do {
      let track: MIRAAudiusTrack = try await api.get("/music/audius/stream/\(encoded)")
      return track.streamUrl
    } catch {
      return nil
    }
  }

  @MainActor
  private func stopPlayback() {
    player?.pause()
    player = nil
    isPlaying = false
  }
}

public struct MIRAHeaderCircleButton: View {
  let systemImage: String
  let size: CGFloat

  public init(systemImage: String, size: CGFloat = 38) {
    self.systemImage = systemImage
    self.size = size
  }

  public var body: some View {
    Image(systemName: systemImage)
      .font(.system(size: 17, weight: .semibold))
      .foregroundStyle(MIRATheme.Color.textPrimary)
      .frame(width: max(44, size), height: max(44, size))
      .background(MIRATheme.Color.surfaceSoft)
      .clipShape(Circle())
  }
}

public enum MIRAScreenEnterStyle {
  case push
  case modal
  case tab
}

public extension View {
  func miraScreenEnter(_ style: MIRAScreenEnterStyle = .push) -> Self {
    // NavigationStack, sheets, and tabs already own their transitions. Keep
    // existing call sites source-compatible without animating whole screens.
    self
  }
}

public enum MIRAScrollFeel: Equatable {
  case feed
  case chat
  case sheet
}

public extension View {
  func miraScrollFeel(_ feel: MIRAScrollFeel) -> Self {
    // The zero-size UIKit probe previously climbed the view hierarchy and
    // could tune a different scroll view, then replace SwiftUI's delegate.
    // Ordinary vertical pages now keep native deceleration/touch handling.
    self
  }
}

public struct MIRAPressButtonStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var isEnabled

  public init() {}

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.99 : 1)
      .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.72 : 1))
      .animation(CaptroMotion.buttonPressAnimation(reduceMotion: reduceMotion), value: configuration.isPressed)
  }
}

public extension ButtonStyle where Self == MIRAPressButtonStyle {
  static var miraPress: MIRAPressButtonStyle { MIRAPressButtonStyle() }
}

public struct MIRAEmptyState: View {
  let title: String
  let message: String
  let systemImage: String

  public var body: some View {
    VStack(spacing: MIRATheme.Space.md) {
      Image(systemName: systemImage)
        .font(.system(size: 28, weight: .regular))
        .foregroundStyle(MIRATheme.Color.textMuted)
        .accessibilityHidden(true)
      Text(title)
        .font(.headline)
        .foregroundStyle(MIRATheme.Color.textPrimary)
        .multilineTextAlignment(.center)
      Text(message)
        .font(.subheadline)
        .foregroundStyle(MIRATheme.Color.textSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(MIRATheme.Space.xxl)
    .frame(maxWidth: .infinity)
  }
}

private final class MIRAImageMemoryCache {
  static let shared = MIRAImageMemoryCache()
  private let cache = NSCache<NSString, UIImage>()

  private init() {
    cache.countLimit = 420
    cache.totalCostLimit = 160 * 1024 * 1024
  }

  func image(
    for url: URL, maxPixelSize: CGFloat,
    scope: String = MIRALocalJSONCache.currentScopeIdentifier
  ) -> UIImage? {
    cache.object(forKey: cacheKey(for: url, maxPixelSize: maxPixelSize, scope: scope))
  }

  func store(
    _ image: UIImage, for url: URL, maxPixelSize: CGFloat, cost: Int,
    scope: String = MIRALocalJSONCache.currentScopeIdentifier
  ) {
    cache.setObject(image, forKey: cacheKey(for: url, maxPixelSize: maxPixelSize, scope: scope), cost: cost)
  }

  func removeAll() {
    cache.removeAllObjects()
  }

  private func cacheKey(for url: URL, maxPixelSize: CGFloat, scope: String) -> NSString {
    "\(scope):\(url.absoluteString)#\(Int(maxPixelSize.rounded()))" as NSString
  }
}

public enum MIRAMediaCacheMaintenance {
  public static func clearMemoryForAccountChange() {
    MIRAImageMemoryCache.shared.removeAll()
  }

  public static func clearMediaCaches() async -> Bool {
    MIRAImageMemoryCache.shared.removeAll()
    MIRAAPIClient.productionSession.configuration.urlCache?.removeAllCachedResponses()
    let didClear = await MIRAImageDiskCache.clear()
    MIRAApplePerformanceLogger.event(didClear ? "media_cache_cleared" : "media_cache_clear_failed", detail: "manual")
    return didClear
  }
}

enum MIRAImageLoadSource: Equatable {
  case memory
  case disk
  case network
}

struct MIRAImageLoadResult {
  let image: UIImage
  let source: MIRAImageLoadSource
}

enum MIRAImageLoadOutcome {
  case loaded(MIRAImageLoadResult), failed(CaptroImageFailure), cancelled
  var result: MIRAImageLoadResult? { if case .loaded(let value) = self { return value }; return nil }
}

actor MIRAImageLoadPipeline {
  static let shared: MIRAImageLoadPipeline = {
#if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--captro-image-recovery-review") {
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [CaptroImageRecoveryFixtureProtocol.self]
      return MIRAImageLoadPipeline(followsNetworkPolicy: true, session: URLSession(configuration: config))
    }
#endif
    return MIRAImageLoadPipeline(followsNetworkPolicy: true)
  }()
  private struct Load {
    let id: UUID
    let task: Task<MIRAImageLoadOutcome, Never>
    var readers: Set<UUID>
  }
  private var inFlight: [String: Load] = [:]
  private let admission: MIRAImageLoadAdmission
  private let followsNetworkPolicy: Bool
  private var policyObserver: NSObjectProtocol?
  private let session: URLSession
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
  private var testLoader: (@Sendable (URL) async -> MIRAImageLoadResult?)?
  private var beforeVisibleJoin: (@Sendable () -> Void)?
  private static let tracesLoads = ProcessInfo.processInfo.arguments.contains("--captro-vertical-diagnostics")

  init(admission: MIRAImageLoadAdmission = MIRAImageLoadAdmission(),
       followsNetworkPolicy: Bool = false,
       session: URLSession = MIRAAPIClient.productionSession,
       testLoader: (@Sendable (URL) async -> MIRAImageLoadResult?)? = nil,
       beforeVisibleJoin: (@Sendable () -> Void)? = nil) {
    self.admission = admission
    self.followsNetworkPolicy = followsNetworkPolicy
    self.testLoader = testLoader
    self.beforeVisibleJoin = beforeVisibleJoin
    self.session = session
  }
  nonisolated var diagnosticSnapshot: MIRAImageLoadAdmission.Snapshot { admission.snapshot }
#else
  private init(followsNetworkPolicy: Bool) {
    admission = MIRAImageLoadAdmission()
    self.followsNetworkPolicy = followsNetworkPolicy
    session = MIRAAPIClient.productionSession
  }
#endif

  private func refreshBudget() {
    guard followsNetworkPolicy else { return }
    let budget = MIRAMediaNetworkPolicy.shared.current
    admission.updateBudget(maximumActive: budget.maximumImageLoads, maximumPrefetch: budget.maximumImagePrefetches)
  }

  private func release(_ reader: UUID, key: String, generation: UUID) {
    guard var load = inFlight[key], load.id == generation else { return }
    load.readers.remove(reader)
    if load.readers.isEmpty {
      load.task.cancel()
      inFlight[key] = nil
    } else { inFlight[key] = load }
  }

  private func wait(for load: Load, reader: UUID, key: String) async -> MIRAImageLoadOutcome {
    await withTaskCancellationHandler {
      let result = await load.task.value
      release(reader, key: key, generation: load.id)
      return Task.isCancelled ? .cancelled : result
    } onCancel: {
      Task { await self.release(reader, key: key, generation: load.id) }
    }
  }

  func image(
    for remoteURL: URL, maxPixelSize: CGFloat,
    expectedScope: String? = nil,
    priority: MIRAImageLoadAdmission.Priority = .visible
  ) async -> MIRAImageLoadResult? {
    await outcome(for: remoteURL, maxPixelSize: maxPixelSize, expectedScope: expectedScope, priority: priority).result
  }

  func outcome(for remoteURL: URL, maxPixelSize: CGFloat, expectedScope: String? = nil,
               priority: MIRAImageLoadAdmission.Priority = .visible) async -> MIRAImageLoadOutcome {
    let scope = expectedScope ?? MIRALocalJSONCache.currentScopeIdentifier
    guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return .cancelled }
    guard remoteURL.isFileURL || MIRANetworkSecurityPolicy.isSecureMediaURL(remoteURL) else { return .failed(.inaccessible) }
    if followsNetworkPolicy {
      if policyObserver == nil {
        policyObserver = NotificationCenter.default.addObserver(forName: MIRAMediaNetworkPolicy.didChange,
          object: nil, queue: nil) { [weak self] _ in Task { await self?.refreshBudget() } }
      }
      refreshBudget()
      if priority == .prefetch && !MIRAMediaNetworkPolicy.shared.current.permitsPrefetch { return .cancelled }
    }
    let resolvedMaxPixelSize = max(64, maxPixelSize)
    let key = "\(scope):\(remoteURL.absoluteString)#\(Int(resolvedMaxPixelSize.rounded()))"

    if let cached = MIRAImageMemoryCache.shared.image(for: remoteURL, maxPixelSize: resolvedMaxPixelSize, scope: scope) {
      MIRAApplePerformanceLogger.event("media_cache_hit", detail: "memory")
      return .loaded(MIRAImageLoadResult(image: cached, source: .memory))
    }

    guard !Task.isCancelled else { return .cancelled }
    let reader = UUID()
    // Budget changes can retire admission before the detached task unwinds.
    // Atomically promote before joining; never attach visible demand to that tombstone.
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
    if priority == .visible, inFlight[key] != nil { beforeVisibleJoin?() }
#endif
    if let existing = inFlight[key], priority == .visible, !admission.promote(existing.id) {
      inFlight[key] = nil
    }
    if var existing = inFlight[key] {
      existing.readers.insert(reader)
      inFlight[key] = existing
      return await wait(for: existing, reader: reader, key: key)
    }

    let requestID = UUID()
    let admission = admission
    let session = session
    admission.register(requestID, priority: priority)
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
    let testLoader = testLoader
#endif
    let task = Task.detached(priority: priority == .visible ? .userInitiated : .utility) { () -> MIRAImageLoadOutcome in
      guard await admission.waitForSlot(requestID) else { return .cancelled }
      defer { admission.release(requestID) }
      guard !Task.isCancelled, scope == MIRALocalJSONCache.currentScopeIdentifier else { return .cancelled }
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
      if Self.tracesLoads && !ProcessInfo.processInfo.arguments.contains("--captro-scroll-performance") {
        let state = admission.snapshot
        print("[CaptroImageLoad] active=\(state.active) prefetch=\(state.activePrefetch) waiting=\(state.waiting) peak=\(state.peakActive)")
      }
      if let testLoader { return await testLoader(remoteURL).map(MIRAImageLoadOutcome.loaded) ?? .failed(.transport) }
#endif
      if remoteURL.isFileURL,
         let data = try? Data(contentsOf: remoteURL),
         let decoded = await MIRAImageDiskCache.decode(data, maxPixelSize: resolvedMaxPixelSize) {
        guard !Task.isCancelled, scope == MIRALocalJSONCache.currentScopeIdentifier else { return .cancelled }
        MIRAImageMemoryCache.shared.store(decoded, for: remoteURL, maxPixelSize: resolvedMaxPixelSize, cost: decoded.miraCacheCost, scope: scope)
        return .loaded(MIRAImageLoadResult(image: decoded, source: .disk))
      }

      if let diskCached = await MIRAImageDiskCache.image(for: remoteURL, maxPixelSize: resolvedMaxPixelSize, scope: scope) {
        guard !Task.isCancelled, scope == MIRALocalJSONCache.currentScopeIdentifier else { return .cancelled }
        MIRAImageMemoryCache.shared.store(diskCached, for: remoteURL, maxPixelSize: resolvedMaxPixelSize, cost: diskCached.miraCacheCost, scope: scope)
        MIRAApplePerformanceLogger.event("media_cache_hit", detail: "disk")
        return .loaded(MIRAImageLoadResult(image: diskCached, source: .disk))
      }

      do {
        guard !Task.isCancelled, scope == MIRALocalJSONCache.currentScopeIdentifier else { return .cancelled }
        MIRAApplePerformanceLogger.event("media_cache_miss", detail: "network")
        var request = URLRequest(url: remoteURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 14
        request.allowsConstrainedNetworkAccess = priority == .visible
        request.setValue("image/jpeg,image/png,*/*;q=0.2", forHTTPHeaderField: "Accept")

        let metric = await MIRAPerformanceMetric.begin(category: "image", label: remoteURL.host ?? remoteURL.path)
        let data: Data
        let response: URLResponse
        do {
          let started = ProcessInfo.processInfo.systemUptime
          (data, response) = try await session.data(for: request)
          MIRAMediaNetworkPolicy.shared.observedDownload(bytes: data.count,
            seconds: ProcessInfo.processInfo.systemUptime - started)
        } catch {
          await metric.finish(status: "error")
          throw error
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        await metric.finish(status: String(status), bytes: data.count)
        guard !Task.isCancelled, scope == MIRALocalJSONCache.currentScopeIdentifier else { return .cancelled }
        if let failure = CaptroImageFailure.response(status: status, mime: response.mimeType) { return .failed(failure) }
        guard data.count <= 24 * 1024 * 1024 else { return .failed(.oversized) }
        guard let decoded = await MIRAImageDiskCache.decode(data, maxPixelSize: resolvedMaxPixelSize) else { return .failed(.invalidData) }
        guard !Task.isCancelled, scope == MIRALocalJSONCache.currentScopeIdentifier else { return .cancelled }

        MIRAImageMemoryCache.shared.store(decoded, for: remoteURL, maxPixelSize: resolvedMaxPixelSize, cost: decoded.miraCacheCost, scope: scope)
        await MIRAImageDiskCache.store(data: data, for: remoteURL, scope: scope)
        return .loaded(MIRAImageLoadResult(image: decoded, source: .network))
      } catch {
        if Task.isCancelled || (error as? URLError)?.code == .cancelled { return .cancelled }
        return .failed(.transport)
      }
    }

    let load = Load(id: requestID, task: task, readers: [reader])
    inFlight[key] = load
    return await wait(for: load, reader: reader, key: key)
  }
}

public struct MIRACachedImage<Content: View, Placeholder: View>: View {
  var pipeline: MIRAImageLoadPipeline = .shared
  let url: String?
  let fallbackURLs: [String]
  let maxPixelSize: CGFloat
  let animatesNetworkLoad: Bool
  let keepsPreviousImageWhileLoading: Bool
  let allowsRetry: Bool
  let showsLoadingStatus: Bool
  let statusRect: CGRect?
  let onLoadFailure: (() -> Void)?
  let onImageLoaded: (UIImage) -> Void
  let content: (Image) -> Content
  let placeholder: () -> Placeholder
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var uiImage: UIImage?
  @State private var loadedURL: URL?
  @State private var loadedScope: String?
  @State private var isImageVisible = false
  @State private var failure: CaptroImageFailure?
  @State private var activeLoad = UUID()
  @State private var wasConnected = MIRAMediaNetworkPolicy.shared.current.connected
  @State private var reconnectAttempts = 0
  @State private var retryGeneration = 0

  public init(
    url: String?,
    fallbackURLs: [String] = [],
    maxPixelSize: CGFloat = MIRAMediaSizing.feedTargetHeight,
    animatesNetworkLoad: Bool = true,
    keepsPreviousImageWhileLoading: Bool = false,
    allowsRetry: Bool = false,
    showsLoadingStatus: Bool = true,
    statusRect: CGRect? = nil,
    onLoadFailure: (() -> Void)? = nil,
    onImageLoaded: @escaping (UIImage) -> Void = { _ in },
    @ViewBuilder content: @escaping (Image) -> Content,
    @ViewBuilder placeholder: @escaping () -> Placeholder
  ) {
    self.url = url
    self.fallbackURLs = fallbackURLs
    self.maxPixelSize = maxPixelSize
    self.animatesNetworkLoad = animatesNetworkLoad
    self.keepsPreviousImageWhileLoading = keepsPreviousImageWhileLoading
    self.allowsRetry = allowsRetry
    self.showsLoadingStatus = showsLoadingStatus
    self.statusRect = statusRect
    self.onLoadFailure = onLoadFailure
    self.onImageLoaded = onImageLoaded
    self.content = content
    self.placeholder = placeholder
  }

  public var body: some View {
    Group {
      if let uiImage, loadedScope == MIRALocalJSONCache.currentScopeIdentifier,
         loadedURL.map({ candidateURLs.contains($0) }) == true {
        content(Image(uiImage: uiImage))
          .opacity(isImageVisible ? 1 : 0)
      } else if let memoryImage = memoryImageForCurrentURL {
        content(Image(uiImage: memoryImage))
      } else {
        placeholder()
      }
    }
    .overlay(alignment: .topLeading) {
      if allowsRetry {
        statusContent
          .frame(width: statusRect?.width, height: statusRect?.height)
          .frame(maxWidth: statusRect == nil ? .infinity : nil, maxHeight: statusRect == nil ? .infinity : nil)
          .offset(x: statusRect?.minX ?? 0, y: statusRect?.minY ?? 0)
      }
    }
    .onChange(of: failure) { _, error in if error != nil { onLoadFailure?() } }
    .task(id: loadTaskID) { await loadImage() }
    .onReceive(NotificationCenter.default.publisher(for: MIRAMediaNetworkPolicy.didChange)) { _ in
      let connected = MIRAMediaNetworkPolicy.shared.current.connected
      defer { wasConnected = connected }
      if connected && !wasConnected && failure?.mayRetryAutomatically == true && reconnectAttempts < 2 {
        reconnectAttempts += 1; retryGeneration += 1
      }
    }
  }

  @ViewBuilder private var statusContent: some View {
    if let failure {
      VStack(spacing: 6) {
        Text(failure.message).font(.caption).multilineTextAlignment(.center)
          .accessibilityIdentifier(failure.unavailable ? "media.image.unavailable" : "media.image.failed")
        if !failure.unavailable {
          Button { retryGeneration += 1 } label: {
            Label("Retry image", systemImage: "arrow.clockwise").font(.caption.weight(.semibold))
              .frame(minWidth: 44, minHeight: 44)
          }.buttonStyle(.plain).accessibilityIdentifier("media.image.retry")
        }
      }.padding(10).background(.regularMaterial)
    } else if showsLoadingStatus && uiImage == nil && memoryImageForCurrentURL == nil {
      ProgressView("Loading image").font(.caption).padding(10).background(.regularMaterial)
        .allowsHitTesting(false).accessibilityIdentifier("media.image.loading")
    }
  }

  private var memoryImageForCurrentURL: UIImage? {
    let resolvedMaxPixelSize = max(64, maxPixelSize)
    for remoteURL in candidateURLs {
      if let image = MIRAImageMemoryCache.shared.image(for: remoteURL, maxPixelSize: resolvedMaxPixelSize) {
        return image
      }
    }
    return nil
  }

  private var loadTaskID: String {
    "\(MIRALocalJSONCache.currentScopeIdentifier)|\(Int(max(64, maxPixelSize).rounded()))|\(retryGeneration)|\(candidateURLStrings.joined(separator: "|"))"
  }

  private var candidateURLStrings: [String] {
    var seen = Set<String>()
    let primary = ([url ?? ""] + fallbackURLs)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    // Only the API/model's explicit same-media URLs. Never unwrap a transform
    // URL to invent an alternate origin that may not have the same authorization.
    return primary
      .filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  private var candidateURLs: [URL] {
    candidateURLStrings.compactMap { URL(string: $0) }
  }

  @MainActor
  private func loadImage() async {
    let generation = UUID()
    activeLoad = generation
    failure = nil
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    let remoteURLs = candidateURLs
    // Bound the complete row recovery, including admission waits and all candidates.
    // No geometry/state identity change. Late results cannot replace the terminal UI.
    let deadline = Task { @MainActor in
      do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { return }
      guard activeLoad == generation, scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
      activeLoad = UUID()
      failure = .transport
    }
    defer { deadline.cancel() }
    guard !remoteURLs.isEmpty else {
      uiImage = nil; loadedURL = nil; loadedScope = nil; failure = .missing
      return
    }
    // Keep an image during same-media refresh/size upgrades, never across reuse.
    if loadedScope != scope || loadedURL.map({ !remoteURLs.contains($0) }) != false {
      uiImage = nil; loadedURL = nil; loadedScope = nil; isImageVisible = false
    }
    let resolvedMaxPixelSize = max(64, maxPixelSize)
    var remaining = remoteURLs
    var lastFailure: CaptroImageFailure = .missing
    for attempt in 0...2 {
      var retryable: [URL] = []
      for remoteURL in remaining {
        let outcome = await pipeline.outcome(for: remoteURL,
          maxPixelSize: resolvedMaxPixelSize, expectedScope: scope)
        guard !Task.isCancelled, activeLoad == generation, scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
        switch outcome {
        case .cancelled:
          // Genuine disappearance/account changes already returned above. A live
          // row must not remain a spinner after an internally cancelled request.
          failure = .transport
          return
        case .loaded(let result):
          uiImage = result.image; loadedURL = remoteURL; loadedScope = scope; failure = nil
          if result.source == .network && animatesNetworkLoad {
            withAnimation(CaptroMotion.mediaFadeAnimation(reduceMotion: reduceMotion)) { isImageVisible = true }
          } else { isImageVisible = true }
          onImageLoaded(result.image)
          return
        case .failed(let cause):
          lastFailure = cause
          if !cause.permitsFallback { failure = cause; return }
          if cause.mayRetryAutomatically { retryable.append(remoteURL) }
        }
      }
      guard attempt < 2, !retryable.isEmpty else { break }
      remaining = retryable
      do { try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 550_000_000) } catch { return }
    }
    guard !Task.isCancelled, activeLoad == generation, scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    failure = lastFailure
  }

}

private extension UIImage {
  var miraCacheCost: Int {
    guard let cgImage else { return 1_000_000 }
    return cgImage.bytesPerRow * cgImage.height
  }
}

public enum MIRAImagePrefetcher {
  public static func prefetch(
    urls: [String],
    maxPixelSize: CGFloat = MIRAMediaSizing.feedTargetHeight,
    limit: Int = 10
  ) async {
    guard MIRAMediaNetworkPolicy.shared.current.permitsPrefetch else { return }
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    let uniqueURLs = Array(orderedUnique(urls)
      .filter { !$0.isVideoURL }
      .prefix(limit))
    guard !uniqueURLs.isEmpty else { return }

    await withTaskGroup(of: Void.self) { group in
      let maxConcurrent = min(4, uniqueURLs.count)
      var nextIndex = 0

      for _ in 0..<maxConcurrent {
        guard !Task.isCancelled else { break }
        let value = uniqueURLs[nextIndex]
        nextIndex += 1
        group.addTask(priority: .utility) {
          await MIRAImagePrefetcher.prefetchImage(value, maxPixelSize: maxPixelSize, scope: scope)
        }
      }

      while await group.next() != nil {
        guard nextIndex < uniqueURLs.count, !Task.isCancelled else { continue }
        let value = uniqueURLs[nextIndex]
        nextIndex += 1
        group.addTask(priority: .utility) {
          await MIRAImagePrefetcher.prefetchImage(value, maxPixelSize: maxPixelSize, scope: scope)
        }
      }
    }
  }

  static func prefetchImage(_ value: String, maxPixelSize: CGFloat, scope: String) async {
    guard !Task.isCancelled, scope == MIRALocalJSONCache.currentScopeIdentifier,
          MIRAMediaNetworkPolicy.shared.current.permitsPrefetch else { return }
    guard let remoteURL = URL(string: value) else { return }
    guard MIRANetworkSecurityPolicy.isSecureMediaURL(remoteURL) else { return }

    let resolvedMaxPixelSize = max(64, maxPixelSize)
    // The shared pipeline owns deduplication and one reader per caller. A second
    // row must retain its interest if the first prefetching row disappears.
    guard !Task.isCancelled, scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    _ = await MIRAImageLoadPipeline.shared.image(
      for: remoteURL, maxPixelSize: resolvedMaxPixelSize, expectedScope: scope, priority: .prefetch
    )
  }

  private static func orderedUnique(_ values: [String]) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for value in values {
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
      result.append(trimmed)
    }
    return result
  }
}

public struct RemoteAvatar: View {
  let url: String?
  let size: CGFloat

  public var body: some View {
    MIRACachedImage(
      url: cleanURL,
      maxPixelSize: max(96, size * 3),
      animatesNetworkLoad: false,
      keepsPreviousImageWhileLoading: true
    ) { image in
      image.resizable().scaledToFill()
    } placeholder: {
      ZStack {
        MIRATheme.Color.surfaceSoft
        Image(systemName: "person.fill")
          .foregroundStyle(MIRATheme.Color.textMuted)
      }
    }
    .frame(width: size, height: size)
    .clipShape(Circle())
  }

  private var cleanURL: String? {
    let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? nil : trimmed
  }
}

public struct MIRAFollowAvatar: View {
  let url: String?
  let size: CGFloat
  let isFollowing: Bool

  public init(url: String?, size: CGFloat, isFollowing: Bool = false) {
    self.url = url
    self.size = size
    self.isFollowing = isFollowing
  }

  public var body: some View {
    ZStack(alignment: .bottomTrailing) {
      RemoteAvatar(url: url, size: size)
      Circle()
        .fill(isFollowing ? MIRATheme.Color.textPrimary : MIRATheme.Color.forest)
        .frame(width: max(18, size * 0.42), height: max(18, size * 0.42))
        .overlay {
          Image(systemName: isFollowing ? "checkmark" : "plus")
            .font(.system(size: max(9, size * 0.22), weight: .bold))
            .foregroundStyle(.white)
        }
        .overlay(Circle().stroke(MIRATheme.Color.surface, lineWidth: 2))
        .offset(x: 2, y: 2)
    }
  }
}

public struct RemoteMediaView: View {
  @State private var networkBudget = MIRAMediaNetworkPolicy.shared.current
  let url: String
  let isVideo: Bool
  let placeholderURL: String?
  let fallbackURL: String?
  let additionalFallbackURLs: [String]
  let contentMode: ContentMode
  let shouldPlay: Bool
  let videoMuted: Bool
  let maxPixelSize: CGFloat
  let showsVideoPlaceholderIcon: Bool
  let placeholderColor: Color
  let placeholderTint: Color
  let plainBackground: Bool
  let prefersPreviewForDataSaver: Bool
  let preparedPreview: UIImage?
  let onDecodedPreview: ((UIImage) -> Void)?
  let imageStatusRect: CGRect?
  let onMediaFailure: (() -> Void)?
  let onVideoProgress: ((Double, AVPlayer) -> Void)?
  let onVideoEnded: (() -> Void)?
  let onMeasuredRatio: (CGFloat) -> Void

  public init(
    url: String,
    isVideo: Bool,
    placeholderURL: String? = nil,
    fallbackURL: String? = nil,
    additionalFallbackURLs: [String] = [],
    contentMode: ContentMode = .fit,
    shouldPlay: Bool = false,
    videoMuted: Bool = false,
    maxPixelSize: CGFloat = MIRAMediaSizing.feedTargetHeight,
    showsVideoPlaceholderIcon: Bool = true,
    placeholderColor: Color = MIRATheme.Color.mediaPlaceholder,
    placeholderTint: Color = MIRATheme.Color.textSecondary.opacity(0.72),
    plainBackground: Bool = false,
    prefersPreviewForDataSaver: Bool = false,
    preparedPreview: UIImage? = nil,
    onDecodedPreview: ((UIImage) -> Void)? = nil,
    imageStatusRect: CGRect? = nil,
    onMediaFailure: (() -> Void)? = nil,
    onVideoProgress: ((Double, AVPlayer) -> Void)? = nil,
    onVideoEnded: (() -> Void)? = nil,
    onMeasuredRatio: @escaping (CGFloat) -> Void = { _ in }
  ) {
    self.onDecodedPreview = onDecodedPreview
    self.preparedPreview = preparedPreview
    self.url = url
    self.isVideo = isVideo
    self.placeholderURL = placeholderURL
    self.fallbackURL = fallbackURL
    self.additionalFallbackURLs = additionalFallbackURLs
    self.contentMode = contentMode
    self.shouldPlay = shouldPlay
    self.videoMuted = videoMuted
    self.maxPixelSize = maxPixelSize
    self.showsVideoPlaceholderIcon = showsVideoPlaceholderIcon
    self.placeholderColor = placeholderColor
    self.placeholderTint = placeholderTint
    self.plainBackground = plainBackground
    self.prefersPreviewForDataSaver = prefersPreviewForDataSaver
    self.imageStatusRect = imageStatusRect
    self.onMediaFailure = onMediaFailure
    self.onVideoProgress = onVideoProgress
    self.onVideoEnded = onVideoEnded
    self.onMeasuredRatio = onMeasuredRatio
  }

  public var body: some View {
    Group {
      if isVideo {
        MIRAResolvedVideoPlayer(
          url: url,
          posterURL: resolvedPlaceholderURL,
          preparedPreview: preparedPreview,
          onDecodedPreview: onDecodedPreview,
          contentMode: contentMode,
          shouldPlay: shouldPlay,
          isMuted: videoMuted,
          showsPlaceholderIcon: showsVideoPlaceholderIcon,
          placeholderColor: placeholderColor,
          placeholderTint: placeholderTint,
          plainBackground: plainBackground,
          onMediaFailure: onMediaFailure, onVideoProgress: onVideoProgress,
          onVideoEnded: onVideoEnded,
          onMeasuredRatio: onMeasuredRatio
        )
          .background(Color.clear)
      } else {
        let previewURL = networkBudget.reducesData ? nil : resolvedPlaceholderURL
        let hasPreview = preparedPreview != nil || previewURL != nil
        ZStack {
          placeholder
          MIRACachedImage(url: networkBudget.reducesData && prefersPreviewForDataSaver ? (resolvedPlaceholderURL ?? url) : url,
            fallbackURLs: [url] + resolvedFallbackURLs + [resolvedPlaceholderURL].compactMap { $0 },
            maxPixelSize: networkBudget.reducesData ? min(maxPixelSize, networkBudget.imagePixelLimit) : maxPixelSize,
            animatesNetworkLoad: !hasPreview, allowsRetry: true, showsLoadingStatus: !plainBackground && !hasPreview,
            statusRect: imageStatusRect, onLoadFailure: onMediaFailure, onImageLoaded: reportRatio) { image in
            image.resizable().aspectRatio(contentMode: contentMode)
          } placeholder: {
            if let preparedPreview {
              Image(uiImage: preparedPreview).resizable().aspectRatio(contentMode: contentMode)
            } else if let previewURL {
              MIRACachedImage(url: previewURL, maxPixelSize: min(maxPixelSize, 520), onImageLoaded: reportRatio) { image in
                image.resizable().aspectRatio(contentMode: contentMode)
                  .blur(radius: contentMode == .fill && !plainBackground ? 8 : 0)
                  .scaleEffect(contentMode == .fill && !plainBackground ? 1.035 : 1)
                  .opacity(0.92)
              } placeholder: {
                Color.clear
              }
            } else {
              Color.clear
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
    .onReceive(NotificationCenter.default.publisher(for: MIRAMediaNetworkPolicy.didChange)) { _ in
      networkBudget = MIRAMediaNetworkPolicy.shared.current
    }
  }

  private var placeholder: some View {
    ZStack {
      placeholderColor
      if !plainBackground {
      LinearGradient(
        colors: [
          MIRATheme.Color.mediaPlaceholderRaised.opacity(0.76),
          placeholderColor,
          MIRATheme.Color.textMuted.opacity(0.18)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
      Image(systemName: "photo")
        .font(.system(size: 22, weight: .light))
        .foregroundStyle(placeholderTint.opacity(0.36))
      }
    }
  }

  private var resolvedPlaceholderURL: String? {
    let trimmed = placeholderURL?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let trimmed, !trimmed.isEmpty, trimmed != url else { return nil }
    return trimmed
  }

  private var resolvedFallbackURLs: [String] {
    var seen = Set([url])
    return ([fallbackURL].compactMap { $0 } + additionalFallbackURLs)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  private func reportRatio(_ image: UIImage) {
    onDecodedPreview?(image)
    guard image.size.width > 0, image.size.height > 0 else { return }
    onMeasuredRatio(image.size.height / image.size.width)
  }
}

struct MIRAResolvedVideoPlayer: View {
  let url: String
  let posterURL: String?
  let preparedPreview: UIImage?
  let onDecodedPreview: ((UIImage) -> Void)?
  let contentMode: ContentMode
  let shouldPlay: Bool
  let isMuted: Bool
  let showsPlaceholderIcon: Bool
  let placeholderColor: Color
  let placeholderTint: Color
  let plainBackground: Bool
  let onMediaFailure: (() -> Void)?
  let onVideoProgress: ((Double, AVPlayer) -> Void)?
  let onVideoEnded: (() -> Void)?
  let onMeasuredRatio: (CGFloat) -> Void
  @Environment(\.captroVideoSoundOutput) private var videoSound
  private var matchingSound: CaptroVideoSoundOutput? {
    videoSound?.source == url ? videoSound : nil
  }
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var player: AVPlayer?
  @State private var thumbnailURL: String?
  @State private var failed = false
  @State private var loadedVideoURL: String?
  @State private var videoMetric: MIRAPerformanceMetric?
  @State private var generatedThumbnail: UIImage?
  @State private var isPlayerReady = false
  @State private var hasPresentedFrame = false
  @State private var globallyPaused = false
  @State private var manualRetry = 0
  @State private var videoRetryAttempt = 0
  @State private var streamReadyRetryAttempt = 0
  @State private var isOnScreen = false
  @State private var wantsPlayback = false
  @State private var wantsMuted = false
  @State private var readinessTask: Task<Void, Never>?

  var body: some View {
    ZStack {
      placeholder

      if let preparedPreview {
        Image(uiImage: preparedPreview).resizable().aspectRatio(contentMode: contentMode)
      } else if let previewURL = currentPosterURL {
        MIRACachedImage(url: previewURL, maxPixelSize: MIRAMediaSizing.feedTargetHeight, onImageLoaded: reportRatio) { image in
          image.resizable().aspectRatio(contentMode: contentMode)
        } placeholder: {
          Color.clear
        }
      } else if let generatedThumbnail {
        Image(uiImage: generatedThumbnail)
          .resizable()
          .aspectRatio(contentMode: contentMode)
      }

      if let player {
        MIRAVideoPlayerView(player: player, contentMode: contentMode) { presentedPlayer, ready in
          guard self.player === presentedPlayer else { return }
          hasPresentedFrame = ready
          if ready { MIRAPerformanceTimeline.markOnce("time_to_first_video_frame", detail: "layer_presented") }
        }
          .opacity(hasPresentedFrame ? 1 : 0)
          .animation(preparedPreview == nil ? CaptroMotion.mediaFadeAnimation(reduceMotion: reduceMotion) : nil, value: hasPresentedFrame)
          .onChange(of: matchingSound, initial: true) { old, new in
            old?.music.detachVideo(player, source: url)
            new?.music.attachVideo(player, source: url)
          }
          .onChange(of: self.player) { old, new in
            if let old { matchingSound?.music.detachVideo(old, source: url) }
            if let new { matchingSound?.music.attachVideo(new, source: url) }
          }
          .onAppear { syncPlayback(player) }
          .onDisappear {
            matchingSound?.music.detachVideo(player, source: url)
            MIRAPlaybackCoordinator.releaseVideo(player)
            stopVideoMetric(status: "disappear")
          }
      }

      if failed {
        Button {
          videoRetryAttempt = 0
          streamReadyRetryAttempt = 0
          manualRetry += 1
        } label: {
          Label("Retry video", systemImage: "arrow.clockwise")
            .font(.caption.weight(.semibold)).frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityHint("The video could not play.")
        .foregroundStyle(MIRATheme.Color.textSecondary)
        .padding(12)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
      }
    }
    .onChange(of: failed) { _, failed in if failed { onMediaFailure?() } }
    .task(id: hasPresentedFrame && shouldPlay && onVideoProgress != nil) {
      guard hasPresentedFrame, shouldPlay, let onVideoProgress, let player else { return }
      while !Task.isCancelled {
        let duration = player.currentItem?.duration.seconds ?? 0
        let elapsed = player.currentTime().seconds
        if elapsed.isFinite {
          onVideoProgress(duration.isFinite && duration > 0 ? min(1, max(0, elapsed / duration)) : 0, player)
        }
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      }
    }
    .task(id: playbackTaskID) { await configurePlayer() }
    .onAppear {
      isOnScreen = true
      wantsPlayback = shouldPlay
      wantsMuted = isMuted
      guard shouldPlay else { return }
      globallyPaused = false
      if let player {
        syncPlayback(player)
      }
    }
    .onChange(of: shouldPlay) { _, requested in
      wantsPlayback = requested
      if requested && isOnScreen { globallyPaused = false }
      if let player {
        syncPlayback(player)
      }
    }
    .onChange(of: isMuted) { _, requested in
      wantsMuted = requested
      if let player { syncPlayback(player) }
    }
    .onDisappear {
      isOnScreen = false
      readinessTask?.cancel()
      readinessTask = nil
      wantsPlayback = false
      globallyPaused = true
      streamReadyRetryAttempt += 1
      videoRetryAttempt += 1
      if let player {
        MIRAPlaybackCoordinator.releaseVideo(player)
        player.replaceCurrentItem(with: nil)
      }
      hasPresentedFrame = false
      player = nil
      isPlayerReady = false
    }
    .onReceive(NotificationCenter.default.publisher(for: .miraPlaybackShouldPause)) { _ in
      pauseForGlobalInterruption()
    }
    .onReceive(NotificationCenter.default.publisher(for: .miraPlaybackMayResume)) { _ in
      resumeAfterGlobalInterruption()
    }
    .onReceive(NotificationCenter.default.publisher(for: MIRAMediaNetworkPolicy.didChange)) { _ in
      if let item = player?.currentItem { configurePlayerItemForFastStoryPlayback(item) }
    }
    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
      guard let player, let item = notification.object as? AVPlayerItem,
            item === player.currentItem, wantsPlayback, isOnScreen, !globallyPaused,
            MIRAPlaybackCoordinator.ownsVideo(player) else { return }
      onVideoEnded?()
      // A Story follows its viewer's queue. Do not replay its first frame or
      // seek the soundtrack while the next Story is taking over.
      if onVideoProgress != nil || matchingSound != nil { player.pause(); return }
      player.seek(to: .zero)
      syncPlayback(player)
    }
  }

  private var playbackTaskID: String {
    "\(url)|\(shouldPlay ? "play" : "poster")|\(manualRetry)"
  }

  private var placeholder: some View {
    ZStack {
      placeholderColor
      if !plainBackground {
      LinearGradient(
        colors: [
          MIRATheme.Color.mediaPlaceholderRaised.opacity(0.72),
          placeholderColor,
          MIRATheme.Color.textMuted.opacity(0.16)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
      if showsPlaceholderIcon {
        Image(systemName: "play.fill")
          .font(.system(size: 24, weight: .semibold))
          .foregroundStyle(placeholderTint.opacity(0.42))
      }
      }
    }
  }

  private var currentPosterURL: String? {
    normalizedPreviewURL(posterURL) ?? normalizedPreviewURL(thumbnailURL)
  }

  private func normalizedPreviewURL(_ value: String?) -> String? {
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let trimmed, !trimmed.isEmpty, trimmed != url else { return nil }
    return trimmed
  }

  @MainActor
  private func configurePlayer() async {
    if loadedVideoURL != url {
      readinessTask?.cancel()
      if let player { MIRAPlaybackCoordinator.releaseVideo(player) }
      stopVideoMetric(status: "url_changed")
      hasPresentedFrame = false
      player = nil
      thumbnailURL = nil
      generatedThumbnail = nil
      failed = false
      isPlayerReady = false
      videoRetryAttempt = 0
      streamReadyRetryAttempt = 0
      loadedVideoURL = url
    } else if failed && shouldPlay {
      player?.pause()
      hasPresentedFrame = false
      player = nil
      isPlayerReady = false
      failed = false
    }

    let directURL = URL(string: url)
    // A remote poster extraction can download MP4 data independently of the
    // player and prefetch budget. Never start one for every mounted idle slide.
    // Stream videos use their supplied poster; local captures can extract safely.
    if let directURL, directURL.isFileURL, directURL.isPlayableFileOrRemoteVideo,
       preparedPreview == nil, generatedThumbnail == nil, currentPosterURL == nil {
      Task { await loadGeneratedThumbnail(for: directURL, expectedURL: url) }
    }

    if !shouldPlay {
      if let player {
        player.pause()
      }
      if currentPosterURL == nil && url.lowercased().hasPrefix("cfstream:")
          && MIRAMediaNetworkPolicy.shared.current.permitsPrefetch {
        await resolveCloudflareStream(createPlayer: false, expectedURL: url)
      }
      return
    }

    failed = false
    if let player {
      syncPlayback(player)
      return
    }

    if let prewarmedPlayer = MIRAVideoPrewarmManager.shared.consumePreparedPlayer(for: url) {
      if let info = MIRAVideoPrewarmManager.shared.streamInfo(for: url) {
        thumbnailURL = info.thumbnail
      }
      configurePlayback(for: prewarmedPlayer)
      prewarmedPlayer.isMuted = isMuted
      prewarmedPlayer.volume = isMuted ? 0 : 1
      player = prewarmedPlayer
      isPlayerReady = prewarmedPlayer.currentItem?.status == .readyToPlay
      await startVideoMetric(label: "prewarmed")
      syncPlayback(prewarmedPlayer)
      observeReadiness(prewarmedPlayer, expectedURL: url)
      return
    }

    if let directURL, directURL.isPlayableFileOrRemoteVideo {
#if CAPTRO_PERFORMANCE_REVIEW
      let work = CaptroScrollWorkMetrics.begin()
#endif
      let item = AVPlayerItem(url: directURL)
      configurePlayerItemForFastStoryPlayback(item)
      let avPlayer = AVPlayer(playerItem: item)
      configurePlayback(for: avPlayer)
#if CAPTRO_PERFORMANCE_REVIEW
      CaptroScrollWorkMetrics.end("directPlayerSetup", start: work)
#endif
      player = avPlayer
      isPlayerReady = false
      await startVideoMetric(label: directURL.host ?? directURL.path)
      syncPlayback(avPlayer)
      observeReadiness(avPlayer, expectedURL: url)
      return
    }

    guard url.lowercased().hasPrefix("cfstream:") else {
      failed = true
      return
    }

    await resolveCloudflareStream(createPlayer: true, expectedURL: url)
  }

  @MainActor
  private func resolveCloudflareStream(createPlayer: Bool, expectedURL: String) async {
    if let cachedInfo = MIRAVideoPrewarmManager.shared.streamInfo(for: url) {
      guard loadedVideoURL == expectedURL, !Task.isCancelled else { return }
      applyStreamPlaybackInfo(cachedInfo, createPlayer: createPlayer)
      return
    }

    let uid = String(url.dropFirst("cfstream:".count))

    do {
      let metric = await MIRAPerformanceMetric.begin(category: "network", label: "STREAM \(uid)")
      do {
        let result = try await MIRAStreamPlaybackResolver.playbackInfo(for: uid)
        await metric.finish(status: "\(result.status)", bytes: result.bytes)
        guard loadedVideoURL == expectedURL, !Task.isCancelled else { return }
        applyStreamPlaybackInfo(result.info, createPlayer: createPlayer)
      } catch {
        await metric.finish(status: "error")
        throw error
      }
    } catch {
      guard loadedVideoURL == expectedURL, !Task.isCancelled else { return }
      if createPlayer {
        failed = false
        stopVideoMetric(status: "error")
        scheduleStreamReadyRetry(expectedURL: url)
      }
    }
  }

  @MainActor
  private func applyStreamPlaybackInfo(_ info: MIRAStreamPlaybackInfo, createPlayer: Bool) {
#if CAPTRO_PERFORMANCE_REVIEW
    let work = CaptroScrollWorkMetrics.begin()
    defer { CaptroScrollWorkMetrics.end("streamPlayerSetup", start: work) }
#endif
    thumbnailURL = info.thumbnail
    guard !createPlayer || (isOnScreen && wantsPlayback) else { return }
    if createPlayer, let player {
      syncPlayback(player)
      return
    }
    if createPlayer, let hls = info.hls?.trimmingCharacters(in: .whitespacesAndNewlines), !hls.isEmpty, let hlsURL = URL(string: hls) {
      let item = AVPlayerItem(url: hlsURL)
      configurePlayerItemForFastStoryPlayback(item)
      let avPlayer = AVPlayer(playerItem: item)
      configurePlayback(for: avPlayer)
      player = avPlayer
      isPlayerReady = false
      Task { await startVideoMetric(label: "stream \(info.uid ?? "video")") }
      syncPlayback(avPlayer)
      observeReadiness(avPlayer, expectedURL: url)
    } else if createPlayer {
      failed = false
      stopVideoMetric(status: "not_ready")
      scheduleStreamReadyRetry(expectedURL: url)
    } else {
      failed = false
    }
  }

  @MainActor
  private func scheduleStreamReadyRetry(expectedURL: String) {
    guard shouldPlay, expectedURL.lowercased().hasPrefix("cfstream:"), streamReadyRetryAttempt < 30 else {
      if shouldPlay, expectedURL.lowercased().hasPrefix("cfstream:") {
        failed = true
      }
      return
    }
    streamReadyRetryAttempt += 1
    let attempt = streamReadyRetryAttempt
    let delay = UInt64(min(900 + attempt * 250, 4_000)) * 1_000_000
    Task {
      try? await Task.sleep(nanoseconds: delay)
      await MainActor.run {
        guard shouldPlay, loadedVideoURL == expectedURL, streamReadyRetryAttempt == attempt, player == nil else { return }
        MIRAApplePerformanceLogger.event("stream_video_retry_ready", detail: "attempt=\(attempt)")
        Task { await resolveCloudflareStream(createPlayer: true, expectedURL: expectedURL) }
      }
    }
  }

  @MainActor
  private func loadGeneratedThumbnail(for directURL: URL, expectedURL: String) async {
    guard generatedThumbnail == nil else { return }
    let image = await Self.generateVideoThumbnail(for: directURL)
    guard loadedVideoURL == expectedURL else { return }
    generatedThumbnail = image
    if let image {
      reportRatio(image)
    }
  }

  @MainActor
  private func observeReadiness(_ expectedPlayer: AVPlayer, expectedURL: String) {
    readinessTask?.cancel()
    readinessTask = Task { await markPlayerReady(expectedPlayer, expectedURL: expectedURL) }
  }

  @MainActor
  private func markPlayerReady(_ expectedPlayer: AVPlayer, expectedURL: String) async {
    guard let item = expectedPlayer.currentItem else { return }
    for await status in MIRAVideoReadiness.statuses(of: item) {
      guard !Task.isCancelled, loadedVideoURL == expectedURL, player === expectedPlayer,
            expectedPlayer.currentItem === item else { return }
      if status == .readyToPlay {
        withAnimation(CaptroMotion.mediaFadeAnimation(reduceMotion: reduceMotion)) {
          isPlayerReady = true
        }
        failed = false
        videoRetryAttempt = 0
        streamReadyRetryAttempt = 0
        stopVideoMetric(status: "ready")
        syncPlayback(expectedPlayer)
        return
      }
      if status == .failed {
        isPlayerReady = false
        stopVideoMetric(status: "failed")
        if canRetryVideo(expectedURL: expectedURL) {
          failed = false
          scheduleVideoRetry(expectedURL: expectedURL)
        } else {
          failed = true
        }
        return
      }
    }
  }

  @MainActor
  private func scheduleVideoRetry(expectedURL: String) {
    guard shouldPlay, videoRetryAttempt < 6 else {
      if shouldPlay { failed = true }
      return
    }
    videoRetryAttempt += 1
    let attempt = videoRetryAttempt
    Task {
      try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_200_000_000)
      await MainActor.run {
        guard shouldPlay, loadedVideoURL == expectedURL, videoRetryAttempt == attempt else { return }
        if let player { MIRAPlaybackCoordinator.releaseVideo(player) }
        hasPresentedFrame = false
        player = nil
        isPlayerReady = false
        failed = false
        MIRAApplePerformanceLogger.event("video_retry_prepare", detail: "attempt=\(attempt)")
        Task { await configurePlayer() }
      }
    }
  }

  private func canRetryVideo(expectedURL: String) -> Bool {
    shouldPlay && videoRetryAttempt < 6 && (
      expectedURL.lowercased().hasPrefix("cfstream:")
        || expectedURL.isVideoURL
    )
  }

  private func reportRatio(_ image: UIImage) {
    onDecodedPreview?(image)
    guard image.size.width > 0, image.size.height > 0 else { return }
    onMeasuredRatio(image.size.height / image.size.width)
  }

  nonisolated static func generateVideoThumbnail(for url: URL) async -> UIImage? {
    let size = CGSize(width: MIRAMediaSizing.feedTargetWidth, height: MIRAMediaSizing.feedTargetHeight)
    guard let frame = await CaptroCarouselFirstFrame.decode(url, maximumSize: size) else { return nil }
    return UIImage(cgImage: frame)
  }

  @MainActor
  private func startVideoMetric(label: String) async {
    guard videoMetric == nil else { return }
    videoMetric = await MIRAPerformanceMetric.begin(category: "video", label: label)
  }

  @MainActor
  private func stopVideoMetric(status: String) {
    guard let metric = videoMetric else { return }
    videoMetric = nil
    Task { await metric.finish(status: status) }
  }

  @MainActor
  private func syncPlayback(_ player: AVPlayer) {
    guard self.player === player, loadedVideoURL == url else {
      MIRAPlaybackCoordinator.releaseVideo(player)
      return
    }
    // Read live state, not the `shouldPlay` value captured by an older async
    // readiness/retry task before another carousel item took ownership.
    if wantsPlayback && isOnScreen && !globallyPaused {
      let alreadyOwnsAudio = MIRAPlaybackCoordinator.ownsVideo(player)
      MIRAPlaybackCoordinator.activateVideo(player, id: url)
      if !wantsMuted {
        if !alreadyOwnsAudio || player.isMuted { configureAudioSession() }
        CaptroStampMusicPlayback.stopActive()
      }
      player.isMuted = wantsMuted
      player.volume = wantsMuted ? 0 : 1
      player.play()
    } else {
      MIRAPlaybackCoordinator.releaseVideo(player)
    }
  }

  @MainActor
  private func configurePlayback(for player: AVPlayer) {
    player.actionAtItemEnd = .none
    player.automaticallyWaitsToMinimizeStalling = true
    player.isMuted = isMuted
    player.volume = isMuted ? 0 : 1
    if let item = player.currentItem {
      configurePlayerItemForFastStoryPlayback(item)
    }
  }

  @MainActor
  private func pauseForGlobalInterruption() {
    globallyPaused = true
    if let player { MIRAPlaybackCoordinator.releaseVideo(player) }
  }

  @MainActor
  private func resumeAfterGlobalInterruption() {
    globallyPaused = false
    guard let player else { return }
    syncPlayback(player)
  }

  @MainActor
  private func configureAudioSession() {
#if CAPTRO_PERFORMANCE_REVIEW
    let work = CaptroScrollWorkMetrics.begin()
    defer { CaptroScrollWorkMetrics.end("audioSessionActivation", start: work) }
#endif
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .moviePlayback)
      try session.setActive(true)
    } catch {
      // Keep the video visible even if iOS refuses the audio session.
    }
  }

  private func configurePlayerItemForFastStoryPlayback(_ item: AVPlayerItem) {
    MIRAVideoBufferingPolicy.apply(to: item, budget: MIRAMediaNetworkPolicy.shared.current)
  }

}

private struct MIRAVideoPlayerView: UIViewRepresentable {
  let player: AVPlayer
  let contentMode: ContentMode
  let onReadiness: (AVPlayer, Bool) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  @MainActor final class Coordinator {
    var observation: NSKeyValueObservation?
    var generation = UUID()
    var player: AVPlayer?
    var item: AVPlayerItem?
    func bind(_ view: PlayerView, player: AVPlayer, callback: @escaping (AVPlayer, Bool) -> Void) {
      guard self.player !== player || item !== player.currentItem else { return }
      observation = nil
      generation = UUID()
      self.player = player
      item = player.currentItem
      let expected = generation
      view.playerLayer.player = player
      // Never reveal the new layer using readiness left over from another item.
      view.playerLayer.opacity = 0
      observation = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak view] layer, _ in
        let ready = layer.isReadyForDisplay
        Task { @MainActor in
          guard let self, let view, self.generation == expected,
                self.player === player, self.item === player.currentItem else { return }
          view.playerLayer.opacity = ready ? 1 : 0
          callback(player, ready)
        }
      }
    }
    func invalidate() { generation = UUID(); observation = nil; player = nil; item = nil }
  }

  static func dismantleUIView(_ uiView: PlayerView, coordinator: Coordinator) {
    coordinator.invalidate()
    uiView.playerLayer.player = nil
  }

  func makeUIView(context: Context) -> PlayerView {
#if CAPTRO_PERFORMANCE_REVIEW
    let work = CaptroScrollWorkMetrics.begin()
    defer { CaptroScrollWorkMetrics.end("playerLayerCreate", start: work) }
#endif
    let view = PlayerView()
    view.backgroundColor = .clear
    context.coordinator.bind(view, player: player, callback: onReadiness)
    view.playerLayer.backgroundColor = UIColor.clear.cgColor
    view.playerLayer.videoGravity = videoGravity
    return view
  }

  func updateUIView(_ uiView: PlayerView, context: Context) {
#if CAPTRO_PERFORMANCE_REVIEW
    let work = CaptroScrollWorkMetrics.begin()
    defer { CaptroScrollWorkMetrics.end("playerLayerUpdate", start: work) }
#endif
    uiView.backgroundColor = .clear
    context.coordinator.bind(uiView, player: player, callback: onReadiness)
    uiView.playerLayer.backgroundColor = UIColor.clear.cgColor
    uiView.playerLayer.videoGravity = videoGravity
  }

  private var videoGravity: AVLayerVideoGravity {
    contentMode == .fill ? .resizeAspectFill : .resizeAspect
  }

  final class PlayerView: UIView {
    override class var layerClass: AnyClass {
      AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
      layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
      super.init(coder: coder)
      backgroundColor = .clear
    }
  }
}

public struct MIRAAdaptiveMediaView: View {
  let urls: [String]
  let cornerRadius: CGFloat
  let maxSingleImageHeight: CGFloat
  let carouselHeight: CGFloat
  let singleImageContentMode: ContentMode
  let shouldPlay: Bool
  let onMediaRatioChange: (String, CGFloat) -> Void
  @State private var selectedIndex = 0

  public init(
    urls: [String],
    cornerRadius: CGFloat = 0,
    maxSingleImageHeight: CGFloat = min(UIScreen.main.bounds.width * 1.18, 560),
    carouselHeight: CGFloat = min(UIScreen.main.bounds.width * 1.08, 520),
    singleImageContentMode: ContentMode = .fill,
    shouldPlay: Bool = true,
    onMediaRatioChange: @escaping (String, CGFloat) -> Void = { _, _ in }
  ) {
    self.urls = urls
    self.cornerRadius = cornerRadius
    self.maxSingleImageHeight = maxSingleImageHeight
    self.carouselHeight = carouselHeight
    self.singleImageContentMode = singleImageContentMode
    self.shouldPlay = shouldPlay
    self.onMediaRatioChange = onMediaRatioChange
  }

  public var body: some View {
    Group {
      if let url = urls.first, urls.count == 1, !url.isVideoURL {
        RemoteMediaView(
          url: url,
          isVideo: false,
          contentMode: singleImageContentMode,
          onMeasuredRatio: { onMediaRatioChange(url, $0) }
        )
          .frame(maxWidth: .infinity)
          .frame(height: maxSingleImageHeight)
          .background(Color.clear)
      } else {
        TabView(selection: $selectedIndex) {
          ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
            RemoteMediaView(
              url: url,
              isVideo: url.isVideoURL,
              shouldPlay: shouldPlay && selectedIndex == index,
              onMeasuredRatio: { onMediaRatioChange(url, $0) }
            )
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .tag(index)
          }
        }
        .tabViewStyle(.page(indexDisplayMode: urls.count > 1 ? .automatic : .never))
        .frame(maxWidth: .infinity)
        .frame(height: carouselHeight)
        .background(Color.clear)
        .onChange(of: urls) { _, _ in selectedIndex = 0 }
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
  }
}

public enum MIRAMediaSizing {
  public static let feedTargetWidth: CGFloat = 1440
  public static let feedTargetHeight: CGFloat = 1536
  public static let feedPreviewRatio: CGFloat = 4.0 / 3.0
  public static let feedLandscapeRatio: CGFloat = 3.0 / 4.0
  public static let feedWideLandscapeRatio: CGFloat = 9.0 / 16.0
  public static let feedTallPortraitRatio: CGFloat = 1536.0 / 999.0
  public static let feedSquareRatio: CGFloat = 1
  public static let feedShortPortraitRatio: CGFloat = 5.0 / 4.0
  public static let feedTallRatio: CGFloat = feedTallPortraitRatio
  public static let feedImmersiveRatio: CGFloat = feedTallPortraitRatio
  public static let profileGridRatio: CGFloat = 5.0 / 4.0
  public static let fullVerticalRatio: CGFloat = 16.0 / 9.0
  public static let maxMainFeedScreenHeightFraction: CGFloat = 0.78
  public static let supportedPostHeightToWidthRatios: [CGFloat] = [
    feedWideLandscapeRatio,
    feedLandscapeRatio,
    feedTallPortraitRatio,
    feedShortPortraitRatio,
    feedPreviewRatio,
    feedSquareRatio,
  ]

  public static func feedHeight(
    for urls: [String],
    aspectRatios: [CGFloat] = [],
    width: CGFloat = UIScreen.main.bounds.width
  ) -> CGFloat {
    if let ratio = aspectRatios.first(where: { $0.isFinite && $0 > 0 }) {
      return boundedHeight(width * supportedFeedHeightToWidthRatio(ratio), width: width)
    }

    let lowercased = urls.map { $0.lowercased() }
    if let ratio = lowercased.compactMap({ flexibleDimensionsRatio(in: $0) ?? aspectRatioHint(in: $0) }).first {
      return boundedHeight(width * supportedFeedHeightToWidthRatio(ratio), width: width)
    }

    return boundedHeight(width * feedPreviewRatio, width: width)
  }

  public static func mainFeedHeight(
    for urls: [String],
    aspectRatios: [CGFloat] = [],
    width: CGFloat = UIScreen.main.bounds.width,
    screenHeight: CGFloat = UIScreen.main.bounds.height
  ) -> CGFloat {
    let displayRatio = mainFeedDisplayRatio(for: urls, aspectRatios: aspectRatios)
    return width * displayRatio
  }

  public static func mainFeedDisplayRatio(
    for urls: [String],
    aspectRatios: [CGFloat] = []
  ) -> CGFloat {
    if let ratio = aspectRatios.first, ratio.isFinite, ratio > 0 {
      return homeDisplayRatio(ratio)
    }
    let lowercased = urls.prefix(1).map { $0.lowercased() }
    if let ratio = lowercased.compactMap({ flexibleDimensionsRatio(in: $0) ?? aspectRatioHint(in: $0) }).first {
      return homeDisplayRatio(ratio)
    }
    return feedShortPortraitRatio
  }

  /// Home crops only. Supported source ratios retain their distinct heights;
  /// unusually tall imports resolve to the tallest supported Home crop.
  public static let homeHeightToWidthRatios: [CGFloat] = [9.0 / 16, 1, 5.0 / 4, 4.0 / 3]
  public static func homeDisplayRatio(_ sourceRatio: CGFloat) -> CGFloat {
    guard sourceRatio.isFinite, sourceRatio > 0 else { return feedShortPortraitRatio }
    return 1 / CaptroPostMediaGeometry.selectedRatio(for: 1 / sourceRatio)
  }

  public static func detailHeight(
    for urls: [String],
    aspectRatios: [CGFloat] = [],
    width: CGFloat = UIScreen.main.bounds.width
  ) -> CGFloat {
    let ideal = feedHeight(for: urls, aspectRatios: aspectRatios, width: width)
    // Detail pages need room for the title/caption and the fixed action/comment bar.
    // Portrait media is still displayed large, but it cannot push controls off-screen.
    let readableDetailHeight = UIScreen.main.bounds.height * 0.48
    return min(ideal, readableDetailHeight)
  }

  public static func heightToWidthRatio(forFormat format: String?) -> CGFloat? {
    guard let format else { return nil }
    return aspectRatioHint(in: format.lowercased()).map(supportedFeedHeightToWidthRatio)
  }

  private static func flexibleDimensionsRatio(in value: String) -> CGFloat? {
    let normalized = (value.removingPercentEncoding ?? value)
      .replacingOccurrences(of: "×", with: "x")
      .replacingOccurrences(of: "Ã—", with: "x")
      .replacingOccurrences(of: "%C3%97", with: "x")
      .replacingOccurrences(of: "%c3%97", with: "x")
    let pattern = #"(?<!\d)(\d{3,5})\s*[xX]\s*(\d{3,5})(?!\d)"#
    guard let expression = try? NSRegularExpression(pattern: pattern) else { return dimensionsRatio(in: value) }
    let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
    guard let match = expression.firstMatch(in: normalized, range: range), match.numberOfRanges == 3,
          let widthRange = Range(match.range(at: 1), in: normalized),
          let heightRange = Range(match.range(at: 2), in: normalized) else {
      return namedDimensionsRatio(in: normalized) ?? dimensionsRatio(in: value)
    }
    let mediaWidth = CGFloat(Double(String(normalized[widthRange])) ?? 0)
    let mediaHeight = CGFloat(Double(String(normalized[heightRange])) ?? 0)
    guard mediaWidth > 0, mediaHeight > 0 else { return namedDimensionsRatio(in: normalized) ?? dimensionsRatio(in: value) }
    return mediaHeight / mediaWidth
  }

  private static func boundedHeight(_ height: CGFloat, width: CGFloat) -> CGFloat {
    min(height, UIScreen.main.bounds.height * maxMainFeedScreenHeightFraction)
  }

  private static func supportedFeedHeightToWidthRatio(_ ratio: CGFloat) -> CGFloat {
    supportedPostHeightToWidthRatio(ratio)
  }

  public static func supportedPostHeightToWidthRatio(_ ratio: CGFloat) -> CGFloat {
    guard ratio.isFinite, ratio > 0 else { return feedPreviewRatio }
    return ratio
  }

  public static func boundedFeedHeightToWidthRatio(_ ratio: CGFloat) -> CGFloat {
    supportedPostHeightToWidthRatio(ratio)
  }

  private static func dimensionsRatio(in value: String) -> CGFloat? {
    let pattern = #"(?<!\d)(\d{3,5})\s*[xX×]\s*(\d{3,5})(?!\d)"#
    guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
    let range = NSRange(value.startIndex..<value.endIndex, in: value)
    guard let match = expression.firstMatch(in: value, range: range), match.numberOfRanges == 3 else { return nil }
    guard
      let widthRange = Range(match.range(at: 1), in: value),
      let heightRange = Range(match.range(at: 2), in: value)
    else { return nil }
    let mediaWidth = CGFloat(Double(String(value[widthRange])) ?? 0)
    let mediaHeight = CGFloat(Double(String(value[heightRange])) ?? 0)
    guard mediaWidth > 0, mediaHeight > 0 else { return nil }
    return supportedFeedHeightToWidthRatio(mediaHeight / mediaWidth)
  }

  private static func namedDimensionsRatio(in value: String) -> CGFloat? {
    let width = captureNumber(in: value, pattern: #"(?i)(?:width|w)[=:_-](\d{2,5})"#)
    let height = captureNumber(in: value, pattern: #"(?i)(?:height|h)[=:_-](\d{2,5})"#)
    guard width > 0, height > 0 else { return nil }
    return supportedFeedHeightToWidthRatio(height / width)
  }

  private static func captureNumber(in value: String, pattern: String) -> CGFloat {
    guard let expression = try? NSRegularExpression(pattern: pattern) else { return 0 }
    let range = NSRange(value.startIndex..<value.endIndex, in: value)
    guard let match = expression.firstMatch(in: value, range: range),
          match.numberOfRanges > 1,
          let numberRange = Range(match.range(at: 1), in: value) else {
      return 0
    }
    return CGFloat(Double(String(value[numberRange])) ?? 0)
  }

  private static func aspectRatioHint(in value: String) -> CGFloat? {
    let decoded = (value.removingPercentEncoding ?? value)
      .lowercased()
      .replacingOccurrences(of: "×", with: "x")
      .replacingOccurrences(of: "Ã—", with: "x")
    if containsRatio("4", "3", in: decoded) { return 3.0 / 4.0 }
    if containsRatio("0.65", "1", in: decoded) { return 1536.0 / 999.0 }
    if containsRatio("4", "5", in: decoded) { return 5.0 / 4.0 }
    if containsRatio("3", "4", in: decoded) { return 4.0 / 3.0 }
    if containsRatio("1", "1", in: decoded) { return 1 }
    if decoded.contains("portrait") { return feedPreviewRatio }
    return nil
  }

  private static func containsRatio(_ width: String, _ height: String, in value: String) -> Bool {
    let normalized = value
      .replacingOccurrences(of: "×", with: "x")
      .replacingOccurrences(of: "Ã—", with: "x")
    let plainTokens = [
      "\(width):\(height)",
      "\(width)x\(height)",
      "\(width)_\(height)",
      "\(width)-\(height)"
    ]
    if plainTokens.contains(where: { normalized.contains($0) }) {
      return true
    }
    let escapedWidth = NSRegularExpression.escapedPattern(for: width)
    let escapedHeight = NSRegularExpression.escapedPattern(for: height)
    let pattern = #"(?<![\d.])\#(escapedWidth)\s*[:x×]\s*\#(escapedHeight)(?![\d.])"#
    guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
      return false
    }
    let range = NSRange(value.startIndex..<value.endIndex, in: value)
    return expression.firstMatch(in: value, range: range) != nil
  }
}

public struct MIRAStatButton: View {
  let systemImage: String
  let value: Int
  let action: () -> Void

  public var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Image(systemName: systemImage)
        Text(compact(value))
      }
      .font(.system(size: 15, weight: .medium))
      .foregroundStyle(MIRATheme.Color.textPrimary)
      .frame(minHeight: 44)
    }
    .buttonStyle(.plain)
  }

  private func compact(_ value: Int) -> String {
    if value >= 1_000_000 { return "\(value / 1_000_000)M" }
    if value >= 1_000 { return "\(value / 1_000)K" }
    return "\(value)"
  }
}

public struct MIRASaveToCollectionSheet: View {
  private let options: [MIRASaveCollectionOption] = [
    .init(title: "Inspiration", systemImage: "lightbulb"),
    .init(title: "Outfits", systemImage: "tshirt"),
    .init(title: "Places", systemImage: "mappin.and.ellipse"),
    .init(title: "Food", systemImage: "fork.knife"),
    .init(title: "Photos", systemImage: "photo.on.rectangle"),
    .init(title: "Videos", systemImage: "play.rectangle")
  ]

  let isSaved: Bool
  let onSelect: (String) -> Void
  let onRemove: () -> Void
  let onClose: () -> Void

  public init(
    isSaved: Bool,
    onSelect: @escaping (String) -> Void,
    onRemove: @escaping () -> Void,
    onClose: @escaping () -> Void
  ) {
    self.isSaved = isSaved
    self.onSelect = onSelect
    self.onRemove = onRemove
    self.onClose = onClose
  }

  public var body: some View {
    VStack(spacing: 0) {
      Capsule()
        .fill(MIRATheme.Color.textMuted.opacity(0.24))
        .frame(width: 42, height: 5)
        .padding(.top, 10)
        .padding(.bottom, MIRATheme.Space.sm)

      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text("Save to")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(MIRATheme.Color.textPrimary)
          Text("Choose the collection for this post.")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(MIRATheme.Color.textMuted)
        }
        Spacer()
        Button {
          CaptroHaptics.light()
          onClose()
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(MIRATheme.Color.textSecondary)
            .frame(width: 34, height: 34)
            .background(MIRATheme.Color.surfaceSoft)
            .clipShape(Circle())
        }
        .buttonStyle(.miraPress)
      }
      .padding(.horizontal, MIRATheme.Space.lg)
      .padding(.bottom, MIRATheme.Space.md)

      LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
        ForEach(options) { option in
          Button {
            CaptroHaptics.light()
            onSelect(option.title)
          } label: {
            HStack(spacing: 10) {
              Image(systemName: option.systemImage)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(MIRATheme.Color.surface)
                .clipShape(Circle())
              Text(option.title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
              Spacer(minLength: 0)
            }
            .foregroundStyle(MIRATheme.Color.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 56)
            .background(MIRATheme.Color.surfaceSoft)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
              RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MIRATheme.Color.hairline, lineWidth: 1)
            }
          }
          .buttonStyle(.miraPress)
        }
      }
      .padding(.horizontal, MIRATheme.Space.lg)

      if isSaved {
        Button(role: .destructive) {
          CaptroHaptics.medium()
          onRemove()
        } label: {
          Label("Remove from saved", systemImage: "bookmark.slash")
            .font(.system(size: 15, weight: .semibold))
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(MIRATheme.Color.surfaceSoft)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.miraPress)
        .padding(.horizontal, MIRATheme.Space.lg)
        .padding(.top, MIRATheme.Space.md)
      }

      Spacer(minLength: 0)
    }
    .background(MIRATheme.Color.surface)
  }
}

private struct MIRASaveCollectionOption: Identifiable {
  let title: String
  let systemImage: String
  var id: String { title }
}

extension String {
  var isVideoURL: Bool {
    let lower = lowercased()
    let url = URL(string: self)
    let host = url?.host?.lowercased() ?? ""
    let isStreamHost = host == "videodelivery.net" || host.hasSuffix(".videodelivery.net")
      || host == "cloudflarestream.com" || host.hasSuffix(".cloudflarestream.com")
    return lower.hasPrefix("cfstream:")
      || ["mp4", "mov", "m4v", "webm", "m3u8"].contains(url?.pathExtension.lowercased() ?? "")
      || (isStreamHost && !lower.contains("/thumbnails/"))
  }
}

private extension URL {
  var isPlayableFileOrRemoteVideo: Bool {
    guard let scheme else { return false }
    return scheme.hasPrefix("http") || scheme == "file"
  }
}
