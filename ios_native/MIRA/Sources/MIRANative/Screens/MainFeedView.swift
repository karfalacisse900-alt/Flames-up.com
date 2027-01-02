import SwiftUI
import UIKit

enum CaptroFeedDiagnostics {
  static func event(_ name: String, feed: String, generation: Int = 0, reason: String, post: String? = nil, media: String? = nil) {
#if DEBUG
    // Identifiers and state only. Never include captions, URLs, tokens or audio.
    print("[CaptroFeed] \(name) feed=\(feed) generation=\(generation) reason=\(reason) post=\(post ?? "none") media=\(media ?? "none")")
#endif
  }
}

enum CaptroFeedReconciliation {
  static func unique(_ posts: [MIRAPost]) -> [MIRAPost] {
    var seen = Set<String>()
    return posts.filter { seen.insert($0.id).inserted }.map { $0.bindingWritingIdentities() }
  }
  static func background(existing: [MIRAPost], fresh: [MIRAPost]) -> [MIRAPost] {
    let records = Dictionary(uniqueKeysWithValues: unique(fresh).map { ($0.id, $0) })
    // First-page absence is not proof of deletion. Explicit removal/block
    // events still remove records. New records wait for pull-to-refresh.
    return unique(existing).map { current in
      guard let update = records[current.id] else { return current }
      // Keep reading geometry/content fixed during browsing. Details/edit events
      // apply full records; background revalidation updates mutable counters.
      return current.updating(liked: update.viewerLikedValue, likesCount: update.likesCount,
        commentsCount: update.commentsCount, saved: update.viewerSavedValue, savesCount: update.savesCount)
    }
  }
}

private struct HomeImageRequest: Hashable, Sendable {
  let url: String
  let pixels: CGFloat
}

private struct MainFeedMediaPreloadPlan: Sendable, Equatable {
  var images: [HomeImageRequest] = []
  var videoPrewarmURLs: [String] = []
  var videoKeepAliveURLs: [String] = []

  var isEmpty: Bool {
    images.isEmpty && videoPrewarmURLs.isEmpty
  }
}

@MainActor
final class MainFeedModel: ObservableObject {
  @Published var posts: [MIRAPost] = [] {
    didSet {
      // Derive once per data mutation, not on every scroll/overlay body update.
      homePosts = posts.filter { $0.isHomePost }
      homePostIDs = homePosts.map(\.id)
    }
  }
  private(set) var homePosts: [MIRAPost] = []
  private(set) var homePostIDs: [String] = []
  @Published var isLoading = true
  @Published var isLoadingMore = false
  @Published var errorMessage: String?
  @Published private(set) var refreshError: String?
  @Published private(set) var paginationError: String?
  @Published private(set) var paginationFailures = 0
  private(set) var paginationNeedsRefresh = false
  @Published private(set) var publicationNotice: CaptroPublicationNotice?
  @Published var currentUserId: String?
  @Published var currentUsername: String?

  let api: MIRAAPIClient
  private let legacyFeedCacheKey = "native.main.feed.v7"
  private let publicFeedCacheKey = "native.main.public.feed.v1"
  private var isGuestFeedMode = false
  private var hasLoadedFreshFeed = false
  private var isLoadingFreshFeed = false
  private var refreshRequested = false
  private(set) var canLoadMore = true
  private var isLoadingCurrentUser = false
  private var accountGeneration = 0
  private var localContentVersion = 0
  private var lastRevalidationAttemptAt: Date?
  private var hasPreparedStartup = false
  private var imageTasks: [HomeImageRequest: Task<Void, Never>] = [:]
  private var lastMediaPreloadPlan: MainFeedMediaPreloadPlan?
  private var publicationGeneration = 0
  private var eligiblePublishedPost: MIRAPost?
  private var followingAuthorIds = Set<String>()
  private var feedSection: MainFeedSection = .forYou
  private var sectionSnapshots: [MainFeedSection: [MIRAPost]] = [:]
  private var pageOffsets: [MainFeedSection: Int] = [:]
  private var pageCursors: [MainFeedSection: String] = [:]
  private var exhaustedSections = Set<MainFeedSection>()
  private var requestGeneration = 0
  private var pendingPosts: [MIRAPost] = []
  private var likeMutationVersions: [String: Int] = [:]
  private let firstPageLimit = 12
  private let paginationTriggerRatio = 0.70
  private let paginationTriggerWindow = 7

  init(api: MIRAAPIClient) {
    self.api = api
  }

#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
  private var isVisualFixture = false
  var testPageLoader: ((String, Int) async throws -> [MIRAPost])?
  var testPageSorter: (([MIRAPost]) async -> [MIRAPost])?
  var testAutomaticPagination = true
  func paginationOffsetForTesting(_ section: MainFeedSection) -> Int? { pageOffsets[section] }

  func videoPrewarmURLsForTesting(focusIndex: Int, selectedMediaID: String?) -> [String] {
    makeMediaPreloadPlan(focusIndex: focusIndex, selectedMediaID: selectedMediaID).videoPrewarmURLs
  }

  convenience init(api: MIRAAPIClient, visualPosts: [MIRAPost]) {
    self.init(api: api)
    posts = visualPosts
    isLoading = false
    canLoadMore = false
    isVisualFixture = true
  }
#endif

  func resetForAccountChange() {
    accountGeneration += 1
    mediaWindow = CaptroHomeMediaWindow()
    CaptroNextSound.clear()
    cancelMediaPrefetch()
    publicationGeneration += 1
    publicationNotice = nil
    eligiblePublishedPost = nil
    api.publications.clear()
    posts = []
    currentUserId = nil
    currentUsername = nil
    errorMessage = nil
    refreshError = nil
    paginationError = nil
    paginationFailures = 0
    hasLoadedFreshFeed = false
    isLoadingFreshFeed = false
    refreshRequested = false
    lastRevalidationAttemptAt = nil
    hasPreparedStartup = false
    preparedScope = nil
    isLoadingCurrentUser = false
    canLoadMore = true
    isLoading = true
    isLoadingMore = false
    followingAuthorIds.removeAll()
    sectionSnapshots.removeAll()
    pageOffsets.removeAll()
    pageCursors.removeAll()
    paginationNeedsRefresh = false
    exhaustedSections.removeAll()
    pendingPosts.removeAll()
    requestGeneration += 1
    feedSection = .forYou
    likeMutationVersions.removeAll()
  }

  func configureGuestMode(_ isGuest: Bool) {
    guard isGuestFeedMode != isGuest else { return }
    isGuestFeedMode = isGuest
    resetForAccountChange()
  }

  private(set) var preparedScope: String?

  func prepareForStartup() async {
    guard !hasPreparedStartup else { return }
    hasPreparedStartup = true
    preparedScope = api.presentationScope
    MIRAPerformanceTimeline.mark("home_startup_prepare")
    if !isGuestFeedMode && currentUserId == nil && currentUsername == nil {
      Task { await loadCurrentUserIfNeeded() }
    }
    await hydrateCachedFeedIfNeeded()
    if posts.isEmpty { isLoading = true }
    Task { await load() }
  }

  func revalidateIfStale(maxAge: TimeInterval = 30) async {
    guard !isLoadingFreshFeed else { return }
    if let lastRevalidationAttemptAt,
       Date().timeIntervalSince(lastRevalidationAttemptAt) < maxAge { return }
    await load(forceRefresh: true)
  }

  func load(forceRefresh: Bool = false, userInitiated: Bool = false) async {
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
    if isVisualFixture { return }
#endif
    if !isGuestFeedMode && currentUserId == nil && currentUsername == nil {
      Task { await loadCurrentUserIfNeeded() }
    }
    // A foreground refresh and pull-to-refresh should coalesce, not race to
    // replace the same first page in an arbitrary completion order.
    if isLoadingFreshFeed {
      if userInitiated { refreshRequested = true }
      return
    }
    if !forceRefresh && hasLoadedFreshFeed && !posts.isEmpty { return }
    isLoadingFreshFeed = true
    if userInitiated { paginationError = nil; paginationNeedsRefresh = false }
    requestGeneration += 1
    let request = requestGeneration
    let section = feedSection
    isLoadingMore = false
    lastRevalidationAttemptAt = Date()
    let generation = accountGeneration
    let contentVersion = localContentVersion
    defer {
      if accountGeneration == generation, requestGeneration == request {
        isLoading = false
        isLoadingFreshFeed = false
        if refreshRequested {
          refreshRequested = false
          Task { await load(forceRefresh: true, userInitiated: true) }
        }
      }
    }
    MIRAPerformanceTimeline.mark("home_load_start", detail: forceRefresh ? "refresh" : "normal")

    await hydrateCachedFeedIfNeeded()
    guard accountGeneration == generation, requestGeneration == request else { return }

    if posts.isEmpty { isLoading = true }
    let page: CaptroFeedPage
    do {
      page = try await fetchFeedPage(skip: 0)
    } catch {
      guard accountGeneration == generation, requestGeneration == request else { return }
      guard !Task.isCancelled, !CaptroRefreshFailure.isCancellation(error) else { return }
      hasLoadedFreshFeed = false
      if CaptroRefreshFailure.deniesFeedAccess(error) {
        posts = []; pendingPosts = []
        await persistCurrentFeed()
        guard accountGeneration == generation, requestGeneration == request else { return }
      }
      if posts.isEmpty { errorMessage = CaptroRefreshFailure.message(error, content: "posts", cached: false) }
      else { refreshError = CaptroRefreshFailure.message(error, content: "posts", cached: true) }
      MIRAPerformanceTimeline.mark("home_feed_page_failed", detail: "first_page")
      return
    }
    guard accountGeneration == generation, requestGeneration == request else { return }
    guard localContentVersion == contentVersion else {
      return
    }
    hasLoadedFreshFeed = true
    refreshError = nil
    let loaded = page.posts
    if posts.isEmpty || userInitiated {
      pageOffsets[section] = loaded.count
      pageCursors[section] = page.nextCursor
      canLoadMore = page.hasMore
      if canLoadMore { exhaustedSections.remove(section) } else { exhaustedSections.insert(section) }
    }
    if loaded.isEmpty {
      // A successful empty response is not a network error. Retire stale
      // cached first-page posts instead of leaving deleted content on screen.
      posts = []
      pendingPosts = []
      canLoadMore = page.hasMore
      pageCursors[section] = page.nextCursor
      pageOffsets[section] = 0
      errorMessage = nil
      await persistCurrentFeed()
      return
    }

    // Rank only a new reading session. Never rerank the on-screen collection
    // because a like, foreground revalidation, or first-page request completed.
    let startsNewOrder = posts.isEmpty || userInitiated
    let sorted = startsNewOrder ? await sortedByNativeScore(loaded) : loaded
    guard accountGeneration == generation, requestGeneration == request else { return }
    guard localContentVersion == contentVersion else {
      return
    }
    let existingIDs = Set(posts.map(\.id))
    pendingPosts = loaded.filter { !existingIDs.contains($0.id) }
    let mixed = startsNewOrder
      ? CaptroFeedReconciliation.unique(interleavePostFormats(sorted))
      : CaptroFeedReconciliation.background(existing: posts, fresh: loaded)
    CaptroFeedDiagnostics.event("page_accept", feed: section.rawValue, generation: request,
      reason: startsNewOrder ? "initial_or_user_refresh" : "background_preserve_order")
    if posts != mixed { posts = mixed }
    if startsNewOrder { prefetchInitialMediaWindow() }
    await persistCurrentFeed()
    MIRAPerformanceTimeline.markOnce("time_to_first_real_home_item", detail: "network")
    errorMessage = nil
    // Background revalidation must not replace the visible post's prewarm
    // neighborhood with the first post while the user is browsing farther down.
    prefetchNextPageIfNeeded(afterInitialCount: posts.count)
  }

  private func hydrateCachedFeedIfNeeded() async {
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
    if testPageLoader != nil { return }
#endif
    guard feedSection == .forYou else { return }
    guard posts.isEmpty else { return }
    let generation = accountGeneration
    let guest = isGuestFeedMode
    let cached: [MIRAPost]?
    if guest {
      cached = await MIRALocalJSONCache.load(
        [MIRAPost].self,
        key: publicFeedCacheKey,
        maxAge: 60 * 60 * 24
      )
    } else {
      var authenticatedCache = await MIRAAppCacheStore.shared.loadFeed()
      if authenticatedCache == nil {
        if let legacy = await MIRALocalJSONCache.load(
          [MIRAPost].self,
          key: legacyFeedCacheKey,
          maxAge: 60 * 60 * 24 * 30
        ) { authenticatedCache = await MIRAPostEngagementSync.apply(to: legacy) }
      }
      cached = authenticatedCache
    }
    guard accountGeneration == generation, isGuestFeedMode == guest, let cached else { return }
    guard posts.isEmpty, feedSection == .forYou else { return }
    posts = CaptroFeedReconciliation.unique(cached)
    MIRAPerformanceTimeline.markOnce("time_to_first_real_home_item", detail: "cache")
    errorMessage = nil
    isLoading = false
    prefetchInitialMediaWindow()
  }
  func loadMoreIfNeeded(after post: MIRAPost) async {
    guard !isLoading else { return }
    guard let index = posts.firstIndex(where: { $0.id == post.id }) else { return }
    let ratioTriggerIndex = max(0, Int((Double(max(posts.count - 1, 0)) * paginationTriggerRatio).rounded(.down)))
    let isNearEnd = posts.suffix(paginationTriggerWindow).contains(where: { $0.id == post.id })
    let isLastVisible = posts.last(where: { $0.isHomePost })?.id == post.id
    guard index >= ratioTriggerIndex || isNearEnd || isLastVisible else { return }
    await loadNextPage(reason: "pager")
  }

  func loadPastNonMediaPage() async {
    // Offset advances using raw server records, never the filtered UI count.
    await loadNextPage(reason: "non_media_page")
  }

  func retryPagination() async {
    // Retry the same server cursor without clearing existing posts, reranking,
    // or issuing a scroll command. Equivalent requests still coalesce below.
    if paginationNeedsRefresh {
      await load(forceRefresh: true, userInitiated: true)
      return
    }
    paginationError = nil
    await loadNextPage(reason: "user_retry")
  }

  func prefetchMedia(around post: MIRAPost, selectedMediaID: String? = nil) {
    guard let index = homePostIDs.firstIndex(of: post.id) else { return }
    mediaWindow.focus(index)
    let plan = makeMediaPreloadPlan(focusIndex: index, selectedMediaID: selectedMediaID)
    guard MIRAMediaNetworkPolicy.shared.current.permitsPrefetch, !plan.isEmpty else {
      cancelMediaPrefetch()
      return
    }
    guard lastMediaPreloadPlan != plan else { return }
    lastMediaPreloadPlan = plan
    MIRAVideoPrewarmManager.shared.prewarm(urls: plan.videoPrewarmURLs, keepOnly: Set(plan.videoKeepAliveURLs))
    let wanted = Set(plan.images)
    for key in Array(imageTasks.keys) where !wanted.contains(key) {
      imageTasks.removeValue(forKey: key)?.cancel()
    }
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    for key in plan.images where imageTasks[key] == nil {
      imageTasks[key] = Task.detached(priority: .utility) {
        await MIRAImagePrefetcher.prefetchImage(key.url, maxPixelSize: key.pixels, scope: scope)
      }
    }
  }

  func cancelMediaPrefetch() {
    for task in imageTasks.values { task.cancel() }
    imageTasks.removeAll()
    lastMediaPreloadPlan = nil
    MIRAVideoPrewarmManager.shared.cancelPendingPrewarm()
  }

  func reconcilePublication(_ receipt: CaptroPublishedPost, canInsertNow: () -> Bool) async {
    guard !isGuestFeedMode, receipt.accountScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    publicationGeneration += 1
    let publication = publicationGeneration
    let generation = accountGeneration
    let section = feedSection
    // A response started before publishing must not overwrite this new state.
    requestGeneration += 1
    let request = requestGeneration
    localContentVersion += 1
    isLoadingFreshFeed = true
    isLoadingMore = false
    publicationNotice = CaptroPublicationNotice(receipt: receipt, state: .checking)
    eligiblePublishedPost = nil
    defer {
      if accountGeneration == generation, requestGeneration == request {
        isLoadingFreshFeed = false
        if refreshRequested {
          refreshRequested = false
          Task { await load(forceRefresh: true, userInitiated: true) }
        }
      }
    }
    do {
      let page = try await fetchFeedPage(skip: 0, freshRead: true)
      let fresh = page.posts
      guard publicationGeneration == publication, accountGeneration == generation,
            requestGeneration == request, feedSection == section,
            receipt.accountScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
      // The scoped API is the authority for privacy, moderation and rank/scope
      // eligibility. A successful POST alone never bypasses those rules.
      let eligible = fresh.first { $0.id == receipt.post.id && $0.isHomePost }
      eligiblePublishedPost = eligible?.bindingWritingIdentities()
      publicationNotice = CaptroPublicationNotice(receipt: receipt,
        state: eligible == nil ? .outsideFeed : .available)
      if posts.isEmpty {
        posts = CaptroFeedReconciliation.unique(interleavePostFormats(fresh))
        pageOffsets[section] = fresh.count
        pageCursors[section] = page.nextCursor
        canLoadMore = page.hasMore
        if canLoadMore { exhaustedSections.remove(section) } else { exhaustedSections.insert(section) }
      } else if canInsertNow() {
        insertEligiblePublication()
      }
      isLoading = false
      hasLoadedFreshFeed = true
      errorMessage = nil
      await persistCurrentFeed()
      CaptroFeedDiagnostics.event("publication_reconcile", feed: section.rawValue, generation: request,
        reason: eligible == nil ? "not_in_scoped_first_page" : "eligible", post: receipt.post.id)
    } catch {
      guard publicationGeneration == publication, accountGeneration == generation,
            requestGeneration == request, receipt.accountScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
      isLoading = false
      publicationNotice = CaptroPublicationNotice(receipt: receipt, state: .retry)
    }
  }

  func applyPublicationIfAtTop(_ isAtTopAndIdle: Bool) {
    guard isAtTopAndIdle else { return }
    insertEligiblePublication()
  }

  private func insertEligiblePublication() {
    guard let post = eligiblePublishedPost,
          publicationNotice?.receipt.accountScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    eligiblePublishedPost = nil
    guard !posts.contains(where: { $0.id == post.id }) else { return }
    localContentVersion += 1
    posts.insert(post, at: 0)
    sectionSnapshots[feedSection] = posts
    // The server's offset is not the UI item count. Do not advance it here.
    cacheCurrentPosts()
  }

  func dismissPublicationNotice() {
    publicationNotice = nil
    eligiblePublishedPost = nil
  }

  var homeSoundPrefetchEnabled = false
  private var mediaWindow = CaptroHomeMediaWindow()

  // The viewport indexes visible Home posts. The backing API page can also
  // contain legacy records that do not produce a row.
  func soundCandidates(at index: Int, includeCurrent: Bool) -> [MIRAPost] {
    mediaWindow.focus(index)
    let nearby = mediaWindow.indices(around: index, count: homePosts.count)
    let candidates = nearby.filter { (includeCurrent || $0 != index) && homePosts[$0].hasAudio }
    return candidates.prefix(2).map { homePosts[$0] }
  }

  func prepareSounds(from index: Int, includeCurrent: Bool) {
    guard homeSoundPrefetchEnabled, MIRAMediaNetworkPolicy.shared.current.permitsPrefetch,
          homePosts.indices.contains(index) else { return }
    CaptroNextSound.prepare(soundCandidates(at: index, includeCurrent: includeCurrent),
      keeping: homePosts[index], api: api)
  }

  private func prefetchInitialMediaWindow() {
    guard let firstPost = homePosts.first else { return }
    prepareSounds(from: 0, includeCurrent: true)
    prefetchMedia(around: firstPost)
  }

  private func makeMediaPreloadPlan(focusIndex: Int, selectedMediaID: String?) -> MainFeedMediaPreloadPlan {
    let lightweight = MIRAMediaNetworkPolicy.shared.current.lightweight
    let orderedIndices = mediaWindow.imageIndices(around: focusIndex, count: homePosts.count, lightweight: lightweight)
    var previews: [HomeImageRequest] = []
    var images: [HomeImageRequest] = []
    var videoPrewarmURLs: [String] = []
    var videoKeepAliveURLs: [String] = []

    for (rank, index) in orderedIndices.enumerated() {
      let post = homePosts[index]
      let mediaURLs = post.mediaURLs.isEmpty ? post.feedMediaURLs : post.mediaURLs
      guard !mediaURLs.isEmpty else { continue }
      let selected = rank == 0 ? (selectedMediaID.flatMap { post.feedMediaIdentities.firstIndex(of: $0) } ?? 0) : 0
      guard mediaURLs.indices.contains(selected) else { continue }
      if post.homeSlideIsVideo(at: selected) {
        let posters = post.posterMediaURLs
        let thumbs = post.thumbnailMediaURLs
        let poster = posters.indices.contains(selected) ? posters[selected] : nil
        let thumb = thumbs.indices.contains(selected) ? thumbs[selected] : nil
        if let path = poster ?? thumb, !path.isEmpty {
          previews.append(HomeImageRequest(url: path, pixels: MIRAMediaSizing.feedTargetHeight))
        }
      } else if let delivery = post.imageDelivery(at: selected, dataSaver: false) {
        let pixels = post.homeMediaGeometry(at: selected).feedPixelTarget
        if let preview = delivery.preview {
          previews.append(HomeImageRequest(url: preview, pixels: min(pixels, 520)))
        }
        if rank < (lightweight ? 2 : 4) || delivery.preview == nil {
          images.append(HomeImageRequest(url: delivery.display, pixels: pixels))
        }
      }
      if rank == 0 {
        let nearby = [selected, selected + 1, selected - 1]
          .filter { mediaURLs.indices.contains($0) }
          .filter { post.homeSlideIsVideo(at: $0) }.map { mediaURLs[$0] }
        videoPrewarmURLs.append(contentsOf: nearby)
        videoKeepAliveURLs.append(contentsOf: nearby)
      }

      if rank > 0 && rank <= (lightweight ? 1 : 3) {
        let videoURLs = mediaURLs.indices.lazy.filter { post.homeSlideIsVideo(at: $0) }.prefix(2).map { mediaURLs[$0] }
        videoPrewarmURLs.append(contentsOf: videoURLs.prefix(1))
        videoKeepAliveURLs.append(contentsOf: videoURLs)
      }
    }

    return MainFeedMediaPreloadPlan(
      images: previews + images,
      videoPrewarmURLs: orderedMediaURLs(videoPrewarmURLs),
      videoKeepAliveURLs: orderedMediaURLs(videoKeepAliveURLs)
    )
  }

  private func orderedMediaURLs(_ values: [String]) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for value in values {
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
      result.append(trimmed)
    }
    return result
  }

  private func loadNextPage(reason: String) async {
    guard canLoadMore, !isLoadingMore, !isLoadingFreshFeed, paginationError == nil else { return }
    isLoadingMore = true
    let generation = accountGeneration
    let contentVersion = localContentVersion
    let request = requestGeneration
    let section = feedSection
    defer { if accountGeneration == generation, requestGeneration == request { isLoadingMore = false } }

    let skip = pageOffsets[section] ?? posts.count
    MIRAPerformanceTimeline.mark("home_load_more_start", detail: "\(reason) skip=\(skip)")
    let page: CaptroFeedPage
    do {
      page = try await fetchFeedPage(skip: skip, continuing: true)
    } catch {
      guard accountGeneration == generation, requestGeneration == request,
            feedSection == section else { return }
      if case let MIRAAPIError.server(_, code, _) = error, code == "FEED_CURSOR_INVALID" {
        paginationNeedsRefresh = true
        paginationError = "This feed has expired. Refresh to continue."
      } else {
        paginationError = "Couldn't load more posts. Check your connection and try again."
      }
      paginationFailures += 1
      MIRAPerformanceTimeline.mark("home_feed_page_failed", detail: "skip=\(skip)")
      return
    }
    guard accountGeneration == generation, requestGeneration == request else {
      CaptroFeedDiagnostics.event("page_reject", feed: section.rawValue, generation: request, reason: "stale_pagination")
      return
    }
    guard localContentVersion == contentVersion else {
      return
    }
    paginationFailures = 0
    let loaded = page.posts
    guard !loaded.isEmpty else {
      pageCursors[section] = page.nextCursor
      canLoadMore = page.hasMore
      if !canLoadMore { exhaustedSections.insert(section) }
      MIRAPerformanceTimeline.mark("home_load_more_empty", detail: "skip=\(skip)")
      return
    }
    let existing = Set(posts.map(\.id))
    let unique = CaptroFeedReconciliation.unique(loaded).filter { !existing.contains($0.id) }

    if unique.isEmpty {
      // No suspension is needed for duplicate-only pages. Commit the consumed
      // server rows now so repeated records cannot strand pagination.
      pageOffsets[section] = skip + loaded.count
      pageCursors[section] = page.nextCursor
      canLoadMore = page.hasMore
      if !canLoadMore { exhaustedSections.insert(section) }
      MIRAPerformanceTimeline.mark("home_load_more_duplicate_page", detail: "skip=\(skip)")
      return
    }

    let sorted = await sortedByNativeScore(unique)
    guard accountGeneration == generation, requestGeneration == request else { return }
    guard localContentVersion == contentVersion else {
      return
    }
    // Ranking suspends MainActor. An edit, removal, or feed change can reject
    // this result while it runs; consume the cursor only when the page itself
    // is accepted, without any suspension between the two mutations.
    pageOffsets[section] = skip + loaded.count
    posts.append(contentsOf: interleavePostFormats(sorted))
    assert(Set(posts.map(\.id)).count == posts.count)
    pageCursors[section] = page.nextCursor
    canLoadMore = page.hasMore
    if !canLoadMore { exhaustedSections.insert(section) }
    MIRAPerformanceTimeline.mark("home_load_more_done", detail: "added=\(unique.count) total=\(posts.count)")
    cacheCurrentPosts()
  }

  private func prefetchNextPageIfNeeded(afterInitialCount initialCount: Int) {
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
    guard testAutomaticPagination else { return }
#endif
    guard canLoadMore, initialCount <= firstPageLimit else { return }
    let generation = accountGeneration
    Task { [weak self] in
      try? await Task.sleep(nanoseconds: 350_000_000)
      guard self?.accountGeneration == generation else { return }
      await self?.prefetchNextPageIfStillCurrent(initialCount)
    }
  }

  private func prefetchNextPageIfStillCurrent(_ initialCount: Int) async {
    guard posts.count == initialCount, !isLoading else { return }
    await loadNextPage(reason: "prefetch")
  }

  func toggleLike(_ post: MIRAPost) async {
    guard let index = posts.firstIndex(where: { $0.id == post.id }) else { return }
    let mutationVersion = beginLikeMutation(for: post.id)
    let previous = posts[index]
    let nextLiked = !previous.viewerLiked
    let nextCount = max(0, (previous.likesCount ?? 0) + (nextLiked ? 1 : -1))
    posts[index] = previous.updating(liked: nextLiked, likesCount: nextCount)
    publishEngagement(for: posts[index])
    cacheCurrentPosts()

    do {
      let response: PostLikeResponse = try await api.post("/posts/\(post.id)/like", body: LikeBody(liked: nextLiked))
      guard isCurrentLikeMutation(mutationVersion, for: post.id) else { return }
      if let currentIndex = posts.firstIndex(where: { $0.id == post.id }) {
        let reconciledLikesCount = stableEngagementCount(
          current: previous.likesCount,
          incoming: response.likesCount,
          optimistic: nextCount,
          toggledOn: response.liked ?? nextLiked
        )
        posts[currentIndex] = posts[currentIndex].updating(
          liked: response.liked ?? nextLiked,
          likesCount: reconciledLikesCount,
          commentsCount: response.commentsCount,
          saved: response.saved,
          savesCount: response.savesCount
        )
        publishEngagement(for: posts[currentIndex])
        cacheCurrentPosts()
      }
    } catch {
      guard isCurrentLikeMutation(mutationVersion, for: post.id) else { return }
      if let currentIndex = posts.firstIndex(where: { $0.id == post.id }) {
        posts[currentIndex] = previous
        publishEngagement(for: previous)
        cacheCurrentPosts()
      }
    }

    finishLikeMutation(mutationVersion, for: post.id)
  }


  func togglePin(_ post: MIRAPost) async {
    guard canDelete(post), let index = posts.firstIndex(where: { $0.id == post.id }) else { return }
    let previous = posts[index]
    let shouldPin = !previous.isPinned
    posts[index] = previous.updatingPinned(at: shouldPin ? ISO8601DateFormatter().string(from: Date()) : nil)
    do {
      let updated: MIRAPost = try await api.put("/posts/\(post.id)/pin", body: PostPinBody(pinned: shouldPin))
      if let currentIndex = posts.firstIndex(where: { $0.id == post.id }) {
        posts[currentIndex] = updated
      }
      cacheCurrentPosts()
      NotificationCenter.default.post(name: .captroPostDetailsUpdated, object: updated)
    } catch {
      if let currentIndex = posts.firstIndex(where: { $0.id == post.id }) {
        posts[currentIndex] = previous
      }
      errorMessage = "Could not update pinned post."
    }
  }

  func applyPostRecord(_ record: MIRAPost) {
    guard let index = posts.firstIndex(where: { $0.id == record.id }) else { return }
    let current = posts[index]
    var merged = record.bindingWritingIdentities().updating(
      liked: record.viewerLikedValue ?? current.viewerLikedValue,
      likesCount: record.likesCount ?? current.likesCount,
      commentsCount: record.commentsCount ?? current.commentsCount,
      saved: record.viewerSavedValue ?? current.viewerSavedValue,
      savesCount: record.savesCount ?? current.savesCount
    )
    if merged.detail == nil { merged.detail = current.detail }
    guard merged != current else { return }
    posts[index] = merged
    localContentVersion += 1
    cacheCurrentPosts()
  }

  func applyCurrentAuthor(_ author: MIRAUser) {
    let updated = posts.map { $0.userId == author.id ? $0.updating(author: author) : $0 }
    guard updated != posts else { return }
    posts = updated
    localContentVersion += 1
    cacheCurrentPosts()
  }

  func applyEngagementUpdate(_ update: MIRAPostEngagementUpdate) {
    guard let index = posts.firstIndex(where: { $0.id == update.postId }) else { return }
    let updated = posts[index].updating(
      liked: update.liked,
      likesCount: stableEngagementCount(current: posts[index].likesCount, incoming: update.likesCount, toggledOn: update.liked),
      commentsCount: update.commentsCount,
      saved: update.saved,
      savesCount: update.savesCount
    )
    guard updated != posts[index] else { return }
    posts[index] = updated
    cacheCurrentPosts()
  }

  func followAuthor(_ post: MIRAPost) async -> Bool {
    let generation = accountGeneration
    guard canFollowAuthor(post) else { return false }
    guard let userId = post.userId, !userId.isEmpty else { return false }
    guard !followingAuthorIds.contains(userId) else { return false }
    followingAuthorIds.insert(userId)
    defer { followingAuthorIds.remove(userId) }

    let previous = posts
    posts = posts.map { $0.userId == userId ? $0.updating(following: true) : $0 }

    do {
      let response: FollowResponse = try await api.post("/users/\(userId)/follow", body: FollowBody(following: true))
      guard accountGeneration == generation else { return false }
      let serverFollowing = response.following ?? true
      posts = posts.map { $0.userId == userId ? $0.updating(following: serverFollowing) : $0 }
      cacheCurrentPosts()
      MIRAUserFollowSync.publish(MIRAUserFollowUpdate(userId: userId, following: serverFollowing, followersCount: response.followersCount ?? response.followingCount))
      return serverFollowing
    } catch {
      guard accountGeneration == generation else { return false }
      let old = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
      posts = posts.map { current in
        guard current.userId == userId, let prior = old[current.id] else { return current }
        return current.updating(following: prior.viewerFollowing)
      }
      errorMessage = "Could not follow this user. Try again in a moment."
      return false
    }
  }

  func canFollowAuthor(_ post: MIRAPost) -> Bool {
    if isGuestFeedMode { return false }
    if post.viewerFollowing { return false }

    if currentUserId == nil && currentUsername == nil {
      Task { await loadCurrentUserIfNeeded() }
      return false
    }

    let postUserId = post.userId?.trimmingCharacters(in: .whitespacesAndNewlines)
    let ownerUsername = post.userUsername?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard postUserId?.isEmpty == false || ownerUsername?.isEmpty == false else { return false }

    if let currentUserId, let postUserId, !postUserId.isEmpty {
      return currentUserId != postUserId
    }

    let viewerUsername = currentUsername?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if let ownerUsername, !ownerUsername.isEmpty, let viewerUsername, !viewerUsername.isEmpty {
      return ownerUsername != viewerUsername
    }

    return false
  }

  func applyFollowUpdate(_ update: MIRAUserFollowUpdate) {
    if !update.following {
      sectionSnapshots[.following]?.removeAll { $0.userId == update.userId }
      if feedSection == .following { posts.removeAll { $0.userId == update.userId } }
    }
    let updated = posts.map { post in
      post.userId == update.userId ? post.updating(following: update.following) : post
    }
    guard updated != posts else { return }
    posts = updated
    cacheCurrentPosts()
  }

  func hidePost(_ post: MIRAPost) {
    localContentVersion += 1
    posts.removeAll { $0.id == post.id }
    for section in MainFeedSection.allCases { sectionSnapshots[section]?.removeAll { $0.id == post.id } }
    cacheCurrentPosts()
    MIRAPostRemovalSync.publish(MIRAPostRemovalUpdate(postId: post.id))
  }

  func hidePosts(byUserId userId: String) {
    localContentVersion += 1
    posts.removeAll { $0.userId == userId }
    for section in MainFeedSection.allCases { sectionSnapshots[section]?.removeAll { $0.userId == userId } }
    cacheCurrentPosts()
  }

  func blockAuthor(_ post: MIRAPost) async {
    let generation = accountGeneration
    localContentVersion += 1
    guard let userId = post.userId, !userId.isEmpty else { return }
    let previous = posts
    posts.removeAll { $0.userId == userId }
    do {
      let _: EmptyResponse? = try await api.post("/users/\(userId)/block", body: EmptyBody())
      guard accountGeneration == generation else { return }
      for section in MainFeedSection.allCases { sectionSnapshots[section]?.removeAll { $0.userId == userId } }
      cacheCurrentPosts()
      errorMessage = nil
    } catch {
      guard accountGeneration == generation else { return }
      for (index, removed) in previous.enumerated() where removed.userId == userId && !posts.contains(where: { $0.id == removed.id }) {
        posts.insert(removed, at: min(index, posts.count))
      }
      errorMessage = "Could not block this user. Try again in a moment."
    }
  }

  func reportPost(_ post: MIRAPost) async {
    do {
      let _: EmptyResponse? = try await api.post(
        "/reports",
        body: PostReportBody(
          reportedType: "post",
          reportedId: post.id,
          reason: "other",
          details: "Reported from the Main feed post menu."
        )
      )
    } catch {
      errorMessage = "Could not send report. Try again in a moment."
    }
  }

  func deletePost(_ post: MIRAPost) async -> Bool {
    let generation = accountGeneration
    localContentVersion += 1
    let previous = posts
    posts.removeAll { $0.id == post.id }
    do {
      let _: EmptyResponse = try await api.delete("/posts/\(post.id)")
      guard accountGeneration == generation else { return false }
      cacheCurrentPosts()
      MIRAPostRemovalSync.publish(MIRAPostRemovalUpdate(postId: post.id))
      errorMessage = nil
      return true
    } catch {
      guard accountGeneration == generation else { return false }
      if !posts.contains(where: { $0.id == post.id }) {
        posts.insert(post, at: min(previous.firstIndex(where: { $0.id == post.id }) ?? posts.count, posts.count))
      }
      errorMessage = "Could not delete this post."
      return false
    }
  }

  func updatePostVisibility(_ post: MIRAPost, visibility: String) async {
    guard posts.contains(where: { $0.id == post.id }) else { return }
    do {
      let updated: MIRAPost = try await api.put(
        "/posts/\(post.id)/visibility",
        body: MainPostVisibilityUpdateBody(visibility: visibility)
      )
      if let index = posts.firstIndex(where: { $0.id == post.id }) {
        posts[index] = updated
      }
      cacheCurrentPosts()
      NotificationCenter.default.post(name: .captroPostDetailsUpdated, object: updated)
      if visibility == "private" {
        MIRAPostRemovalSync.publish(MIRAPostRemovalUpdate(postId: post.id))
      }
      errorMessage = nil
    } catch {
      errorMessage = "Could not update post visibility."
    }
  }

  private func loadCurrentUserIfNeeded() async {
    guard !isGuestFeedMode else { return }
    guard currentUserId == nil && currentUsername == nil else { return }
    guard !isLoadingCurrentUser else { return }
    let generation = accountGeneration
    isLoadingCurrentUser = true
    defer { if accountGeneration == generation { isLoadingCurrentUser = false } }
    let me: MIRAUser? = try? await api.get("/auth/me")
    guard accountGeneration == generation, !isGuestFeedMode else { return }
    currentUserId = me?.id
    currentUsername = me?.username
  }

  func canDelete(_ post: MIRAPost) -> Bool {
    if isGuestFeedMode { return false }
    if currentUserId == nil {
      Task { await loadCurrentUserIfNeeded() }
      return false
    }
    return currentUserId == post.userId
  }

  private func cacheCurrentPosts() {
    guard feedSection == .forYou else { return }
    let snapshot = posts
    let isGuest = isGuestFeedMode
    let publicCacheKey = publicFeedCacheKey
    let expectedScope = MIRALocalJSONCache.currentScopeIdentifier
    Task {
      if isGuest {
        await MIRALocalJSONCache.save(Array(snapshot.prefix(120)), key: publicCacheKey, expectedScopeIdentifier: expectedScope)
      } else {
        await MIRAAppCacheStore.shared.saveFeed(snapshot, expectedScope: expectedScope)
      }
    }
  }

  private func persistCurrentFeed() async {
    guard feedSection == .forYou else { return }
    let expectedScope = MIRALocalJSONCache.currentScopeIdentifier
    if isGuestFeedMode {
      await MIRALocalJSONCache.save(Array(posts.prefix(120)), key: publicFeedCacheKey, expectedScopeIdentifier: expectedScope)
    } else {
      await MIRAAppCacheStore.shared.saveFeed(posts, expectedScope: expectedScope)
    }
  }

  private func mergePublicFirstPage(existing: [MIRAPost], fresh: [MIRAPost]) -> [MIRAPost] {
    let freshIDs = Set(fresh.map(\.id))
    return Array((fresh + existing.filter { !freshIDs.contains($0.id) }).prefix(120))
  }

  func removePostLocally(id postId: String) {
    let hadVisiblePost = posts.contains(where: { $0.id == postId })
    posts.removeAll { $0.id == postId }
    for section in MainFeedSection.allCases { sectionSnapshots[section]?.removeAll { $0.id == postId } }
    guard hadVisiblePost else { return }
    localContentVersion += 1
    cacheCurrentPosts()
  }

  private func publishEngagement(for post: MIRAPost) {
    MIRAPostEngagementSync.publish(
      MIRAPostEngagementUpdate(
        postId: post.id,
        liked: post.viewerLiked,
        likesCount: post.likesCount,
        saved: post.viewerSaved,
        savesCount: post.savesCount,
        commentsCount: post.commentsCount
      )
    )
  }

  private func fetchFeedPage(skip: Int, freshRead: Bool = false, continuing: Bool = false) async throws -> CaptroFeedPage {
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
    if let testPageLoader { return CaptroFeedPage(legacy: try await testPageLoader(feedSection.apiScope, skip), limit: firstPageLimit) }
#endif
    let endpoint = isGuestFeedMode ? "/posts/world-board" : "/posts/feed"
    var query = "pagination=v2&limit=\(firstPageLimit)&skip=\(skip)&scope=\(feedSection.apiScope)"
    if continuing, let cursor = pageCursors[feedSection] {
      var allowed = CharacterSet.urlQueryAllowed
      allowed.remove(charactersIn: "+&=?#")
      if let encoded = cursor.addingPercentEncoding(withAllowedCharacters: allowed) { query += "&cursor=\(encoded)" }
    }
    // A failed or legitimately empty personalized feed must not silently turn
    // into a different public feed while retaining the signed-in UI state.
    let path = "\(endpoint)?\(query)"
    if freshRead { return try await api.getFresh(path) }
    return try await api.get(path)
  }

  func selectFeedSection(_ section: MainFeedSection) {
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
    if isVisualFixture {
      feedSection = section
      return
    }
#endif
    guard feedSection != section else { return }
    sectionSnapshots[feedSection] = posts
    accountGeneration += 1 // Late page responses cannot replace the newly selected source.
    requestGeneration += 1
    cancelMediaPrefetch()
    feedSection = section
    publicationGeneration += 1
    publicationNotice = nil
    eligiblePublishedPost = nil
    posts = sectionSnapshots[section] ?? []
    errorMessage = nil
    paginationError = nil
    paginationFailures = 0
    paginationNeedsRefresh = false
    isLoading = posts.isEmpty
    isLoadingMore = false
    isLoadingFreshFeed = false
    isLoadingCurrentUser = false
    hasLoadedFreshFeed = false
    canLoadMore = !exhaustedSections.contains(section)
    refreshRequested = false
    lastRevalidationAttemptAt = nil
    if !posts.isEmpty { prefetchInitialMediaWindow() }
    Task { await load(forceRefresh: true) }
  }

  private func stableEngagementCount(current: Int?, incoming: Int?, optimistic: Int? = nil, toggledOn: Bool? = nil) -> Int? {
    let fallback = optimistic ?? current
    guard let incoming else { return fallback }
    return max(0, incoming)
  }

  private func beginLikeMutation(for postId: String) -> Int {
    let next = (likeMutationVersions[postId] ?? 0) + 1
    likeMutationVersions[postId] = next
    return next
  }

  private func isCurrentLikeMutation(_ version: Int, for postId: String) -> Bool {
    likeMutationVersions[postId] == version
  }

  private func finishLikeMutation(_ version: Int, for postId: String) {
    if likeMutationVersions[postId] == version {
      likeMutationVersions[postId] = nil
    }
  }

  private func sortedByNativeScore(_ posts: [MIRAPost]) async -> [MIRAPost] {
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
    if let testPageSorter { return await testPageSorter(posts) }
#endif
    return await Task.detached(priority: .userInitiated) {
      let formatter = ISO8601DateFormatter()
      return posts
        .map { post in
          (
            post,
            MIRANativeEngine.scoreFeedItem(
              likes: Double(post.likesCount ?? 0),
              comments: Double(post.commentsCount ?? 0),
              saves: Double(post.savesCount ?? 0),
              shares: Double(post.sharesCount ?? 0),
              views: Double(post.viewsCount ?? 0),
              ageHours: Self.ageHours(from: post.createdAt, formatter: formatter),
              isFollowed: post.isFollowing == true,
              isVideo: post.homeSlideIsVideo(at: 0)
            )
          )
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }.value
  }

  private func interleavePostFormats(_ rankedPosts: [MIRAPost]) -> [MIRAPost] {
    CaptroFeedFormatMixer.mix(rankedPosts) { post in
      if post.feedMediaURLs.isEmpty { return 2 }
      return post.isCoverPost ? 0 : 1
    }
  }

  nonisolated private static func ageHours(from value: String?, formatter: ISO8601DateFormatter) -> Double {
    guard let value, let date = formatter.date(from: value) else { return 24 }
    return max(0, Date().timeIntervalSince(date) / 3600)
  }
}

/// Mix existing ranked posts without changing their order within each format.
/// Applied to cached, initial, and paginated results; it never fabricates posts.
enum CaptroFeedFormatMixer {
  static func mix<Item, Kind: Hashable>(_ items: [Item], category: (Item) -> Kind) -> [Item] {
    var kinds: [Kind] = []
    var buckets: [Kind: [Item]] = [:]
    for item in items {
      let kind = category(item)
      if buckets[kind] == nil { kinds.append(kind) }
      buckets[kind, default: []].append(item)
    }
    guard kinds.count > 1 else { return items }
    var offsets: [Kind: Int] = [:]
    var mixed: [Item] = []
    mixed.reserveCapacity(items.count)
    while mixed.count < items.count {
      for kind in kinds {
        let offset = offsets[kind, default: 0]
        guard let bucket = buckets[kind], offset < bucket.count else { continue }
        mixed.append(bucket[offset])
        offsets[kind] = offset + 1
      }
    }
    return mixed
  }
}

private struct MainPostVisibilityUpdateBody: Encodable {
  let visibility: String
}
enum MainFeedSection: String, CaseIterable {
  case around
  case following
  case forYou
  var title: String {
    switch self { case .around: return "Around"; case .following: return "Following"; case .forYou: return "For You" }
  }
  var apiScope: String {
    switch self { case .around: return "around"; case .following: return "following"; case .forYou: return "for_you" }
  }
}

public struct MainFeedView: View {
  @State private var homeStories: [MIRAStoryGroup] = []
  @State private var homeStoriesExpiry: Date?
  @State private var homeAvatarURL: String?
  @State private var isRefreshingHomeStories = false
  @State private var lastHomeStoriesRefreshAttemptAt: Date?
  @State private var selectedStoryGroup: MIRAStoryGroup?
  @StateObject private var model: MainFeedModel
  private let isTabActive: Bool
  private let isGuest: Bool
  private let viewerID: String?
  @EnvironmentObject private var localization: MIRALocalization
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @State private var activeVideoPostID: String?
  @State private var selectedPostID: String?
  @StateObject private var viewport = CaptroFeedViewport()
  @State private var storiesCollapsed = false
  @StateObject private var rowStates = CaptroFeedRowStateStore()
  @State private var postActivationTask: Task<Void, Never>?
  @State private var selectedPostFallbackIndex = 0
  private var inboxModel: ChatNativeModel? = nil
  @State private var showsInbox = false
  @State private var isShowingCreatePost = false
  @State private var detailPost: MIRAPost?
  @State private var postOptionsTarget: MIRAPost?
  @State private var isPostOptionsPresented = false
  @State private var deletePostTarget: MIRAPost?
  @State private var isDeletePostConfirmationPresented = false
  @State private var queuedPostDeletion = false
  @State private var postActionError: String?
  @State private var queuedPostReport: MIRAPost?
  @State private var queuedStoryReport: MIRAReportTarget?
  @State private var reportTarget: MIRAReportTarget?
  @State private var reportSourcePost: MIRAPost?
  @State private var isReportSheetPresented = false


  public init(api: MIRAAPIClient, isGuest: Bool = false) {
    _model = StateObject(wrappedValue: MainFeedModel(api: api))
    self.isTabActive = true
    self.isGuest = isGuest
    self.viewerID = nil
  }

  init(
    api: MIRAAPIClient,
    model: MainFeedModel,
    isTabActive: Bool = true,
    isGuest: Bool = false,
    viewerID: String? = nil,
    inboxModel: ChatNativeModel? = nil
  ) {
    _model = StateObject(wrappedValue: model)
    self.isTabActive = isTabActive
    self.isGuest = isGuest
    self.viewerID = viewerID
    self.inboxModel = inboxModel
  }

  private var presentedFeed: some View {
      GeometryReader { proxy in
        VStack(spacing: 0) {
          homeTopBar
            .frame(height: storiesCollapsed ? 0 : 78, alignment: .top)
            .clipped()
            .allowsHitTesting(!storiesCollapsed)
            .accessibilityHidden(storiesCollapsed)

          GeometryReader { feedProxy in
            feedContent(size: feedProxy.size, bottomInset: feedProxy.safeAreaInsets.bottom)
          }
          .ignoresSafeArea(.container, edges: .horizontal)
        }
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
      }
      .background(MIRATheme.Color.appBackground)
      .miraScreenEnter(.tab)
      .toolbar(.hidden, for: .navigationBar)
      .toolbar(feedTabBarVisibility, for: .tabBar)
      .navigationDestination(item: $detailPost) { post in
        PostDetailNativeView(post: post, api: model.api, commentsEnabled: false,
          initiallyMuted: rowStates.state(for: post.id).stampReading.mutedMediaIDs.contains("music:" + post.id))
          .miraHideTabBarOnAppear()
      }
      .miraActionModal(
        isPresented: $isPostOptionsPresented,
        onDismissed: {
          postOptionsTarget = nil
          if queuedPostDeletion {
            queuedPostDeletion = false
            isDeletePostConfirmationPresented = true
          }
          if let post = queuedPostReport {
            queuedPostReport = nil
            presentReport(for: post)
          }
        }
      ) { dismiss in
        if let post = postOptionsTarget {
          MainFeedPostOptionsSheet(
            canDelete: model.canDelete(post),
            onDelete: {
              deletePostTarget = post
              queuedPostDeletion = true
              dismiss()
            },
            onReport: { reportPostFromOptions(post, dismiss: dismiss) },
            onNotInterested: {
              CaptroHaptics.light()
              model.hidePost(post)
              dismiss()
            }
          )
        } else {
          Color.clear
        }
      }
      .confirmationDialog("Delete this post?", isPresented: $isDeletePostConfirmationPresented,
        titleVisibility: .visible) {
        Button("Delete post", role: .destructive) {
          if let deletePostTarget {
            Task {
              if await model.deletePost(deletePostTarget) == false {
                postActionError = "Could not delete this post. Try again."
              }
            }
          }
          deletePostTarget = nil
        }
        Button("Cancel", role: .cancel) { deletePostTarget = nil }
      } message: {
        Text("This post will be removed from Captro.")
      }
      .alert("Couldn't complete that action", isPresented: Binding(
        get: { postActionError != nil }, set: { if !$0 { postActionError = nil } })) {
        Button("OK", role: .cancel) { postActionError = nil }
      } message: { Text(postActionError ?? "") }
      .miraBottomSheet(
        isPresented: $isReportSheetPresented,
        preferredHeightFraction: 0.72,
        maxHeight: 640,
        onDismissed: {
          reportTarget = nil
          reportSourcePost = nil
        }
      ) { dismiss in
        if let target = reportTarget {
          MIRAReportSheet(
            target: target,
            api: model.api,
            onSubmitted: { result in handleReportResult(result) },
            onClose: dismiss
          )
        } else {
          Color.clear
        }
      }
      .fullScreenCover(isPresented: $isShowingCreatePost) {
        CreatePostNativeView(api: model.api, onClose: { isShowingCreatePost = false })
      }
      .fullScreenCover(item: $selectedStoryGroup, onDismiss: {
        if let target = queuedStoryReport {
          queuedStoryReport = nil
          reportTarget = target
          isReportSheetPresented = true
        }
      }) { group in
        let dismissStory = { selectedStoryGroup = nil }
        StoryViewerNativeView(
          group: group,
          allGroups: homeStories,
          api: model.api,
          isGuest: isGuest,
          onClose: dismissStory,
          onReportStory: { target in
            queuedStoryReport = target
            dismissStory()
          },
          signedInUserID: model.currentUserId
        )
      }
  }

  private var observingFeed: some View {
      presentedFeed
      .task(id: isGuest) {
        model.configureGuestMode(isGuest)
        async let feed: Void = model.prepareForStartup()
        async let stories: Void = loadHomeStories()
        _ = await (feed, stories)
      }
      .onReceive(NotificationCenter.default.publisher(for: Notification.Name("captroStoryDidChange"))) { _ in
        Task { await loadHomeStories(forceRefresh: true) }
      }
      .onReceive(NotificationCenter.default.publisher(for: .miraPostEngagementDidChange)) { notification in
        guard let update = MIRAPostEngagementSync.update(from: notification) else { return }
        model.applyEngagementUpdate(update)
      }
      .onReceive(model.api.publications.$latest) { receipt in
        guard let receipt else { return }
        Task {
          // @Published emits before its setter completes. Consume after that
          // callback returns, and never clear a newer publication's receipt.
          guard model.api.publications.consume(receipt) else { return }
          await model.reconcilePublication(receipt, canInsertNow: { viewport.isAtTopAndIdle })
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: .captroPostDetailsUpdated)) { notification in
        guard let post = notification.object as? MIRAPost else { return }
        model.applyPostRecord(post)
      }
      .onReceive(NotificationCenter.default.publisher(for: .captroCurrentProfileUpdated)) { notification in
        guard let author = notification.object as? MIRAUser else { return }
        model.applyCurrentAuthor(author)
      }
      .onReceive(NotificationCenter.default.publisher(for: .miraPostWasRemoved)) { notification in
        guard let update = MIRAPostRemovalSync.update(from: notification) else { return }
        model.removePostLocally(id: update.postId)
      }
      .onReceive(NotificationCenter.default.publisher(for: .miraUserFollowDidChange)) { notification in
        guard let update = MIRAUserFollowSync.update(from: notification) else { return }
        model.applyFollowUpdate(update)
      }
  }

  private var activeFeed: some View {
      observingFeed
      .onReceive(NotificationCenter.default.publisher(for: MIRAMediaNetworkPolicy.didChange)) { _ in
        if !MIRAMediaNetworkPolicy.shared.current.permitsPrefetch {
          model.cancelMediaPrefetch()
          CaptroNextSound.clear()
        } else if !isMediaPlaybackSuppressed, displayedPosts.indices.contains(currentPostIndex) {
          let focused = displayedPosts[currentPostIndex]
          model.prefetchMedia(around: focused, selectedMediaID: rowStates.state(for: focused.id).selectedMediaID)
        }
      }
      .onChange(of: scenePhase) { _, phase in
        guard phase == .active else { return }
        updateHomeStories(homeStories)
        Task {
          async let feed: Void = model.revalidateIfStale()
          async let stories: Void = loadHomeStories()
          _ = await (feed, stories)
        }
      }
      .onChange(of: isMediaPlaybackSuppressed) { _, suppressed in
        model.homeSoundPrefetchEnabled = !suppressed
        if suppressed {
          CaptroNextSound.clear()
          model.cancelMediaPrefetch()
          MIRAPlaybackCoordinator.pauseAll(reason: "home_feed_overlay")
        } else {
          activateCurrentPost(reason: "home_feed_overlay_closed")
          MIRAPlaybackCoordinator.resumeVisible(reason: "home_feed_overlay_closed")
        }
      }
      .onChange(of: isViewportSuspended) { _, suspended in
        viewport.setActive(!suspended)
        if !suspended { model.applyPublicationIfAtTop(viewport.isAtTopAndIdle) }
      }
      .onChange(of: model.homePostIDs) { _, _ in
        viewport.updateOrder(model.homePostIDs)
        reconcileCurrentPostSelection()
      }
      .onChange(of: selectedPostID) { _, _ in
        scheduleCurrentPostActivation()
      }
  }

  public var body: some View {
    NavigationStack {
      activeFeed.onAppear(perform: feedDidAppear)
      .sheet(isPresented: $showsInbox) {
        if let inboxModel {
          NavigationStack { ChatNativeView(api: model.api, currentUserId: viewerID ?? "", model: inboxModel) }
        }
      }
      .overlay(alignment: .top) {
        VStack(spacing: 4) {
          CaptroFavoriteNotice(store: model.api.favorites)
          publicationBanner
        }
      }
      .onDisappear {
        model.homeSoundPrefetchEnabled = false
        CaptroNextSound.clear()
        viewport.setActive(false)
        postActivationTask?.cancel()
        model.cancelMediaPrefetch()
        pauseVisibleMedia(reason: "home_feed_disappeared")
      }
    }
  }

  @ViewBuilder
  private var publicationBanner: some View {
    if let notice = model.publicationNotice,
       notice.receipt.accountScope == MIRALocalJSONCache.currentScopeIdentifier {
      HStack(spacing: 12) {
        Text(notice.message).font(.footnote)
        Spacer(minLength: 0)
        if notice.state == .retry {
          Button("Retry") {
            Task { await model.reconcilePublication(notice.receipt, canInsertNow: { viewport.isAtTopAndIdle }) }
          }.frame(minWidth: 44, minHeight: 44)
        }
        Button("View post") {
          viewport.setActive(false)
          detailPost = notice.receipt.post
          model.dismissPublicationNotice()
        }.frame(minHeight: 44).accessibilityIdentifier("home.publication.view")
        Button { model.dismissPublicationNotice() } label: {
          Image(systemName: "xmark").frame(width: 44, height: 44)
        }.accessibilityLabel("Dismiss publication confirmation")
      }
      .foregroundStyle(MIRATheme.Color.textPrimary)
      .padding(.leading, 12)
      .background(MIRATheme.Color.surface)
      .overlay(Rectangle().stroke(MIRATheme.Color.hairline, lineWidth: 1))
      .padding(.horizontal, 12)
      .accessibilityIdentifier("home.publication.notice")
    }
  }

  private func feedDidAppear() {
    model.homeSoundPrefetchEnabled = !isMediaPlaybackSuppressed
    model.prepareSounds(from: currentPostIndex, includeCurrent: true)
    model.selectFeedSection(.forYou)
    viewport.select(MainFeedSection.forYou.rawValue)
    viewport.setActive(!isViewportSuspended)
    let selection: Binding<String?> = $selectedPostID
    let active: Binding<String?> = $activeVideoPostID
    viewport.onVisible = { (id: String?) in
      CaptroNextSound.noteFocus(id)
      selection.wrappedValue = id
      if id == nil { active.wrappedValue = nil }
      CaptroFeedDiagnostics.event("visible", feed: "home", reason: "visibility_threshold", post: id)
    }
    viewport.onStoryRailVisibility = { collapsed in
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
        storiesCollapsed = collapsed
      }
    }
    viewport.updateOrder(model.homePostIDs)
    reconcileCurrentPostSelection()
    MIRAApplePerformanceLogger.event("feed_render", detail: model.posts.isEmpty ? "empty" : "posts")
    if !isMediaPlaybackSuppressed {
      activateCurrentPost(reason: "home_feed_appeared")
      MIRAPlaybackCoordinator.resumeVisible(reason: "home_feed_appeared")
    }
  }

  private var homeTopBar: some View {
    HStack(spacing: 0) {
      HStack(spacing: 8) {
        Button {
          CaptroHaptics.light()
          isShowingCreatePost = true
        } label: {
          Image(systemName: "plus.circle.fill")
            .font(.system(size: 28, weight: .medium))
            .foregroundStyle(CaptroTeaStyle.accent)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.miraPress)
        .accessibilityLabel("Create post")
        .accessibilityIdentifier("home.create.post")
      }
      .padding(.leading, 8)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("home.fixed.controls")

      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(spacing: 12) {
          if !isGuest {
            NavigationLink(destination: CreateStoryNativeView(api: model.api).miraHideTabBarOnAppear()) {
              homeStoryAvatar(url: homeAvatarURL, unseen: false, add: true)
            }
            .buttonStyle(.miraPress)
            .accessibilityLabel("Add story")
          }
          ForEach(homeStories) { group in
            Button {
              selectedStoryGroup = CaptroStoryExpiry.groups([group], at: Date()).first
            } label: {
              homeStoryAvatar(url: group.userProfileImage, unseen: group.hasUnviewed == true, add: false, clubName: group.ownerType == "club" ? group.displayName : nil)
            }
            .buttonStyle(.miraPress)
            .accessibilityLabel("View \(group.displayName)'s story")
          }
        }
        .padding(.leading, 8)
        .padding(.trailing, 14)
      }
      .frame(maxWidth: .infinity)
      .clipped()
      .accessibilityIdentifier("home.story.rail")
      .task(id: homeStoriesExpiry) {
        guard let expiry = homeStoriesExpiry else { return }
        do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) }
        catch { return }
        guard !Task.isCancelled else { return }
        updateHomeStories(homeStories)
      }
    }
    .frame(height: 78)
    .background(MIRATheme.Color.appBackground)
    .overlay(alignment: .bottom) {
      MIRAHairline(color: MIRATheme.Color.hairline)
    }
    .zIndex(10)
  }

  private func homeStoryAvatar(url: String?, unseen: Bool, add: Bool, clubName: String? = nil) -> some View {
    ZStack(alignment: .bottomTrailing) {
      Group {
        if let clubName {
          Circle()
            .fill(MIRATheme.Color.surfaceSoft)
            .frame(width: 64, height: 64)
            .overlay {
              Text(String(clubName.prefix(2)).uppercased())
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(MIRATheme.Color.textPrimary)
            }
        } else {
          RemoteAvatar(url: url, size: 64)
        }
      }
      .padding(3)
      .overlay(Circle().stroke(unseen ? MIRATheme.Color.textPrimary : MIRATheme.Color.hairline, lineWidth: unseen ? 1.5 : 1))
      if add {
        Image(systemName: "plus")
          .font(.system(size: 10, weight: .bold))
          .foregroundStyle(.white)
          .frame(width: 20, height: 20)
          .background(MIRATheme.Color.textPrimary, in: Circle())
          .overlay(Circle().stroke(MIRATheme.Color.surface, lineWidth: 2))
      }
    }
    .frame(width: 72, height: 72)
    .contentShape(Circle())
  }

  private func loadHomeStories(forceRefresh: Bool = false) async {
    updateHomeStories(homeStories)
    guard !isRefreshingHomeStories else { return }
    if !forceRefresh, let lastHomeStoriesRefreshAttemptAt,
       Date().timeIntervalSince(lastHomeStoriesRefreshAttemptAt) < 30 { return }
    isRefreshingHomeStories = true
    lastHomeStoriesRefreshAttemptAt = Date()
    defer { isRefreshingHomeStories = false }
    let owner = model.api.presentationScope
    let diskScope = MIRALocalJSONCache.currentScopeIdentifier
    if !isGuest, let profile = await MIRAAppCacheStore.shared.loadCurrentProfile(), owner == model.api.presentationScope {
      homeAvatarURL = profile.profileImage
    }
    if !isGuest, let cached = await MIRAAppCacheStore.shared.loadDiscoverStories(), owner == model.api.presentationScope, homeStories.isEmpty {
      updateHomeStories(cached)
      MIRAPerformanceTimeline.mark("home_stories_visible", detail: "cache")
    }
    do {
      let fresh: [MIRAStoryGroup] = try await model.api.getFresh(isGuest ? "/statuses/public" : "/statuses")
      guard owner == model.api.presentationScope, !Task.isCancelled else { return }
      updateHomeStories(fresh)
      MIRAPerformanceTimeline.mark("home_stories_visible", detail: "server")
      if !isGuest { await MIRAAppCacheStore.shared.saveDiscoverStories(homeStories, expectedScope: diskScope) }
    } catch {
      // Preserve only still-valid cached content, never revive expired Stories.
      updateHomeStories(homeStories)
    }
  }
  private func updateHomeStories(_ groups: [MIRAStoryGroup]) {
    let active = CaptroStoryExpiry.groups(groups, at: Date())
    if homeStories != active { homeStories = active }
    homeStoriesExpiry = CaptroStoryExpiry.next(active)
  }
  @ViewBuilder
  private func feedContent(size: CGSize, bottomInset: CGFloat) -> some View {
    if model.isLoading && model.posts.isEmpty {
      MainPostSkeleton()
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipped()
    } else if let error = model.errorMessage, model.posts.isEmpty {
      ScrollView {
        VStack(spacing: 20) {
          MIRAEmptyState(title: "Couldn't load your feed", message: error, systemImage: "wifi.exclamationmark")
          MIRAPrimaryButton("Try again") { Task { await model.load() } }
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: size.height)
      }
    } else if displayedPosts.isEmpty {
      VStack(spacing: 12) {
      MIRAEmptyState(
        title: localization.string("feed.empty.title"),
        message: localization.string("feed.empty.message"),
        systemImage: "sparkles"
      )
        if model.canLoadMore {
          if let error = model.paginationError {
            Text(error).font(.footnote).foregroundStyle(MIRATheme.Color.textSecondary)
          }
          if model.paginationError != nil {
            Button(model.paginationNeedsRefresh ? "Refresh feed" : "Try again") { Task { await model.retryPagination() } }
              .frame(minHeight: 44).disabled(model.isLoadingMore)
          } else {
            ProgressView().accessibilityLabel("Loading posts")
          }
        }
      }
      .frame(width: size.width, height: size.height)
      .task(id: model.posts.last?.id) {
        guard model.canLoadMore else { return }
        await model.loadPastNonMediaPage()
      }
    } else {
      verticalPostStream(width: size.width, bottomInset: bottomInset)
    }
  }

  private func verticalPostStream(width: CGFloat, bottomInset: CGFloat) -> some View {
#if CAPTRO_PERFORMANCE_REVIEW
    let work = CaptroScrollWorkMetrics.begin()
    defer { CaptroScrollWorkMetrics.end("feedBody", start: work) }
#endif
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
    CaptroCarouselTraceRecorder.shared.noteFeedEvaluation()
#endif
    return ScrollView(.vertical) {
      LazyVStack(spacing: 0) {
        ForEach(displayedPosts, id: \.id) { post in
          feedPage(post: post, width: width, isCurrent: post.id == selectedPostID)
            .background(CaptroFeedViewportMarker(owner: viewport, postID: post.id, feed: MainFeedSection.forYou.rawValue).allowsHitTesting(false))
            .id(post.id)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.post.page.\(post.id)")
        }
        CaptroFeedPaginationFooter()
          .task(id: model.posts.last?.id) {
            guard model.canLoadMore, model.paginationError == nil, model.refreshError == nil else { return }
            await model.loadPastNonMediaPage()
          }
          .task(id: model.paginationFailures) {
            guard model.paginationError != nil, model.canLoadMore else { return }
            let seconds = min(30, 3 * (1 << min(model.paginationFailures - 1, 4)))
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, model.paginationError != nil else { return }
            await model.retryPagination()
          }
      }
    }
    // Respect the native TabView's safe region. Extending this scroll viewport
    // under the floating bar let authored captions and controls sit behind it;
    // a trailing content spacer only protected the final item, not the viewport.
    .safeAreaInset(edge: .bottom, spacing: 0) {
      // The native floating tab bar can sit above the reported safe area.
      // Reserve its touch region in the feed viewport, not just after the last post.
      Color.clear.frame(height: max(0, 78 - bottomInset))
        .allowsHitTesting(false)
    }
    .contentMargins(.bottom, 12, for: .scrollContent)
    .background(MIRATheme.Color.appBackground)
    .scrollIndicators(.hidden)
    .refreshable { await model.load(forceRefresh: true, userInitiated: true) }
    .accessibilityLabel("Home posts")
    .accessibilityValue("Post \(currentPostIndex + 1) of \(displayedPosts.count)")
    .accessibilityIdentifier("home.post.stream")
#if DEBUG || CAPTRO_PERFORMANCE_REVIEW
    .overlay(alignment: .topLeading) {
      if ProcessInfo.processInfo.arguments.contains("--captro-restore-audit") {
        CaptroFeedViewportDiagnostics(owner: viewport).frame(width: 2, height: 2).allowsHitTesting(false)
        CaptroFeedViewportTraceDiagnostics(owner: viewport).frame(width: 2, height: 2).allowsHitTesting(false)
      }
    }
#endif
  }

  private func feedPage(post: MIRAPost, width: CGFloat, isCurrent: Bool) -> some View {
    CaptroFeedPostView(
      post: post,
      api: model.api,
      isVideoActive: isCurrent && post.id == activeVideoPostID && !isMediaPlaybackSuppressed,
      isPostActive: isCurrent && !isMediaPlaybackSuppressed,
      showsFeedControls: false,
      onFollow: { await model.followAuthor(post) },
      onOpenOptions: { presentPostOptions(for: post) },
      onCreate: {
        CaptroHaptics.light()
        isShowingCreatePost = true
      },
      onOpenPost: {
        CaptroHaptics.light()
        viewport.setActive(false)
        detailPost = post
      },
      onSave: {
        Task { await model.api.favorites.toggle(post) }
      },
      canFollowAuthor: !isGuest && model.canFollowAuthor(post),
      feedWidth: width,
      rowState: rowStates.state(for: post.id),
      onMediaSelectionChange: { mediaID in
        guard selectedPostID == post.id, !isMediaPlaybackSuppressed else { return }
        model.prefetchMedia(around: post, selectedMediaID: mediaID)
      },
      canRespond: !isGuest
    )
  }

  private var displayedPosts: [MIRAPost] {
    model.homePosts
  }

  private var currentPostIndex: Int {
    if let selectedPostID,
       let index = displayedPosts.firstIndex(where: { $0.id == selectedPostID }) {
      return index
    }
    return min(max(selectedPostFallbackIndex, 0), max(displayedPosts.count - 1, 0))
  }

  private var currentPost: MIRAPost? {
    guard let selectedPostID else { return nil }
    return displayedPosts.first { $0.id == selectedPostID }
  }

  private func reconcileCurrentPostSelection() {
    guard !displayedPosts.isEmpty else {
      selectedPostID = nil
      selectedPostFallbackIndex = 0
      activeVideoPostID = nil
      return
    }

    if let selectedPostID,
       let index = displayedPosts.firstIndex(where: { $0.id == selectedPostID }) {
      selectedPostFallbackIndex = index
    } else {
      let index = min(max(selectedPostFallbackIndex, 0), displayedPosts.count - 1)
      CaptroNextSound.noteFocus(displayedPosts[index].id)
      selectedPostID = displayedPosts[index].id
      selectedPostFallbackIndex = index
    }
  }

  private func activateCurrentPost(reason _: String) {
    guard let post = currentPost else {
      activeVideoPostID = nil
      return
    }

    let shouldPlayVideo = !isMediaPlaybackSuppressed && post.feedMediaURLs.indices.contains { post.homeSlideIsVideo(at: $0) }
    if activeVideoPostID != (shouldPlayVideo ? post.id : nil) {
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        activeVideoPostID = shouldPlayVideo ? post.id : nil
      }
      MIRAMemoryMetrics.log("main_feed_video_switch")
    }

    MIRAApplePerformanceLogger.event(
      "post_cell_appear",
      detail: post.homeSlideIsVideo(at: 0) ? "video" : "image"
    )
    model.prepareSounds(from: currentPostIndex, includeCurrent: false)
    model.prefetchMedia(around: post, selectedMediaID: rowStates.state(for: post.id).selectedMediaID)
    Task { await model.loadMoreIfNeeded(after: post) }
  }

  private func scheduleCurrentPostActivation() {
    postActivationTask?.cancel()
    let expectedPostID = selectedPostID
    guard expectedPostID != nil else { return }
    postActivationTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(140))
      guard !Task.isCancelled, selectedPostID == expectedPostID, !isMediaPlaybackSuppressed else { return }
      if let expectedPostID,
         let index = displayedPosts.firstIndex(where: { $0.id == expectedPostID }) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { selectedPostFallbackIndex = index }
      }
      activateCurrentPost(reason: "home_post_settled")
    }
  }

  private func pauseVisibleMedia(reason: String) {
    MIRAPlaybackCoordinator.pauseAll(reason: reason)
    if activeVideoPostID != nil {
      var transaction = Transaction()
      transaction.animation = nil
      withTransaction(transaction) {
        activeVideoPostID = nil
      }
    }
  }

  private func presentPostOptions(for post: MIRAPost) {
    CaptroHaptics.light()
    MIRAApplePerformanceLogger.event("modal_open", detail: "post_options")
    postOptionsTarget = post
    DispatchQueue.main.async {
      withAnimation(CaptroMotion.bottomSheetAnimation(reduceMotion: reduceMotion)) {
        isPostOptionsPresented = true
      }
    }
  }

  private func reportPostFromOptions(_ post: MIRAPost, dismiss: @escaping () -> Void) {
    CaptroHaptics.medium()
    queuedPostReport = post
    dismiss()
  }

  private func presentReport(for post: MIRAPost) {
    CaptroHaptics.medium()
    reportSourcePost = post
    reportTarget = MIRAReportTarget(
      targetType: "post",
      targetId: post.id,
      ownerUserId: post.userId,
      title: "Report post",
      subtitle: post.titleText
    )
    DispatchQueue.main.async {
      withAnimation(CaptroMotion.bottomSheetAnimation(reduceMotion: reduceMotion)) {
        isReportSheetPresented = true
      }
    }
  }

  private func handleReportResult(_ result: MIRAReportResult) {
    guard let post = reportSourcePost else { return }
    if result.blocked, let userId = post.userId {
      model.hidePosts(byUserId: userId)
    } else if result.hidden {
      model.hidePost(post)
    }
  }

  private var feedTabBarVisibility: Visibility {
    isFeedOverlayPresented ? .hidden : .visible
  }

  private var isMediaPlaybackSuppressed: Bool {
    !isTabActive || scenePhase != .active || detailPost != nil || isFeedOverlayPresented
  }

  private var isViewportSuspended: Bool {
    !isTabActive || scenePhase != .active || detailPost != nil || isShowingCreatePost || showsInbox || selectedStoryGroup != nil
  }

  private var isFeedOverlayPresented: Bool {
    isPostOptionsPresented ||
      postOptionsTarget != nil ||
      isReportSheetPresented ||
      reportTarget != nil ||
      isShowingCreatePost ||
      showsInbox ||
      selectedStoryGroup != nil
  }
}

private struct MainFeedPostOptionsSheet: View {
  let canDelete: Bool
  let onDelete: () -> Void
  let onReport: () -> Void
  let onNotInterested: () -> Void

  var body: some View {
    MIRAActionModalCard {
      if canDelete {
        MIRAActionModalButton(title: "Delete post", systemImage: "trash",
          isDestructive: true, staggerIndex: 0, action: onDelete)
      }
      MIRAActionModalButton(
        title: "Report",
        systemImage: "exclamationmark.triangle",
        staggerIndex: 0,
        action: onReport
      )

      MIRAActionModalButton(
        title: "Not Interested",
        systemImage: "hand.thumbsdown",
        staggerIndex: 1,
        action: onNotInterested
      )

    }
  }
}

private struct MainPostSkeleton: View {
  var body: some View {
    Rectangle()
      .fill(MIRATheme.Color.surfaceSoft)
      .aspectRatio(4.0 / 5.0, contentMode: .fit)
      .frame(maxWidth: .infinity, alignment: .top)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Loading posts")
      .onAppear {
        MIRAPerformanceTimeline.markOnce("time_to_first_home_skeleton")
      }
  }
}
