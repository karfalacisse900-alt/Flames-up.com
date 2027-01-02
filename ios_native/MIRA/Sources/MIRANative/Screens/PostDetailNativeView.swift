import SwiftUI
import StoreKit
import UIKit
import os

@MainActor
final class PostDetailModel: ObservableObject {
  @Published var post: MIRAPost
  @Published var comments: [MIRAComment] = []
  @Published private(set) var didResolveComments = false
  let commentsEnabled: Bool
  let thread: PostThreadPresentation
  @Published var draft: String {
    didSet { if sameCommentViewer { thread.draft = draft } }
  }
  @Published var replyParentID: String? {
    didSet { if sameCommentViewer { thread.parentID = replyParentID } }
  }
  var replyParent: MIRAComment? { comments.first { $0.id == replyParentID } }
  @Published var isLoadingComments = false
  @Published var currentUserId: String?
  @Published var didAttemptCurrentUserLoad = false
  @Published var isSaving = false
  @Published var isUpdatingAttendance = false
  @Published var actionError: String?
  @Published var commentsError: String?
  @Published var privateObject: CaptroPrivatePostObject?
  @Published var isLoadingObject = false
  @Published var objectError: String?
  @Published var commerce: CaptroCommerceDetails?
  @Published var commercePurchase: CaptroCommercePurchase?
  @Published var commercePass: CaptroCommercePass?
  @Published var isUpdatingCommerce = false
  @Published var commerceError: String?

  let api: MIRAAPIClient
  private(set) var mediaSnapshot: CaptroPostMediaSnapshot
#if DEBUG
  var testPostLoader: (() async throws -> MIRAPost)?
#endif
  private let commerceLog = Logger(subsystem: "com.captro.app", category: "commerce")
  private var likeMutationVersions: [String: Int] = [:]
  private let commentScope: String
  private let commentCacheScope: String
  private var lastCommentRefresh: Date?
  private var commentsDenied = false
  private var isLoadingViewer = false
  private var sameCommentViewer: Bool { api.presentationScope == commentScope }
  private var canMutateComments: Bool { sameCommentViewer && !commentsDenied }
  private var likingCommentIds = Set<String>()
  private var paymentRequestKey: String?
  private var paymentStorageKey: String?

  init(post: MIRAPost, api: MIRAAPIClient, commentsEnabled: Bool = true) {
    self.commentsEnabled = commentsEnabled
    self.post = post
    self.mediaSnapshot = CaptroPostMediaSnapshot(post: post)
    self.api = api
    self.commentScope = api.presentationScope
    self.commentCacheScope = MIRALocalJSONCache.currentScopeIdentifier
    let state = api.presentations.postState(post.id)
    self.thread = state
    self.draft = state.draft
    self.replyParentID = state.parentID
    self.commerce = post.detail?.commerce
    if commentsEnabled, post.visibility == "public", let cached = api.presentations.cachedPublicThread(post.id) {
      comments = cached
      didResolveComments = true
    }
#if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--captro-delayed-detail-framing-test") {
      currentUserId = "framing-test-viewer"
      testPostLoader = {
        try await Task.sleep(nanoseconds: 500_000_000)
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(post)) as! [String: Any]
        object["title"] = "Refreshed server title"
        object["mediaDimensions"] = post.mediaURLs.map { _ in
          ["width": 1920, "height": 1080, "displayAspectRatio": 16.0 / 9]
        }
        return try JSONDecoder().decode(MIRAPost.self, from: JSONSerialization.data(withJSONObject: object))
      }
    }
#endif
  }

  func hydrateFromLocalCache() async {
    post = await MIRAPostEngagementSync.apply(to: post)
    guard let cached = await MIRAAppCacheStore.shared.loadCachedPost(id: post.id) else { return }
    applyCachedEngagement(from: cached)
    if post.detail == nil { post.detail = cached.detail }
  }

  func refreshPost() async {
    do {
      let apiPost: MIRAPost
#if DEBUG
      if let testPostLoader { apiPost = try await testPostLoader() }
      else { apiPost = try await api.get("/posts/\(post.id)") }
#else
      apiPost = try await api.get("/posts/\(post.id)")
#endif
      let refreshed = await MIRAPostEngagementSync.apply(to: apiPost)
      let current = post
      var merged = refreshed.updating(
        liked: refreshed.viewerLikedValue ?? current.viewerLikedValue,
        likesCount: refreshed.likesCount ?? current.likesCount,
        commentsCount: refreshed.commentsCount ?? current.commentsCount,
        saved: refreshed.viewerSavedValue ?? current.viewerSavedValue,
        savesCount: refreshed.savesCount ?? current.savesCount,
        following: refreshed.isFollowing ?? refreshed.following?.value ?? refreshed.followed?.value ?? current.viewerFollowing
      )
      if merged.detail == nil { merged.detail = current.detail }
      if merged.detail?.commerce == nil { merged.detail?.commerce = commerce ?? current.detail?.commerce }
      var transaction = Transaction()
      transaction.animation = nil
      withTransaction(transaction) {
        post = merged
      }
      publishEngagement()
    } catch {
      // Keep the accepted post/geometry, but leave a privacy-safe diagnostic.
      CaptroFeedDiagnostics.event("detail_refresh_failed", feed: "details", reason: "request_failed", post: post.id)
    }
  }

  func loadCommerce() async {
    guard commerce != nil || post.detail?.commerce != nil || post.captroStampKind.commerceContentType != nil else { return }
    do {
      let response = try await api.loadCommerce(postId: post.id)
      commerce = response.commerce
      api.teaDetails.updateCommerce(postID: post.id, commerce: response.commerce)
      var updated = post
      if updated.detail == nil { updated.detail = CaptroPostDetails() }
      updated.detail?.commerce = response.commerce
      post = updated
      commerceError = nil
      if let entitlementId = response.commerce.viewerEntitlementId,
         response.commerce.isActiveForViewer,
         ["ticket", "redemption"].contains(response.commerce.fulfillmentType) || response.commerce.passRequired {
        await loadCommercePass(entitlementId: entitlementId)
      }
    } catch {
      logCommerceError(error, endpoint: "GET /commerce/posts/:postId")
      let detail = (error as? MIRAAPIError)?.errorDescription
        ?? ((error as? URLError) != nil ? "Could not connect to refresh access details." : "Could not refresh access details.")
      commerceError = commerce == nil ? detail : "\(detail) Showing previously loaded details. Refresh to check availability."
    }
  }

  func performCommerceAction(
    priceId: String,
    quantity: Int,
    selection: CaptroCommerceSelection
  ) async {
    guard let commerce, currentUserId != nil, !isUpdatingCommerce else { return }
    if let message = commerce.endedMessage { commerceError = message; return }
    isUpdatingCommerce = true
    commerceError = nil
    defer { isUpdatingCommerce = false }
    do {
      guard !commerce.isPaid, !commerce.requiresPaymentContinuation,
            commerce.prices.contains(where: { $0.id == priceId && $0.active && $0.unitAmount == 0 }) else {
        commerceError = "Pay in person"
        return
      }
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let selectionKey = (try encoder.encode(selection)).base64EncodedString()
      let storageKey = "captro.pendingPayment.\(currentUserId ?? "session").\(post.id).\(priceId).\(quantity).\(selectionKey)"
      paymentStorageKey = storageKey
      paymentRequestKey = UserDefaults.standard.string(forKey: storageKey) ?? UUID().uuidString
      UserDefaults.standard.set(paymentRequestKey, forKey: storageKey)
      let response = try await api.beginCommercePurchase(
        postId: post.id,
        commerce: commerce,
        priceId: priceId,
        quantity: quantity,
        selection: selection,
        idempotencyKey: paymentRequestKey!,
        useHostedCheckout: true
      )
      commercePurchase = response.purchase
      if let paymentStorageKey { UserDefaults.standard.removeObject(forKey: paymentStorageKey) }
      paymentRequestKey = nil
      await loadCommerce()
    } catch {
      logCommerceError(error, endpoint: "POST /payments/create")
      commerceError = (error as? MIRAAPIError)?.errorDescription ?? "Could not complete this request. Please try again."
    }
  }

  private func logCommerceError(_ error: Error, endpoint: String) {
    switch error {
    case MIRAAPIError.server(let status, let code, _):
      commerceLog.error("\(endpoint, privacy: .public) status=\(status) code=\(code ?? "unknown", privacy: .public)")
    case MIRAAPIError.badStatus(let status):
      commerceLog.error("\(endpoint, privacy: .public) status=\(status)")
    case MIRAAPIError.decodingFailed:
      commerceLog.error("\(endpoint, privacy: .public) response_decode_failed")
    case let network as URLError:
      commerceLog.error("\(endpoint, privacy: .public) network_code=\(network.errorCode)")
    default:
      commerceLog.error("\(endpoint, privacy: .public) request_failed")
    }
  }

  func loadCommercePass(entitlementId: String? = nil) async {
    guard let entitlementId = entitlementId ?? commerce?.viewerEntitlementId else { return }
    do {
      let response = try await api.loadCommercePass(entitlementId: entitlementId)
      commercePurchase = response.purchase
      commercePass = response.pass
      commerceError = nil
    } catch {
      commerceError = "Could not load this pass."
    }
  }

  func loadPrivateObject() async {
    guard [.event, .travel].contains(post.detailKind) else { return }
    isLoadingObject = true
    objectError = nil
    defer { isLoadingObject = false }
    do {
      privateObject = try await api.get("/posts/\(post.id)/object")
    } catch {
      privateObject = nil
      objectError = "Couldn't load private details. Try again."
    }
  }

  var canEditEvent: Bool {
    post.detailKind == .event && post.detail?.event?.creatorEditable != false
      && currentUserId != nil && currentUserId == post.userId
  }

  var canDeletePost: Bool {
    currentUserId != nil && currentUserId == post.userId
  }

  func applyPostRecord(_ record: MIRAPost) {
    guard record.id == post.id else { return }
    let current = post
    var merged = record.updating(
      liked: record.viewerLikedValue ?? current.viewerLikedValue,
      likesCount: record.likesCount ?? current.likesCount,
      commentsCount: record.commentsCount ?? current.commentsCount,
      saved: record.viewerSavedValue ?? current.viewerSavedValue,
      savesCount: record.savesCount ?? current.savesCount
    )
    if merged.detail == nil { merged.detail = current.detail }
    if merged.detail?.commerce == nil { merged.detail?.commerce = current.detail?.commerce }
    // This route is an explicit edit notification, unlike passive revalidation.
    mediaSnapshot = CaptroPostMediaSnapshot(post: merged)
    if merged != current { post = merged }
  }

  func applyCurrentAuthor(_ author: MIRAUser) {
    guard post.userId == author.id else { return }
    post = post.updating(author: author)
  }

  func updateEvent(_ input: CaptroEventInput) async throws {
    guard canEditEvent else { throw MIRAAPIError.badStatus(403) }
    let updated: MIRAPost = try await api.put("/posts/\(post.id)/event", body: input)
    post = updated
    commerce = updated.detail?.commerce
    api.teaDetails.invalidate()
    NotificationCenter.default.post(name: .captroPostDetailsUpdated, object: updated)
  }

  func loadComments() async {
    guard commentsEnabled else { return }
    guard sameCommentViewer else { comments = []; return }
    guard !isLoadingComments else { return }
    if let lastCommentRefresh, Date().timeIntervalSince(lastCommentRefresh) < 30 { return }
    isLoadingComments = true
    commentsError = nil
    defer { isLoadingComments = false }
    if post.visibility == "public", !didResolveComments, comments.isEmpty,
       let cached = await MIRAAppCacheStore.shared.loadComments(postId: post.id, scope: commentCacheScope) {
      guard sameCommentViewer, !Task.isCancelled else { return }
      if comments.isEmpty { comments = cached }
      api.presentations.setPublicThread(comments, for: post.id)
      didResolveComments = true
      prefetchCommentAvatars(comments)
    }

    let startingRows = comments
    do {
      let fresh: [MIRAComment] = try await api.get("/posts/\(post.id)/comments")
      guard sameCommentViewer, !Task.isCancelled else { return }
      // Preserve edits and sends made during this GET. A cached row absent
      // from the response otherwise has no authority to stay visible.
      let before = Dictionary(startingRows.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
      let removed = Set(before.keys).subtracting(comments.map(\.id))
      let changed = comments.filter { before[$0.id] != $0 }
      let retained = Set(changed.map(\.id)).union(removed)
      comments = (fresh.filter { !retained.contains($0.id) } + changed).sorted {
        if $0.pinned != $1.pinned { return $0.pinned }
        return ($0.createdAt ?? "") < ($1.createdAt ?? "")
      }
      didResolveComments = true
      commentsDenied = false
      lastCommentRefresh = Date()
      prefetchCommentAvatars(comments)
      // The endpoint returns at most 80 rows. Preserve the post's full total.
      if (post.commentsCount ?? 0) < comments.count {
        post = post.updating(commentsCount: comments.count)
        publishEngagement()
      }
      await saveVisibleComments()
    } catch {
      guard sameCommentViewer, !CaptroRefreshFailure.isCancellation(error) else { return }
      switch error {
      case MIRAAPIError.badStatus(let status), MIRAAPIError.server(let status, _, _):
        commentsDenied = [401, 403, 404, 410].contains(status)
      default:
        commentsDenied = CaptroRefreshFailure.deniesFeedAccess(error)
      }
      if commentsDenied {
        draft = ""; replyParentID = nil; thread.clear()
        comments = []
        didResolveComments = false
        commentsError = "These comments are unavailable."
        api.presentations.setPublicThread(nil, for: post.id)
        await MIRAAppCacheStore.shared.discardComments(postId: post.id, scope: commentCacheScope)
      } else {
        commentsError = CaptroRefreshFailure.message(error, content: "comments", cached: !comments.isEmpty)
      }
    }
  }

  private func saveVisibleComments() async {
    guard canMutateComments, post.visibility == "public" else { return }
    api.presentations.setPublicThread(comments, for: post.id)
    await MIRAAppCacheStore.shared.saveComments(comments, postId: post.id, scope: commentCacheScope)
  }

  func applyEngagementUpdate(_ update: MIRAPostEngagementUpdate) {
    guard update.postId == post.id else { return }
    post = post.updating(
      liked: update.liked,
      likesCount: stableEngagementCount(current: post.likesCount, incoming: update.likesCount, toggledOn: update.liked),
      commentsCount: update.commentsCount,
      saved: update.saved,
      savesCount: update.savesCount
    )
  }

  @discardableResult
  func sendComment(_ text: String, parentId: String? = nil) async -> Bool {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canMutateComments, !clean.isEmpty else { return false }
    do {
      let comment: MIRAComment = try await api.post("/posts/\(post.id)/comments", body: PostCommentBody(content: clean, parentId: parentId, voiceAudioId: nil))
      guard canMutateComments else { return false }
      if !comments.contains(where: { $0.id == comment.id }) { comments.append(comment) }
      await saveVisibleComments()
      post = post.updating(commentsCount: max(comments.count, (post.commentsCount ?? 0) + 1))
      publishEngagement()
      return true
    } catch {
      actionError = (error as? LocalizedError)?.errorDescription
        ?? "Couldn't send your comment. Your draft has been kept."
      return false
    }
  }

  func toggleCommentLike(_ comment: MIRAComment) async {
    guard canMutateComments else { return }
    guard let index = comments.firstIndex(where: { $0.id == comment.id }) else { return }
    guard !likingCommentIds.contains(comment.id) else { return }
    likingCommentIds.insert(comment.id)
    defer { likingCommentIds.remove(comment.id) }

    let previous = comments[index]
    let nextLiked = !previous.viewerLiked
    let nextCount = max(0, (previous.likesCount ?? 0) + (nextLiked ? 1 : -1))
    comments[index] = previous.updating(liked: nextLiked, likesCount: nextCount)

    do {
      let response: CommentLikeResponse = try await api.post("/comments/\(comment.id)/like", body: LikeBody(liked: nextLiked))
      guard canMutateComments else { return }
      if let currentIndex = comments.firstIndex(where: { $0.id == comment.id }) {
        comments[currentIndex] = comments[currentIndex].updating(
          liked: response.liked ?? nextLiked,
          likesCount: response.likesCount ?? nextCount
        )
        await saveVisibleComments()
      }
    } catch {
      guard canMutateComments else { return }
      if let currentIndex = comments.firstIndex(where: { $0.id == comment.id }) {
        comments[currentIndex] = previous
      }
    }
  }

  func toggleCommentPin(_ comment: MIRAComment) async {
    guard canMutateComments else { return }
    let shouldPin = !comment.pinned
    do {
      let response: CommentPinResponse = try await api.post("/comments/\(comment.id)/pin", body: CommentPinBody(pinned: shouldPin))
      guard canMutateComments else { return }
      let pinnedAt = response.pinnedAt ?? (shouldPin ? ISO8601DateFormatter().string(from: Date()) : nil)
      comments = comments.map { item in
        guard item.id == comment.id else {
          return shouldPin ? item.updating(clearPin: true) : item
        }
        return item.updating(pinnedAt: response.pinned == false ? nil : pinnedAt, clearPin: response.pinned == false)
      }
      comments.sort { lhs, rhs in
        if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
        return (lhs.createdAt ?? "") < (rhs.createdAt ?? "")
      }
      await saveVisibleComments()
    } catch {}
  }

  func deleteComment(_ comment: MIRAComment) async {
    guard canMutateComments else { return }
    let previous = comments
    comments.removeAll { $0.id == comment.id }
    do {
      let response: CommentMutationResponse = try await api.delete("/comments/\(comment.id)")
      guard canMutateComments else { return }
      let nextCount = response.commentsCount ?? max(0, (post.commentsCount ?? previous.count) - 1)
      post = post.updating(commentsCount: nextCount)
      await saveVisibleComments()
      publishEngagement()
    } catch {
      guard canMutateComments else { return }
      if !comments.contains(where: { $0.id == comment.id }) {
        comments.insert(comment, at: min(previous.firstIndex(of: comment) ?? comments.count, comments.count))
      }
    }
  }

  func hideComment(_ comment: MIRAComment) async {
    guard canMutateComments else { return }
    let previous = comments
    comments.removeAll { $0.id == comment.id }
    do {
      let response: CommentMutationResponse = try await api.post("/comments/\(comment.id)/hide", body: EmptyBody())
      guard canMutateComments else { return }
      let nextCount = response.commentsCount ?? max(0, (post.commentsCount ?? previous.count) - 1)
      post = post.updating(commentsCount: nextCount)
      await saveVisibleComments()
      publishEngagement()
    } catch {
      guard canMutateComments else { return }
      if !comments.contains(where: { $0.id == comment.id }) {
        comments.insert(comment, at: min(previous.firstIndex(of: comment) ?? comments.count, comments.count))
      }
    }
  }

  func reportComment(_ comment: MIRAComment) async {
    guard canMutateComments else { return }
    do {
      let _: EmptyResponse? = try await api.post(
        "/reports",
        body: PostReportBody(
          reportedType: "comment",
          reportedId: comment.id,
          reason: "other",
          details: "Reported from the comments sheet."
        )
      )
    } catch {}
  }

  func removeCommentLocally(_ comment: MIRAComment) {
    comments.removeAll { $0.id == comment.id }
    Task { await saveVisibleComments() }
  }

  func removeComments(byUserId userId: String) {
    comments.removeAll { $0.userId == userId }
    Task { await saveVisibleComments() }
  }

  func blockCommentAuthor(_ comment: MIRAComment) async {
    guard canMutateComments else { return }
    guard let userId = comment.userId, !userId.isEmpty else { return }
    do {
      let _: EmptyResponse? = try await api.post("/users/\(userId)/block", body: EmptyBody())
      removeComments(byUserId: userId)
    } catch {}
  }

  private func prefetchCommentAvatars(_ rows: [MIRAComment]) {
    let urls = rows.prefix(80)
      .compactMap { $0.user?.profileImage?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !urls.isEmpty else { return }
    Task.detached(priority: .utility) {
      await MIRAImagePrefetcher.prefetch(urls: urls, maxPixelSize: 180, limit: 24)
    }
  }

  func toggleLike() async {
    let mutationVersion = beginLikeMutation(for: post.id)
    let previous = post
    let nextLiked = !post.viewerLiked
    let nextCount = max(0, (post.likesCount ?? 0) + (nextLiked ? 1 : -1))
    post = post.updating(liked: nextLiked, likesCount: nextCount)
    publishEngagement()
    do {
      let response: PostLikeResponse = try await api.post("/posts/\(post.id)/like", body: LikeBody(liked: nextLiked))
      guard isCurrentLikeMutation(mutationVersion, for: post.id) else { return }
      let reconciledLikesCount = stableEngagementCount(
        current: previous.likesCount,
        incoming: response.likesCount,
        optimistic: nextCount,
        toggledOn: response.liked ?? nextLiked
      )
      post = post.updating(
        liked: response.liked ?? nextLiked,
        likesCount: reconciledLikesCount,
        commentsCount: response.commentsCount,
        saved: response.saved,
        savesCount: response.savesCount
      )
      publishEngagement()
    } catch {
      guard isCurrentLikeMutation(mutationVersion, for: post.id) else { return }
      post = post.updating(liked: previous.viewerLiked, likesCount: previous.likesCount ?? 0)
      actionError = "Couldn't update your like. Please try again."
      publishEngagement()
    }
    finishLikeMutation(mutationVersion, for: post.id)
  }

  func toggleSave() async {
    guard !isSaving else { return }
    isSaving = true
    defer { isSaving = false }
    await api.favorites.toggle(post)
  }

  func toggleAttendance() async {
    guard !isUpdatingAttendance, let event = post.detail?.event, event.attendanceEnabled == true,
          (event.endsAt.flatMap(captroTeaDate) ?? .distantPast) > Date() else { return }
    isUpdatingAttendance = true
    defer { isUpdatingAttendance = false }
    let going = event.viewerGoing != true
    do {
      let response: CaptroAttendanceResponse = try await api.post(
        "/posts/\(post.id)/attendance", body: CaptroAttendanceBody(going: going)
      )
      guard response.event.viewerGoing == going else {
        actionError = "Couldn't update your RSVP. Please try again."
        return
      }
      var updated = post
      updated.detail?.event = response.event
      post = updated
    } catch {
      actionError = "Couldn't update your RSVP. Please try again."
    }
  }

  func toggleFollowAuthor() async {
    guard let userId = post.userId, !userId.isEmpty else { return }
    let previous = post
    let nextFollowing = !post.viewerFollowing
    post = post.updating(following: nextFollowing)
    do {
      let response: FollowResponse = try await api.post("/users/\(userId)/follow", body: FollowBody(following: nextFollowing))
      post = post.updating(following: response.following ?? nextFollowing)
    } catch {
      post = previous
    }
  }

  private func publishEngagement() {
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

  private func applyCachedEngagement(from cached: MIRAPost) {
    post = post.updating(
      liked: post.viewerLikedValue ?? cached.viewerLikedValue,
      likesCount: post.likesCount ?? cached.likesCount,
      commentsCount: post.commentsCount ?? cached.commentsCount,
      saved: post.viewerSavedValue ?? cached.viewerSavedValue,
      savesCount: post.savesCount ?? cached.savesCount
    )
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

  func loadCurrentUserIfNeeded() async {
    guard sameCommentViewer, currentUserId == nil, !isLoadingViewer else { return }
    isLoadingViewer = true
    defer { didAttemptCurrentUserLoad = true; isLoadingViewer = false }
    do {
      let me: MIRAUser = try await api.get("/auth/me")
      guard sameCommentViewer else { return }
      currentUserId = me.id
    } catch {
      logCommerceError(error, endpoint: "GET /auth/me")
    }
  }
}

private struct CaptroAttendanceBody: Encodable {
  let going: Bool
}

private struct CaptroAttendanceResponse: Decodable {
  let event: CaptroEventDetails
}

public struct PostDetailNativeView: View {
  @Environment(\.dismiss) private var dismiss
  @StateObject private var model: PostDetailModel
  @State private var isSendingComment = false
  @State private var reportTarget: MIRAReportTarget?
  @State private var reportComment: MIRAComment?
  @State private var isReportSheetPresented = false
  @State private var isPostOptionsPresented = false
  @State private var isDeletePostConfirmationPresented = false
  @State private var isDeletingPost = false
  @State private var isEditingEvent = false
  @State private var supportPresentation: CaptroSupportPresentation?
  @FocusState private var isCommentFocused: Bool

  @State private var isMuted: Bool
  @State private var isVideoPaused = false
  @State private var isMediaViewerPresented = false
  @State private var detailVisible = false
  @State private var selectedSlide = 0

  public init(post: MIRAPost, api: MIRAAPIClient, commentsEnabled: Bool = true, initiallyMuted: Bool = false) {
    _isMuted = State(initialValue: initiallyMuted)
    _model = StateObject(wrappedValue: PostDetailModel(post: post, api: api, commentsEnabled: commentsEnabled))
  }

  private var detailMediaURLs: [String] {
    let originals = model.post.mediaURLs
    return originals.isEmpty ? model.post.feedMediaURLs : originals
  }

  public var body: some View {
    if model.post.postType == "open_call" {
      CaptroOpenCallDetail(id: model.post.id, api: model.api)
    } else {
      postContent
    }
  }

  private var postContent: some View {
    GeometryReader { layout in
      VStack(spacing: 0) {
        ScrollViewReader { scroll in
          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
              if ![.receipt, .invoice].contains(model.post.detailKind), !detailMediaURLs.isEmpty {
                PostDetailOptimizedMediaCarousel(
                  urls: detailMediaURLs,
                  api: model.api,
                  post: model.post,
                  mediaSnapshot: model.mediaSnapshot,
                  width: layout.size.width, selectedIndex: $selectedSlide, isVideoPaused: $isVideoPaused, isMuted: $isMuted,
                  isMediaViewerPresented: $isMediaViewerPresented
                )
              }

              CaptroPostDetailSections(model: model, onOpenOptions: { isPostOptionsPresented = true },
                onEditEvent: { isEditingEvent = true }, onReply: { isCommentFocused = true },
                onPresentSupport: { supportPresentation = $0 })
              if model.isLoadingObject {
                ProgressView().frame(maxWidth: .infinity).padding(16)
              } else if let error = model.objectError {
                Button { Task { await model.loadPrivateObject() } } label: {
                  Label(error, systemImage: "arrow.clockwise").font(.system(size: 13)).padding(16)
                }
              }
              if model.post.detailKind == .placeReview || model.post.detailKind == .regular {
                CaptroDetailLocationSection(post: model.post)
                  .padding(.horizontal, 16)
                  .padding(.bottom, 16)
              }

              if model.commentsEnabled { commentsSection.id("post-comments") }
            }
            .padding(.bottom, 24)
            .background(CaptroFeedViewportMarker(owner: model.thread.viewport, postID: model.post.id,
              feed: model.post.id).allowsHitTesting(false))
          }
          .scrollIndicators(.hidden)
          .scrollDismissesKeyboard(.interactively)
        }
      }
    }
    .captroSoundtrack(track: CaptroPostSoundtrack(model.post), api: model.api,
      active: detailVisible && !isMuted && !isMediaViewerPresented,
      isPostDetail: true, videoSource: model.post.homeSlideIsVideo(at: selectedSlide) && detailMediaURLs.indices.contains(selectedSlide) ? detailMediaURLs[selectedSlide] : nil)
    .onAppear { detailVisible = true; model.thread.viewport.setActive(true) }
    .onDisappear { detailVisible = false; model.thread.viewport.setActive(false) }
    .safeAreaInset(edge: .bottom, spacing: 0) { if model.commentsEnabled { commentBar } }
    .background(MIRATheme.Color.editorialCream)
    .foregroundStyle(CaptroDetailStyle.ink)
    .tint(CaptroDetailStyle.accent)
    .miraScreenEnter(.push)
    .navigationTitle("")
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(false)
    .toolbar(.visible, for: .navigationBar)
    .toolbar { detailHeader }
    .miraHideTabBarOnAppear()
    .confirmationDialog("Post", isPresented: $isPostOptionsPresented, titleVisibility: .hidden) {
      if model.canEditEvent { Button("Edit meetup") { isEditingEvent = true } }
      if model.canDeletePost {
        Button("Delete post", role: .destructive) { isDeletePostConfirmationPresented = true }
      }
      Button("Report post", role: .destructive) { presentPostReport() }
      Button("Cancel", role: .cancel) {}
    }
    .confirmationDialog("Delete this post?", isPresented: $isDeletePostConfirmationPresented,
      titleVisibility: .visible) {
      Button("Delete post", role: .destructive) { Task { await deleteOwnedPost() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This post will be removed from Captro.")
    }
    .sheet(isPresented: $isEditingEvent) { CaptroEventEditSheet(model: model) }
    .sheet(item: $supportPresentation) { presentation in
      CaptroSupportSheet(creatorID: presentation.creatorID, name: presentation.name, username: presentation.username,
        avatar: presentation.avatar, api: presentation.api, originPostID: presentation.originPostID,
        checkoutAvailable: presentation.checkoutAvailable, unavailableMessage: presentation.unavailableMessage,
        paymentMode: presentation.paymentMode, currentStorefront: presentation.currentStorefront, openBrowser: presentation.openBrowser)
        .id(presentation.id)
        .presentationDetents([.large]).presentationDragIndicator(.visible)
    }
    .alert("Couldn't complete that action", isPresented: Binding(
      get: { model.actionError != nil },
      set: { if !$0 { model.actionError = nil } }
    )) {
      Button("OK", role: .cancel) { model.actionError = nil }
    } message: {
      Text(model.actionError ?? "")
    }
    .miraBottomSheet(
      isPresented: $isReportSheetPresented,
      preferredHeightFraction: 0.78,
      maxHeight: 700,
      onDismissed: { reportTarget = nil; reportComment = nil }
    ) { dismissSheet in
      if let reportTarget {
        MIRAReportSheet(
          target: reportTarget,
          api: model.api,
          onSubmitted: { result in handleReportResult(result) },
          onClose: dismissSheet
        )
      } else {
        Color.clear
      }
    }
    .task { await model.loadComments() }
    .task { await model.loadCurrentUserIfNeeded() }
    .task {
      await model.hydrateFromLocalCache()
      await model.refreshPost()
      await model.loadCommerce()
      await model.loadPrivateObject()
    }
    .onReceive(NotificationCenter.default.publisher(for: .captroPostDetailsUpdated)) { notification in
      guard let record = notification.object as? MIRAPost else { return }
      model.applyPostRecord(record)
    }
    .onReceive(NotificationCenter.default.publisher(for: .captroCurrentProfileUpdated)) { notification in
      guard let author = notification.object as? MIRAUser else { return }
      model.applyCurrentAuthor(author)
    }
    .onReceive(NotificationCenter.default.publisher(for: .miraPostEngagementDidChange)) { notification in
      guard let update = MIRAPostEngagementSync.update(from: notification) else { return }
      model.applyEngagementUpdate(update)
    }
    .overlay(alignment: .top) { CaptroFavoriteNotice(store: model.api.favorites) }
  }

  @ToolbarContentBuilder
  private var detailHeader: some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
      Menu {
        CaptroFavoriteMenuAction(post: model.post, store: model.api.favorites)
        if model.canEditEvent { Button("Edit meetup") { isEditingEvent = true } }
        if model.canDeletePost {
          Button("Delete post", role: .destructive) { isDeletePostConfirmationPresented = true }
        }
        Button("Report post", role: .destructive) { presentPostReport() }
      } label: {
        Image(systemName: "ellipsis").frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .accessibilityLabel("Post options")
      .accessibilityIdentifier("post.detail.options")
    }
  }

  @MainActor
  private func deleteOwnedPost() async {
    guard model.canDeletePost, !isDeletingPost else { return }
    isDeletingPost = true
    defer { isDeletingPost = false }
    do {
      let _: EmptyResponse = try await model.api.delete("/posts/\(model.post.id)")
      MIRAPostRemovalSync.publish(MIRAPostRemovalUpdate(postId: model.post.id))
      dismiss()
    } catch {
      model.actionError = "Could not delete this post. Try again."
    }
  }

  private var commentsSection: some View {
    VStack(alignment: .leading, spacing: 18) {
      Rectangle().fill(CaptroDetailStyle.divider).frame(height: 0.5)

      if !model.didResolveComments && model.commentsError == nil && model.comments.isEmpty {
        ForEach(0..<3, id: \.self) { _ in PostDetailCommentSkeleton() }
      } else if let error = model.commentsError {
        PostCommentsRetry(error: error, model: model)
      } else if model.comments.isEmpty {
        Text("No comments yet.")
          .font(.system(size: 14))
          .foregroundStyle(CaptroDetailStyle.secondary)
          .padding(.vertical, 12)
      }

      LazyVStack(spacing: 20) {
        ForEach(model.comments) { comment in
          CommentRow(
            comment: comment,
            currentUserId: model.currentUserId,
            postOwnerId: model.post.userId,
            onReply: { model.replyParentID = comment.id; isCommentFocused = true },
            onLike: { Task { await model.toggleCommentLike(comment) } },
            onPin: { Task { await model.toggleCommentPin(comment) } },
            onReport: { presentReport(for: comment) },
            onBlockUser: { Task { await model.blockCommentAuthor(comment) } },
            onDelete: { Task { await model.deleteComment(comment) } },
            onHide: { Task { await model.hideComment(comment) } },
            editorial: true
          )
        }
      }
    }
    .padding(.horizontal, 16)
  }

  private var commentBar: some View {
    VStack(alignment: .leading, spacing: 8) {
      if model.replyParentID != nil {
        HStack {
          Text("Replying to \(model.replyParent?.user?.displayName ?? "comment")")
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
          Spacer(minLength: 0)
          Button { model.replyParentID = nil } label: {
            Image(systemName: "xmark").font(.system(size: 14)).frame(width: 44, height: 44)
          }
          .accessibilityLabel("Cancel reply")
        }
        .foregroundStyle(CaptroDetailStyle.secondary)
      }
      HStack(alignment: .bottom, spacing: 8) {
        TextField("Add a comment...", text: $model.draft, axis: .vertical)
          .font(.body)
          .textInputAutocapitalization(.sentences)
          .submitLabel(.send)
          .focused($isCommentFocused)
          .lineLimit(1...5)
          .padding(.horizontal, 12)
          .padding(.vertical, 12)
          .frame(minHeight: 44)
          .background(MIRATheme.Color.surfaceSoft)
          .clipShape(RoundedRectangle(cornerRadius: MIRATheme.Radius.small))
          .overlay(RoundedRectangle(cornerRadius: MIRATheme.Radius.small).stroke(isCommentFocused ? MIRATheme.Color.forest : CaptroDetailStyle.divider, lineWidth: isCommentFocused ? 2 : 1))
          .onSubmit(sendDraftComment)
          .accessibilityLabel("Add a comment")
        Button(action: sendDraftComment) {
          Group {
            if isSendingComment {
              ProgressView().tint(CaptroDetailStyle.accent)
            } else {
              Image(systemName: "arrow.up.circle.fill").font(.system(size: 28))
            }
          }
          .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(canSendComment ? CaptroDetailStyle.accent : CaptroDetailStyle.secondary)
        .disabled(!canSendComment)
        .accessibilityLabel("Send comment")
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(MIRATheme.Color.surface)
    .overlay(alignment: .top) {
      Rectangle().fill(CaptroDetailStyle.divider).frame(height: 0.5)
    }
  }

  private var canSendComment: Bool {
    !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSendingComment
  }

  private func sendDraftComment() {
    let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canSendComment else { return }
    let parentId = model.replyParentID
    isSendingComment = true
    Task {
      let didSend = await model.sendComment(text, parentId: parentId)
      if didSend {
        if model.draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { model.draft = "" }
        model.replyParentID = nil
      }
      isSendingComment = false
    }
  }

  private func presentPostReport() {
    reportComment = nil
    reportTarget = MIRAReportTarget(
      targetType: "post", targetId: model.post.id, ownerUserId: model.post.userId,
      title: "Report post", subtitle: model.post.titleText
    )
    isReportSheetPresented = true
  }

  private func presentReport(for comment: MIRAComment) {
    reportComment = comment
    reportTarget = MIRAReportTarget(
      targetType: "comment", targetId: comment.id, ownerUserId: comment.userId,
      title: "Report comment", subtitle: comment.text
    )
    isReportSheetPresented = true
  }

  private func handleReportResult(_ result: MIRAReportResult) {
    guard let reportComment else {
      if result.hidden || result.blocked { dismiss() }
      return
    }
    if result.blocked, let userId = reportComment.userId {
      model.removeComments(byUserId: userId)
    } else if result.hidden {
      model.removeCommentLocally(reportComment)
    }
  }
}

private struct PostDetailOptimizedMediaCarousel: View {
  let urls: [String]
  let api: MIRAAPIClient
  let post: MIRAPost
  let mediaSnapshot: CaptroPostMediaSnapshot
  let width: CGFloat
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Binding var selectedIndex: Int
  @State private var isVisible = false
  @Binding var isVideoPaused: Bool
  @Binding var isMuted: Bool
  @Binding var isMediaViewerPresented: Bool
  private struct Slide: Identifiable {
    let id: String
    let index: Int
    let url: String
  }
  private var slides: [Slide] {
    urls.enumerated().map { Slide(id: MIRAPost.mediaIdentity($0.element), index: $0.offset, url: $0.element) }
  }

  private var currentHeight: CGFloat {
    let index = urls.indices.contains(selectedIndex) ? selectedIndex : 0
    return mediaSnapshot.geometry(post: post, index: index)
      .renderedSize(width: width, isVideo: isVideo(at: index, url: urls[index])).height
  }

  private var visibleDots: [Int] {
    let start = min(max(0, selectedIndex - 3), max(0, urls.count - 7))
    return Array(start..<min(urls.count, start + 7))
  }

  var body: some View {
    Group {
      if urls.count == 1 {
        mediaSlide(index: 0, url: urls[0])
      } else {
        TabView(selection: $selectedIndex) {
          ForEach(slides) { slide in
            mediaSlide(index: slide.index, url: slide.url).tag(slide.index)
          }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
      }
    }
    .frame(height: currentHeight)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: selectedIndex)
    .accessibilityIdentifier("post.detail.media")
#if DEBUG
    .overlay(alignment: .topLeading) {
      if CaptroCarouselTraceRecorder.isEnabled {
        CaptroCarouselTraceSnapshot(surface: "details", postID: post.id)
          .frame(width: 2, height: 2).allowsHitTesting(false)
      }
    }
#endif
    .frame(maxWidth: .infinity)
    .background(Color.black.opacity(0.03))
    .clipped()
    .overlay(alignment: .topTrailing) {
      if urls.count > 1 {
        Text("\(selectedIndex + 1) / \(urls.count)")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white)
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .background(Color.black.opacity(0.55))
          .clipShape(RoundedRectangle(cornerRadius: 4))
          .padding(12)
          .allowsHitTesting(false)
      }
    }
    .overlay(alignment: .bottom) {
      if urls.count > 1 {
        HStack(spacing: 5) {
          ForEach(visibleDots, id: \.self) { index in
            Circle()
              .fill(index == selectedIndex ? Color.white : Color.white.opacity(0.45))
              .frame(width: 6, height: 6)
          }
        }
        .padding(7)
        .background(Color.black.opacity(0.22))
        .clipShape(Capsule())
        .padding(.bottom, 18)
        .accessibilityHidden(true)
      }
    }
    .overlay(alignment: .topLeading) {
      if urls.indices.contains(selectedIndex), post.hasAudio || isVideo(at: selectedIndex, url: urls[selectedIndex]) {
        CaptroVideoControls(isPaused: $isVideoPaused, isMuted: $isMuted, surface: "details",
          showsPlay: isVideo(at: selectedIndex, url: urls[selectedIndex]), hasMusic: post.hasAudio)
          .padding(12)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Post media, \(selectedIndex + 1) of \(urls.count)")
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: selectedIndex = min(urls.count - 1, selectedIndex + 1)
      case .decrement: selectedIndex = max(0, selectedIndex - 1)
      @unknown default: break
      }
    }
    .onAppear { isVisible = true }
    .onDisappear { isVisible = false }
    .onChange(of: selectedIndex) { _, _ in isVideoPaused = false }
    .onChange(of: isMediaViewerPresented) { _, shown in
      isVisible = !shown
      if shown { MIRAPlaybackCoordinator.pauseAll(reason: "full_media_viewer_open") }
      else { MIRAPlaybackCoordinator.resumeVisible(reason: "full_media_viewer_closed") }
    }
    .onChange(of: urls) { old, new in
      let previous = old.indices.contains(selectedIndex) ? MIRAPost.mediaIdentity(old[selectedIndex]) : nil
      selectedIndex = new.firstIndex(where: { MIRAPost.mediaIdentity($0) == previous }) ?? min(selectedIndex, max(0, new.count - 1))
    }
    .task(id: "\(post.id):\(selectedIndex)") { await prefetchNearbyMedia() }
    .fullScreenCover(isPresented: $isMediaViewerPresented) {
      CaptroFullscreenMediaViewer(urls: urls, post: post, initialIndex: selectedIndex, api: api, muted: $isMuted)
    }
  }

  private func mediaSlide(index: Int, url: String) -> some View {
    // Keep Details' native pager, but use the exact Home crop transform. The
    // full-screen viewer remains the intentionally fitted original-media view.
    CaptroPostMediaView(url: url, geometry: mediaSnapshot.geometry(post: post, index: index),
      size: CGSize(width: width, height: currentHeight), isVideo: isVideo(at: index, url: url),
      placeholderURL: isVideo(at: index, url: url) ? placeholderURL(at: index, mediaURL: url) : nil,
      shouldPlay: isVisible && scenePhase == .active && selectedIndex == index && !isVideoPaused,
      muted: post.suppressesOriginalAudio || isMuted, writing: nil, imageDelivery: post.imageDelivery(at: index, dataSaver: false)
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
#if DEBUG
    .background {
      if CaptroCarouselTraceRecorder.isEnabled {
        CaptroCarouselTraceProbe(surface: "details", postID: post.id,
          mediaID: MIRAPost.mediaIdentity(url), selected: selectedIndex == index)
      }
    }
#endif
    .contentShape(Rectangle())
    .onTapGesture { isMediaViewerPresented = true }
    .clipped()
  }

  private func isVideo(at index: Int, url: String) -> Bool {
    let types = post.mediaTypes?.values ?? []
    if types.indices.contains(index) {
      return types[index].lowercased().contains("video")
    }
    return url.isVideoURL
  }

  private func placeholderURL(at index: Int, mediaURL: String) -> String? {
    let posters = post.posterMediaURLs
    if posters.indices.contains(index), posters[index] != mediaURL { return posters[index] }
    let thumbnails = post.thumbnailMediaURLs
    if thumbnails.indices.contains(index), thumbnails[index] != mediaURL { return thumbnails[index] }
    return nil // Never borrow another slide's poster.
  }

  private func fallbackURL(at index: Int, mediaURL: String) -> String? {
    let originals = post.fallbackMediaURLs
    guard originals.indices.contains(index) else { return nil }
    let original = originals[index].trimmingCharacters(in: .whitespacesAndNewlines)
    guard !original.isEmpty, original != mediaURL, !original.isVideoURL else { return nil }
    return original
  }

  private func prefetchNearbyMedia() async {
    let budget = MIRAMediaNetworkPolicy.shared.current
    guard budget.permitsPrefetch else { return }
    let neighbors = urls.indices.filter { abs($0 - selectedIndex) <= 1 }.map {
      post.imageDelivery(at: $0, dataSaver: budget.reducesData)?.display ?? urls[$0]
    }
    await MIRAImagePrefetcher.prefetch(urls: neighbors.filter { !$0.isVideoURL }, maxPixelSize: MIRAMediaSizing.feedTargetHeight, limit: 3)
    guard !Task.isCancelled else { return }
    await MainActor.run {
      MIRAVideoPrewarmManager.shared.prewarm(urls: neighbors.filter(\.isVideoURL), keepOnly: Set(neighbors.filter(\.isVideoURL).prefix(2)))
    }
  }
}

public struct DiscoverPostDetailNativeView: View {
  private let post: MIRAPost
  private let api: MIRAAPIClient

  public init(post: MIRAPost, api: MIRAAPIClient) {
    self.post = post
    self.api = api
  }

  public var body: some View {
    PostDetailNativeView(post: post, api: api)
  }
}

struct PostCommentsRetry: View {
  let error: String
  let model: PostDetailModel

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(error).font(.footnote).foregroundStyle(.secondary)
      Button("Retry") { Task { await model.loadComments() } }.frame(minHeight: 44)
    }
  }
}

struct DiscoverDetailCommentsSheet: View {
  @ObservedObject var model: PostDetailModel
  @State private var isSending = false
  @FocusState private var isReplyFocused: Bool
  @EnvironmentObject private var localization: MIRALocalization
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let onClose: () -> Void
  let onReportComment: (MIRAComment) -> Void
  let onBlockCommentUser: (MIRAComment) -> Void

  var body: some View {
    VStack(spacing: 0) {
      sheetHeader

      ScrollView {
        LazyVStack(alignment: .leading, spacing: MIRATheme.Space.lg) {
          if !model.didResolveComments && model.commentsError == nil && model.comments.isEmpty {
            ForEach(0..<5, id: \.self) { _ in
              PostDetailCommentSkeleton()
            }
          } else if let error = model.commentsError, model.comments.isEmpty {
            PostCommentsRetry(error: error, model: model)
          } else if model.comments.isEmpty {
            MIRAEmptyState(title: localization.string("comments.empty.title"), message: localization.string("comments.empty.message"), systemImage: "bubble.left")
              .frame(maxWidth: .infinity)
              .padding(.top, 28)
          } else {
            if let error = model.commentsError { PostCommentsRetry(error: error, model: model) }
            ForEach(model.comments) { comment in
              CommentRow(
                comment: comment,
                currentUserId: model.currentUserId,
                postOwnerId: model.post.userId,
                onReply: {
                  model.replyParentID = comment.id
                  isReplyFocused = true
                },
                onLike: {
                  Task { await model.toggleCommentLike(comment) }
                },
                onPin: {
                  Task { await model.toggleCommentPin(comment) }
                },
                onReport: {
                  onReportComment(comment)
                },
                onBlockUser: {
                  onBlockCommentUser(comment)
                },
                onDelete: {
                  Task { await model.deleteComment(comment) }
                },
                onHide: {
                  Task { await model.hideComment(comment) }
                }
              )
            }
          }
        }
        .padding(.horizontal, MIRATheme.Space.md)
        .padding(.top, MIRATheme.Space.md)
        .padding(.bottom, 18)
      }
      .scrollIndicators(.hidden)
      .scrollDismissesKeyboard(.interactively)
      .miraScrollFeel(.sheet)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      commentComposer
    }
    .background(MIRATheme.Color.surface)
    .task { await model.loadComments() }
    .task { await model.loadCurrentUserIfNeeded() }
  }

  private var sheetHeader: some View {
    VStack(spacing: MIRATheme.Space.sm) {
      Capsule()
        .fill(MIRATheme.Color.textMuted.opacity(0.22))
        .frame(width: 42, height: 5)
        .padding(.top, 10)

      HStack(spacing: MIRATheme.Space.sm) {
        Text(localization.string("comments.title"))
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(MIRATheme.Color.textPrimary)
        Text(compact(model.post.commentsCount ?? model.comments.count))
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(MIRATheme.Color.textMuted)
          .padding(.horizontal, 7)
          .padding(.vertical, 3)
          .background(MIRATheme.Color.surfaceSoft)
          .clipShape(Capsule())
        Spacer()
        Button {
          isReplyFocused = false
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
      .padding(.horizontal, MIRATheme.Space.md)
    }
    .padding(.bottom, MIRATheme.Space.sm)
    .overlay(alignment: .bottom) {
      Rectangle().fill(MIRATheme.Color.hairline).frame(height: 0.5)
    }
  }

  private var commentComposer: some View {
    VStack(spacing: 0) {
      if model.replyParentID != nil {
        HStack(spacing: 8) {
          Image(systemName: "arrowshape.turn.up.left")
            .font(.system(size: 12, weight: .semibold))
          Text("Replying to \(model.replyParent?.user?.displayName ?? "comment")")
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 0)
          Button {
            CaptroHaptics.light()
            model.replyParentID = nil
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 11, weight: .bold))
              .frame(width: 24, height: 24)
          }
          .buttonStyle(.miraPress)
        }
        .foregroundStyle(MIRATheme.Color.textMuted)
        .padding(.horizontal, MIRATheme.Space.md)
        .padding(.top, MIRATheme.Space.sm)
      }

      HStack(alignment: .bottom, spacing: MIRATheme.Space.sm) {
        TextField(model.replyParentID == nil ? localization.string("comments.add_placeholder") : localization.string("comments.reply_placeholder"), text: $model.draft, axis: .vertical)
          .font(.system(size: 15, weight: .regular))
          .textInputAutocapitalization(.sentences)
          .submitLabel(.send)
          .focused($isReplyFocused)
          .lineLimit(1...5)
          .padding(.horizontal, MIRATheme.Space.md)
          .padding(.vertical, 11)
          .background(MIRATheme.Color.surfaceSoft)
          .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
          .overlay {
            RoundedRectangle(cornerRadius: 21, style: .continuous)
              .stroke(isReplyFocused ? MIRATheme.Color.forest.opacity(0.18) : MIRATheme.Color.hairline, lineWidth: 1)
          }
          .onSubmit(sendComment)
          .animation(CaptroMotion.feedChromeAnimation(reduceMotion: reduceMotion), value: isReplyFocused)

        Button(action: sendComment) {
          Group {
            if isSending {
              ProgressView()
                .tint(.white)
                .frame(width: 17, height: 17)
            } else {
              Image(systemName: "arrow.up")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
            }
          }
          .frame(width: 40, height: 40)
          .background(canSend ? MIRATheme.Color.forest : MIRATheme.Color.textMuted.opacity(0.28))
          .clipShape(Circle())
        }
        .buttonStyle(.miraPress)
        .disabled(!canSend || isSending)
      }
      .padding(.horizontal, MIRATheme.Space.md)
      .padding(.top, MIRATheme.Space.sm)
      .padding(.bottom, MIRATheme.Space.md)
    }
    .background(MIRATheme.Color.surface)
    .overlay(alignment: .top) {
      Rectangle().fill(MIRATheme.Color.hairline).frame(height: 0.5)
    }
  }

  private var canSend: Bool {
    !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSending
  }

  private func sendComment() {
    let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !isSending else { return }
    CaptroHaptics.light()
    isSending = true
    Task {
      let parentId = model.replyParentID
      let didSend = await model.sendComment(text, parentId: parentId)
      if didSend {
        if model.draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { model.draft = "" }
        model.replyParentID = nil
      }
      isSending = false
    }
  }
}

private struct CommentRow: View {
  let comment: MIRAComment
  let currentUserId: String?
  let postOwnerId: String?
  let onReply: () -> Void
  let onLike: () -> Void
  let onPin: () -> Void
  let onReport: () -> Void
  let onBlockUser: () -> Void
  let onDelete: () -> Void
  let onHide: () -> Void
  var editorial = false

  private var isOwnComment: Bool {
    guard let currentUserId, let userId = comment.userId else { return false }
    return currentUserId == userId
  }

  private var isPostCreator: Bool {
    guard let currentUserId, let postOwnerId else { return false }
    return currentUserId == postOwnerId
  }

  var body: some View {
    HStack(alignment: .top, spacing: MIRATheme.Space.sm) {
      RemoteAvatar(url: comment.user?.profileImage, size: 32)
        .padding(.top, 2)
      VStack(alignment: .leading, spacing: 7) {
        if comment.pinned {
          Label("Pinned by creator", systemImage: "pin.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(editorial ? CaptroDetailStyle.accent : MIRATheme.Color.forest)
        }
        VStack(alignment: .leading, spacing: 5) {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(comment.user?.displayName ?? "user")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(editorial ? CaptroDetailStyle.ink : MIRATheme.Color.textPrimary)
              .lineLimit(2)
              .truncationMode(.tail)
              .layoutPriority(1)
            CaptroVerifiedBadge(verified: comment.user?.isVerified == true)
            if let createdAt = comment.createdAt {
              Text(relativeAge(createdAt))
                .font(.caption.weight(.medium))
                .foregroundStyle(editorial ? CaptroDetailStyle.secondary : MIRATheme.Color.textMuted.opacity(0.82))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
          }
          Text(comment.text)
            .font(.body)
            .foregroundStyle(editorial ? CaptroDetailStyle.ink : MIRATheme.Color.textPrimary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
          if comment.voice != nil && comment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text("Legacy voice reply").font(.footnote).foregroundStyle(CaptroDetailStyle.secondary)
          }
        }
        .padding(.horizontal, editorial ? 0 : MIRATheme.Space.md)
        .padding(.vertical, editorial ? 0 : 10)
        .background(editorial ? Color.clear : MIRATheme.Color.surfaceSoft.opacity(0.78))
        .clipShape(RoundedRectangle(cornerRadius: editorial ? 0 : 16, style: .continuous))

        HStack(spacing: MIRATheme.Space.lg) {
          Button {
            CaptroHaptics.light()
            onReply()
          } label: {
            Text("Reply").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          Button {
            CaptroHaptics.light()
            onLike()
          } label: {
            HStack(spacing: 4) {
              Text(comment.viewerLiked ? "Liked" : "Like")
              if (comment.likesCount ?? 0) > 0 { Text(compact(comment.likesCount ?? 0)) }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .foregroundStyle(comment.viewerLiked ? MIRATheme.Color.like : (editorial ? CaptroDetailStyle.secondary : MIRATheme.Color.textMuted))
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(editorial ? CaptroDetailStyle.secondary : MIRATheme.Color.textMuted)
        .padding(.leading, MIRATheme.Space.xs)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .layoutPriority(1)
    }
    .padding(.leading, comment.isReply ? 36 : 0)
    .contextMenu {
      Button(action: onReply) {
        Label("Reply", systemImage: "arrowshape.turn.up.left")
      }
      Button(action: onLike) {
        Text(comment.viewerLiked ? "Unlike comment" : "Like comment")
      }
      if isPostCreator {
        Button(action: onPin) {
          Label(comment.pinned ? "Unpin comment" : "Pin comment", systemImage: comment.pinned ? "pin.slash" : "pin")
        }
        if !isOwnComment {
          Button(role: .destructive, action: onHide) {
            Label("Hide comment", systemImage: "eye.slash")
          }
        }
      }
      if isOwnComment {
        Button(role: .destructive, action: onDelete) {
          Label("Delete comment", systemImage: "trash")
        }
      } else {
        Button(role: .destructive, action: onBlockUser) {
          Label("Block user", systemImage: "hand.raised")
        }
        Button(role: .destructive, action: onReport) {
          Label("Report comment", systemImage: "flag")
        }
      }
    }
  }
}

private struct PostDetailCommentSkeleton: View {
  var body: some View {
    HStack(alignment: .top, spacing: MIRATheme.Space.sm) {
      Circle()
        .fill(MIRATheme.Color.surfaceSoft)
        .frame(width: 32, height: 32)
      VStack(alignment: .leading, spacing: 8) {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(MIRATheme.Color.surfaceSoft)
          .frame(width: 128, height: 12)
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(MIRATheme.Color.surfaceSoft)
          .frame(maxWidth: .infinity, minHeight: 42, maxHeight: 42)
      }
    }
    .redacted(reason: .placeholder)
  }
}

func relativeAge(_ value: String?) -> String {
  guard let value else { return "" }
  let formatter = ISO8601DateFormatter()
  let standardDate = formatter.date(from: value)
  formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  guard let date = standardDate ?? formatter.date(from: value) else { return "" }
  let seconds = max(0, Date().timeIntervalSince(date))
  if seconds < 60 { return "now" }
  let minutes = Int(seconds / 60)
  if minutes < 60 { return "\(minutes)m ago" }
  let hours = Int(seconds / 3600)
  if hours < 24 { return "\(hours)h ago" }
  let days = Int(seconds / 86_400)
  if days < 30 { return "\(days) days ago" }
  let months = Int(seconds / 2_592_000)
  if months < 12 { return "\(months) month\(months == 1 ? "" : "s") ago" }
  let years = Int(seconds / 31_536_000)
  return "\(years) year\(years == 1 ? "" : "s") ago"
}

private func compact(_ value: Int) -> String {
  if value >= 1_000_000 { return compactDecimal(Double(value) / 1_000_000, suffix: "M") }
  if value >= 1_000 { return compactDecimal(Double(value) / 1_000, suffix: "K") }
  return "\(value)"
}

private func compactDecimal(_ value: Double, suffix: String) -> String {
  let rounded = value >= 100 ? floor(value) : floor(value * 10) / 10
  if rounded.truncatingRemainder(dividingBy: 1) == 0 {
    return "\(Int(rounded))\(suffix)"
  }
  return String(format: "%.1f%@", rounded, suffix)
}

private func shareURL(for post: MIRAPost) -> URL {
  MIRAProductionBackend.siteURL("post/\(post.id)")
}
