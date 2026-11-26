import Foundation
import CryptoKit

enum CaptroChatOperation {
  static func accepting(_ sent: MIRAMessage, localID: String, in rows: [MIRAMessage]) -> [MIRAMessage] {
    let original = rows.first { $0.id == localID }
    let retained = rows.filter { $0.id != localID && $0.id != sent.id }
    return retained + [sent.updating(localCreatedAt: original?.localCreatedAt ?? original?.createdAt)]
  }
  static func canonicalID(_ message: MIRAMessage) -> String {
    guard message.id.hasPrefix("local-"), let sender = message.senderId, !sender.isEmpty,
          let target = message.groupId ?? message.receiverId else { return message.id }
    let text = ["captro-chat-v1", sender, message.groupId == nil ? "direct" : "group", target, message.id.lowercased()].joined(separator: "\0")
    return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}

enum CaptroHiddenMessages {
  static func key(account: String, kind: ConversationNativeKind) -> String {
    let thread: String
    switch kind { case .direct(let id): thread = "direct.\(id)"; case .group(let id): thread = "group.\(id)" }
    return "captro.chat.hidden.v1.\(account).\(thread)"
  }
  static func hide(_ id: String, account: String, kind: ConversationNativeKind, defaults: UserDefaults = .standard) {
    guard !account.isEmpty else { return }
    let key = key(account: account, kind: kind)
    var ids = Set(defaults.stringArray(forKey: key) ?? [])
    ids.insert(id)
    defaults.set(ids.sorted(), forKey: key)
  }
  static func visible(_ rows: [MIRAMessage], account: String, kind: ConversationNativeKind, defaults: UserDefaults = .standard) -> [MIRAMessage] {
    let ids = Set(defaults.stringArray(forKey: key(account: account, kind: kind)) ?? [])
    return rows.filter { !ids.contains($0.id) && !ids.contains(CaptroChatOperation.canonicalID($0)) }
  }
}

public struct MIRAChatThreadSnapshot: Codable, Hashable {
  public let messages: [MIRAMessage]
  public let lastSyncedAt: String?
  public let lastServerSequence: Int?
  public let hasOlderRemote: Bool
  public let savedAt: String
}

public struct MIRAChatConversationsSnapshot: Codable, Hashable {
  public let conversations: [MIRAConversation]
  public let lastSyncedAt: String?
  public let savedAt: String
}

public struct MIRAChatMediaDownloadSettings: Codable, Hashable {
  public var autoDownloadImagesOnWiFi: Bool
  public var autoDownloadVideosOnWiFi: Bool
  public var autoDownloadFilesOnWiFi: Bool
  public var useCellularForMediaDownloads: Bool

  public static let defaults = MIRAChatMediaDownloadSettings(
    autoDownloadImagesOnWiFi: true,
    autoDownloadVideosOnWiFi: false,
    autoDownloadFilesOnWiFi: false,
    useCellularForMediaDownloads: false
  )
}

actor MIRAChatLocalStore {
  static let shared = MIRAChatLocalStore()

  private let maxThreadMessages = 320
  private let cacheMaxAge: TimeInterval = 60 * 60 * 24 * 90

  func loadConversations(userId: String) async -> MIRAChatConversationsSnapshot? {
    await MIRALocalJSONCache.load(
      MIRAChatConversationsSnapshot.self,
      key: conversationsKey(userId: userId),
      maxAge: cacheMaxAge
    )
  }

  func saveConversations(_ conversations: [MIRAConversation], userId: String) async {
    let snapshot = MIRAChatConversationsSnapshot(
      conversations: conversations,
      lastSyncedAt: nowISO(),
      savedAt: nowISO()
    )
    await MIRALocalJSONCache.save(snapshot, key: conversationsKey(userId: userId))
  }

  func loadThread(kind: ConversationNativeKind, currentUserId: String, limit: Int = 50) async -> MIRAChatThreadSnapshot? {
    guard let snapshot = await MIRALocalJSONCache.load(
      MIRAChatThreadSnapshot.self,
      key: threadKey(kind: kind, currentUserId: currentUserId),
      maxAge: cacheMaxAge
    ) else { return nil }

    let sorted = sortedMessages(snapshot.messages)
    let visible = limit > 0 ? Array(sorted.suffix(limit)) : sorted
    return MIRAChatThreadSnapshot(
      messages: visible,
      lastSyncedAt: snapshot.lastSyncedAt,
      lastServerSequence: snapshot.lastServerSequence,
      hasOlderRemote: snapshot.hasOlderRemote || sorted.count > visible.count,
      savedAt: snapshot.savedAt
    )
  }

  func saveThread(
    kind: ConversationNativeKind,
    currentUserId: String,
    messages: [MIRAMessage],
    lastSyncedAt: String?,
    lastServerSequence: Int?,
    hasOlderRemote: Bool,
    expectedScopeIdentifier: String? = nil
  ) async {
    let owner = expectedScopeIdentifier ?? MIRALocalJSONCache.currentScopeIdentifier
    guard owner == MIRALocalJSONCache.currentScopeIdentifier else { return }
    let sorted = sortedMessages(dedupedMessages(messages))
    let trimmed = Array(sorted.suffix(maxThreadMessages))
    let latestCursor = lastSyncedAt ?? latestRemoteCursor(in: trimmed)
    let snapshot = MIRAChatThreadSnapshot(
      messages: trimmed,
      lastSyncedAt: latestCursor,
      lastServerSequence: lastServerSequence ?? trimmed.compactMap(\.serverSequence).max(),
      hasOlderRemote: hasOlderRemote || sorted.count > trimmed.count,
      savedAt: nowISO()
    )
    await MIRALocalJSONCache.save(snapshot, key: threadKey(kind: kind, currentUserId: currentUserId), expectedScopeIdentifier: owner)
  }

  func merge(_ existing: [MIRAMessage], with incoming: [MIRAMessage]) -> [MIRAMessage] {
    sortedMessages(dedupedMessages(existing + incoming))
  }

  // The server returns the latest 50 rows. Keep older cached history only
  // when a full page proves there may be more; remove deleted recent rows.
  func reconcileRecent(_ existing: [MIRAMessage], with serverRows: [MIRAMessage], pageLimit: Int = 50) -> [MIRAMessage] {
    let oldestServerDate = serverRows.compactMap(\.createdAt).map(dateValue).min()
    let retained = existing.filter { message in
      if message.id.hasPrefix("local-") { return true }
      guard serverRows.count >= pageLimit,
            let oldestServerDate,
            let createdAt = message.createdAt else { return false }
      return dateValue(createdAt) < oldestServerDate
    }
    return sortedMessages(dedupedMessages(retained + serverRows))
  }

  func removeThread(kind: ConversationNativeKind, currentUserId: String, expectedScopeIdentifier: String? = nil) async {
    await MIRALocalJSONCache.remove(key: threadKey(kind: kind, currentUserId: currentUserId), expectedScopeIdentifier: expectedScopeIdentifier)
  }

  func loadDownloadSettings() async -> MIRAChatMediaDownloadSettings {
    await MIRALocalJSONCache.load(
      MIRAChatMediaDownloadSettings.self,
      key: "native.chat.media.download.settings.v1",
      maxAge: cacheMaxAge
    ) ?? .defaults
  }

  func saveDownloadSettings(_ settings: MIRAChatMediaDownloadSettings) async {
    await MIRALocalJSONCache.save(settings, key: "native.chat.media.download.settings.v1")
  }

  func storeOutgoingMedia(data: Data, fileName: String) async -> URL? {
    await Task.detached(priority: .utility) {
      guard let directory = chatMediaDirectory() else { return nil }
      let safeName = fileName
        .replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: ":", with: "-")
      let url = directory.appendingPathComponent("\(UUID().uuidString)-\(safeName)")
      do {
        try data.write(to: url, options: [.atomic])
        return url
      } catch {
        return nil
      }
    }.value
  }

  private func conversationsKey(userId: String) -> String {
    "native.chat.conversations.local.v1.\(userId.isEmpty ? "anonymous" : userId)"
  }

  private func threadKey(kind: ConversationNativeKind, currentUserId: String) -> String {
    switch kind {
    case let .direct(peerId):
      return "native.chat.thread.local.v1.\(currentUserId.isEmpty ? "anonymous" : currentUserId).direct.\(peerId)"
    case let .group(groupId):
      return "native.chat.thread.local.v1.\(currentUserId.isEmpty ? "anonymous" : currentUserId).group.\(groupId)"
    }
  }

  private func latestRemoteCursor(in messages: [MIRAMessage]) -> String? {
    messages
      .filter { !($0.id.hasPrefix("local-")) }
      .compactMap(\.createdAt)
      .max { lhs, rhs in dateValue(lhs) < dateValue(rhs) }
  }

  private func dedupedMessages(_ messages: [MIRAMessage]) -> [MIRAMessage] {
    var byId: [String: MIRAMessage] = [:]
    for message in messages {
      let key = CaptroChatOperation.canonicalID(message)
      if let existing = byId[key] {
        // Canonical server acceptance wins over an older failed local bubble.
        if !existing.id.hasPrefix("local-") && message.id.hasPrefix("local-") { continue }
        byId[key] = message.updating(localCreatedAt: existing.localCreatedAt)
      } else {
        byId[key] = message
      }
    }
    return Array(byId.values)
  }

  private func sortedMessages(_ messages: [MIRAMessage]) -> [MIRAMessage] {
    messages.sorted { lhs, rhs in
      if let lhsSequence = lhs.serverSequence, let rhsSequence = rhs.serverSequence, lhsSequence != rhsSequence {
        return lhsSequence < rhsSequence
      }
      let left = sortDate(lhs)
      let right = sortDate(rhs)
      if left == right {
        return lhs.id < rhs.id
      }
      return left < right
    }
  }

  private func sortDate(_ message: MIRAMessage) -> Date {
    let status = message.status?.lowercased() ?? ""
    let shouldUseLocalDate = message.id.hasPrefix("local-") || status == "sending" || status == "failed"
    if shouldUseLocalDate, let localCreatedAt = message.localCreatedAt {
      return dateValue(localCreatedAt)
    }
    if let createdAt = message.createdAt {
      return dateValue(createdAt)
    }
    if let localCreatedAt = message.localCreatedAt {
      return dateValue(localCreatedAt)
    }
    return .distantPast
  }

  private func dateValue(_ value: String) -> Date {
    if let date = ISO8601DateFormatter.miraChatFractional.date(from: value) { return date }
    if let date = ISO8601DateFormatter.miraChat.date(from: value) { return date }
    return .distantPast
  }

  private func nowISO() -> String {
    ISO8601DateFormatter.miraChatFractional.string(from: Date())
  }
}

private extension ISO8601DateFormatter {
  static let miraChat: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()

  static let miraChatFractional: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
}

private func chatMediaDirectory() -> URL? {
  guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
  let directory = caches.appendingPathComponent("MIRAChatMedia", isDirectory: true)
  if !FileManager.default.fileExists(atPath: directory.path) {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  return directory
}
