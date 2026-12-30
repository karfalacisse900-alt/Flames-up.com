import XCTest
import UIKit
@testable import MIRANative

@MainActor
final class CaptroScreenLoadingTests: XCTestCase {
  private func api() -> MIRAAPIClient {
    PolishLoadingProtocol.reset()
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PolishLoadingProtocol.self]
    return MIRAAPIClient(baseURL: URL(string: "https://localhost")!, session: URLSession(configuration: config))
  }
  func testVisitorProfileKeepsOnlyMomentsAcrossLoadingStates() async {
    let model = UserProfileNativeModel(userId: "polish-visitor", api: api())
    XCTAssertEqual(model.visibleSections, CaptroProfileSection.allCases)
    await model.load()
    XCTAssertNil(model.errorMessage)
    XCTAssertEqual(model.visibleSections, [.moments])
    PolishLoadingProtocol.fullProfilePage = true
    await model.load()
    XCTAssertEqual(model.visibleSections, [.moments])
    PolishLoadingProtocol.fail = true
    await model.load()
    XCTAssertEqual(model.visibleSections, CaptroProfileSection.allCases)
  }

  func testPresentationReusePreservesChatDraftAndViewportAndClearsOnAccountSwitch() {
    MIRALocalJSONCache.setAccountScope(userId: "presentation-a")
    defer { MIRALocalJSONCache.setAccountScope(userId: nil) }
    let client = api()
    let room = client.presentations.room(.direct(peerId: "friend"), userID: "presentation-a")
    room.draft = "Keep my unfinished message"
    let reopened = client.presentations.room(.direct(peerId: "friend"), userID: "presentation-a")
    XCTAssertTrue(room === reopened); XCTAssertTrue(room.viewport === reopened.viewport)
    XCTAssertEqual(reopened.draft, "Keep my unfinished message")
    let other = client.presentations.room(.direct(peerId: "other"), userID: "presentation-a")
    XCTAssertEqual(other.draft, "")
    MIRALocalJSONCache.setAccountScope(userId: "presentation-b")
    let switched = client.presentations.room(.direct(peerId: "friend"), userID: "presentation-b")
    XCTAssertFalse(room === switched); XCTAssertFalse(room.valid)
    XCTAssertEqual(room.draft, ""); XCTAssertEqual(switched.draft, "")
  }
  func testCancelledChatReadDoesNotBecomeReconnectErrorAndRetryRecovers() async {
    let client = api()
    let model = ConversationNativeModel(kind: .direct(peerId: "polish-peer"), api: client, currentUserId: "polish-\(UUID())")
    XCTAssertFalse(model.hasThreadSnapshot)
    PolishLoadingProtocol.cancelNextRead()
    await model.load()
    XCTAssertNil(model.errorMessage); XCTAssertNil(model.syncNotice)
    XCTAssertFalse(model.hasThreadSnapshot, "Cancellation cannot confirm an empty thread")
    await model.load()
    XCTAssertTrue(model.hasThreadSnapshot)
    XCTAssertEqual(PolishLoadingProtocol.count("/messages/polish-peer"), 2)
    XCTAssertNil(model.errorMessage)
  }
  func testRevokedRoomRejectsEarlierHistoryAndSendEvenAfterRecovery() async throws {
    let account = "revoked-chat-\(UUID())"
    MIRALocalJSONCache.setAccountScope(userId: account)
    defer { MIRALocalJSONCache.setAccountScope(userId: nil) }
    let client = api()
    let room = ConversationNativeModel(kind: .direct(peerId: "race-peer"), api: client, currentUserId: account)
    room.messages = [MIRAMessage(id: "visible", content: "Fixture", createdAt: "2026-11-23T12:00:00Z")]
    room.hasOlderMessages = true
    room.draft = "Unconfirmed fixture message"
    let held = expectation(description: "Both history and send reached transport")
    held.expectedFulfillmentCount = 2
    PolishLoadingProtocol.holdRoomOperations { held.fulfill() }
    defer { PolishLoadingProtocol.releaseRoomOperations() }
    let history = Task { await room.loadOlderMessagesIfNeeded() }
    let send = Task { await room.sendDraft() }
    await fulfillment(of: [held], timeout: 3)
    PolishLoadingProtocol.denyRoom = true
    await room.retryRefresh()
    XCTAssertTrue(room.messages.isEmpty)
    let revoked = await MIRAChatLocalStore.shared.loadThread(kind: room.kind, currentUserId: account)
    XCTAssertNil(revoked)
    PolishLoadingProtocol.denyRoom = false
    await room.retryRefresh()
    XCTAssertEqual(room.messages.map(\.id), ["restored"])
    PolishLoadingProtocol.releaseRoomOperations()
    await history.value
    await send.value
    XCTAssertEqual(room.messages.map(\.id), ["restored"])
    let recovered = await MIRAChatLocalStore.shared.loadThread(kind: room.kind, currentUserId: account)
    XCTAssertEqual(recovered?.messages.map(\.id), ["restored"])
    XCTAssertNil(room.errorMessage)
  }

  func testCommentsKeepCachedRepliesOnFailureAndClearRevokedAccess() async throws {
    MIRALocalJSONCache.setAccountScope(userId: "comment-viewer-\(UUID())")
    defer { MIRALocalJSONCache.setAccountScope(userId: nil) }
    let post = try JSONDecoder().decode(MIRAPost.self, from: Data(#"{"id":"comments-fixture","visibility":"public","commentsCount":94}"#.utf8))
    let reply = try JSONDecoder().decode(MIRAComment.self, from: Data(#"{"id":"reply","parentId":"parent","content":"Fixture reply"}"#.utf8))
    let client = api()
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    await MIRAAppCacheStore.shared.saveComments([reply], postId: post.id, scope: scope)
    let detail = PostDetailModel(post: post, api: client)
    PolishLoadingProtocol.fail = true
    await detail.loadComments()
    XCTAssertEqual(detail.comments.map(\.id), ["reply"])
    XCTAssertFalse(detail.isLoadingComments)
    XCTAssertNotNil(detail.commentsError)
    PolishLoadingProtocol.fail = false
    PolishLoadingProtocol.denyProfilePosts = true
    await detail.loadComments()
    XCTAssertTrue(detail.comments.isEmpty)
    let disk = await MIRAAppCacheStore.shared.loadComments(postId: post.id, scope: scope)
    XCTAssertNil(disk)
    PolishLoadingProtocol.denyProfilePosts = false
    await detail.loadComments()
    XCTAssertTrue(detail.didResolveComments)
    XCTAssertNil(detail.commentsError)
    XCTAssertEqual(detail.post.commentsCount, 94)
    let requests = PolishLoadingProtocol.count("/posts/comments-fixture/comments")
    await detail.loadComments()
    XCTAssertEqual(PolishLoadingProtocol.count("/posts/comments-fixture/comments"), requests)
    XCTAssertEqual(PolishLoadingProtocol.count("/auth/me"), 0, "Comments should not wait for the viewer profile")
  }

  func testReopeningPublicThreadHasRowsBeforeFirstTaskAndPrivateThreadWaits() throws {
    let client = api()
    let row = try JSONDecoder().decode(MIRAComment.self, from: Data(#"{"id":"c","content":"Seen"}"#.utf8))
    client.presentations.setPublicThread([row], for: "p")
    for visibility in ["public", "private"] {
      let data = try JSONSerialization.data(withJSONObject: ["id": "p", "visibility": visibility])
      let post = try JSONDecoder().decode(MIRAPost.self, from: data)
      let detail = PostDetailModel(post: post, api: client)
      XCTAssertEqual(detail.didResolveComments, visibility == "public")
      XCTAssertEqual(detail.comments.count, visibility == "public" ? 1 : 0)
    }
    let state = client.presentations.postState("p")
    state.draft = "Unsent reply"
    state.parentID = "c"
    XCTAssertTrue(state === client.presentations.postState("p"))
    client.presentations.invalidate()
    XCTAssertNil(client.presentations.cachedPublicThread("p"))
    XCTAssertTrue(state.draft.isEmpty)
    XCTAssertNil(state.parentID)
  }

  func testSelectingAndRemovingChatMediaDoesNotUploadOrSend() async throws {
    let room = ConversationNativeModel(kind: .direct(peerId: "peer"), api: api(), currentUserId: "sender")
    let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 24, height: 16)).image { renderer in
      UIColor.blue.setFill()
      renderer.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
    }.pngData())
    try await room.stageAttachment(data: png, types: [.png])
    let id = try XCTUnwrap(room.attachments.first?.id)
    XCTAssertNotNil(room.attachments.first?.preview)
    XCTAssertTrue(room.hasDraft)
    XCTAssertTrue(room.messages.isEmpty)
    let file = try XCTUnwrap(room.attachments.first?.file)
    room.removeAttachment(id)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    XCTAssertFalse(room.hasDraft)
    await room.sendDraft()
    XCTAssertTrue(room.messages.isEmpty)
    XCTAssertTrue(PolishLoadingProtocol.sendIDs.isEmpty)
    XCTAssertEqual(PolishLoadingProtocol.count("/media/upload-intent"), 0)
  }

  func testGroupShareWaitsForExplicitSend() async throws {
    let group = ConversationNativeModel(kind: .group(groupId: "share-test"), api: api(), currentUserId: "sender")
    group.sharedPostDraft = try JSONDecoder().decode(MIRAPost.self, from: Data(#"{"id":"test-post"}"#.utf8))
    XCTAssertTrue(group.hasDraft)
    XCTAssertTrue(group.messages.isEmpty)
    XCTAssertEqual(PolishLoadingProtocol.count("/group-chats/share-test/messages"), 0)
    await group.sendDraft()
    XCTAssertNil(group.sharedPostDraft)
    XCTAssertEqual(PolishLoadingProtocol.count("/group-chats/share-test/messages"), 1)
    XCTAssertEqual(group.messages.count, 1)
    XCTAssertEqual(group.messages.first?.status, "sent")
    XCTAssertEqual(group.messages.first?.content, MIRAProductionBackend.siteURL("post/test-post").absoluteString)
  }

  func testRetryCannotResendAnAcknowledgedMessageFromAnOldButton() async throws {
    MIRALocalJSONCache.setAccountScope(userId: "send-\(UUID())")
    defer { MIRALocalJSONCache.setAccountScope(userId: nil) }
    let client = api()
    let model = ConversationNativeModel(kind: .direct(peerId: "polish-peer"), api: client, currentUserId: "polish-user")
    model.draft = "One message"
    await model.sendText()
    let failed = try XCTUnwrap(model.messages.first)
    XCTAssertEqual(failed.status, "failed")
    await model.retry(failed)
    XCTAssertEqual(model.messages.count, 1)
    XCTAssertEqual(model.messages.first?.status, "sent")
    await model.retry(failed)
    let ids = PolishLoadingProtocol.sendIDs
    XCTAssertEqual(ids.count, 2)
    XCTAssertFalse(ids.first?.isEmpty ?? true)
    XCTAssertEqual(ids.first, ids.last, "Ambiguous delivery retries must keep their durable identity")
  }
  func testPrivateProfileIsFreshWithoutFetchingRestrictedContent() async {
    let client = api()
    PolishLoadingProtocol.privateProfile = true
    let model = client.presentations.profile("polish-visitor")
    await model.revalidateIfStale(); await model.revalidateIfStale()
    XCTAssertEqual(model.user?.privacyLocked, true)
    XCTAssertTrue(model.posts.isEmpty)
    XCTAssertEqual(PolishLoadingProtocol.count("/users/polish-visitor"), 1)
    XCTAssertEqual(PolishLoadingProtocol.count("/users/polish-visitor/posts"), 0)
  }
  func testPaginationDenialClearsPreviouslyAuthorizedProfileContent() async {
    let client = api()
    PolishLoadingProtocol.fullProfilePage = true
    let model = client.presentations.profile("polish-visitor")
    await model.load()
    XCTAssertNotNil(model.user); XCTAssertTrue(model.canLoadMore)
    PolishLoadingProtocol.denyProfilePosts = true
    await model.loadMore()
    XCTAssertNil(model.user); XCTAssertTrue(model.posts.isEmpty)
    XCTAssertFalse(model.canLoadMore); XCTAssertNotNil(model.errorMessage)
  }
  func testEmptyInboxIsAValidFreshResponse() async {
    let model = ChatNativeModel(api: api())
    model.configure(currentUserId: "polish-\(UUID())")
    XCTAssertFalse(model.hasInboxSnapshot)
    await model.load(); await model.load()
    XCTAssertEqual(PolishLoadingProtocol.count("/conversations"), 1)
    XCTAssertTrue(model.conversations.isEmpty)
    XCTAssertTrue(model.hasInboxSnapshot)
    XCTAssertNil(model.loadError)
    await model.load(forceRefresh: true)
    XCTAssertEqual(PolishLoadingProtocol.count("/conversations"), 2)
    PolishLoadingProtocol.fail = true
    await model.load(forceRefresh: true)
    XCTAssertTrue(model.hasInboxSnapshot, "A failed refresh must preserve the known empty inbox")
    XCTAssertNotNil(model.loadError)
    model.configure(currentUserId: "other-user")
    XCTAssertFalse(model.hasInboxSnapshot)
  }
  func testChatReopenDoesNotRepeatInitialSyncAndFailureCanRecover() async {
    let client = api()
    let model = ConversationNativeModel(kind: .direct(peerId: "polish-peer"), api: client, currentUserId: "polish-\(UUID())")
    PolishLoadingProtocol.fail = true
    await model.load()
    XCTAssertNotNil(model.errorMessage)
    XCTAssertFalse(model.hasThreadSnapshot)
    PolishLoadingProtocol.fail = false
    await model.load(); await model.load()
    XCTAssertTrue(model.hasThreadSnapshot)
    XCTAssertNil(model.errorMessage)
    XCTAssertEqual(PolishLoadingProtocol.count("/messages/polish-peer"), 2)
  }
  func testNotificationFreshnessAndExplicitRefreshFailure() async {
    MIRALocalJSONCache.setAccountScope(userId: "polish-\(UUID())")
    defer { MIRALocalJSONCache.setAccountScope(userId: nil) }
    let model = NotificationNativeModel(api: api())
    await model.load(); await model.load()
    XCTAssertEqual(PolishLoadingProtocol.count("/notifications"), 1)
    PolishLoadingProtocol.fail = true
    await model.load(force: true)
    XCTAssertNotNil(model.errorMessage)
    XCTAssertFalse(model.isLoading)
    PolishLoadingProtocol.fail = false
    await model.load(force: true)
    XCTAssertNil(model.errorMessage)
  }
  func testSettingsReturnUsesFreshDataAndRefreshKeepsUserOnFailure() async {
    MIRALocalJSONCache.setAccountScope(userId: "polish-\(UUID())")
    defer { MIRALocalJSONCache.setAccountScope(userId: nil) }
    let model = SettingsNativeModel(api: api(), authSession: nil)
    await model.load(); await model.load()
    XCTAssertEqual(PolishLoadingProtocol.count("/auth/me"), 1)
    XCTAssertEqual(model.user?.id, "polish-user")
    PolishLoadingProtocol.fail = true
    await model.load(force: true)
    XCTAssertEqual(model.user?.id, "polish-user")
    XCTAssertNotNil(model.loadError)
    XCTAssertFalse(model.isLoading)
    MIRALocalJSONCache.setAccountScope(userId: "polish-other-\(UUID())")
    await model.load()
    XCTAssertNil(model.user, "The previous account's fresh settings must not survive a scope change")
    XCTAssertEqual(PolishLoadingProtocol.count("/auth/me"), 3)
  }
  func testThemeCanvasAndTextContrastInBothAppearances() {
    for style: UIUserInterfaceStyle in [.light, .dark] {
      let traits = UITraitCollection(userInterfaceStyle: style)
      let canvas = UIColor(MIRATheme.Color.appBackground).resolvedColor(with: traits)
      var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
      canvas.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
      XCTAssertEqual(red, style == .light ? 1 : 0, accuracy: 0.001)
      XCTAssertEqual(red, green, accuracy: 0.001); XCTAssertEqual(green, blue, accuracy: 0.001)
      func luminance(_ color: UIColor) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        func channel(_ c: CGFloat) -> Double { let v = Double(c); return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
      }
      for (text, background) in [(MIRATheme.Color.textPrimary, MIRATheme.Color.appBackground),
                                 (MIRATheme.Color.textSecondary, MIRATheme.Color.appBackground),
                                 (MIRATheme.Color.onPrimary, MIRATheme.Color.forest)] {
        let a = luminance(UIColor(text)), b = luminance(UIColor(background))
        XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5)
      }
    }
  }

  func testCancelledOwnProfileRefreshKeepsPostsWithoutErrorAndRetryWorks() async throws {
    MIRALocalJSONCache.setAccountScope(userId: "profile-cancel-\(UUID())")
    defer { MIRALocalJSONCache.setAccountScope(userId: nil) }
    let model = ProfileNativeModel(api: api())
    PolishLoadingProtocol.fullProfilePage = true
    await model.load()
    XCTAssertNil(model.profileError)
    let visible = model.posts.map(\.id)
    XCTAssertFalse(visible.isEmpty)
    PolishLoadingProtocol.cancelNextRead()
    await model.load()
    XCTAssertNil(model.profileError, "Screen cancellation must not report a failed refresh")
    XCTAssertEqual(model.posts.map(\.id), visible)
    await model.load()
    XCTAssertNil(model.profileError)
    XCTAssertEqual(model.posts.map(\.id), visible)
    PolishLoadingProtocol.fail = true
    await model.load()
    XCTAssertNotNil(model.profileError, "Real network failures keep retry feedback")
    XCTAssertEqual(model.posts.map(\.id), visible)
  }

  func testProfileIdentityMismatchEndsLoadingInsteadOfSpinningBesideError() async throws {
    MIRALocalJSONCache.setAccountScope(userId: "polish-\(UUID())")
    defer { MIRALocalJSONCache.setAccountScope(userId: nil) }
    let model = ProfileNativeModel(api: api())
    let previous = try JSONDecoder().decode(MIRAUser.self, from: Data(#"{"id":"different-account","username":"previous"}"#.utf8))
    model.primeUser(previous)
    await model.load()
    XCTAssertTrue(model.hasLoadedProfile)
    XCTAssertNil(model.user)
    XCTAssertNotNil(model.profileError)
  }

  func testDiscoverFailureIsNotEmptySuccessAndRetryBecomesFresh() async {
    MIRALocalJSONCache.setAccountScope(userId: "polish-\(UUID())")
    defer { MIRALocalJSONCache.setAccountScope(userId: nil) }
    let model = DiscoverNativeModel(api: api())
    PolishLoadingProtocol.fail = true
    await model.refreshVisiblePosts()
    XCTAssertNotNil(model.postsLoadError)
    XCTAssertFalse(model.isLoadingPosts)
    PolishLoadingProtocol.fail = false
    await model.refreshVisiblePosts()
    XCTAssertNil(model.postsLoadError)
    XCTAssertFalse(model.isLoadingPosts)
    let requests = PolishLoadingProtocol.count("/discover")
    await model.refreshVisiblePosts(force: false)
    XCTAssertEqual(PolishLoadingProtocol.count("/discover"), requests)
  }

  func testVisitorProfileRejectsOldAccountCompletionAndFreshReopenDoesNotRefetch() async {
    MIRALocalJSONCache.setAccountScope(userId: "polish-a-\(UUID())")
    defer { MIRALocalJSONCache.setAccountScope(userId: nil) }
    let client = api()
    let model = client.presentations.profile("polish-visitor")
    let started = expectation(description: "Old account profile read held")
    PolishLoadingProtocol.holdProfile { started.fulfill() }
    let old = Task { await model.revalidateIfStale() }
    await fulfillment(of: [started], timeout: 2)
    MIRALocalJSONCache.setAccountScope(userId: "polish-b-\(UUID())")
    PolishLoadingProtocol.releaseProfile()
    await old.value
    XCTAssertNil(model.user, "An old viewer's response must never populate the new scope")
    XCTAssertFalse(model.isLoading)
    XCTAssertFalse(model.valid)
    let next = client.presentations.profile("polish-visitor")
    XCTAssertFalse(next === model)
    await next.revalidateIfStale()
    XCTAssertEqual(next.user?.id, "polish-visitor")
    XCTAssertNil(next.errorMessage)
    await next.revalidateIfStale()
    XCTAssertEqual(PolishLoadingProtocol.count("/users/polish-visitor"), 2)
    XCTAssertEqual(PolishLoadingProtocol.count("/users/polish-visitor/posts"), 1)
  }
}

private final class PolishLoadingProtocol: URLProtocol {
  private static let lock = NSLock()
  private static var counts: [String: Int] = [:]
  private static var failed = false
  private static var lockedProfile = false, fullPage = false, deniedPosts = false
  static var privateProfile: Bool { get { lock.withLock { lockedProfile } } set { lock.withLock { lockedProfile = newValue } } }
  static var fullProfilePage: Bool { get { lock.withLock { fullPage } } set { lock.withLock { fullPage = newValue } } }
  static var denyProfilePosts: Bool { get { lock.withLock { deniedPosts } } set { lock.withLock { deniedPosts = newValue } } }
  private static var cancelRead = false
  private static var sentIDs: [String] = []
  static var sendIDs: [String] { lock.withLock { sentIDs } }
  static func cancelNextRead() { lock.withLock { cancelRead = true } }
  private static var roomDenied = false
  static var denyRoom: Bool {
    get { lock.withLock { roomDenied } }
    set { lock.withLock { roomDenied = newValue } }
  }
  private static var heldRoomOperations: [PolishLoadingProtocol] = []
  private static var onRoomHeld: (() -> Void)?
  static func holdRoomOperations(_ callback: @escaping () -> Void) {
    lock.withLock { onRoomHeld = callback }
  }
  static func releaseRoomOperations() {
    let requests = lock.withLock {
      let requests = heldRoomOperations
      heldRoomOperations = []; onRoomHeld = nil; roomDenied = false
      return requests
    }
    for item in requests {
      let message = #"{"id":"stale","content":"Older fixture response"}"#
      item.finishFixture(item.request.httpMethod == "POST" ? message : "[" + message + "]", status: 200)
    }
  }
  private static var heldProfile: PolishLoadingProtocol?
  private static var onProfileHeld: (() -> Void)?
  static var fail: Bool {
    get { lock.withLock { failed } }
    set { lock.withLock { failed = newValue } }
  }
  static func reset() { lock.withLock { counts = [:]; failed = false; cancelRead = false; sentIDs = []; lockedProfile = false; fullPage = false; deniedPosts = false } }
  static func count(_ path: String) -> Int { lock.withLock { counts[path, default: 0] } }
  static func holdProfile(_ started: @escaping () -> Void) { lock.withLock { onProfileHeld = started } }
  static func releaseProfile() {
    let held = lock.withLock { let value = heldProfile; heldProfile = nil; return value }
    held?.respond()
  }
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    if (url.path == "/messages" && request.httpMethod == "POST") ||
       (url.path == "/messages/race-peer" && url.query?.contains("before=") == true) {
      let callback = Self.lock.withLock { () -> (() -> Void)? in
        guard let callback = Self.onRoomHeld else { return nil }
        Self.heldRoomOperations.append(self)
        return callback
      }
      if let callback { callback(); return }
    }
    if url.path == "/messages/race-peer" {
      let denied = Self.denyRoom
      finishFixture(denied ? #"{"detail":"Access revoked"}"# : #"[{"id":"restored","content":"Restored fixture"}]"#,
                    status: denied ? 403 : 200)
      return
    }
    if request.httpMethod == "POST", url.path == "/messages" {
      var data = request.httpBody ?? Data()
      if data.isEmpty, let stream = request.httpBodyStream {
        stream.open(); defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
          let count = stream.read(&bytes, maxLength: bytes.count)
          if count <= 0 { break }; data.append(contentsOf: bytes.prefix(count))
        }
      }
      let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
      let id = body["client_request_id"] as? String ?? ""
      let attempt = Self.lock.withLock { Self.sentIDs.append(id); return Self.sentIDs.count }
      if attempt == 1 { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"application/json"])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(#"{"id":"acknowledged","sender_id":"polish-user","receiver_id":"polish-peer","content":"One message","created_at":"2026-11-15T12:00:00Z","status":"sent"}"#.utf8))
      client?.urlProtocolDidFinishLoading(self); return
    }
    let canceled = Self.lock.withLock { let value = Self.cancelRead; Self.cancelRead = false; return value }
    Self.lock.withLock { Self.counts[url.path, default: 0] += 1 }
    if canceled { client?.urlProtocol(self, didFailWithError: URLError(.cancelled)); return }
    if url.path == "/users/polish-visitor" {
      let started: (() -> Void)? = Self.lock.withLock {
        guard let callback = Self.onProfileHeld else { return nil }
        Self.onProfileHeld = nil; Self.heldProfile = self; return callback
      }
      if let started { started(); return }
    }
    respond()
  }
  private func finishFixture(_ body: String, status: Int) {
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  private func respond() {
    let url = request.url!
    let denied = Self.denyProfilePosts && (url.path.hasSuffix("/posts") || url.path == "/posts/comments-fixture/comments")
    let failed = Self.fail || denied
    let body: String
    if failed { body = #"{"detail":"Isolated failure"}"# }
    else if url.path == "/group-chats/share-test/messages" {
      let sharedURL = MIRAProductionBackend.siteURL("post/test-post").absoluteString
      body = String(decoding: try! JSONEncoder().encode(["id": "group-ack", "content": sharedURL]), as: UTF8.self)
    }
    else if url.path == "/auth/me" { body = #"{"id":"polish-user","username":"fixture"}"# }
    else if url.path == "/users/polish-visitor" { body = Self.privateProfile ? #"{"id":"polish-visitor","username":"visitor","privacyLocked":true}"# : #"{"id":"polish-visitor","username":"visitor"}"# }
    else if url.path.hasSuffix("/posts"), Self.fullProfilePage {
      let rows = (0..<60).map { ["id": "profile-fixture-\($0)", "images": ["https://example.invalid/image.jpg"]] as [String: Any] }
      body = String(data: try! JSONSerialization.data(withJSONObject: rows), encoding: .utf8)!
    }
    else if url.path.hasSuffix("/showcase") { body = #"{"pinned":null,"clubs":[]}"# }
    else { body = "[]" }
    let response = HTTPURLResponse(url: url, statusCode: denied ? 403 : failed ? 503 : 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
