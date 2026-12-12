import Foundation

struct MIRASettingsSnapshot: Codable, Hashable {
  let user: MIRAUser?
  let language: String
  let isPrivate: Bool
  let savedAt: String
}

struct MIRADraftPlaceSnapshot: Codable, Hashable {
  let provider: String
  let providerPlaceId: String?
  let name: String
  let formattedAddress: String?
  let latitude: Double?
  let longitude: Double?
  let category: String?
  let city: String?
  let region: String?
  let country: String?
  var timeZoneID: String?
}

struct MIRADraftBroadLocationSnapshot: Codable, Hashable {
  let city: String?
  let region: String?
  let country: String?
  let label: String?
  let source: String
  let visibility: String
}

struct MIRAPostDraftMediaSnapshot: Codable, Hashable, Identifiable {
  let id: String
  let localFilePath: String
  let kind: String
  let fileName: String
  let mimeType: String
  let editorMetadata: MIRANativeEditedMediaMetadata?
  var mediaWriting: CaptroMediaWriting? = nil
  var sourceDimension: MIRAMediaDimension? = nil
  var postFraming: CaptroPostMediaGeometry? = nil
}

struct MIRAVoiceDraftSnapshot: Codable, Hashable {
  let localFilePath: String
  let duration: TimeInterval
  let levels: [Float]
  let disclosureVersion: String
  let disclosureAcceptedAt: Date

  // Decoding-only compatibility record. Retiring voice never launches a recorder
  // or turns an old local file back into a submit-ready attachment.
}

struct MIRAPostDraftSnapshot: Codable, Hashable {
  let title: String
  let bodyText: String
  let stampType: String?
  var stampVariant: String? = nil
  var momentType: String? = nil
  var creationIntent: String? = nil
  var audience: String? = nil
  var compositionTime: Date? = nil
  var clientRequestID: String? = nil
  var eventDraft: CaptroEventDraft? = nil
  var commerceDraft: CaptroCommerceDraft? = nil
  var postResponse: CaptroPostResponseDraft? = nil
  let hashtags: [String]
  let selectedDiscoverCategory: String?
  let selectedAudioTrack: MIRAAudiusTrack?
  let place: MIRADraftPlaceSnapshot?
  let broadLocation: MIRADraftBroadLocationSnapshot?
  let showBroadLocation: Bool
  let isEditingPostDetails: Bool?
  let media: [MIRAPostDraftMediaSnapshot]
  var originalMedia: [MIRAPostDraftMediaSnapshot]? = nil
  var voiceDraft: MIRAVoiceDraftSnapshot? = nil
  let uploadStatus: String
  let errorMessage: String?
  let savedAt: String
}

private struct MIRAAppDataStateSnapshot: Codable, Hashable {
  let database: String?
  let mediaStorage: String?
  let dataGeneration: String?
  let dataResetAt: String?
  let appDataCleared: Bool?
}

actor MIRAAppCacheStore {
  static let shared = MIRAAppCacheStore()

  private static let dataGenerationDefaultsKey = "native.app.data_generation.v1"

  private var didClearPostDraftFromPreviousProcess = false
#if DEBUG
  private var afterDraftCleanupReadForTesting: (@Sendable () async -> Void)?
  func setAfterDraftCleanupReadForTesting(_ hook: (@Sendable () async -> Void)?) {
    afterDraftCleanupReadForTesting = hook
  }
#endif

  private let shortCacheAge: TimeInterval = 60 * 60 * 24 * 7
  private let contentCacheAge: TimeInterval = 60 * 60 * 24 * 30
  private let profileCacheAge: TimeInterval = 60 * 60 * 24 * 90
  private let maxFeedPosts = 80
  private let maxDiscoverPosts = 90
  private let maxProfilePosts = 120
  private let maxCachedComments = 80
  private let maxNotifications = 120

  @discardableResult
  func reconcileServerDataState(api: MIRAAPIClient) async -> Bool {
    let accountScope = MIRALocalJSONCache.currentScopeIdentifier
    do {
      let snapshot: MIRAAppDataStateSnapshot = try await api.get("system/data-state")
      guard accountScope == MIRALocalJSONCache.currentScopeIdentifier else { return false }
      guard let generation = snapshot.dataGeneration?.trimmingCharacters(in: .whitespacesAndNewlines),
            !generation.isEmpty
      else { return false }

      let defaults = UserDefaults.standard
      let stored = defaults.string(forKey: Self.dataGenerationDefaultsKey)
      if stored == nil {
        // Establish the baseline without treating an app upgrade as a server
        // reset. Normal stale-while-revalidate reads still refresh snapshots.
        defaults.set(generation, forKey: Self.dataGenerationDefaultsKey)
        return false
      }
      guard stored != generation else { return false }

      await purgeContentCaches()
      defaults.set(generation, forKey: Self.dataGenerationDefaultsKey)
      MIRAPerformanceTimeline.mark("app_data_generation_reconciled", detail: snapshot.dataResetAt ?? "unknown")
      return true
    } catch {
      MIRAPerformanceTimeline.mark("app_data_generation_check_failed", detail: "will_keep_existing_cache")
      return false
    }
  }

  func purgeContentCaches() async {
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    var drafts: [(String?, MIRAPostDraftSnapshot)] = []
    for type in [nil, "club", "event", "meetup", "deal"] as [String?] {
      if let draft = await loadPostDraft(activityType: type) { drafts.append((type, draft)) }
    }
    guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    await MIRALocalJSONCache.removeAll()
    for (type, draft) in drafts {
      await MIRALocalJSONCache.save(draft, key: compositionKey(type), expectedScopeIdentifier: scope)
    }
    await MIRAImageDiskCache.clear()
    MIRAAPIClient.productionSession.configuration.urlCache?.removeAllCachedResponses()
  }

  func loadFeed() async -> [MIRAPost]? {
    guard let posts = await MIRALocalJSONCache.load([MIRAPost].self, key: CacheKey.feed, maxAge: contentCacheAge) else {
      return nil
    }
    return await MIRAPostEngagementSync.apply(to: posts)
  }

  func saveFeed(_ posts: [MIRAPost], expectedScope: String? = nil) async {
    if let expectedScope {
      await MIRALocalJSONCache.save(Array(posts.prefix(maxFeedPosts)), key: CacheKey.feed, expectedScopeIdentifier: expectedScope)
    } else {
      await MIRALocalJSONCache.save(Array(posts.prefix(maxFeedPosts)), key: CacheKey.feed)
    }
  }

  func mergePostsPreservingVisibleState(existing: [MIRAPost], fresh: [MIRAPost], preferFreshOrderWhenEmpty: Bool = true) -> [MIRAPost] {
    guard !existing.isEmpty else { return Array(fresh.prefix(maxFeedPosts)) }
    guard !fresh.isEmpty else { return existing }

    let freshById = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0) })
    var seen = Set<String>()
    var merged = existing.map { cached -> MIRAPost in
      seen.insert(cached.id)
      guard let freshPost = freshById[cached.id] else { return cached }
      return mergedPostPreservingViewerState(cached: cached, fresh: freshPost)
    }

    let newItems = fresh.filter { seen.insert($0.id).inserted }
    if preferFreshOrderWhenEmpty, existing.isEmpty {
      merged = fresh
    } else {
      merged.append(contentsOf: newItems)
    }
    return Array(merged.prefix(maxFeedPosts))
  }

  func mergeFreshFirstPage(existing: [MIRAPost], fresh: [MIRAPost], pageLimit: Int) async -> [MIRAPost] {
    guard !existing.isEmpty else {
      return await MIRAPostEngagementSync.apply(to: Array(fresh.prefix(maxFeedPosts)))
    }
    guard !fresh.isEmpty else {
      return await MIRAPostEngagementSync.apply(to: existing)
    }

    let freshIds = Set(fresh.map(\.id))
    let preservedTail = existing.enumerated().compactMap { index, post -> MIRAPost? in
      if freshIds.contains(post.id) { return nil }
      if index < pageLimit { return nil }
      return post
    }
    let mergedFresh = await mergeFreshPostsPreservingViewerState(existing: existing, fresh: fresh)
    return await MIRAPostEngagementSync.apply(to: Array((mergedFresh + preservedTail).prefix(maxFeedPosts)))
  }

  func mergeFreshPostsPreservingViewerState(existing: [MIRAPost], fresh: [MIRAPost], maxCount: Int? = nil) async -> [MIRAPost] {
    guard !existing.isEmpty, !fresh.isEmpty else {
      return await MIRAPostEngagementSync.apply(to: Array(fresh.prefix(maxCount ?? fresh.count)))
    }
    var existingById: [String: MIRAPost] = [:]
    for post in existing {
      existingById[post.id] = post
    }
    let merged = fresh.map { freshPost -> MIRAPost in
      guard let cached = existingById[freshPost.id] else { return freshPost }
      return mergedPostPreservingViewerState(cached: cached, fresh: freshPost)
    }
    return await MIRAPostEngagementSync.apply(to: Array(merged.prefix(maxCount ?? merged.count)))
  }

  func loadDiscoverPosts(category: String) async -> [MIRAPost]? {
    guard let posts = await MIRALocalJSONCache.load([MIRAPost].self, key: CacheKey.discoverPosts(category), maxAge: contentCacheAge) else {
      return nil
    }
    return await MIRAPostEngagementSync.apply(to: posts)
  }

  func saveDiscoverPosts(_ posts: [MIRAPost], category: String) async {
    await MIRALocalJSONCache.save(Array(posts.prefix(maxDiscoverPosts)), key: CacheKey.discoverPosts(category))
  }

  func loadCachedPost(id postId: String) async -> MIRAPost? {
    var best: MIRAPost?
    if let feed = await loadFeed() {
      best = preferredPost(best, feed.first { $0.id == postId })
    }
    for category in CacheKey.discoverCategoryIds {
      if let posts = await loadDiscoverPosts(category: category) {
        best = preferredPost(best, posts.first { $0.id == postId })
      }
    }
    guard let best else { return nil }
    return await MIRAPostEngagementSync.apply(to: best)
  }

  func loadDiscoverStories() async -> [MIRAStoryGroup]? {
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    guard let cached = await MIRALocalJSONCache.load([MIRAStoryGroup].self, key: CacheKey.discoverStories,
      maxAge: contentCacheAge, expectedScopeIdentifier: scope),
      scope == MIRALocalJSONCache.currentScopeIdentifier else { return nil }
    let active = CaptroStoryExpiry.groups(cached, at: Date())
    if active != cached {
      await MIRALocalJSONCache.save(active, key: CacheKey.discoverStories, expectedScopeIdentifier: scope)
    }
    return scope == MIRALocalJSONCache.currentScopeIdentifier ? active : nil
  }

  func saveDiscoverStories(_ stories: [MIRAStoryGroup], expectedScope: String = MIRALocalJSONCache.currentScopeIdentifier) async {
    await MIRALocalJSONCache.save(stories, key: CacheKey.discoverStories, expectedScopeIdentifier: expectedScope)
  }

  func loadCurrentProfile() async -> MIRAUser? {
    await MIRALocalJSONCache.load(MIRAUser.self, key: CacheKey.currentProfile, maxAge: profileCacheAge)
  }

  func saveCurrentProfile(_ user: MIRAUser) async {
    await MIRALocalJSONCache.save(user, key: CacheKey.currentProfile, accountUserID: user.id)
  }

  func loadProfilePosts(userId: String) async -> [MIRAPost]? {
    guard let posts = await MIRALocalJSONCache.load([MIRAPost].self, key: CacheKey.profilePosts(userId), maxAge: profileCacheAge) else {
      return nil
    }
    return await MIRAPostEngagementSync.apply(to: posts)
  }

  func saveProfilePosts(_ posts: [MIRAPost], userId: String) async {
    await MIRALocalJSONCache.save(Array(posts.prefix(maxProfilePosts)), key: CacheKey.profilePosts(userId))
  }

  func loadViewedProfile(userId: String) async -> MIRAUser? {
    await MIRALocalJSONCache.load(MIRAUser.self, key: CacheKey.viewedProfile(userId), maxAge: profileCacheAge)
  }

  func saveViewedProfile(_ user: MIRAUser, userId: String) async {
    await MIRALocalJSONCache.save(user, key: CacheKey.viewedProfile(userId))
  }

  func loadComments(postId: String, scope: String) async -> [MIRAComment]? {
    await MIRALocalJSONCache.load([MIRAComment].self, key: CacheKey.comments(postId), maxAge: shortCacheAge,
                                  expectedScopeIdentifier: scope)
  }

  func saveComments(_ comments: [MIRAComment], postId: String, scope: String) async {
    await MIRALocalJSONCache.save(Array(sortComments(comments).prefix(maxCachedComments)),
                                  key: CacheKey.comments(postId), expectedScopeIdentifier: scope)
  }

  func discardComments(postId: String, scope: String) async {
    await MIRALocalJSONCache.remove(key: CacheKey.comments(postId), expectedScopeIdentifier: scope)
  }

  func loadNotifications() async -> [MIRANotification]? {
    await MIRALocalJSONCache.load([MIRANotification].self, key: CacheKey.notifications, maxAge: shortCacheAge)
  }

  func saveNotifications(_ notifications: [MIRANotification]) async {
    await MIRALocalJSONCache.save(Array(notifications.prefix(maxNotifications)), key: CacheKey.notifications)
  }

  func markNotificationsRead(_ notifications: [MIRANotification]) async -> [MIRANotification] {
    let updated = notifications.map { $0.updatingRead(true) }
    await saveNotifications(updated)
    return updated
  }

  func loadSettings() async -> MIRASettingsSnapshot? {
    await MIRALocalJSONCache.load(MIRASettingsSnapshot.self, key: CacheKey.settings, maxAge: profileCacheAge)
  }

  func saveSettings(user: MIRAUser?, language: String, isPrivate: Bool) async {
    let snapshot = MIRASettingsSnapshot(user: user, language: language, isPrivate: isPrivate, savedAt: nowISO())
    await MIRALocalJSONCache.save(snapshot, key: CacheKey.settings)
  }

  private func compositionKey(_ activityType: String?) -> String {
    guard let activityType, ["club", "event", "meetup", "deal"].contains(activityType) else { return CacheKey.postDraft }
    return CacheKey.postDraft + ".tea." + activityType
  }

  func loadPostDraft(activityType: String? = nil) async -> MIRAPostDraftSnapshot? {
    // Move old structured drafts, not their content, into Tea's existing composer.
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    if let old = await MIRALocalJSONCache.load(MIRAPostDraftSnapshot.self, key: CacheKey.postDraft, maxAge: profileCacheAge),
       let type = old.stampType, ["club", "event", "meetup", "deal"].contains(type) {
      let key = compositionKey(type)
      if await MIRALocalJSONCache.load(MIRAPostDraftSnapshot.self, key: key, maxAge: profileCacheAge) == nil {
        await MIRALocalJSONCache.save(old, key: key, expectedScopeIdentifier: scope)
        if let copied = await MIRALocalJSONCache.load(MIRAPostDraftSnapshot.self, key: key, maxAge: profileCacheAge), copied == old {
          await MIRALocalJSONCache.remove(key: CacheKey.postDraft, expectedScopeIdentifier: scope)
        }
      }
    }
    guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return nil }
    let draft = await MIRALocalJSONCache.load(MIRAPostDraftSnapshot.self, key: compositionKey(activityType), maxAge: profileCacheAge)
    if activityType == nil, let type = draft?.stampType, ["club", "event", "meetup", "deal"].contains(type) { return nil }
    return draft
  }

  func savePostDraft(_ draft: MIRAPostDraftSnapshot, activityType: String? = nil) async {
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    await MIRALocalJSONCache.save(draft, key: compositionKey(activityType), expectedScopeIdentifier: scope)
    // Never delete the prior media until the new snapshot can be read back.
    guard let verified = await loadPostDraft(activityType: activityType), verified == draft,
          let directory = postDraftMediaDirectory() else { return }
    let retained = await retainedCompositionMedia()
    guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    pruneStoredPostDraftMedia(in: directory, keeping: retained)
  }

  private func retainedCompositionMedia() async -> Set<String> {
    var retained = Set<String>()
    for key in [CacheKey.postDraft] + ["club", "event", "meetup", "deal"].map({ compositionKey($0) }) {
      if let draft = await MIRALocalJSONCache.load(MIRAPostDraftSnapshot.self, key: key, maxAge: profileCacheAge) {
        retained.formUnion((draft.media + (draft.originalMedia ?? [])).map(\.localFilePath))
        if let voice = draft.voiceDraft { retained.insert(voice.localFilePath) }
      }
    }
    return retained
  }

  func clearPostDraftFromPreviousProcessIfNeeded() async {
    guard !didClearPostDraftFromPreviousProcess else { return }
    didClearPostDraftFromPreviousProcess = true
    // Keep the existing entry point, but do not silently discard a saved composer
    // attachment on relaunch. An explicit discard or completed post clears it.
  }

  func storePostDraftMedia(_ mediaItems: [MIRAPickedMedia]) async throws -> [MIRAPostDraftMediaSnapshot] {
    guard let directory = postDraftMediaDirectory() else { throw MIRAAPIError.emptyResponse }
    var written: [URL] = []
    var snapshots: [MIRAPostDraftMediaSnapshot] = []
    do {
      for item in mediaItems {
        let safeName = item.fileName
          .replacingOccurrences(of: "/", with: "-")
          .replacingOccurrences(of: "\\", with: "-")
          .replacingOccurrences(of: ":", with: "-")
        let fileURL = directory.appendingPathComponent("captro-post-draft-\(UUID().uuidString)-\(safeName)")
        try item.data.write(to: fileURL, options: [.atomic])
        written.append(fileURL)
        snapshots.append(MIRAPostDraftMediaSnapshot(
          id: UUID().uuidString,
          localFilePath: fileURL.path,
          kind: item.kind.rawValue,
          fileName: item.fileName,
          mimeType: item.mimeType,
          editorMetadata: item.editorMetadata,
          mediaWriting: item.mediaWriting, sourceDimension: item.sourceDimension, postFraming: item.postFraming
        ))
      }
      return snapshots
    } catch {
      for url in written { try? FileManager.default.removeItem(at: url) }
      throw error
    }
  }

  func loadPostDraftMedia(_ draft: MIRAPostDraftSnapshot, snapshots: [MIRAPostDraftMediaSnapshot]? = nil) async -> [MIRAPickedMedia] {
    (snapshots ?? draft.media).compactMap { item in
      guard let data = try? Data(contentsOf: URL(fileURLWithPath: item.localFilePath)),
            !data.isEmpty,
            let kind = MIRAPickedMediaKind(rawValue: item.kind)
      else { return nil }
      return MIRAPickedMedia(
        data: data,
        kind: kind,
        fileName: item.fileName,
        mimeType: item.mimeType,
        editorMetadata: item.editorMetadata,
        mediaWriting: item.mediaWriting, sourceDimension: item.sourceDimension, postFraming: item.postFraming
      )
    }
  }

  func clearPostDraft(expectedScope: String? = nil, activityType: String? = nil) async {
    let scope = expectedScope ?? MIRALocalJSONCache.currentScopeIdentifier
    guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    let draft = await MIRALocalJSONCache.load(MIRAPostDraftSnapshot.self, key: compositionKey(activityType),
      maxAge: profileCacheAge, expectedScopeIdentifier: scope)
#if DEBUG
    if let afterDraftCleanupReadForTesting { await afterDraftCleanupReadForTesting() }
#endif
    guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    if let voice = draft?.voiceDraft {
      // Preserve the old attachment metadata and file when the revised composer
      // publishes media or closes. It must not silently discard retired content.
      await MIRALocalJSONCache.save(voice, key: CacheKey.retiredVoiceDraft, expectedScopeIdentifier: scope)
    }
    guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    await MIRALocalJSONCache.remove(key: compositionKey(activityType), expectedScopeIdentifier: scope)
    let retained = await retainedCompositionMedia()
    guard scope == MIRALocalJSONCache.currentScopeIdentifier,
          let directory = postDraftMediaDirectory(scopeIdentifier: scope) else { return }
    pruneStoredPostDraftMedia(in: directory, keeping: retained.union([draft?.voiceDraft?.localFilePath].compactMap { $0 }))
  }

  func cleanup() async {
    await MIRALocalJSONCache.trim(maxAge: contentCacheAge)
    await MIRAImageDiskCache.trim()
  }

  private func sortComments(_ comments: [MIRAComment]) -> [MIRAComment] {
    comments.sorted { lhs, rhs in
      if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
      return (lhs.createdAt ?? "") < (rhs.createdAt ?? "")
    }
  }

  private func preferredPost(_ lhs: MIRAPost?, _ rhs: MIRAPost?) -> MIRAPost? {
    guard let lhs else { return rhs }
    guard let rhs else { return lhs }
    return mergedPostPreservingViewerState(cached: lhs, fresh: rhs)
  }

  private func mergedPostPreservingViewerState(cached: MIRAPost, fresh: MIRAPost) -> MIRAPost {
    fresh.updating(
      liked: mergedViewerFlag(cached: cached.viewerLikedValue, fresh: fresh.viewerLikedValue, cachedCount: cached.likesCount, freshCount: fresh.likesCount),
      likesCount: mergedEngagementCount(
        cached: cached.likesCount,
        fresh: fresh.likesCount,
        cachedFlag: cached.viewerLikedValue,
        freshFlag: fresh.viewerLikedValue
      ),
      commentsCount: fresh.commentsCount ?? cached.commentsCount,
      saved: mergedViewerFlag(cached: cached.viewerSavedValue, fresh: fresh.viewerSavedValue, cachedCount: cached.savesCount, freshCount: fresh.savesCount),
      savesCount: mergedEngagementCount(
        cached: cached.savesCount,
        fresh: fresh.savesCount,
        cachedFlag: cached.viewerSavedValue,
        freshFlag: fresh.viewerSavedValue
      )
    )
  }

  private func mergedViewerFlag(cached: Bool?, fresh: Bool?, cachedCount _: Int?, freshCount _: Int?) -> Bool? {
    if let fresh { return fresh }
    return cached
  }

  private func mergedEngagementCount(cached: Int?, fresh: Int?, cachedFlag _: Bool?, freshFlag _: Bool?) -> Int? {
    guard cached != nil || fresh != nil else { return nil }
    if let fresh { return max(0, fresh) }
    return max(0, cached ?? 0)
  }

  private func nowISO() -> String {
    ISO8601DateFormatter.miraCacheStore.string(from: Date())
  }
}

private enum CacheKey {
  static let feed = "native.main.feed.v7.cache_first"
  static let discoverStories = "native.discover.stories.v6.cache_first"
  static let currentProfile = "native.profile.me.v5.cache_first"
  static let notifications = "native.notifications.v4.cache_first"
  static let settings = "native.settings.v1.cache_first"
  static let postDraft = "native.post_draft.v1.cache_first"
  static let retiredVoiceDraft = "native.retired_voice_draft.v1"
  static let discoverCategoryIds = [
    "all",
    "photography",
    "outdoors",
    "art",
    "nightlife",
    "outfits",
    "events"
  ]

  static func discoverPosts(_ category: String) -> String {
    "native.discover.posts.v7.cache_first.\(category)"
  }

  static func profilePosts(_ userId: String) -> String {
    "native.profile.posts.v6.cache_first.\(userId)"
  }

  static func viewedProfile(_ userId: String) -> String {
    "native.profile.user.v5.cache_first.\(userId)"
  }

  static func comments(_ postId: String) -> String {
    "native.comments.v3.cache_first.\(postId)"
  }
}

private extension ISO8601DateFormatter {
  static let miraCacheStore: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
}

func postDraftMediaDirectory(scopeIdentifier: String = MIRALocalJSONCache.currentScopeIdentifier) -> URL? {
  guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
  var directory = support
    .appendingPathComponent("MIRAPostDraftMedia", isDirectory: true)
    .appendingPathComponent(scopeIdentifier, isDirectory: true)
  if !FileManager.default.fileExists(atPath: directory.path) {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
  var values = URLResourceValues()
  values.isExcludedFromBackup = true
  try? directory.setResourceValues(values)
  return directory
}

private func pruneStoredPostDraftMedia(in directory: URL, keeping paths: Set<String>) {
  guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
  for file in files where file.lastPathComponent.hasPrefix("captro-post-draft-") && !paths.contains(file.path) {
    try? FileManager.default.removeItem(at: file)
  }
}
