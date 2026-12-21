import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum ConversationNativeKind: Hashable {
  case direct(peerId: String)
  case group(groupId: String)
}

private enum ChatRoomPalette {
  static let background = MIRATheme.Color.appBackground
  static let composer = MIRATheme.Color.appBackground
  static let incomingBubble = MIRATheme.Color.surfaceSoft
  static let outgoingBubble = MIRATheme.Color.forest
  static let accent = MIRATheme.Color.forest
  static let hairline = MIRATheme.Color.hairline
  static let incomingTimestamp = MIRATheme.Color.textSecondary
  static let outgoingTimestamp = MIRATheme.Color.onPrimary.opacity(0.85)
}

/// Local-only selection. Keep large movie bytes off the room model while a draft is open.
final class ChatDraftAttachment: Identifiable {
  let id = UUID()
  let file: URL
  let preview: UIImage?
  let types: [UTType]
  let isVideo: Bool

  private init(file: URL, preview: UIImage?, types: [UTType], isVideo: Bool) {
    self.file = file
    self.preview = preview
    self.types = types
    self.isVideo = isVideo
  }

  static func prepare(data: Data, types: [UTType]) async throws -> ChatDraftAttachment {
    let (kind, name, mime) = pickedMediaKind(from: types, fallbackData: data)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    try await Task.detached(priority: .userInitiated) {
      try data.write(to: file, options: [.atomic, .completeFileProtection])
    }.value
    let media = MIRAPickedMedia(data: data, kind: kind, fileName: name, mimeType: mime)
    let preview = await CaptroCaptureReview.thumbnail(media, maxPixelSize: 220)
    return ChatDraftAttachment(file: file, preview: preview, types: types, isVideo: kind == .video)
  }

  deinit { try? FileManager.default.removeItem(at: file) }
}

@MainActor
final class ConversationNativeModel: ObservableObject {
  @Published var messages: [MIRAMessage] = []
  @Published var groupInfo: MIRAGroupInfo?
  @Published var presence: MIRAPresence?
  @Published var draft = ""
  @Published private(set) var attachments: [ChatDraftAttachment] = []
  @Published var sharedPostDraft: MIRAPost?
  @Published private(set) var attachmentError: String?
  @Published private(set) var isPreparingAttachments = false
  @Published private(set) var isSubmittingDraft = false
  var composerBusy: Bool { isSending || isUploading || isSubmittingDraft || isPreparingAttachments }
  var hasDraft: Bool { sharedPostDraft != nil || !attachments.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  @Published private(set) var hasThreadSnapshot = false
  @Published var isSyncing = false
  @Published var isLoadingOlder = false
  @Published private(set) var earlierLoadFailed = false
  @Published var hasOlderMessages = false
  @Published var isSending = false
  @Published var isUploading = false
  @Published var errorMessage: String?
  @Published private(set) var syncNotice: String?
  let viewport = CaptroFeedViewport()
  private let scope: String
  private let cacheScope: String
  private var invalidated = false
  @Published private var accessRevoked = false
  var canCompose: Bool { valid && !accessRevoked }
  private var accessGeneration = 0
  private var persistenceTask: Task<Void, Never>?
  private func accepts(_ generation: Int) -> Bool { valid && generation == accessGeneration }
  private var syncState = CaptroChatSyncState()
  private var mediaPrefetchTask: Task<Void, Never>?
  private var lastPrefetchURLs: [String] = []

  let kind: ConversationNativeKind
  let api: MIRAAPIClient
  let currentUserId: String
  private let uploadService: MIRAMediaUploadService
  private let localStore = MIRAChatLocalStore.shared
  private var didBeginInitialLoad = false
  private var lastSyncedAt: String?
  private var lastServerSequence: Int?
  private var consecutiveSyncFailures = 0
  private var isRealtimeConnected = false
  private var lastRecentReconcile = Date.distantPast
  private var lastSuccessfulSync = Date.distantPast

  init(kind: ConversationNativeKind, api: MIRAAPIClient, currentUserId: String = "") {
    self.kind = kind
    self.api = api
    self.currentUserId = currentUserId
    scope = api.presentationScope
    cacheScope = MIRALocalJSONCache.currentScopeIdentifier
    self.uploadService = MIRAMediaUploadService(api: api)
    // New chats retain the native bottom anchor; only a saved visit restores.
    viewport.select("chat", restoreIfMissing: false); viewport.updateOrder([])
  }

  var valid: Bool { !invalidated && scope == api.presentationScope }
  func clearPresentation() {
    attachments.removeAll(); sharedPostDraft = nil; attachmentError = nil
    invalidated = true; messages = []; draft = ""; groupInfo = nil; presence = nil
    viewport.setActive(false); mediaPrefetchTask?.cancel(); lastPrefetchURLs = []
    syncNotice = nil; hasThreadSnapshot = false; isSyncing = false
  }
  func retryRefresh() async { guard valid else { return }; await refreshRecentMessages() }

  private func recordSyncFailure(_ error: Error) {
    guard valid, !Task.isCancelled, !CaptroRefreshFailure.isCancellation(error) else { return }
    syncState.failed(error)
    consecutiveSyncFailures = syncState.failures
    syncNotice = messages.isEmpty ? nil : syncState.notice()
    if messages.isEmpty { errorMessage = CaptroRefreshFailure.message(error, content: "messages", cached: false) }
    MIRAApplePerformanceLogger.event("chat_sync_failed", detail: CaptroRefreshFailure.isOffline(error) ? "offline" : "transport")
  }
  private func recordSyncSuccess() {
    if !hasThreadSnapshot { hasThreadSnapshot = true }
    syncState.succeeded(); consecutiveSyncFailures = 0; syncNotice = nil
    lastSuccessfulSync = Date(); accessRevoked = false
    if !messages.contains(where: { $0.status == "failed" }) { errorMessage = nil }
  }

  var isGroup: Bool {
    if case .group = kind { return true }
    return false
  }

  var peerId: String? {
    if case let .direct(peerId) = kind { return peerId }
    return nil
  }

  func load() async {
    guard valid else { return }
    if didBeginInitialLoad {
      // An inbox alert or a just-sent Interested note can arrive between visits.
      // Reconcile direct threads on entry even inside the short group refresh window.
      if !isGroup || Date().timeIntervalSince(lastSuccessfulSync) >= 5 {
        if Date().timeIntervalSince(lastRecentReconcile) >= 45 { await refreshRecentMessages() }
        else { await syncNewMessages() }
      }
      return
    }
    didBeginInitialLoad = true
    await hydrateLocalMessages()
    if !messages.isEmpty {
      await refreshRecentMessages()
    } else {
      await syncNewMessages()
    }
  }

  private func hydrateLocalMessages() async {
    let generation = accessGeneration
    guard accepts(generation), !accessRevoked, messages.isEmpty else { return }
    if let snapshot = await localStore.loadThread(kind: kind, currentUserId: currentUserId, limit: 50) {
      guard accepts(generation) else { return }
      messages = CaptroHiddenMessages.visible(snapshot.messages, account: currentUserId, kind: kind)
      hasThreadSnapshot = true
      lastSyncedAt = snapshot.lastSyncedAt ?? latestMessageCursor()
      lastServerSequence = snapshot.lastServerSequence
      hasOlderMessages = snapshot.hasOlderRemote
      prefetchMessageMedia(snapshot.messages)
      MIRAPerformanceTimeline.markOnce("chat_room_first_content", detail: "cache")
    }
  }

  private func syncNewMessages() async {
    let generation = accessGeneration
    guard accepts(generation), !isSyncing else { return }
    isSyncing = true
    defer { isSyncing = false }
    do {
      let rows: [MIRAMessage]
      let cursor = lastSyncedAt ?? latestMessageCursor()
      switch kind {
      case let .direct(peerId):
        rows = try await api.get(messagesPath("/messages/\(peerId)", after: cursor, limit: 50))
      case let .group(groupId):
        let response: MIRAGroupMessagesResponse = try await api.get(messagesPath("/group-chats/\(groupId)/messages", after: cursor, limit: 50))
        guard accepts(generation), !Task.isCancelled else { return }
        groupInfo = response.group
        rows = response.messages
      }
      guard accepts(generation), !Task.isCancelled else { return }
      if !rows.isEmpty {
        let merged = CaptroHiddenMessages.visible(await localStore.merge(messages, with: rows), account: currentUserId, kind: kind)
        guard accepts(generation), !Task.isCancelled else { return }
        if messages != merged { messages = merged }
        lastSyncedAt = latestMessageCursor() ?? lastSyncedAt
        lastServerSequence = messages.compactMap(\.serverSequence).max() ?? lastServerSequence
        if messages.count >= 50 { hasOlderMessages = true }
        prefetchMessageMedia(messages)
        recordSyncSuccess()
        await persistThread()
      } else {
        let firstSnapshot = !hasThreadSnapshot
        recordSyncSuccess()
        if firstSnapshot { await persistThread() }
      }
    } catch {
      guard accepts(generation), !Task.isCancelled, !CaptroRefreshFailure.isCancellation(error) else { return }
      if await clearIfAccessRevoked(error) { return }
      recordSyncFailure(error)
    }
  }

  func pollMessagesWhileActive() async {
    await load()
    guard valid, !accessRevoked, !Task.isCancelled else { return }
    let generation = accessGeneration
    let realtimeTask = Task { [weak self] in
      guard let self else { return }
      await MIRAChatRealtime.observe(
        kind: kind, userId: currentUserId, api: api,
        onChange: { [weak self] in
          guard let self, self.accepts(generation) else { return }
          await self.syncNewMessages()
        },
        onConnectionChange: { [weak self] connected in
          guard let self, self.accepts(generation) else { return }
          self.isRealtimeConnected = connected
        }
      )
    }
    defer {
      realtimeTask.cancel()
      isRealtimeConnected = false
    }
    while !Task.isCancelled, valid, !accessRevoked {
      // A healthy socket still gets occasional reconciliation for removals,
      // changed permissions, and events missed while the app was suspended.
      let delay = syncState.pollDelay(socketConnected: isRealtimeConnected)
      do { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000) }
      catch { break }
      guard accepts(generation), !accessRevoked else { break }
      if Date().timeIntervalSince(lastRecentReconcile) >= 45 { await refreshRecentMessages() }
      else { await syncNewMessages() }
    }
  }

  private func refreshRecentMessages() async {
    let generation = accessGeneration
    guard accepts(generation), !isSyncing else { return }
    isSyncing = true
    lastRecentReconcile = Date()
    defer { isSyncing = false }
    do {
      let rows: [MIRAMessage]
      switch kind {
      case let .direct(peerId):
        rows = try await api.get(messagesPath("/messages/\(peerId)", limit: 50))
      case let .group(groupId):
        let response: MIRAGroupMessagesResponse = try await api.get(messagesPath("/group-chats/\(groupId)/messages", limit: 50))
        guard accepts(generation), !Task.isCancelled else { return }
        groupInfo = response.group
        rows = response.messages
      }
      guard accepts(generation), !Task.isCancelled else { return }
      let reconciled = CaptroHiddenMessages.visible(await localStore.reconcileRecent(messages, with: rows), account: currentUserId, kind: kind)
      guard accepts(generation), !Task.isCancelled else { return }
      let changed = messages != reconciled
      if changed { messages = reconciled }
      lastSyncedAt = latestMessageCursor()
      lastServerSequence = messages.compactMap(\.serverSequence).max()
      hasOlderMessages = rows.count >= 50 || messages.filter { !$0.id.hasPrefix("local-") }.count > rows.count
      prefetchMessageMedia(rows)
      recordSyncSuccess()
      if changed { await persistThread() }
    } catch {
      guard accepts(generation), !Task.isCancelled, !CaptroRefreshFailure.isCancellation(error) else { return }
      if await clearIfAccessRevoked(error) { return }
      recordSyncFailure(error)
    }
  }

  private func clearIfAccessRevoked(_ error: Error) async -> Bool {
    let status: Int
    switch error {
    case MIRAAPIError.server(let code, _, _): status = code
    case MIRAAPIError.badStatus(let code): status = code
    default: return false
    }
    guard status == 401 || status == 403 || status == 404 else { return false }
    accessGeneration += 1
    accessRevoked = true; hasThreadSnapshot = false; syncNotice = nil; mediaPrefetchTask?.cancel(); presence = nil
    messages = []
    groupInfo = nil
    lastSyncedAt = nil
    lastServerSequence = nil
    hasOlderMessages = false
    earlierLoadFailed = false
    // An expired login must hide this screen, not discard unsent drafts or the
    // account-scoped snapshot needed after the user signs back in.
    errorMessage = status == 401
      ? "Please sign in again to open this conversation."
      : "This conversation is no longer available."
    if status != 401 {
      attachments.removeAll(); sharedPostDraft = nil; attachmentError = nil
      await queuePersistence { [localStore, kind, currentUserId, cacheScope] in
        await localStore.removeThread(kind: kind, currentUserId: currentUserId, expectedScopeIdentifier: cacheScope)
      }
    }
    return true
  }

  func loadOlderMessagesIfNeeded() async {
    let generation = accessGeneration
    guard accepts(generation), !accessRevoked, hasOlderMessages, !isLoadingOlder, let before = messages.first?.createdAt else { return }
    isLoadingOlder = true
    earlierLoadFailed = false
    defer { isLoadingOlder = false }
    do {
      let rows: [MIRAMessage]
      switch kind {
      case let .direct(peerId):
        rows = try await api.get(messagesPath("/messages/\(peerId)", before: before, limit: 50))
      case let .group(groupId):
        let response: MIRAGroupMessagesResponse = try await api.get(messagesPath("/group-chats/\(groupId)/messages", before: before, limit: 50))
        guard accepts(generation), !Task.isCancelled else { return }
        groupInfo = response.group
        rows = response.messages
      }
      guard accepts(generation), !Task.isCancelled else { return }
      guard !rows.isEmpty else {
        hasOlderMessages = false
        await persistThread()
        return
      }
      let merged = CaptroHiddenMessages.visible(await localStore.merge(rows, with: messages), account: currentUserId, kind: kind)
      guard accepts(generation), !Task.isCancelled else { return }
      messages = merged
      hasOlderMessages = rows.count >= 50
      prefetchMessageMedia(rows)
      await persistThread()
    } catch {
      guard accepts(generation), !Task.isCancelled, !CaptroRefreshFailure.isCancellation(error) else { return }
      if await clearIfAccessRevoked(error) { return }
      earlierLoadFailed = true
    }
  }

  func pollPresence() async {
    let generation = accessGeneration
    guard case let .direct(peerId) = kind else { return }
    while !Task.isCancelled, valid, !accessRevoked {
      let value: MIRAPresence? = try? await api.get("/messages/presence/\(peerId)")
      guard accepts(generation), !Task.isCancelled else { return }
      presence = value
      try? await Task.sleep(nanoseconds: 8_000_000_000)
    }
  }

  func stageSelections(_ items: [PhotosPickerItem]) async {
    let generation = accessGeneration
    guard accepts(generation), !accessRevoked, !composerBusy else { return }
    isPreparingAttachments = true
    attachmentError = nil
    defer { isPreparingAttachments = false }
    for item in items {
      guard accepts(generation), !accessRevoked else { return }
      do {
        guard let data = try await item.loadTransferable(type: Data.self), !data.isEmpty else { throw MIRAAPIError.emptyResponse }
        guard accepts(generation), !accessRevoked else { return }
        try await stageAttachment(data: data, types: item.supportedContentTypes)
      } catch {
        if accepts(generation) { attachmentError = "Couldn’t read the selected attachment. Choose it again." }
      }
    }
  }

  func stageAttachment(data: Data, types: [UTType]) async throws {
    let generation = accessGeneration
    guard accepts(generation), !accessRevoked else { return }
    let attachment = try await ChatDraftAttachment.prepare(data: data, types: types)
    guard accepts(generation), !accessRevoked else { return }
    attachments.append(attachment)
  }

  func removeAttachment(_ id: UUID) {
    guard !isSubmittingDraft else { return }
    attachments.removeAll { $0.id == id }
  }

  func sendDraft() async {
    let generation = accessGeneration
    guard accepts(generation), !accessRevoked, !composerBusy, hasDraft else { return }
    isSubmittingDraft = true
    attachmentError = nil
    defer { isSubmittingDraft = false }
    for attachment in attachments {
      guard let data = await loadLocalRetryData(from: attachment.file), accepts(generation), !accessRevoked else {
        if accepts(generation) { attachmentError = "Couldn’t open this attachment. Remove it and choose it again." }
        return
      }
      let caption = draft.trimmingCharacters(in: .whitespacesAndNewlines)
      // Once enqueued, a failed upload is owned by the retryable message.
      guard await sendPickedMedia(data: data, contentTypes: attachment.types, caption: caption) else { return }
      guard accepts(generation) else { return }
      attachments.removeAll { $0.id == attachment.id }
      draft = ""
      updateTyping(false)
      if errorMessage != nil { return }
    }
    if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      await sendText()
      if errorMessage != nil { return }
    }
    if let post = sharedPostDraft, accepts(generation), !accessRevoked {
      sharedPostDraft = nil
      _ = await send(content: MIRAProductionBackend.siteURL("post/\(post.id)").absoluteString, mediaUrl: nil, mediaType: nil)
    }
  }

  func sendText() async {
    let generation = accessGeneration
    let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard accepts(generation), !accessRevoked, !clean.isEmpty, !isSending else { return }
    draft = ""
    updateTyping(false)
    if !(await send(content: clean, mediaUrl: nil, mediaType: nil)), accepts(generation), !accessRevoked {
      errorMessage = "Could not confirm delivery. Retry the saved message below."
    }
  }

  @discardableResult
  func sendPickedMedia(data: Data, contentTypes: [UTType], caption: String = "", replacingLocalId: String? = nil) async -> Bool {
    let generation = accessGeneration
    guard accepts(generation), !accessRevoked, !isUploading, !isSending else { return false }
    isUploading = true
    defer { isUploading = false }
    let (kind, fileName, mimeType) = pickedMediaKind(from: contentTypes, fallbackData: data)
    let localId: String
    if let replacingLocalId {
      localId = replacingLocalId
    } else {
      guard let localURL = await localStore.storeOutgoingMedia(data: data, fileName: fileName) else {
        attachmentError = "Couldn’t save this attachment for sending. Try again."
        return false
      }
      guard accepts(generation), !accessRevoked else { return false }
      localId = appendLocalOutgoingMessage(
        content: caption, mediaUrl: localURL.absoluteString,
        mediaType: kind == .video ? "video" : "image", uploadStatus: "uploading"
      )
    }
    await persistThread()
    do {
      guard accepts(generation), !accessRevoked else { return false }
      let url = try await uploadService.upload(MIRAPickedMedia(data: data, kind: kind, fileName: fileName, mimeType: mimeType))
      guard accepts(generation), !accessRevoked else { return false }
      if let index = messages.firstIndex(where: { $0.id == localId }) {
        messages[index] = messages[index].updating(mediaUrl: url, uploadStatus: "uploaded")
        await persistThread()
      }
      guard accepts(generation), !accessRevoked else { return false }
      await send(content: caption, mediaUrl: url, mediaType: kind == .video ? "video" : "image", replacingLocalId: localId)
    } catch {
      guard accepts(generation), !accessRevoked else { return false }
      updateLocalMessage(localId, status: "failed", uploadStatus: "failed")
      errorMessage = "Could not send this media."
    }
    return true
  }

  func updateTyping(_ typing: Bool) {
    guard valid, !accessRevoked, case let .direct(peerId) = kind else { return }
    Task {
      guard valid else { return }
      let _: EmptyResponse? = try? await api.post("/messages/typing", body: TypingBody(peerId: peerId, isTyping: typing))
    }
  }

  func deleteForMe(_ message: MIRAMessage) {
    CaptroHiddenMessages.hide(message.id, account: currentUserId, kind: kind)
    CaptroHiddenMessages.hide(CaptroChatOperation.canonicalID(message), account: currentUserId, kind: kind)
    messages.removeAll { $0.id == message.id }
    Task { await persistThread() }
  }

  func removeMessages(byUserId userId: String) {
    messages.removeAll { $0.senderId == userId || $0.receiverId == userId }
    Task { await persistThread() }
  }

  func blockUser(_ userId: String) async {
    guard !userId.isEmpty, userId != currentUserId else { return }
    do {
      let _: EmptyResponse? = try await api.post("/users/\(userId)/block", body: EmptyBody())
      removeMessages(byUserId: userId)
      errorMessage = nil
    } catch {
      errorMessage = "Could not block this user. Try again in a moment."
    }
  }

  func blockPeer() async -> Bool {
    guard let peerId, !peerId.isEmpty else { return false }
    do {
      let _: EmptyResponse? = try await api.post("/users/\(peerId)/block", body: EmptyBody())
      messages = []
      await persistThread()
      errorMessage = nil
      return true
    } catch {
      errorMessage = "Could not block this user. Try again in a moment."
      return false
    }
  }

  @discardableResult
  private func send(content: String, mediaUrl: String?, mediaType: String?, replacingLocalId: String? = nil) async -> Bool {
    let generation = accessGeneration
    guard accepts(generation), !accessRevoked, !isSending else { return false }
    isSending = true
    let localId = replacingLocalId ?? appendLocalOutgoingMessage(content: content, mediaUrl: mediaUrl, mediaType: mediaType, uploadStatus: mediaUrl == nil ? nil : "uploaded")
    if replacingLocalId != nil { updateLocalMessage(localId, status: "sending", uploadStatus: mediaUrl == nil ? nil : "uploaded") }
    await persistThread()
    defer { isSending = false }
    guard accepts(generation) else { return false }
    do {
      let sent: MIRAMessage
      switch kind {
      case let .direct(peerId):
        sent = try await api.post(
          "/messages",
          body: SendMessageBody(receiverId: peerId, content: content, mediaUrl: mediaUrl, mediaType: mediaType, clientRequestId: localId)
        )
      case let .group(groupId):
        sent = try await api.post(
          "/group-chats/\(groupId)/messages",
          body: GroupMessageBody(content: content, mediaUrl: mediaUrl, mediaType: mediaType, clientRequestId: localId)
        )
      }
      guard accepts(generation) else { return false }
      replaceLocalMessage(localId, with: sent.updating(status: "sent", uploadStatus: "uploaded"))
      errorMessage = nil
      return true
    } catch {
      guard accepts(generation) else { return false }
      updateLocalMessage(localId, status: "failed", uploadStatus: mediaUrl == nil ? nil : "failed")
      errorMessage = "Could not send this message."
      return false
    }
  }

  func retry(_ message: MIRAMessage) async {
    let generation = accessGeneration
    guard accepts(generation), !accessRevoked, !composerBusy,
          messages.contains(where: { $0.id == message.id && $0.status?.lowercased() == "failed" }) else { return }
    guard !["voice", "audio"].contains(message.mediaType?.lowercased() ?? "") else {
      errorMessage = "Voice messages are no longer supported. Your saved recording has not been deleted."
      return
    }
    let mediaUrl = message.mediaUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let mediaUrl,
       let url = URL(string: mediaUrl),
       url.isFileURL {
      let retryData = await loadLocalRetryData(from: url)
      guard accepts(generation), !accessRevoked else { return }
      guard let data = retryData, !data.isEmpty else {
        errorMessage = "The saved attachment is unavailable. Your message has not been sent."
        return
      }
      let type = message.mediaType?.lowercased() == "video" ? UTType.movie : UTType.image
      await sendPickedMedia(data: data, contentTypes: [type], caption: message.content ?? "", replacingLocalId: message.id)
      return
    }
    _ = await send(
      content: message.content ?? "",
      mediaUrl: (mediaUrl?.isEmpty == false && URL(string: mediaUrl ?? "")?.isFileURL != true) ? mediaUrl : nil,
      mediaType: message.mediaType,
      replacingLocalId: message.id
    )
  }

  private func prefetchMessageMedia(_ rows: [MIRAMessage]) {
    guard shouldAutoDownloadChatImagePreviews else { return }
    let avatarURLs = rows.suffix(40)
      .compactMap { $0.profileImage?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let imageURLs = rows.suffix(30).flatMap { message -> [String] in
      let mediaType = message.mediaType?.lowercased()
      guard mediaType == "image" || mediaType == "video" else { return [] }
      return [message.thumbnailUrl, message.posterUrl, message.mediaType?.lowercased() == "image" ? message.mediaUrl : nil]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty && !$0.isVideoURL }
    }
    let urls = avatarURLs + imageURLs
    guard !urls.isEmpty, urls != lastPrefetchURLs else { return }
    mediaPrefetchTask?.cancel(); lastPrefetchURLs = urls
    mediaPrefetchTask = Task.detached(priority: .utility) {
      await MIRAImagePrefetcher.prefetch(urls: urls, maxPixelSize: 760, limit: 18)
    }
  }

  private func appendLocalOutgoingMessage(content: String, mediaUrl: String?, mediaType: String?, uploadStatus: String?) -> String {
    let id = "local-\(UUID().uuidString)"
    let timestamp = ISO8601DateFormatter.miraConversation.string(from: Date())
    let message = MIRAMessage(
      id: id,
      groupId: groupId,
      senderId: currentUserId,
      receiverId: peerId,
      content: content,
      mediaUrl: mediaUrl,
      mediaType: mediaType,
      createdAt: timestamp,
      updatedAt: timestamp,
      status: "sending",
      localCreatedAt: timestamp,
      uploadStatus: uploadStatus
    )
    messages.append(message)
    return id
  }

  private func replaceLocalMessage(_ localId: String, with sent: MIRAMessage) {
    // A poll/realtime event may have accepted this canonical row before POST returned.
    messages = CaptroHiddenMessages.visible(
      CaptroChatOperation.accepting(sent, localID: localId, in: messages), account: currentUserId, kind: kind)
    messages = messages.sortedForConversation()
    lastSyncedAt = latestMessageCursor() ?? lastSyncedAt
    lastServerSequence = messages.compactMap(\.serverSequence).max() ?? lastServerSequence
    Task { await persistThread() }
  }

  private func updateLocalMessage(_ localId: String, status: String, uploadStatus: String?) {
    guard let index = messages.firstIndex(where: { $0.id == localId }) else { return }
    messages[index] = messages[index].updating(status: status, uploadStatus: uploadStatus)
    Task { await persistThread() }
  }

  private func persistThread() async {
    guard valid, !accessRevoked else { return }
    let generation = accessGeneration
    let cursor = lastSyncedAt ?? latestMessageCursor()
    await queuePersistence { [self, messages, lastServerSequence, hasOlderMessages] in
      guard accepts(generation), !accessRevoked else { return }
      await localStore.saveThread(kind: kind, currentUserId: currentUserId, messages: messages,
                                  lastSyncedAt: cursor, lastServerSequence: lastServerSequence,
                                  hasOlderRemote: hasOlderMessages, expectedScopeIdentifier: cacheScope)
    }
  }

  // A denial removes the on-disk snapshot after any write already in progress.
  // Later, authorized recovery writes wait for that removal.
  private func queuePersistence(_ operation: @escaping @MainActor () async -> Void) async {
    let preceding = persistenceTask
    let task = Task {
      await preceding?.value
      await operation()
    }
    persistenceTask = task
    await task.value
  }

  private func messagesPath(_ base: String, after: String? = nil, before: String? = nil, limit: Int) -> String {
    var components = URLComponents()
    var items = [URLQueryItem(name: "limit", value: "\(limit)")]
    if let after, !after.isEmpty { items.append(URLQueryItem(name: "after", value: after)) }
    if let before, !before.isEmpty { items.append(URLQueryItem(name: "before", value: before)) }
    components.queryItems = items
    return "\(base)?\(components.percentEncodedQuery ?? "limit=\(limit)")"
  }

  private func latestMessageCursor() -> String? {
    messages
      .filter { !$0.id.hasPrefix("local-") && ($0.status ?? "sent") != "failed" }
      .compactMap(\.createdAt)
      .max { lhs, rhs in conversationDateValue(lhs) < conversationDateValue(rhs) }
  }

  private var groupId: String? {
    if case let .group(groupId) = kind { return groupId }
    return nil
  }

  private var shouldAutoDownloadChatImagePreviews: Bool {
    let key = "mira.chat.autodownload.images.wifi"
    if UserDefaults.standard.object(forKey: key) == nil { return true }
    return UserDefaults.standard.bool(forKey: key)
  }

  private nonisolated func loadLocalRetryData(from url: URL) async -> Data? {
    await Task.detached(priority: .utility) {
      try? Data(contentsOf: url)
    }.value
  }
}

public struct ConversationNativeView: View {
  @StateObject private var model: ConversationNativeModel
  @State private var pickerItems: [PhotosPickerItem] = []
  @State private var showMediaPicker = false
  @State private var showGroupMembers = false
  @State private var showSharePostPicker = false
  @State private var linkedListing: CaptroInterestContext?
  @State private var showPinnedMessage = false
  @State private var showActivityDetails = false
  @State private var showProfileOptions = false
  @State private var queuedProfileReport = false
  @State private var reportTarget: MIRAReportTarget?
  @State private var reportMessage: MIRAMessage?
  @State private var isReportSheetPresented = false
  @State private var isViewingLatestMessage = true
  @State private var hasNewMessages = false
  @State private var isVisible = false
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let title: String
  private let initialAvatarURL: String?

  public init(peerId: String, title: String, api: MIRAAPIClient, currentUserId: String = "", initialAvatarURL: String? = nil) {
    self.title = title
    self.initialAvatarURL = initialAvatarURL
    _model = StateObject(wrappedValue: api.presentations.room(.direct(peerId: peerId), userID: currentUserId))
  }

  public init(groupId: String, title: String, api: MIRAAPIClient, currentUserId: String = "", initialAvatarURL: String? = nil) {
    self.title = title
    self.initialAvatarURL = initialAvatarURL
    _model = StateObject(wrappedValue: api.presentations.room(.group(groupId: groupId), userID: currentUserId))
  }

  init(title: String, model: ConversationNativeModel, initialAvatarURL: String? = nil) {
    self.title = title
    self.initialAvatarURL = initialAvatarURL
    _model = StateObject(wrappedValue: model)
  }

  public var body: some View {
    VStack(spacing: 0) {
      if model.isGroup {
        clubContextHeader
      } else {
        chatHeader
      }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 5) {
            if !model.valid {
              MIRAEmptyState(title: "Conversation access changed", message: "Reopen this chat to check its current access.", systemImage: "lock")
              Button("Back to chats") { dismiss() }.frame(minHeight: 44)
            } else if model.messages.isEmpty && !model.hasThreadSnapshot && model.errorMessage == nil {
              chatSkeleton
            } else if model.messages.isEmpty, let error = model.errorMessage {
              MIRAEmptyState(title: "Couldn't load messages", message: error, systemImage: "wifi.exclamationmark")
              Button("Retry") { Task { await model.load() } }.frame(minHeight: 44)
                .accessibilityIdentifier("chat.retry")
            } else if model.messages.isEmpty {
              MIRAEmptyState(title: "Start the chat", message: "Send a message when you are ready.", systemImage: "message")
            } else {
              if model.hasOlderMessages {
                loadEarlierControl
              }
              let rows = model.messages
              ForEach(Array(rows.enumerated()), id: \.element.id) { index, message in
                let startsRun = index == 0 || startsMessageRun(message, after: rows[index - 1])
                messageBubble(message, startsRun: startsRun)
                  .background(CaptroFeedViewportMarker(owner: model.viewport, postID: message.id, feed: "chat").allowsHitTesting(false))
                  .padding(.top, startsRun ? 8 : 0)
                  .id(message.id)
              }
              Color.clear
                .frame(height: 1)
                .id("chat-bottom")
                .onAppear { isViewingLatestMessage = true; hasNewMessages = false }
                .onDisappear { isViewingLatestMessage = false }
            }
          }
          .padding(.horizontal, 14)
          .padding(.top, 14)
          .padding(.bottom, 16)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .miraScrollFeel(.chat)
        .refreshable { await model.retryRefresh() }
        .onChange(of: model.messages.map(\.id)) { oldIDs, newIDs in
          model.viewport.updateOrder(newIDs)
          guard let last = newIDs.last else { return }
          if oldIDs.isEmpty {
            guard !model.viewport.hasSavedPosition else { return }
            DispatchQueue.main.async {
              var transaction = Transaction()
              transaction.disablesAnimations = true
              withTransaction(transaction) {
                proxy.scrollTo(last, anchor: .bottom)
              }
            }
            return
          }
          // Deletion, reordering and an acknowledged local send can change the
          // final ID without adding a message. Keep the reader's position.
          guard oldIDs.last != last, !oldIDs.contains(last) else { return }
          let outgoing = model.messages.last?.senderId == model.currentUserId
          if outgoing, !last.hasPrefix("local-"), oldIDs.last?.hasPrefix("local-") == true { return }
          guard isViewingLatestMessage || outgoing else {
            hasNewMessages = true
            return
          }
          DispatchQueue.main.async {
            guard model.messages.last?.id == last else { return }
            withAnimation(CaptroMotion.feedChromeAnimation(reduceMotion: reduceMotion)) {
              proxy.scrollTo("chat-bottom", anchor: .bottom)
            }
          }
        }
        .overlay(alignment: .bottom) {
          if hasNewMessages && !isViewingLatestMessage {
            Button {
              withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo("chat-bottom", anchor: .bottom) }
              hasNewMessages = false
            } label: {
              Label("New messages", systemImage: "arrow.down").font(.footnote.weight(.medium))
                .padding(.horizontal, 14).frame(minHeight: 44).background(MIRATheme.Color.surface, in: Capsule())
            }.tint(MIRATheme.Color.forest).padding(.bottom, 8)
          }
        }
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if model.canCompose { composerContainer }
    }
    .background(ChatRoomPalette.background)
    .miraScreenEnter(.push)
    .toolbar(.hidden, for: .navigationBar)
    .toolbar(.hidden, for: .tabBar)
    .onAppear {
      isVisible = true
      model.viewport.updateOrder(model.messages.map(\.id)); model.viewport.setActive(true)
    }
    .onDisappear { isVisible = false; model.viewport.setActive(false) }
    .task(id: scenePhase == .active && isVisible) {
      guard scenePhase == .active, isVisible else { return }
      await model.pollMessagesWhileActive()
    }
    .task(id: scenePhase == .active && isVisible) {
      guard scenePhase == .active, isVisible else { return }
      await model.pollPresence()
    }
    .miraActionModal(isPresented: $showProfileOptions, onDismissed: {
      if queuedProfileReport {
        queuedProfileReport = false
        presentProfileReport()
      }
    }) { dismissOptions in
      ChatProfileOptionsSheet(
        isGroup: model.isGroup,
        onReport: {
          queuedProfileReport = true
          dismissOptions()
        },
        onBlock: {
          dismissOptions()
          Task { _ = await model.blockPeer() }
        }
      )
    }
    .miraBottomSheet(
      isPresented: $isReportSheetPresented,
      preferredHeightFraction: 0.78,
      maxHeight: 700,
      onDismissed: {
        reportTarget = nil
        reportMessage = nil
      }
    ) { dismissReport in
      if let reportTarget {
        MIRAReportSheet(
          target: reportTarget,
          api: model.api,
          onSubmitted: { result in handleReportResult(result) },
          onClose: dismissReport
        )
      } else {
        Color.clear
      }
    }
    .navigationDestination(item: $linkedListing) { listing in
      CaptroClubPostDestination(id: listing.postId, api: model.api)
    }
    .sheet(isPresented: $showSharePostPicker) {
      ClubPostShareSheet(api: model.api, userId: model.currentUserId) { post in
        showSharePostPicker = false
        if model.valid { model.sharedPostDraft = post }
      }
    }
    .sheet(isPresented: $showGroupMembers) {
      ClubMembersSheet(members: model.groupInfo?.members ?? [], api: model.api)
    }
    .alert("Pinned message", isPresented: $showPinnedMessage) {
      Button("Done", role: .cancel) {}
    } message: {
      Text(model.groupInfo?.pinnedMessage ?? "")
    }
    .sheet(isPresented: $showActivityDetails) {
      if let activity = model.groupInfo?.activity {
        NavigationStack {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              Text(activity.title).font(.title2.bold())
              if let subtitle = activity.subtitle { Text(subtitle) }
              if let detail = activity.detail { Text(detail).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
          }
          .background(MIRATheme.Color.appBackground)
          .navigationTitle("Club activity")
          .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
      }
    }
    .photosPicker(isPresented: $showMediaPicker, selection: $pickerItems, maxSelectionCount: nil,
                  selectionBehavior: .ordered, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
    .onChange(of: pickerItems) { _, selected in
      guard !selected.isEmpty else { return }
      pickerItems = []
      Task { await model.stageSelections(selected) }
    }
  }

  private var clubContextHeader: some View {
    VStack(spacing: 0) {
      chatHeader
      if let pinned = model.groupInfo?.pinnedMessage, !pinned.isEmpty {
        ClubPinnedMessageRow(message: pinned) { showPinnedMessage = true }
        MIRAHairline(color: ChatRoomPalette.hairline)
      }
    }
    .background(ChatRoomPalette.background)
  }

  private var chatHeader: some View {
    VStack(spacing: 0) {
      headerControls
      if let notice = model.syncNotice {
        Button { Task { await model.retryRefresh() } } label: {
          Text(notice.hasPrefix("Offline") ? notice : "Reconnecting…")
            .miraText(.metadata).foregroundStyle(MIRATheme.Color.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint("Retry message updates")
        .accessibilityIdentifier("chat.sync.status")
      }
    }
    .background(ChatRoomPalette.composer)
    .overlay(alignment: .bottom) { MIRAHairline(color: ChatRoomPalette.hairline) }
  }

  private var headerControls: some View {
    HStack(spacing: 10) {
      Button {
        CaptroHaptics.light()
        dismiss()
      } label: {
        Image(systemName: "chevron.left")
          .font(.system(size: 19, weight: .semibold))
          .foregroundStyle(MIRATheme.Color.textPrimary)
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .buttonStyle(.miraPress)
      .accessibilityLabel("Back")

      RemoteAvatar(url: peerAvatarURL, size: 36)

      chatHeading
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)

      Menu {
        if model.isGroup {
          Button("Members", systemImage: "person.2") { showGroupMembers = true }
          if model.groupInfo?.activity != nil {
            Button("Club activity", systemImage: "calendar") { showActivityDetails = true }
          }
        }
        Button("Conversation options", systemImage: "ellipsis") { showProfileOptions = true }
      } label: {
        Image(systemName: "ellipsis")
          .font(.system(size: 19, weight: .heavy))
          .foregroundStyle(MIRATheme.Color.textSecondary)
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .buttonStyle(.miraPress)
      .accessibilityLabel("Chat options")
      .zIndex(2)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 2)
  }

  private var chatHeading: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).miraText(.rowTitle).foregroundStyle(MIRATheme.Color.textPrimary)
        .lineLimit(2).truncationMode(.tail)
      if let statusText {
        Text(statusText).miraText(.metadata).foregroundStyle(MIRATheme.Color.textSecondary).lineLimit(1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
  }

  private var statusText: String? {
    if model.isGroup { return "group chat" }
    if model.presence?.isTyping == true { return "typing..." }
    if model.presence?.isOnline == true { return "online" }
    return nil
  }

  private func presentProfileReport() {
    guard let peerId = model.peerId, !peerId.isEmpty else { return }
    CaptroHaptics.medium()
    reportMessage = nil
    reportTarget = MIRAReportTarget(
      targetType: "profile",
      targetId: peerId,
      ownerUserId: peerId,
      title: "Report profile",
      subtitle: title
    )
    DispatchQueue.main.async {
      withAnimation(CaptroMotion.bottomSheetAnimation(reduceMotion: reduceMotion)) {
        isReportSheetPresented = true
      }
    }
  }

  private func presentReport(for message: MIRAMessage) {
    CaptroHaptics.medium()
    reportMessage = message
    reportTarget = MIRAReportTarget(
      targetType: "message",
      targetId: message.id,
      ownerUserId: message.senderId,
      title: "Report message",
      subtitle: message.content?.isEmpty == false ? message.content : "Media message"
    )
    DispatchQueue.main.async {
      withAnimation(CaptroMotion.bottomSheetAnimation(reduceMotion: reduceMotion)) {
        isReportSheetPresented = true
      }
    }
  }

  private func handleReportResult(_ result: MIRAReportResult) {
    if result.blocked, let peerId = model.peerId {
      model.removeMessages(byUserId: peerId)
    } else if result.hidden, let reportMessage {
      model.deleteForMe(reportMessage)
    }
  }

  private var peerAvatarURL: String? {
    let messageAvatar = model.messages
      .first { !isOutgoing($0) }?
      .profileImage?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if let messageAvatar, !messageAvatar.isEmpty {
      return messageAvatar
    }
    let initial = initialAvatarURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return initial.isEmpty ? nil : initial
  }

  private var chatSkeleton: some View {
    VStack(spacing: MIRATheme.Space.md) {
      ForEach(0..<5, id: \.self) { index in
        HStack {
          if index.isMultiple(of: 2) { Spacer(minLength: 72) }
          RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(MIRATheme.Color.surfaceSoft)
            .frame(maxWidth: index.isMultiple(of: 2) ? 190 : 245).frame(height: 42)
          if !index.isMultiple(of: 2) { Spacer(minLength: 72) }
        }
      }
    }
    .redacted(reason: .placeholder)
    .padding(.top, MIRATheme.Space.xl)
  }

  @ViewBuilder
  private func messageBubble(_ message: MIRAMessage, startsRun: Bool) -> some View {
    if model.isGroup {
      clubMessageBubble(message, startsRun: startsRun)
    } else {
      directMessageBubble(message)
    }
  }

  private func clubMessageBubble(_ message: MIRAMessage, startsRun: Bool) -> some View {
    let outgoing = isOutgoing(message)
    let sender = model.groupInfo?.members?.first { $0.id == message.senderId }
    return HStack(alignment: .top, spacing: 2) {
      if startsRun {
        NavigationLink(destination: UserProfileNativeView(userId: message.senderId ?? "", api: model.api)) {
          RemoteAvatar(url: message.profileImage ?? sender?.profileImage, size: 32)
            .frame(width: 44, height: 44, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(message.senderId == nil)
      } else { Color.clear.frame(width: 44, height: 1).accessibilityHidden(true) }
      VStack(alignment: .leading, spacing: 5) {
        if startsRun {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(outgoing ? "You" : (message.fullName ?? message.username ?? sender?.displayName ?? "Member"))
              .font(.caption.weight(.semibold))
              .foregroundStyle(MIRATheme.Color.textPrimary)
            if let role = sender?.role, role == "owner" || role == "admin" {
              Text(role == "owner" ? "HOST" : "MOD")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(MIRATheme.Color.textMuted)
            }
            Text(clubMessageTime(message.createdAt))
              .font(.caption2)
              .foregroundStyle(MIRATheme.Color.textMuted)
          }
        }
        if let link = clubMessageLinkURL(message.content) {
          ClubChatLinkMessage(url: link, api: model.api)
        } else {
          MessageBubbleContent(
            message: message,
            outgoing: outgoing,
            maxWidth: min(UIScreen.main.bounds.width - 80, 420),
            timestamp: nil,
            editorial: true
          )
        }
        if message.status == "failed" {
          Text("Failed to send · long press to retry")
            .font(.caption2)
            .foregroundStyle(MIRATheme.Color.textError)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .contextMenu {
      if let content = message.content, !content.isEmpty {
        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = content }
      }
      if outgoing && message.status?.lowercased() == "failed" {
        Button("Retry", systemImage: "arrow.clockwise") { Task { await model.retry(message) } }
      }
      if !outgoing {
        Button("Report", systemImage: "flag") { presentReport(for: message) }
        if let senderId = message.senderId {
          Button(role: .destructive) {
            Task { await model.blockUser(senderId) }
          } label: {
            Label("Block user", systemImage: "hand.raised")
          }
        }
      }
      Button("Hide for me", systemImage: "eye.slash") { model.deleteForMe(message) }
    }
  }

  private func startsMessageRun(_ message: MIRAMessage, after previous: MIRAMessage) -> Bool {
    previous.senderId != message.senderId
      || conversationSortDate(message).timeIntervalSince(conversationSortDate(previous)) > 300
  }

  private func clubMessageLinkURL(_ content: String?) -> URL? {
    guard let content = content?.trimmingCharacters(in: .whitespacesAndNewlines),
          !content.contains(where: \.isWhitespace),
          let url = URL(string: content),
          let scheme = url.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          url.host != nil else { return nil }
    return url
  }

  private func clubMessageTime(_ value: String?) -> String {
    guard let value, let date = ISO8601DateFormatter().date(from: value) else { return "" }
    return DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
  }

  private func directMessageBubble(_ message: MIRAMessage) -> some View {
    let outgoing = isOutgoing(message)
    return HStack(alignment: .bottom, spacing: 0) {
      if outgoing { Spacer(minLength: 68) }
      VStack(alignment: outgoing ? .trailing : .leading, spacing: 6) {
        MessageBubbleContent(
          message: message,
          outgoing: outgoing,
          maxWidth: bubbleMaxWidth,
          timestamp: statusText(for: message, outgoing: outgoing),
          editorial: false,
          openListing: { linkedListing = $0 }
        )
      }
      .frame(maxWidth: bubbleMaxWidth, alignment: outgoing ? .trailing : .leading)
      if !outgoing { Spacer(minLength: 68) }
    }
    .contextMenu {
      if outgoing, message.status?.lowercased() == "failed" {
        Button { Task { await model.retry(message) } } label: {
          Label("Retry", systemImage: "arrow.clockwise")
        }
      }
      if !outgoing {
        Button(role: .destructive) { presentReport(for: message) } label: {
          Label("Report message", systemImage: "flag")
        }
        Button(role: .destructive) { Task { _ = await model.blockPeer() } } label: {
          Label("Block user", systemImage: "hand.raised")
        }
      }
      Button(role: .destructive) { model.deleteForMe(message) } label: {
        Label("Delete for me", systemImage: "trash")
      }
    }
  }
  private var bubbleMaxWidth: CGFloat {
    min(UIScreen.main.bounds.width * 0.72, 296)
  }

  private func conversationMessageAge(_ value: String) -> String {
    guard let date = ISO8601DateFormatter().date(from: value) else { return "" }
    let minutes = max(0, Int(Date().timeIntervalSince(date) / 60))
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours)h" }
    let days = hours / 24
    if days < 7 { return "\(days)d" }
    return "\(max(1, days / 7))w"
  }

  private func isOutgoing(_ message: MIRAMessage) -> Bool {
    if !model.currentUserId.isEmpty {
      return message.senderId == model.currentUserId
    }
    if let peerId = model.peerId {
      return message.senderId != peerId
    }
    return false
  }

  private var loadEarlierControl: some View {
    Button {
      Task { await model.loadOlderMessagesIfNeeded() }
    } label: {
      HStack(spacing: 8) {
        if model.isLoadingOlder {
          ProgressView()
            .scaleEffect(0.75)
        }
        Text(model.isLoadingOlder ? "Loading earlier messages…" :
               (model.earlierLoadFailed ? "Retry loading earlier messages" : "Load earlier messages"))
          .font(.caption.weight(.semibold))
      }
      .foregroundStyle(MIRATheme.Color.textSecondary)
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(MIRATheme.Color.surfaceSoft)
      .clipShape(Capsule())
      .frame(minHeight: 44).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(model.isLoadingOlder)
    .onAppear {
      guard !model.earlierLoadFailed, model.messages.count >= 35 else { return }
      Task { await model.loadOlderMessagesIfNeeded() }
    }
  }

  private func statusText(for message: MIRAMessage, outgoing: Bool) -> String? {
    guard outgoing else { return nil }
    switch message.status?.lowercased() {
    case "sending":
      return message.uploadStatus == "uploading" ? "uploading" : "sending"
    case "failed":
      return "failed · hold to retry"
    case "delivered":
      return "delivered"
    case "read":
      return "read"
    case "sent":
      return "sent"
    default:
      return nil
    }
  }

  private var composerContainer: some View {
    VStack(spacing: 0) {
      if let error = model.attachmentError ?? (model.messages.isEmpty ? nil : model.errorMessage) {
        Text(error)
          .font(.footnote)
          .foregroundStyle(MIRATheme.Color.textError)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, MIRATheme.Space.md)
          .padding(.top, MIRATheme.Space.xs)
          .padding(.bottom, MIRATheme.Space.xs)
          .background(ChatRoomPalette.composer)
      }
      composer
    }
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 4) {
      if model.isPreparingAttachments || model.isUploading {
        ProgressView(model.isPreparingAttachments ? "Preparing attachments…" : "Sending…")
          .font(.footnote).padding(.horizontal, 16)
      }
      if !model.attachments.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(model.attachments) { attachment in
              ZStack(alignment: .topTrailing) {
                ZStack {
                  if let image = attachment.preview {
                    Image(uiImage: image).resizable().scaledToFill()
                  } else {
                    Image(systemName: attachment.isVideo ? "film" : "photo")
                  }
                  if attachment.isVideo, attachment.preview != nil {
                    Image(systemName: "play.circle.fill").foregroundStyle(.white, .black)
                  }
                }
                .frame(width: 68, height: 68).clipped()
                .accessibilityLabel(attachment.isVideo ? "Selected video" : "Selected photo")
                Button { model.removeAttachment(attachment.id) } label: {
                  Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black)
                    .frame(width: 44, height: 44, alignment: .topTrailing)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Remove attachment")
              }
            }
          }.padding(.horizontal, 16)
        }.disabled(model.isSubmittingDraft)
      }
      if let post = model.sharedPostDraft {
        HStack {
          Image(systemName: "square.on.square")
          Text(post.titleText.isEmpty ? "Captro post" : post.titleText).lineLimit(2)
          Button { model.sharedPostDraft = nil } label: {
            Image(systemName: "xmark").frame(width: 44, height: 44)
          }
          .accessibilityLabel("Remove shared post")
        }.padding(.horizontal, 16).disabled(model.isSubmittingDraft)
      }
      HStack(spacing: 8) {
        Group {
          if model.isGroup {
            Menu {
              Button("Photos & Videos", systemImage: "photo.on.rectangle") { showMediaPicker = true }
              Button("Captro post", systemImage: "square.on.square") { showSharePostPicker = true }
            } label: { attachmentIcon }
          } else {
            Button { showMediaPicker = true } label: { attachmentIcon }
          }
        }
        .buttonStyle(.plain).disabled(model.composerBusy)
        .accessibilityLabel("Add attachment")

        TextField(model.isGroup ? "Message the club…" : "Message", text: $model.draft, axis: .vertical)
          .lineLimit(1...4).miraText(.body).foregroundStyle(MIRATheme.Color.textPrimary)
          .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 44)
          .overlay { RoundedRectangle(cornerRadius: 22).stroke(ChatRoomPalette.hairline, lineWidth: 1) }
          .disabled(model.isSubmittingDraft)
          .onChange(of: model.draft) { _, value in model.updateTyping(!value.isEmpty) }

        if model.hasDraft {
          Button {
            CaptroHaptics.light()
            Task { await model.sendDraft() }
          } label: {
            Image(systemName: "arrow.up")
              .font(.system(size: 15, weight: .bold))
              .foregroundStyle(MIRATheme.Color.onPrimary)
              .frame(width: 44, height: 44).background(ChatRoomPalette.accent, in: Circle())
          }
          .buttonStyle(.miraPress).disabled(model.composerBusy)
          .accessibilityLabel(model.isSubmittingDraft ? "Sending message" : "Send message")
        }
      }
      .padding(.horizontal, 12).padding(.vertical, 4)
    }
    .background(ChatRoomPalette.composer)
  }

  private var attachmentIcon: some View {
    Image(systemName: "plus").font(.system(size: 22))
      .foregroundStyle(MIRATheme.Color.textSecondary)
      .frame(width: 44, height: 44).contentShape(Rectangle())
  }

}

private struct ChatProfileOptionsSheet: View {
  let isGroup: Bool
  let onReport: () -> Void
  let onBlock: () -> Void

  var body: some View {
    MIRAActionModalCard {
      if !isGroup {
        MIRAActionModalButton(
          title: "Block",
          systemImage: "nosign",
          isDestructive: true,
          staggerIndex: 0,
          action: onBlock
        )

        MIRAActionModalButton(
          title: "Report",
          systemImage: "exclamationmark.triangle",
          staggerIndex: 1,
          action: onReport
        )
      } else {
        MIRAActionModalPillLabel(
          title: "Group chat",
          systemImage: "person.3.fill"
        )
          .opacity(0.72)
      }
    }
  }
}

private struct ChatProfileOptionRow: View {
  let title: String
  let subtitle: String
  let systemImage: String
  let tint: Color

  var body: some View {
    HStack(spacing: MIRATheme.Space.md) {
      Image(systemName: systemImage)
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(tint)
        .frame(width: 38, height: 38)
        .background(tint.opacity(0.10))
        .clipShape(Circle())

      VStack(alignment: .leading, spacing: 3) {
        Text(title)
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(MIRATheme.Color.textPrimary)
        Text(subtitle)
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(MIRATheme.Color.textSecondary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      Image(systemName: "chevron.right")
        .font(.system(size: 12, weight: .bold))
        .foregroundStyle(MIRATheme.Color.textMuted)
    }
    .padding(.horizontal, MIRATheme.Space.lg)
    .frame(minHeight: 58)
    .contentShape(Rectangle())
  }
}

private struct MessageBubbleContent: View {
  let message: MIRAMessage
  let outgoing: Bool
  let maxWidth: CGFloat
  let timestamp: String?
  let editorial: Bool
  var openListing: ((CaptroInterestContext) -> Void)? = nil
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @State private var isVideoPlaying = false
  @State private var measuredRatio: CGFloat?

  var body: some View {
    VStack(alignment: outgoing && !editorial ? .trailing : .leading, spacing: hasLargeMedia ? 6 : 5) {
      if let mediaUrl = message.mediaUrl, !mediaUrl.isEmpty {
        mediaContent(url: mediaUrl)
      }
      if let listing = message.interest, listing.isValid, let openListing {
        Button { openListing(listing) } label: {
          HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "link").font(.caption).accessibilityHidden(true)
            Text(listing.title).font(.subheadline.weight(.semibold)).underline()
              .multilineTextAlignment(.leading)
          }
          .foregroundStyle(bubbleTextColor)
          .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the original post")
        .accessibilityIdentifier("chat.interest.post")
        bubbleText(listing.message)
        if let sample = listing.workSample {
          Button { openListing(sample) } label: {
            Label("View work sample", systemImage: "link").font(.subheadline).foregroundStyle(bubbleTextColor)
              .frame(minHeight: 44)
          }.buttonStyle(.plain)
        }
      } else if let content = normalizedText {
        bubbleText(content)
      }
      if let timestamp, !timestamp.isEmpty {
        Text(timestamp)
          .miraText(.metadata)
          .foregroundStyle(outgoing && !hasLargeMedia ? ChatRoomPalette.outgoingTimestamp : ChatRoomPalette.incomingTimestamp)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, hasLargeMedia ? 0 : 1)
      }
    }
    .padding(.horizontal, hasLargeMedia ? 0 : 12)
    .padding(.vertical, hasLargeMedia ? 0 : 8)
    .fixedSize(horizontal: false, vertical: true)
    .background {
      if !hasLargeMedia {
        RoundedRectangle(cornerRadius: editorial ? 10 : 16, style: .continuous)
          .fill(outgoing ? ChatRoomPalette.outgoingBubble : ChatRoomPalette.incomingBubble)
      }
    }
  }

  private var hasLargeMedia: Bool {
    guard let url = message.mediaUrl, !url.isEmpty else { return false }
    return !["file", "voice", "audio"].contains(message.mediaType?.lowercased() ?? "")
  }

  private var normalizedText: String? {
    if let content = message.content?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty {
      return content
    }
    return nil
  }

  private var bubbleTextColor: Color {
    outgoing && !hasLargeMedia ? MIRATheme.Color.onPrimary : MIRATheme.Color.textPrimary
  }

  private func bubbleText(_ content: String) -> some View {
    Text(content)
      .miraText(.body)
      .foregroundStyle(bubbleTextColor)
      .multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var mediaRatio: CGFloat {
    if let width = message.width, let height = message.height, width > 0, height > 0 {
      return CGFloat(height) / CGFloat(width)
    }
    return measuredRatio ?? 1
  }

  @ViewBuilder
  private func mediaContent(url: String) -> some View {
    let type = message.mediaType?.lowercased() ?? ""
    let mediaWidth = min(maxWidth, 260, 320 / mediaRatio)
    let isVideo = type == "video" || url.isVideoURL
    if type == "file" {
      fileCard
    } else if type == "voice" || type == "audio" {
      Text("Legacy voice message")
        .font(.footnote).foregroundStyle(bubbleTextColor)
        .padding(12)
    } else {
      ZStack {
        RemoteMediaView(
          url: url,
          isVideo: isVideo,
          placeholderURL: isVideo ? (message.posterUrl ?? message.thumbnailUrl) : (message.thumbnailUrl ?? message.posterUrl),
          shouldPlay: isVideo && isVideoPlaying && scenePhase == .active,
          maxPixelSize: 900,
          showsVideoPlaceholderIcon: false,
          placeholderColor: .clear,
          plainBackground: true,
          onMediaFailure: { if isVideo { isVideoPlaying = false } },
          onMeasuredRatio: { ratio in
            if ratio.isFinite, ratio > 0, measuredRatio != ratio { measuredRatio = ratio }
          }
        )
        .allowsHitTesting(false)

        if isVideo && !isVideoPlaying {
          Image(systemName: "play.fill")
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 54, height: 54)
            .background(.black.opacity(0.48), in: Circle())
            .allowsHitTesting(false)
        }
      }
        .frame(width: mediaWidth, height: mediaWidth * mediaRatio)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .onTapGesture {
          guard isVideo else { return }
          toggleVideoPlayback()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isVideo ? (isVideoPlaying ? "Pause video message" : "Play video message") : "Image message")
        .accessibilityAddTraits(isVideo ? .isButton : .isImage)
        .onChange(of: scenePhase) { _, phase in
          if phase != .active { isVideoPlaying = false }
        }
        .onChange(of: url) { _, _ in
          isVideoPlaying = false
          measuredRatio = nil
        }
        .onDisappear {
          isVideoPlaying = false
        }
    }
  }

  private func toggleVideoPlayback() {
    CaptroHaptics.light()
    MIRAApplePerformanceLogger.event(isVideoPlaying ? "chat_video_pause" : "chat_video_prepare")
    withAnimation(CaptroMotion.smallMenuAnimation(reduceMotion: reduceMotion)) {
      isVideoPlaying.toggle()
    }
  }

  private var fileCard: some View {
    HStack(spacing: 10) {
      Image(systemName: "doc.fill")
        .font(.body.weight(.semibold))
        .foregroundStyle(bubbleTextColor)
        .frame(width: 34, height: 34)
        .background((outgoing ? MIRATheme.Color.onPrimary : MIRATheme.Color.textPrimary).opacity(0.12))
        .clipShape(Circle())
      VStack(alignment: .leading, spacing: 3) {
        Text(message.fileName?.isEmpty == false ? message.fileName! : "File")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(bubbleTextColor)
          .lineLimit(1)
        if let fileSize = message.fileSize, fileSize > 0 {
          Text(ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file))
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(outgoing ? ChatRoomPalette.outgoingTimestamp : MIRATheme.Color.textSecondary)
        }
      }
    }
    .padding(.vertical, 4)
  }
}

private extension Array where Element == MIRAMessage {
  func sortedForConversation() -> [MIRAMessage] {
    sorted { lhs, rhs in
      if let lhsSequence = lhs.serverSequence, let rhsSequence = rhs.serverSequence, lhsSequence != rhsSequence {
        return lhsSequence < rhsSequence
      }
      let left = conversationSortDate(lhs)
      let right = conversationSortDate(rhs)
      if left == right {
        return lhs.id < rhs.id
      }
      return left < right
    }
  }
}

private func conversationSortDate(_ message: MIRAMessage) -> Date {
  let status = message.status?.lowercased() ?? ""
  let shouldUseLocalDate = message.id.hasPrefix("local-") || status == "sending" || status == "failed"
  if shouldUseLocalDate, let localCreatedAt = message.localCreatedAt {
    return conversationDateValue(localCreatedAt)
  }
  if let createdAt = message.createdAt {
    return conversationDateValue(createdAt)
  }
  if let localCreatedAt = message.localCreatedAt {
    return conversationDateValue(localCreatedAt)
  }
  return .distantPast
}

private func conversationDateValue(_ value: String) -> Date {
  if let date = ISO8601DateFormatter.miraConversation.date(from: value) { return date }
  if let date = ISO8601DateFormatter.miraConversationPlain.date(from: value) { return date }
  return .distantPast
}

private extension ISO8601DateFormatter {
  static let miraConversation: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  static let miraConversationPlain: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()
}
