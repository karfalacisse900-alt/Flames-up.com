import AVFoundation
import CoreLocation
import MapKit
import PhotosUI
import SwiftUI
import UIKit

@MainActor
final class NotificationNativeModel: ObservableObject {
  @Published var notifications: [MIRANotification] = []
  @Published var isLoading = false
  @Published var errorMessage: String?
  let api: MIRAAPIClient
  private var isFetching = false
  private var scope = ""
  private var lastSuccess = Date.distantPast

  init(api: MIRAAPIClient) {
    self.api = api
  }

  func load(force: Bool = false) async {
    let owner = api.presentationScope
    if scope != owner {
      scope = owner; notifications = []; lastSuccess = .distantPast; isFetching = false; errorMessage = nil
    }
    guard !isFetching, force || Date().timeIntervalSince(lastSuccess) >= 30 else { return }
    isFetching = true
    defer { if scope == owner { isFetching = false; isLoading = false } }
    if notifications.isEmpty, let cached = await MIRAAppCacheStore.shared.loadNotifications() {
      guard owner == api.presentationScope else { return }
      notifications = cached
    }
    guard owner == api.presentationScope else { return }
    isLoading = notifications.isEmpty
    do {
      let fresh: [MIRANotification] = try await api.getFresh("/notifications?limit=60")
      guard owner == api.presentationScope else { return }
      if notifications != fresh {
        notifications = fresh
      }
      await MIRAAppCacheStore.shared.saveNotifications(fresh)
      errorMessage = nil
      lastSuccess = Date()
    } catch {
      guard owner == api.presentationScope else { return }
      errorMessage = notifications.isEmpty ? "Notifications could not load." : "Could not refresh. Showing saved notifications."
    }
  }

  func markOpened(_ id: String) async {
    let owner = api.presentationScope
    guard scope == owner else { return }
    do {
      let _: EmptyResponse = try await api.post("/notifications/mark-read", body: ReadBody(ids: [id]))
      guard scope == owner, owner == api.presentationScope else { return }
      notifications = notifications.map { $0.id == id ? $0.updatingRead(true) : $0 }
      await MIRAAppCacheStore.shared.saveNotifications(notifications)
    } catch { errorMessage = "Opened, but read status couldn’t be saved. Refresh to retry." }
  }
  private struct ReadBody: Encodable { let ids: [String] }
}

public struct NotificationNativeView: View {
  @StateObject private var model: NotificationNativeModel
  @State private var target: CaptroNotificationTarget?
  @State private var targetPost: MIRAPost?
  @State private var currentUserID = ""
  @State private var opening = false
  @State private var notice: String?

  public init(api: MIRAAPIClient) {
    _model = StateObject(wrappedValue: NotificationNativeModel(api: api))
  }

  public var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if model.isLoading && model.notifications.isEmpty {
          ForEach(0..<6, id: \.self) { _ in notificationSkeleton }
        } else if let error = model.errorMessage, model.notifications.isEmpty {
          MIRAEmptyState(title: "Couldn't load notifications", message: error, systemImage: "wifi.exclamationmark")
          MIRAPrimaryButton("Try again") { Task { await model.load() } }
        } else if model.notifications.isEmpty {
          MIRAEmptyState(title: "No notifications yet", message: "Likes, replies, follows, and activity will appear here.", systemImage: "bell")
        } else {
          ForEach(model.notifications) { item in
            Button { Task { await open(item) } } label: { notificationRow(item) }
              .buttonStyle(.plain).disabled(opening)
            Divider().padding(.leading, 64)
          }
          if let error = model.errorMessage { Text(error).font(.footnote) }
        }
      }
    }
    .background(MIRATheme.Color.appBackground)
    .miraScreenEnter(.push)
    .navigationTitle("Notifications")
    .miraNavigationSurface()
    .miraHideTabBarOnAppear()
    .task { await model.load(force: true) }
    .refreshable { await model.load(force: true) }
    .onReceive(NotificationCenter.default.publisher(for: .captroAlertsChanged)) { _ in
      Task { await model.load(force: true) }
    }
    .navigationDestination(item: $target) { destination in
      switch destination {
      case .nearby(let id): CaptroNoticeDetail(id: id, api: model.api)
      case .post: if let targetPost { DiscoverPostDetailNativeView(post: targetPost, api: model.api) }
      case .profile(let id): UserProfileNativeView(userId: id, api: model.api)
      case .direct(let id): ConversationNativeView(peerId: id, title: "Conversation", api: model.api, currentUserId: currentUserID)
      case .group(let id): ConversationNativeView(groupId: id, title: "Conversation", api: model.api, currentUserId: currentUserID)
      }
    }
    .alert("Activity", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
      Button("OK", role: .cancel) { notice = nil }
    } message: { Text(notice ?? "") }
  }

  @MainActor private func open(_ item: MIRANotification) async {
    guard !opening else { return }; opening = true; defer { opening = false }
    let owner = model.api.presentationScope
    guard let destination = CaptroNotificationTarget.resolve(item) else {
      notice = item.body ?? "This activity has no available destination."
      await model.markOpened(item.id)
      return
    }
    do {
      switch destination {
      case .nearby: break
      case .post(let id): targetPost = try await model.api.get("/posts/\(id)")
      case .profile(let id): let _: MIRAUser = try await model.api.get("/users/\(id)")
      case .direct, .group:
        let me: MIRAUser = try await model.api.get("/auth/me"); currentUserID = me.id
      }
      guard model.api.presentationScope == owner else { return }
      target = destination
      if case .nearby = destination { return }
      await model.markOpened(item.id)
    } catch { notice = "This activity couldn’t be opened. It may be unavailable, or your connection needs to recover. Try again." }
  }

  private func notificationRow(_ item: MIRANotification) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: icon(for: item.type))
        .font(.system(size: 16, weight: .medium))
        .foregroundStyle(MIRATheme.Color.forest)
        .frame(width: 36, height: 36)
        .background(MIRATheme.Color.forestSoft)
        .clipShape(Circle())
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(item.title ?? "New activity")
            .font(.subheadline.weight(item.isRead?.value == false ? .semibold : .medium))
            .foregroundStyle(MIRATheme.Color.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
          if let created = CaptroStoryExpiry.date(item.createdAt) {
            Text(created, style: .relative)
              .font(.caption2)
              .foregroundStyle(MIRATheme.Color.textMuted)
              .fixedSize()
          }
        }
        if let body = item.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
          Text(body)
            .font(.subheadline)
            .foregroundStyle(MIRATheme.Color.textSecondary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      if item.isRead?.value == false {
        Circle().fill(MIRATheme.Color.accent).frame(width: 7, height: 7).padding(.top, 6)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 13)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .background(item.isRead?.value == false ? MIRATheme.Color.forestSoft.opacity(0.22) : .clear)
  }

  private var notificationSkeleton: some View {
    HStack(spacing: 12) {
      Circle().fill(MIRATheme.Color.surfaceSoft).frame(width: 36, height: 36)
      VStack(alignment: .leading, spacing: 8) {
        RoundedRectangle(cornerRadius: 6).fill(MIRATheme.Color.surfaceSoft).frame(width: 180, height: 14)
        RoundedRectangle(cornerRadius: 6).fill(MIRATheme.Color.surfaceSoft).frame(width: 250, height: 12)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 13)
    .redacted(reason: .placeholder)
  }

  private func icon(for type: String?) -> String {
    switch type {
    case "like": return "heart.fill"
    case "comment", "comment_reply": return "bubble.left.fill"
    case "follow": return "person.badge.plus"
    case "message": return "message.fill"
    case "coin_gift": return "gift.fill"
    case "new_post": return "sparkles"
    default: return "bell.fill"
    }
  }
}

@MainActor
final class LibraryNativeModel: ObservableObject {
  enum Section: String, CaseIterable, Identifiable, Hashable {
    case inspiration = "Inspiration"
    case outfits = "Outfits"
    case places = "Places"
    case food = "Food"
    case photos = "Photos"
    case videos = "Videos"
    case liked = "Liked"

    var id: String { rawValue }

    var systemImage: String {
      switch self {
      case .inspiration: return "lightbulb"
      case .outfits: return "tshirt"
      case .places: return "mappin.and.ellipse"
      case .food: return "fork.knife"
      case .photos: return "photo.on.rectangle"
      case .videos: return "play.rectangle"
      case .liked: return "heart"
      }
    }

    var collectionName: String? {
      self == .liked ? nil : rawValue
    }
  }

  @Published var selectedSection: Section = .inspiration
  @Published var posts: [MIRAPost] = []
  @Published var collectionCounts: [String: Int] = [:]
  @Published var isLoading = false
  @Published var errorMessage: String?
  let api: MIRAAPIClient
  private var postsBySection: [Section: [MIRAPost]] = [:]
  private let countsCacheKey = "native.library.counts.v3.cache_first"

  init(api: MIRAAPIClient) {
    self.api = api
  }

  func load(force: Bool = false) async {
    await loadCollectionCounts()
    await loadSelectedSection(force: force)
  }

  func select(_ section: Section) async {
    guard selectedSection != section || posts.isEmpty else { return }
    selectedSection = section
    if let cached = postsBySection[section] {
      posts = cached
      errorMessage = nil
      return
    }
    await loadSelectedSection(force: false)
  }

  private func loadSelectedSection(force: Bool) async {
    if let cached = postsBySection[selectedSection], !force {
      posts = cached
      errorMessage = nil
      return
    }
    if !force, let cached: [MIRAPost] = await MIRALocalJSONCache.load([MIRAPost].self, key: sectionCacheKey(selectedSection), maxAge: 60 * 60 * 24 * 30) {
      let hydrated = await MIRAPostEngagementSync.apply(to: cached)
      posts = hydrated
      postsBySection[selectedSection] = hydrated
      errorMessage = nil
    }
    isLoading = true
    defer { isLoading = false }
    do {
      let loaded: [MIRAPost]
      if selectedSection == .liked {
        loaded = try await api.get("/library/liked")
      } else if let collectionName = selectedSection.collectionName {
        let encoded = collectionName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? collectionName
        loaded = try await api.get("/library/saved?collection=\(encoded)")
      } else {
        loaded = []
      }
      let hydrated = await MIRAPostEngagementSync.apply(to: loaded)
      posts = hydrated
      postsBySection[selectedSection] = hydrated
      await MIRALocalJSONCache.save(hydrated, key: sectionCacheKey(selectedSection))
      errorMessage = nil
    } catch {
      if posts.isEmpty {
        errorMessage = "Could not load this library section."
      }
    }
  }

  private func loadCollectionCounts() async {
    if collectionCounts.isEmpty, let cached: [String: Int] = await MIRALocalJSONCache.load([String: Int].self, key: countsCacheKey, maxAge: 60 * 60 * 24 * 30) {
      collectionCounts = cached
    }
    guard let collections: [MIRALibraryCollection] = try? await api.get("/library/collections") else { return }
    var counts: [String: Int] = [:]
    for item in collections {
      let name = item.collection ?? item.name ?? ""
      guard !name.isEmpty else { continue }
      counts[name] = item.count ?? 0
    }
    collectionCounts = counts
    await MIRALocalJSONCache.save(counts, key: countsCacheKey)
  }

  func count(for section: Section) -> Int {
    guard let collectionName = section.collectionName else { return 0 }
    return collectionCounts[collectionName] ?? 0
  }

  func applyEngagementUpdate(_ update: MIRAPostEngagementUpdate) async {
    func apply(to values: [MIRAPost], in section: Section) -> [MIRAPost] {
      values.compactMap { post in
        guard post.id == update.postId else { return post }
        if section == .liked, update.liked == false { return nil }
        if section.collectionName != nil, update.saved == false { return nil }
        return post.updating(
          liked: update.liked,
          likesCount: update.likesCount,
          commentsCount: update.commentsCount,
          saved: update.saved,
          savesCount: update.savesCount
        )
      }
    }

    for section in postsBySection.keys {
      postsBySection[section] = apply(to: postsBySection[section] ?? [], in: section)
    }

    posts = apply(to: posts, in: selectedSection)
    if let collectionName = selectedSection.collectionName, update.saved == false {
      collectionCounts[collectionName] = max(0, (collectionCounts[collectionName] ?? 1) - 1)
      await MIRALocalJSONCache.save(collectionCounts, key: countsCacheKey)
    }
    await MIRALocalJSONCache.save(posts, key: sectionCacheKey(selectedSection))
  }

  private func sectionCacheKey(_ section: Section) -> String {
    "native.library.section.v3.cache_first.\(section.rawValue.lowercased())"
  }
}

public struct LibraryNativeView: View {
  @StateObject private var model: LibraryNativeModel
  @State private var queuedCommentReport: MIRAComment?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var singlePhotoPreviewPost: MIRAPost?
  @State private var isSinglePhotoPreviewPresented = false
  @State private var reportTarget: MIRAReportTarget?
  @State private var isReportSheetPresented = false

  public init(api: MIRAAPIClient) {
    _model = StateObject(wrappedValue: LibraryNativeModel(api: api))
  }

  public var body: some View {
    ScrollView(showsIndicators: false) {
      VStack(alignment: .leading, spacing: MIRATheme.Space.lg) {
        libraryIntro
        sectionRail

        if let errorMessage = model.errorMessage {
          libraryErrorBanner(errorMessage)
            .padding(.horizontal, MIRATheme.Space.md)
        }

        if model.isLoading && model.posts.isEmpty {
          librarySkeleton
        } else if model.posts.isEmpty {
          MIRAEmptyState(
            title: "Nothing saved here yet",
            message: emptyMessage,
            systemImage: model.selectedSection.systemImage
          )
          .padding(.horizontal, MIRATheme.Space.md)
        } else {
          postGrid(posts: model.posts)
        }
      }
      .padding(.top, MIRATheme.Space.md)
      .padding(.bottom, MIRATheme.Space.xxl)
    }
    .background(MIRATheme.Color.appBackground)
    .miraScrollFeel(.feed)
    .miraScreenEnter(.push)
    .navigationTitle("Bookmarks")
    .navigationBarTitleDisplayMode(.inline)
    .miraHideTabBarOnAppear()
    .task { await model.load() }
    .onReceive(NotificationCenter.default.publisher(for: .miraPostEngagementDidChange)) { notification in
      guard let update = MIRAPostEngagementSync.update(from: notification) else { return }
      Task { await model.applyEngagementUpdate(update) }
    }
    .miraBottomSheet(
      isPresented: $isSinglePhotoPreviewPresented,
      preferredHeightFraction: 0.78,
      maxHeight: 720,
      onDismissed: {
        singlePhotoPreviewPost = nil
        if let comment = queuedCommentReport {
          queuedCommentReport = nil
          presentReport(for: comment)
        }
      }
    ) { dismissPreview in
      if let post = singlePhotoPreviewPost {
        DiscoverSinglePhotoPreviewSheet(
          post: post,
          api: model.api,
          onReportComment: { comment in
            queuedCommentReport = comment
            dismissPreview()
          }
        )
      } else {
        Color.clear
      }
    }
    .miraBottomSheet(
      isPresented: $isReportSheetPresented,
      preferredHeightFraction: 0.72,
      maxHeight: 640,
      onDismissed: { reportTarget = nil }
    ) { dismissReport in
      if let reportTarget {
        MIRAReportSheet(
          target: reportTarget,
          api: model.api,
          onSubmitted: { _ in },
          onClose: dismissReport
        )
      } else {
        Color.clear
      }
    }
  }

  private var libraryIntro: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text("Bookmarks")
        .font(.system(size: 26, weight: .bold))
        .foregroundStyle(MIRATheme.Color.textPrimary)
      Text("Saved posts organized by what inspired you.")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(MIRATheme.Color.textMuted)
    }
    .padding(.horizontal, MIRATheme.Space.md)
  }

  private var sectionRail: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: MIRATheme.Space.sm) {
        ForEach(LibraryNativeModel.Section.allCases) { section in
          let isSelected = model.selectedSection == section
          Button {
            Task { await model.select(section) }
          } label: {
            HStack(spacing: 8) {
              Image(systemName: section.systemImage)
                .font(.system(size: 14, weight: .semibold))
              Text(section.rawValue)
                .font(.system(size: 14, weight: .semibold))
              if section != .liked {
                Text("\(model.count(for: section))")
                  .font(.system(size: 11, weight: .bold))
                  .foregroundStyle(isSelected ? .white.opacity(0.78) : MIRATheme.Color.textMuted)
              }
            }
            .foregroundStyle(isSelected ? .white : MIRATheme.Color.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(isSelected ? MIRATheme.Color.forest : MIRATheme.Color.surfaceRaised)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(isSelected ? Color.clear : MIRATheme.Color.hairline, lineWidth: 1))
          }
          .buttonStyle(.miraPress)
        }
      }
      .padding(.horizontal, MIRATheme.Space.md)
    }
  }

  private func libraryErrorBanner(_ message: String) -> some View {
    Text(message)
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(.red)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(MIRATheme.Space.md)
      .background(Color.red.opacity(0.08))
      .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private func postGrid(posts: [MIRAPost]) -> some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10), count: 2), spacing: 10) {
      ForEach(posts) { post in
        libraryPostTile(post)
      }
    }
    .padding(.horizontal, MIRATheme.Space.md)
  }

  private func libraryPostTile(_ post: MIRAPost) -> some View {
    Group {
      if miraShouldOpenSinglePhotoPreview(post) {
        Button {
          openSinglePhotoPreview(post)
        } label: {
          libraryPostTileContent(post)
        }
        .buttonStyle(.plain)
      } else {
        NavigationLink(destination: DiscoverPostDetailNativeView(post: post, api: model.api).miraHideTabBarOnAppear()) {
          libraryPostTileContent(post)
        }
        .buttonStyle(.plain)
      }
    }
  }

  private func libraryPostTileContent(_ post: MIRAPost) -> some View {
    ZStack(alignment: .bottomLeading) {
      MIRATheme.Color.mediaPlaceholder

      if let media = post.thumbnailMediaURLs.first ?? post.feedMediaURLs.first {
        RemoteMediaView(url: media, isVideo: media.isVideoURL)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .clipped()
      } else {
        ZStack {
          MIRATheme.Color.surfaceSoft
          Text(post.titleText)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(MIRATheme.Color.textSecondary)
            .lineLimit(4)
            .multilineTextAlignment(.leading)
            .padding(12)
        }
      }

      LinearGradient(colors: [.clear, .black.opacity(0.52)], startPoint: .center, endPoint: .bottom)
        .allowsHitTesting(false)

      Text(post.titleText)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white)
        .lineLimit(2)
        .padding(10)
        .shadow(radius: 4)
    }
    .aspectRatio(3.0 / 4.0, contentMode: .fit)
    .frame(maxWidth: .infinity)
    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(MIRATheme.Color.hairline, lineWidth: 1))
    .clipped()
  }

  private func openSinglePhotoPreview(_ post: MIRAPost) {
    CaptroHaptics.light()
    singlePhotoPreviewPost = post
    withAnimation(CaptroMotion.bottomSheetAnimation(reduceMotion: reduceMotion)) {
      isSinglePhotoPreviewPresented = true
    }
  }

  private func presentReport(for comment: MIRAComment) {
    reportTarget = MIRAReportTarget(
      targetType: "comment",
      targetId: comment.id,
      ownerUserId: comment.userId,
      title: "Report comment",
      subtitle: comment.text
    )
    DispatchQueue.main.async {
      withAnimation(CaptroMotion.bottomSheetAnimation(reduceMotion: reduceMotion)) {
        isReportSheetPresented = true
      }
    }
  }

  private var librarySkeleton: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
      ForEach(0..<6, id: \.self) { _ in
        RoundedRectangle(cornerRadius: 18, style: .continuous)
          .fill(MIRATheme.Color.surfaceSoft)
          .aspectRatio(3.0 / 4.0, contentMode: .fit)
          .redacted(reason: .placeholder)
      }
    }
    .padding(.horizontal, MIRATheme.Space.md)
  }

  private var emptyMessage: String {
    if model.selectedSection == .liked {
      return "Posts you like will show here."
    }
    return "Tap save on a post and choose \(model.selectedSection.rawValue) to organize it here."
  }
}

@MainActor
final class SearchUsersNativeModel: ObservableObject {
  @Published var query = "" {
    didSet {
      users = []
      errorMessage = nil
      isLoading = query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }
  }
  @Published var users: [MIRAUser] = []
  @Published var isLoading = false
  @Published var errorMessage: String?
  let api: MIRAAPIClient

  init(api: MIRAAPIClient) {
    self.api = api
  }

  func search() async {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !Task.isCancelled else { return }
    guard trimmed.count >= 2 else {
      users = []
      isLoading = false
      return
    }
    isLoading = true
    errorMessage = nil
    let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? trimmed
    do {
      let result: [MIRAUser] = try await api.get("/users/search/\(encoded)")
      guard !Task.isCancelled, trimmed == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
      users = result
      isLoading = false
    } catch {
      guard !Task.isCancelled, trimmed == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
      isLoading = false
      errorMessage = "Couldn't search right now. Check your connection and try again."
    }
  }
}

public struct SearchUsersNativeView: View {
  @StateObject private var model: SearchUsersNativeModel
  @Environment(\.dismiss) private var dismiss

  public init(api: MIRAAPIClient) {
    _model = StateObject(wrappedValue: SearchUsersNativeModel(api: api))
  }

  public var body: some View {
    VStack(spacing: 0) {
      searchHeader

      List {
        if model.query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 {
          Text("Search people by name or username.")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(MIRATheme.Color.textMuted)
            .listRowBackground(MIRATheme.Color.appBackground)
        } else if model.isLoading && model.users.isEmpty {
          HStack {
            ProgressView()
            Text("Searching...")
              .font(.system(size: 14, weight: .medium))
              .foregroundStyle(MIRATheme.Color.textMuted)
          }
          .listRowBackground(MIRATheme.Color.appBackground)
        } else if let error = model.errorMessage {
          VStack(alignment: .leading, spacing: 12) {
            Text(error).font(.subheadline)
            Button("Try again") { Task { await model.search() } }
              .frame(minHeight: 44)
          }
          .listRowBackground(MIRATheme.Color.appBackground)
        } else if model.users.isEmpty {
          Text("No people found.")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(MIRATheme.Color.textMuted)
            .listRowBackground(MIRATheme.Color.appBackground)
        } else {
          ForEach(model.users) { user in
            NavigationLink(destination: UserProfileNativeView(userId: user.id, api: model.api)) {
              HStack(spacing: MIRATheme.Space.md) {
                RemoteAvatar(url: user.profileImage, size: 44)
                VStack(alignment: .leading) {
                  Text(user.displayName).font(.system(size: 16, weight: .semibold))
                  if let bio = user.bio, !bio.isEmpty {
                    Text(bio).font(.system(size: 13)).foregroundStyle(MIRATheme.Color.textMuted).lineLimit(1)
                  }
                }
              }
            }
            .buttonStyle(.plain)
            .listRowBackground(MIRATheme.Color.surface)
          }
        }
      }
      .scrollContentBackground(.hidden)
    }
    .background(MIRATheme.Color.appBackground)
    .miraScreenEnter(.push)
    .navigationBarBackButtonHidden(true)
    .toolbar(.hidden, for: .navigationBar)
    .miraHideTabBarOnAppear()
    .task(id: model.query) {
      do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
      await model.search()
    }
  }

  private var searchHeader: some View {
    HStack(spacing: MIRATheme.Space.sm) {
      Button { dismiss() } label: {
        Image(systemName: "chevron.left")
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(MIRATheme.Color.textPrimary)
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.miraPress)

      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(MIRATheme.Color.textMuted)
        TextField("Search people", text: $model.query)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .font(.body)
        if !model.query.isEmpty {
          Button {
            model.query = ""
            model.users = []
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(.system(size: 16, weight: .semibold))
              .foregroundStyle(MIRATheme.Color.textMuted)
              .frame(width: 44, height: 44)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Clear search")
        }
      }
      .padding(.horizontal, 14)
      .frame(minHeight: 48)
      .background(MIRATheme.Color.surfaceRaised)
      .clipShape(Capsule())
      .overlay(Capsule().stroke(MIRATheme.Color.hairline, lineWidth: 1))
    }
    .padding(.horizontal, MIRATheme.Space.md)
    .padding(.vertical, MIRATheme.Space.sm)
    .background(MIRATheme.Color.surface)
    .overlay(alignment: .bottom) {
      Rectangle().fill(MIRATheme.Color.hairline).frame(height: 0.5)
    }
  }
}

private struct MIRAEditorPresentation: Identifiable {
  let id = UUID()
  let media: MIRAPickedMedia
  var replacementIndex: Int?
  var returnsToCamera = false
}

private enum PostDetailSheet: Identifiable, Equatable {
  case location
  case city
  case people
  case tags
  case music
  case aiAssist

  var id: String {
    switch self {
    case .location: return "location"
    case .city: return "city"
    case .people: return "people"
    case .tags: return "tags"
    case .music: return "music"
    case .aiAssist: return "aiAssist"
    }
  }
}

private enum PostDetailsFocusField: Hashable {
  case title
  case caption
}

private let postComposerDiscoverCategories = [
  "photography",
  "outdoors",
  "art",
  "nightlife",
  "outfits",
  "events"
]

private struct MIRABroadDisplayLocation: Codable, Hashable {
  var city: String?
  var region: String?
  var country: String?
  var label: String?
  var source: String = "none"
  var visibility: String = "hidden"

  var hasVisibleLabel: Bool {
    let clean = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return visibility != "hidden" && !clean.isEmpty
  }
}

private struct MIRABroadLocationReverseResponse: Decodable {
  let location: MIRABroadLocationSearchResult?
}

private struct MIRABroadLocationSearchResponse: Decodable {
  let locations: [MIRABroadLocationSearchResult]
}

private struct MIRABroadLocationSearchResult: Decodable, Identifiable, Hashable {
  let city: String?
  let region: String?
  let country: String?
  let label: String?
  let displayLocationLabel: String?
  let displayLocationSource: String?

  var id: String {
    [resolvedLabel, city, region, country].compactMap { $0 }.joined(separator: "-")
  }

  var resolvedLabel: String {
    let explicit = (displayLocationLabel ?? label)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !explicit.isEmpty { return explicit }
    return [city, region, country]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: ", ")
  }

  var displayLocation: MIRABroadDisplayLocation {
    MIRABroadDisplayLocation(
      city: city,
      region: region,
      country: country,
      label: resolvedLabel,
      source: displayLocationSource ?? "mapbox_reverse_geocode",
      visibility: "public"
    )
  }
}

extension MIRAExactPostPlace {
  init(mapItem: MKMapItem) {
    let placemark = mapItem.placemark
    let coordinate = placemark.coordinate
    let name = (mapItem.name ?? placemark.name ?? placemark.title ?? "Place")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let addressParts = [
      [placemark.subThoroughfare, placemark.thoroughfare].compactMap { $0 }.joined(separator: " "),
      placemark.locality,
      placemark.administrativeArea,
      placemark.country
    ]
      .map { $0?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
      .filter { !$0.isEmpty }
    let address = addressParts.joined(separator: ", ")
    let providerIdBase = [
      name,
      placemark.locality ?? "",
      String(format: "%.5f", coordinate.latitude),
      String(format: "%.5f", coordinate.longitude)
    ]
      .joined(separator: "-")
      .lowercased()
      .replacingOccurrences(of: #"[^a-z0-9_.-]+"#, with: "-", options: .regularExpression)
    self.init(
      providerPlaceId: "apple-mapkit-\(providerIdBase)",
      name: name.isEmpty ? "Place" : name,
      formattedAddress: address.isEmpty ? nil : address,
      latitude: CLLocationCoordinate2DIsValid(coordinate) ? coordinate.latitude : nil,
      longitude: CLLocationCoordinate2DIsValid(coordinate) ? coordinate.longitude : nil,
      category: mapItem.pointOfInterestCategory?.rawValue,
      city: placemark.locality,
      region: placemark.administrativeArea,
      country: placemark.country
    )
    timeZoneID = (mapItem.timeZone ?? placemark.timeZone)?.identifier
    neighborhood = placemark.subLocality
  }

  init(snapshot: MIRADraftPlaceSnapshot) {
    self.init(
      provider: snapshot.provider,
      providerPlaceId: snapshot.providerPlaceId,
      name: snapshot.name,
      formattedAddress: snapshot.formattedAddress,
      latitude: snapshot.latitude,
      longitude: snapshot.longitude,
      category: snapshot.category,
      city: snapshot.city,
      region: snapshot.region,
      country: snapshot.country
    )
    timeZoneID = snapshot.timeZoneID
  }
}

@MainActor
private final class MIRABroadLocationResolver: NSObject, ObservableObject, CLLocationManagerDelegate {
  @Published var isResolving = false
  private let manager = CLLocationManager()
  private var continuation: CheckedContinuation<CLLocation?, Never>?

  override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
  }

  func resolveCurrentLocation() async -> CLLocation? {
    guard !isResolving else { return nil }
    isResolving = true
    return await withCheckedContinuation { continuation in
      self.continuation = continuation
      Task { [weak self] in
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        await self?.finish(nil)
      }
      switch manager.authorizationStatus {
      case .notDetermined:
        manager.requestWhenInUseAuthorization()
      case .authorizedAlways, .authorizedWhenInUse:
        manager.requestLocation()
      case .denied, .restricted:
        finish(nil)
      @unknown default:
        finish(nil)
      }
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard continuation != nil else { return }
    switch manager.authorizationStatus {
    case .authorizedAlways, .authorizedWhenInUse:
      manager.requestLocation()
    case .denied, .restricted:
      finish(nil)
    case .notDetermined:
      break
    @unknown default:
      finish(nil)
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    finish(locations.last)
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    finish(nil)
  }

  private func finish(_ location: CLLocation?) {
    guard let continuation else { return }
    self.continuation = nil
    isResolving = false
    continuation.resume(returning: location)
  }
}

public struct CreatePostNativeView: View {
  let api: MIRAAPIClient
  private let onClose: (() -> Void)?
  private let activityType: String?
  private let onCreated: ((MIRAPost) -> Void)?
  @State private var showingAccess = false
  @State private var showingMore = false
  private let initialMedia: MIRAPickedMedia?
  private let initialAdditionalMedia: [MIRAPickedMedia]
  private let initialCaption: String?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @State private var draft = CaptroCompositionDraft()
  @ScaledMetric(relativeTo: .body) private var writingSize: CGFloat = 18
  @State private var writingFocused = false
  private enum Presentation: Equatable, Identifiable {
    case audience, time, media, camera, framing
    case detail(PostDetailSheet)
    var id: String {
      switch self {
      case .detail(let detail): return "detail-\(detail.id)"
      default: return String(describing: self)
      }
    }
  }
  @State private var presentation: Presentation?
  @State private var writingMediaIndex = 0
  @State private var pendingTime = Date()
  @State private var creationCapabilities: CaptroCreationCapabilities?
  @State private var editedAudience = false
  @State private var initialAudience = CaptroCompositionAudience.everyone
  @State private var restoredComposition = false
  @State private var mediaSnapshotDirty = false
  @State private var draftSaveTask: Task<Void, Never>?
  @State private var isClosing = false
  @StateObject private var broadLocationResolver = MIRABroadLocationResolver()
  private var title: String {
    get { draft.title }
    nonmutating set { draft.title = newValue }
  }
  private var bodyText: String {
    get { draft.bodyText }
    nonmutating set { draft.bodyText = newValue }
  }
  private var mediaItems: [MIRAPickedMedia] {
    get { draft.mediaItems }
    nonmutating set {
      guard activityType == nil else { draft.mediaItems = newValue; return }
      let ratio = newValue.first?.postFraming?.displayAspectRatio
      draft.mediaItems = newValue.map { item in
        var item = item
        item.postFraming = item.postFraming?.homeFrame(albumRatio: ratio)
        return item
      }
    }
  }
  @State private var pickerItems: [PhotosPickerItem] = []
  @State private var pendingFramingItems: [MIRAPickedMedia] = []
  @State private var composerUser: MIRAUser?
  private var hasSelectedStamp: Bool {
    get { draft.hasSelectedStamp }
    nonmutating set { draft.hasSelectedStamp = newValue }
  }
  private var momentType: String {
    get { draft.momentType }
    nonmutating set { draft.momentType = newValue }
  }
  @State private var isPosting = false
  @State private var postStage = "Preparing post"
  @State private var postUploadFraction: Double?
  @State private var activeUploadIndex: Int?
  @State private var showDiscardConfirmation = false
  @State private var postUploader: MIRAMediaUploadService?
  private var postRequestID: String {
    get { draft.requestID }
    nonmutating set { draft.requestID = newValue }
  }
  @State private var isLoadingMedia = false
  @State private var errorMessage: String?
  private var activePostDetailSheet: PostDetailSheet? {
    get { if case .detail(let detail) = presentation { return detail }; return nil }
    nonmutating set { if let newValue { openPresentation(.detail(newValue)) } else if activePostDetailSheet != nil { presentation = nil } }
  }
  private var selectedStampKind: CaptroStampKind {
    get { draft.selectedStampKind }
    nonmutating set { draft.selectedStampKind = newValue }
  }
  private var eventDraft: CaptroEventDraft {
    get { draft.eventDraft }
    nonmutating set { draft.eventDraft = newValue }
  }
  private var commerceDraft: CaptroCommerceDraft {
    get { draft.commerceDraft }
    nonmutating set { draft.commerceDraft = newValue }
  }
  private var postResponse: CaptroPostResponseDraft? {
    get { draft.postResponse }
    nonmutating set { draft.postResponse = newValue }
  }
  private var selectedPlace: MIRAExactPostPlace? {
    get { draft.selectedPlace }
    nonmutating set { draft.selectedPlace = newValue }
  }
  @State private var broadLocation = MIRABroadDisplayLocation()
  @State private var showBroadLocation = false
  @State private var broadLocationError: String?
  @State private var hasLoadedBroadLocation = false
  @State private var loadingCapabilities = false
  @State private var capabilitiesError: String?
  @State private var missingDraftMediaCount = 0
  @State private var showMissingDraftMedia = false
  @State private var taggedUsers: [MIRAUser] = []
  @State private var hashtags: [String] = []
  @State private var selectedAudioTrack: MIRAAudiusTrack?
  // Compatibility data only: older drafts keep their recording without exposing
  // a recorder, player, or upload route in the retired voice feature.
  @State private var legacyVoiceDraft: MIRAVoiceDraftSnapshot?
  @State private var selectedDiscoverCategory: String?
  @State private var postAssistResponse: MIRAPostAssistResponse?
  @State private var isGeneratingPostAssist = false
  @State private var postAssistError: String?
  @State private var hasRestoredPostDraft = false
  @State private var didApplyInitialCapture = false
  @State private var pendingInitialCapture: [MIRAPickedMedia] = []
  @State private var isRestoringPostDraft = false
  @State private var draftMediaSnapshots: [MIRAPostDraftMediaSnapshot] = []
  @State private var draftOriginalMediaSnapshots: [MIRAPostDraftMediaSnapshot] = []

  public init(api: MIRAAPIClient, initialMedia: MIRAPickedMedia? = nil, initialAdditionalMedia: [MIRAPickedMedia] = [], initialCaption: String? = nil, activityType: String? = nil, onCreated: ((MIRAPost) -> Void)? = nil, onClose: (() -> Void)? = nil) {
    self.api = api
    self.initialMedia = initialMedia
    self.initialAdditionalMedia = initialAdditionalMedia
    self.initialCaption = initialCaption
    self.onClose = onClose
    self.activityType = activityType == "event" ? "meetup" : activityType.flatMap { ["club", "event", "meetup", "deal"].contains($0) ? $0 : nil }
    self.onCreated = onCreated
    var composition = CaptroCompositionDraft()
    if let type = self.activityType, let kind = CaptroStampKind(rawValue: type) {
      composition.selectedStampKind = kind
      composition.hasSelectedStamp = true
      composition.commerceDraft.enabled = true
      composition.commerceDraft.configureDefaults(for: kind)
      composition.eventDraft.hasSchedule = kind == .meetup
      composition.eventDraft.hasEndTime = kind == .meetup
      composition.commerceDraft.hasExpiration = kind == .deal
      if composition.eventDraft.hasSchedule {
        composition.eventDraft.startsAt = Date().addingTimeInterval(86400)
        composition.eventDraft.endsAt = composition.eventDraft.startsAt.addingTimeInterval(3600)
      }
    }
    _draft = State(initialValue: composition)
  }

  public var body: some View {
    NavigationStack {
      composerSheetPage
        .navigationTitle(activityType == nil ? "" : "Create " + selectedStampKind.displayName.lowercased())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { compositionNavigation }
        .miraNavigationSurface()
    }
    .interactiveDismissDisabled(isPosting || hasUnsavedPost)
    .alert("Some draft attachments are unavailable", isPresented: $showMissingDraftMedia) {
      Button("Retry recovery") { Task { hasRestoredPostDraft = false; await restorePostDraftIfNeeded() } }
      Button("Remove missing attachments", role: .destructive) {
        missingDraftMediaCount = 0
        cacheComposerDraft(includeMedia: true)
      }
      Button("Keep draft", role: .cancel) { }
    } message: {
      Text("\(missingDraftMediaCount) attachment(s) could not be restored. Your saved draft is unchanged. Retry recovery or explicitly remove the missing attachments before publishing.")
    }
    .alert("Discard this post?", isPresented: $showDiscardConfirmation) {
      Button("Discard post", role: .destructive) { close() }
      Button("Keep editing", role: .cancel) { writingFocused = true }
    } message: {
      Text("Your text and selected media will be removed from this draft.")
    }
  }

  @ToolbarContentBuilder
  private var compositionNavigation: some ToolbarContent {
    if #available(iOS 26.0, *) {
      ToolbarItem(placement: .cancellationAction) { cancelCompositionButton }
        .sharedBackgroundVisibility(.hidden)
      ToolbarItem(placement: .confirmationAction) { createCompositionButton }
        .sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: .cancellationAction) { cancelCompositionButton }
      ToolbarItem(placement: .confirmationAction) { createCompositionButton }
    }
  }

  private var cancelCompositionButton: some View {
    Button {
      if hasUnsavedPost { showDiscardConfirmation = true } else { close() }
    } label: {
      Text("Cancel").font(.body).fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: 60, minHeight: 44).contentShape(Rectangle())
    }
    .buttonStyle(.plain).foregroundStyle(MIRATheme.Color.textSecondary)
    .disabled(isPosting)
  }

  private var createCompositionButton: some View {
    Button { Task { await submit() } } label: {
      Group {
        if isPosting { ProgressView().controlSize(.small) }
        else { Text(activityType == nil ? "Post" : "Publish").font(.body.weight(.semibold)) }
      }.fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: 60, minHeight: 44).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.horizontal, activityType == nil ? 6 : 0)
    .foregroundStyle(activityType == nil ? Color.white : MIRATheme.Color.forest)
    .background {
      if activityType == nil {
        Capsule().fill(canPost && !isLoadingMedia ? MIRATheme.Color.forest : Color.secondary.opacity(0.35)).frame(height: 34)
      }
    }
    .disabled(isPosting || isLoadingMedia || !canPost)
    .accessibilityIdentifier("composer.create")
  }

  private var composerLifecyclePage: some View {
    composerPage
    .toolbar(.visible, for: .navigationBar)
    .miraHideTabBarOnAppear()
    .navigationBarBackButtonHidden(true)
    .onAppear {
      MIRAPlaybackCoordinator.pauseAll(reason: "post_creation_open")
    }
    .task {
      await preparePostComposerForDisplay()
    }
    .onChange(of: pickerItems) { _, newItems in
      guard !newItems.isEmpty else { return }
      Task { await loadPickerItems(newItems) }
    }
  }

  private var composerPrimaryDraftObservedPage: some View {
    composerLifecyclePage
    .onChange(of: title) { _, _ in cacheComposerDraft() }
    .onChange(of: bodyText) { _, _ in cacheComposerDraft() }
    .onChange(of: mediaItems) { _, _ in cacheComposerDraft(includeMedia: true) }
    .onChange(of: videoClipLimit) { _, limit in
      guard !hasVideo || limit != nil else { return }
      if let track = selectedAudioTrack { selectedAudioTrack = track.adjustedForPost(videoSeconds: limit) }
    }
    .onChange(of: selectedPlace) { _, _ in cacheComposerDraft() }
    .onChange(of: selectedStampKind) { _, kind in
      if kind.commerceContentType != nil {
        commerceDraft.enabled = true
        commerceDraft.configureDefaults(for: kind)
      } else {
        commerceDraft.enabled = false
      }
      cacheComposerDraft()
    }
    .onChange(of: hasSelectedStamp) { _, _ in cacheComposerDraft() }
  }

  private var composerDraftObservedPage: some View {
    composerPrimaryDraftObservedPage
    .onChange(of: momentType) { _, _ in cacheComposerDraft() }
    .onChange(of: eventDraft) { _, _ in cacheComposerDraft() }
    .onChange(of: commerceDraft) { _, _ in cacheComposerDraft() }
    .onChange(of: postResponse) { _, _ in cacheComposerDraft() }
    .onChange(of: broadLocation) { _, _ in cacheComposerDraft() }
    .onChange(of: hashtags) { _, _ in cacheComposerDraft() }
    .onChange(of: selectedDiscoverCategory) { _, _ in cacheComposerDraft() }
    .onChange(of: selectedAudioTrack) { _, _ in cacheComposerDraft() }
    .onChange(of: showBroadLocation) { _, isOn in
      guard !isRestoringPostDraft else { return }
      cacheComposerDraft()
      guard isOn else { return }
      Task { await resolveCurrentBroadLocationForPost() }
    }
    .onChange(of: draft.intent) { _, _ in cacheComposerDraft() }
    .onChange(of: draft.audience) { _, _ in cacheComposerDraft() }
    .onChange(of: draft.time) { _, _ in cacheComposerDraft() }
    .onChange(of: scenePhase) { _, phase in
      handleComposerScenePhaseChange(phase)
    }
  }

  private var composerSheetPage: some View {
    composerDraftObservedPage
    .fullScreenCover(isPresented: presentationBinding(.framing), onDismiss: { pendingFramingItems = [] }) {
      CaptroPostFramingEditor(items: pendingFramingItems, selected: writingMediaIndex, coverMode: draft.isCover,
        onCommit: { selection, originals, cover in
          writingMediaIndex = selection
          for item in originals where !draft.originalMediaItems.contains(item) { draft.originalMediaItems.append(item) }
          if activityType == nil { draft.intent = cover ? .cover : .free }
        }, allowsCover: activityType == nil) { updated in
          mediaItems = updated
        }
    }
    .photosPicker(isPresented: presentationBinding(.media), selection: $pickerItems,
      maxSelectionCount: max(1, CaptroComposerMediaHandoff.maximumItems - mediaItems.count), selectionBehavior: .ordered,
      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
    .fullScreenCover(isPresented: presentationBinding(.camera)) {
      MIRAStoryLiveCameraView(captureMode: .photoAndVideo, showsMusicButton: false,
        showsGridOverlay: false, simpleCaptureUI: true, allowsMultiplePhotoCapture: true,
        maximumPhotoCount: max(1, CaptroComposerMediaHandoff.maximumItems - mediaItems.count),
        maximumVideoSeconds: maximumVideoSeconds,
        onCapture: { media in addCapturedMediaAndContinue(media); presentation = nil },
        onCancel: { presentation = nil },
        onGallerySelection: { media in addGalleryMedia(media); presentation = nil })
        .ignoresSafeArea()
    }
    .sheet(item: selectionPresentationBinding) { selection in
      let closeSheet: () -> Void = { activePostDetailSheet = nil }
      Group {
      switch selection {
      case .time: timePicker
      case .detail(.location):
        PostLocationPickerSheet(
          meetingSpot: draft.requiresMeetingSpot,
          selectedPlace: Binding(get: { draft.selectedPlace }, set: { draft.selectActivityPlace($0) }),
          onClose: closeSheet
        )
      case .detail(.city):
        PostBroadLocationPickerSheet(api: api, broadLocation: $broadLocation, showBroadLocation: $showBroadLocation, onClose: closeSheet)
      case .detail(.people):
        PostPeopleTagSheet(api: api, selectedUsers: $taggedUsers, onClose: closeSheet)
      case .detail(.tags):
        PostHashtagSheet(hashtags: $hashtags, onClose: closeSheet)
      case .detail(.music):
        MIRAAudiusMusicPickerSheet(api: api, selectedTrack: $selectedAudioTrack, onClose: closeSheet, homePost: true,
          video: previewVideo?.element, videoIndex: previewVideo.map { $0.offset + 1 })
      case .detail(.aiAssist):
        PostAIAssistSheet(
          response: postAssistResponse,
          isLoading: isGeneratingPostAssist,
          errorMessage: postAssistError,
          onGenerate: {
            Task { await generatePostAssist() }
          },
          onApplyHeadline: { suggestion in
            title = suggestion
            activePostDetailSheet = nil
          },
          onApplyCaption: { suggestion in
            bodyText = suggestion
            activePostDetailSheet = nil
          },
          onClose: closeSheet
        )
      default:
        Color.clear
      }
      }
      .presentationDragIndicator(.visible)
    }
  }

  private var composerPage: some View {
    mediaFirstPage
  }

  private var selectionPresentationBinding: Binding<Presentation?> {
    Binding(
      get: {
        switch presentation { case .time, .detail: return presentation; default: return nil }
      },
      set: { presentation = $0 }
    )
  }

  private func presentationBinding(_ target: Presentation) -> Binding<Bool> {
    Binding(get: { presentation == target }, set: { shown in
      if shown { openPresentation(target) } else if presentation == target { presentation = nil }
    })
  }
  private func openPresentation(_ target: Presentation) {
    writingFocused = false
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    presentation = target
  }
  private var mediaFirstPage: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if activityType == nil { homePostFields } else { activityFields }
        if !pendingInitialCapture.isEmpty {
          Text("Remove an item to make room for your capture.").font(.footnote)
          Button("Add capture") { retryInitialCapture() }
            .disabled(mediaItems.count >= CaptroComposerMediaHandoff.maximumItems)
        }
        if isLoadingMedia { ProgressView("Preparing media…") }
        if isPosting {
          HStack {
            if let postUploadFraction { ProgressView(value: postUploadFraction) }
            Text(postStage)
          }.font(.footnote).accessibilityAddTraits(.updatesFrequently)
        }
        if let errorMessage {
          Text(errorMessage).font(.footnote).foregroundStyle(.red)
            .accessibilityIdentifier("composer.error")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 16).padding(.vertical, 12)
    }
    .scrollDismissesKeyboard(.interactively)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if activityType == nil {
        VStack(alignment: .leading, spacing: 0) {
          audienceControl
          Divider()
          HStack(spacing: 0) {
            mediaTool("Gallery", "photo.on.rectangle", enabled: canAddMedia) { openPresentation(.media) }
            mediaTool("Camera", "camera", enabled: canAddMedia) { openPresentation(.camera) }
            mediaTool("Edit", "crop", enabled: !mediaItems.isEmpty && !isLoadingMedia) {
              pendingFramingItems = mediaItems
              openPresentation(.framing)
            }
            mediaTool("Add Music", "music.note", enabled: true) { activePostDetailSheet = .music }
              .accessibilityValue(selectedAudioTrack?.displayTitle ?? "")
          }
        }
        .padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
        .background(MIRATheme.Color.surface)
      }
    }
    .disabled(isPosting)
    .background(MIRATheme.Color.surface.ignoresSafeArea())
    .tint(MIRATheme.Color.forest)
  }

  private var canAddMedia: Bool {
    !isLoadingMedia && mediaItems.count < CaptroComposerMediaHandoff.maximumItems
  }

  private func mediaTool(_ name: String, _ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.body.weight(.medium)).frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).foregroundStyle(enabled ? MIRATheme.Color.forest : MIRATheme.Color.textMuted)
      .disabled(!enabled).accessibilityLabel(name).accessibilityIdentifier("composer." + name.lowercased())
  }

  private var audienceControl: some View {
    Button { openPresentation(.audience) } label: {
      HStack(spacing: 6) {
        Image(systemName: draft.audience.icon)
        Text(draft.audience.title)
      }.font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
    }
    .buttonStyle(.plain).foregroundStyle(MIRATheme.Color.forest)
    .accessibilityLabel("Audience, \(draft.audience.title)").accessibilityIdentifier("composer.audience")
    .popover(isPresented: presentationBinding(.audience), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) { audiencePicker }
  }

  @ViewBuilder private var homePostFields: some View {
    HStack(alignment: .top, spacing: 10) {
      RemoteAvatar(url: composerUser?.profileImage, size: 36).accessibilityHidden(true)
      ZStack(alignment: .topLeading) {
        if bodyText.isEmpty {
          Text("Write a caption…").font(.system(size: writingSize)).foregroundStyle(MIRATheme.Color.textMuted)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        CaptroCompositionTextView(text: $draft.bodyText, focused: $writingFocused,
          fontSize: writingSize, placeholder: "Write a caption…")
          .fixedSize(horizontal: false, vertical: true)
      }.padding(.top, 5)
    }
    if !mediaItems.isEmpty { composerPreview }
    if let track = selectedAudioTrack {
      HStack {
        Button { activePostDetailSheet = .music } label: {
          Label(track.displayTitle + " · " + track.displayArtist, systemImage: "music.note")
            .font(.subheadline).multilineTextAlignment(.leading)
        }.accessibilityHint("Change attached music")
        Button { selectedAudioTrack = nil } label: {
          Image(systemName: "xmark.circle").frame(width: 44, height: 44)
        }.accessibilityLabel("Remove attached music")
      }
      .buttonStyle(.plain)
      .captroSoundtrack(track: CaptroPostSoundtrack(track), api: api,
        active: composerCanPlay && !mediaItems.isEmpty && !hasVideo)
    }
    if let validation = draft.writingValidationMessage { fieldError(validation) }
    if legacyVoiceDraft != nil {
      Text("Your saved voice attachment is retained in the draft and cannot be published.").font(.footnote)
    }
  }

  private var previewVideo: (offset: Int, element: MIRAPickedMedia)? {
    mediaItems.enumerated().filter { $0.element.kind == .video }.max {
      ($0.element.sourceDimension?.durationSeconds ?? 0) < ($1.element.sourceDimension?.durationSeconds ?? 0)
    }
  }

  private var maximumVideoSeconds: Double {
    activityType == nil ? CaptroPostVideoLimits.homeMaxDurationSeconds : CaptroPostVideoLimits.maxDurationSeconds
  }

  private var hasVideo: Bool { mediaItems.contains { $0.kind == .video } }

  private var videoClipLimit: Int? {
    previewVideo?.element.sourceDimension?.durationSeconds.flatMap { $0 >= 1 ? Int($0.rounded(.down)) : nil }
  }

  private var composerCanPlay: Bool {
    scenePhase == .active && presentation == nil && !isPosting
  }

  private var composerPreview: some View {
    GeometryReader { proxy in
      TabView(selection: $writingMediaIndex) {
        ForEach(Array(mediaItems.enumerated()), id: \.element.localID) { index, item in
          CaptroPickedMediaPreview(media: item, size: proxy.size,
            shouldPlay: composerCanPlay && writingMediaIndex == index, muted: selectedAudioTrack != nil,
            soundtrack: item.kind == .video ? selectedAudioTrack : nil, musicAPI: api)
            .clipShape(RoundedRectangle(cornerRadius: 5)).tag(index)
        }
      }.tabViewStyle(.page(indexDisplayMode: .never))
        .overlay(alignment: .topTrailing) {
          if mediaItems.count > 1 {
            Text("\(writingMediaIndex + 1) / \(mediaItems.count)").font(.caption.monospacedDigit())
              .foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 3)
              .background(.black.opacity(0.65), in: Capsule()).padding(8).allowsHitTesting(false)
          }
        }
    }.aspectRatio(activityType == nil ? (mediaItems.first?.postFraming?.displayAspectRatio ?? 0.8) : 1.9, contentMode: .fit).accessibilityIdentifier("composer.preview")
  }

  private var nameLabel: String { selectedStampKind == .deal ? "Deal title" : selectedStampKind.displayName + " name" }

  @ViewBuilder private var activityFields: some View {
    HStack(spacing: 10) {
      RemoteAvatar(url: composerUser?.profileImage, size: 42)
      Text(composerUser?.fullName ?? composerUser?.displayName ?? "You").font(.headline)
      Divider().frame(height: 24)
      if draft.requiresPublicConfirmation {
        Label("Restricted draft", systemImage: "lock").font(.subheadline).foregroundStyle(.secondary)
      } else {
        HStack(spacing: 5) {
          Image(systemName: "globe").accessibilityHidden(true)
          Text("Public").accessibilityIdentifier("activity.public")
        }.font(.subheadline.weight(.medium)).foregroundStyle(MIRATheme.Color.forest)
          .fixedSize(horizontal: true, vertical: false)
      }
    }
    if draft.requiresPublicConfirmation {
      Text("This draft has a limited audience. New activities are public. Review the details before changing who can see them.")
        .font(.footnote).foregroundStyle(.secondary)
      Button("Make draft public") { draft.confirmPublicActivity() }
        .frame(minHeight: 44)
    }
    VStack(alignment: .leading, spacing: 5) {
      Text(nameLabel).font(.subheadline).foregroundStyle(.secondary)
      TextField(nameLabel, text: $draft.title, prompt: Text("Required")).font(.title3).accessibilityLabel(nameLabel)
      if let message = draft.titleValidationMessage { fieldError(message) }
    }
    Divider()
    VStack(alignment: .leading, spacing: 5) {
      Text("Description").font(.subheadline).foregroundStyle(.secondary)
      TextField("Description", text: $draft.bodyText, prompt: Text("Write a description…"), axis: .vertical).lineLimit(1...)
        .accessibilityIdentifier("activity.description")
      if bodyText.count > draft.bodyCharacterLimit, let message = draft.writingValidationMessage { fieldError(message) }
    }
    Divider()
    if isEventStamp {
      Group {
        DatePicker("Starts", selection: $draft.eventDraft.startsAt)
        Divider()
        DatePicker("Ends", selection: $draft.eventDraft.endsAt)
      }.environment(\.timeZone, TimeZone(identifier: eventDraft.timeZone) ?? .current)
      Divider()
    } else if selectedStampKind == .deal {
      DatePicker("Ends", selection: $draft.commerceDraft.expiresAt)
        .environment(\.timeZone, TimeZone(identifier: eventDraft.timeZone) ?? .current)
      Divider()
    }
    if selectedStampKind == .club { activityAccess }
    activityLocation
    if isEventStamp {
      if !draft.hasSelectedMeetingSpot {
        if selectedPlace != nil || !eventDraft.address.isEmpty || !eventDraft.venueName.isEmpty {
          fieldError("Choose this spot again in Maps to confirm its street address.")
        }
      } else if let issue = eventDraft.meetupValidationError { fieldError(issue) }
    }
    if selectedStampKind == .deal || (isEventStamp && draft.hasSelectedMeetingSpot) {
      if selectedPlace?.timeZoneID == nil {
        Picker("Time zone", selection: $draft.eventDraft.timeZone) {
          ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { zone in
            Text(zone.replacingOccurrences(of: "_", with: " ")).tag(zone)
          }
        }.pickerStyle(.menu)
      } else if eventDraft.timeZone != TimeZone.current.identifier {
        Text("Times in \(eventDraft.timeZone.replacingOccurrences(of: "_", with: " "))")
          .font(.footnote).foregroundStyle(.secondary)
      }
    }
    Divider()
    if selectedStampKind == .deal { activityAccess }
    DisclosureGroup("More options", isExpanded: $showingMore) {
      VStack(alignment: .leading, spacing: 12) {
        capacitySection
        if selectedStampKind == .deal {
          TextField("Redemption instructions", text: $draft.commerceDraft.redemptionRules, axis: .vertical)
        }
        if selectedStampKind == .club { optionalScheduleSection(label: "Add date (optional)") }
      }.padding(.top, 10)
    }.frame(minHeight: 44)
    Divider()
    Button { openPresentation(.media) } label: {
      Label("Add photos or videos", systemImage: "photo.on.rectangle").frame(minHeight: 44)
    }.disabled(!canAddMedia)
    if !mediaItems.isEmpty {
      composerPreview
      Button("Edit media") { pendingFramingItems = mediaItems; openPresentation(.framing) }
    }
    if let validation = commerceDraft.validationError { fieldError(validation) }
    Divider()
    if let capabilities = creationCapabilities, !capabilities.structuredTypes.contains(selectedStampKind.backendPostType) {
      fieldError("This account cannot publish this activity.")
    }
    if let capabilitiesError {
      fieldError(capabilitiesError)
      Button("Retry creation access") { Task { await loadCreationCapabilities() } }
    }
  }

  private var activityLocation: some View {
    let meeting = draft.requiresMeetingSpot
    let name = selectedPlace?.displayName ?? (meeting ? eventDraft.venueName : "")
    let address = selectedPlace?.formattedAddress ?? (meeting ? eventDraft.address : "")
    return Button { activePostDetailSheet = .location } label: {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 5) {
          Text(meeting ? "Meeting spot" : selectedStampKind == .club ? "Location (optional)" : "Redemption location")
          if !name.isEmpty { Text(name).foregroundStyle(MIRATheme.Color.textPrimary) }
          if !address.isEmpty { Text(address).font(.subheadline).foregroundStyle(.secondary) }
        }.fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if name.isEmpty && address.isEmpty {
          Text("Add location").foregroundStyle(.secondary)
        }
        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
      }.frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityIdentifier(meeting ? "activity.meetingSpot" : "activity.location")
  }

  private var activityAccess: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button { showingAccess.toggle() } label: {
        HStack {
          Text("Access")
          Spacer()
          Text(commerceDraft.isPaid ? "Paid" : "Free").foregroundStyle(.secondary)
          Image(systemName: showingAccess ? "chevron.down" : "chevron.right").font(.caption)
        }.frame(minHeight: 44).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityIdentifier("activity.access")
      if showingAccess { accessSection }
      Divider()
    }
  }

  private func fieldError(_ message: String) -> some View {
    Text(message).font(.footnote).foregroundStyle(.red)
  }

  private var audiencePicker: some View {
    CaptroEditorialMenu(title: "Audience") {
      ForEach(CaptroCompositionAudience.allCases) { audience in
        CaptroEditorialMenuRow(title: audience.title, selected: draft.audience == audience) {
          editedAudience = true
          draft.audience = audience
          // Selection affects this draft only; opening/cancelling never widens visibility.
          presentation = nil
        }
      }
    }
  }

  private var timePicker: some View {
    NavigationStack {
      VStack(spacing: 12) {
        DatePicker("Time", selection: $pendingTime, displayedComponents: [.date, .hourAndMinute])
          .datePickerStyle(.wheel).labelsHidden()
          .accessibilityLabel("Date and time")
        Text("Time zone: \(TimeZone.current.identifier)").font(.footnote).foregroundStyle(.secondary)
        if draft.time != nil {
          Button("Remove time", role: .destructive) { draft.time = nil; presentation = nil }
            .frame(minHeight: 44)
        }
      }
      .padding(.horizontal, 20).padding(.bottom, 16)
      .navigationTitle("Time").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { presentation = nil } }
        ToolbarItem(placement: .confirmationAction) { Button("Save") { draft.time = pendingTime; presentation = nil } }
      }
    }.tint(MIRATheme.Color.forest)
      .presentationDetents([.height(draft.time == nil ? 340 : 390), .large])
      .presentationBackground(MIRATheme.Color.surface)
  }

  private var hasUnsavedPost: Bool {
    hasDraftContent || draft.intent != .free || draft.time != nil || draft.audience != initialAudience
  }
  private var accessSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker("Access", selection: $draft.commerceDraft.isPaid) {
        Text("Free").tag(false)
        Text("Paid").tag(true)
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      if commerceDraft.isPaid {
        TextField("Price", text: primaryCommercePrice)
          .keyboardType(.decimalPad)
        Picker("Currency", selection: $draft.commerceDraft.currency) {
          ForEach(CaptroMoney.creationCurrencies, id: \.self) { Text($0).tag($0) }
        }
        Text("Pay in person").font(.footnote).foregroundStyle(.secondary)
        TextField("When I collect payment in person (optional)", text: Binding(
          get: { commerceDraft.organizerCollectionTime ?? "" },
          set: { commerceDraft.organizerCollectionTime = String($0.prefix(180)) }
        ))
        TextField("Refund / cancellation policy (optional)", text: $draft.commerceDraft.refundPolicy, axis: .vertical)
          .lineLimit(2...4)
      }
    }
  }

  private var primaryCommercePrice: Binding<String> {
    Binding(
      get: { commerceDraft.prices.first?.price ?? "" },
      set: { value in
        if commerceDraft.prices.isEmpty {
          commerceDraft.prices = [CaptroCommercePriceDraft()]
        }
        commerceDraft.prices[0].price = value
      }
    )
  }

  @ViewBuilder
  private func optionalScheduleSection(label: String) -> some View {
    Section {
      if eventDraft.hasSchedule {
        DatePicker("Date", selection: $draft.eventDraft.startsAt, displayedComponents: [.date, .hourAndMinute])
        Button("Remove date", role: .destructive) { eventDraft.hasSchedule = false }
      } else {
        Button {
          eventDraft.hasSchedule = true
        } label: {
          Label(label, systemImage: "plus")
        }
      }
    }
  }

  private var capacitySection: some View {
    Section {
      HStack {
        Image(systemName: "plus")
        TextField("Add capacity (optional)", text: $draft.commerceDraft.capacity)
          .keyboardType(.numberPad)
      }
    }
  }

  private var isEventStamp: Bool {
    [.event, .meetup, .party, .ticket, .booking].contains(selectedStampKind)
  }

  private func postOptionRow(icon: String, title: String, subtitle: String? = nil, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: icon)
          .font(.system(size: icon == "ellipsis" ? 20 : 22, weight: .regular))
          .foregroundStyle(MIRATheme.Color.textPrimary)
          .frame(width: 28)

        VStack(alignment: .leading, spacing: 3) {
          Text(title)
            .font(.system(size: 16, weight: .regular))
            .foregroundStyle(MIRATheme.Color.textPrimary)
          if let subtitle {
            Text(subtitle)
              .font(.system(size: 12, weight: .regular))
              .foregroundStyle(MIRATheme.Color.textMuted)
          }
        }

        Spacer()

        Image(systemName: "chevron.right")
          .font(.system(size: 20, weight: .regular))
          .foregroundStyle(MIRATheme.Color.textMuted.opacity(0.82))
      }
      .frame(minHeight: 58)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(MIRATheme.Color.hairline.opacity(0.72))
        .frame(height: 0.7)
    }
  }

  private var broadLocationOptionRow: some View {
    HStack(spacing: 12) {
      Image(systemName: "location.circle")
        .font(.system(size: 22, weight: .regular))
        .foregroundStyle(MIRATheme.Color.textPrimary)
        .frame(width: 28)

      VStack(alignment: .leading, spacing: 3) {
        Text("Show city/country")
          .font(.system(size: 16, weight: .regular))
          .foregroundStyle(MIRATheme.Color.textPrimary)
        Text(broadLocationStatusText)
          .font(.system(size: 12, weight: .regular))
          .foregroundStyle(MIRATheme.Color.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }

      Spacer()

      Toggle("", isOn: $showBroadLocation)
        .labelsHidden()
        .disabled(broadLocationResolver.isResolving)
    }
    .frame(minHeight: 58)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(MIRATheme.Color.hairline.opacity(0.72))
        .frame(height: 0.7)
    }
  }

  private var broadLocationStatusText: String {
    if broadLocationResolver.isResolving {
      return "Finding your city..."
    }
    if let broadLocationError, !broadLocationError.isEmpty {
      return broadLocationError
    }
    if let label = broadLocation.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
      return showBroadLocation ? label : "\(label) hidden"
    }
    return showBroadLocation ? "Tap Allow to add your city/country" : "Hidden for this post"
  }

  private var shouldPublishBroadLocation: Bool {
    selectedPlace == nil && showBroadLocation && broadLocation.hasVisibleLabel
  }

  @ViewBuilder
  private func postComposerMedia(_ media: MIRAPickedMedia, width: CGFloat, height: CGFloat, cornerRadius: CGFloat) -> some View {
    LocalMediaThumb(media: media, width: width, height: height, cornerRadius: cornerRadius)
  }

  private var canPost: Bool {
    guard draft.structured == (activityType != nil) else { return false }
    guard draft.publishVisibility != nil else { return false }
    guard !draft.requiresMeetingSpot || draft.hasSelectedMeetingSpot else { return false }
    guard missingDraftMediaCount == 0 else { return false }
    guard pendingInitialCapture.isEmpty, mediaItems.count <= CaptroComposerMediaHandoff.maximumItems else { return false }
    guard mediaItems.allSatisfy({ $0.postFraming?.isValid == true }) else { return false }
    guard draft.writingValidationMessage == nil, draft.mediaRequirementMessage == nil else { return false }
    if draft.isCover {
      guard let cover = mediaItems.first?.mediaWriting, cover.schemaVersion == 2,
        !cover.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    }
    if mediaItems.contains(where: { $0.mediaWriting?.validationMessage != nil }) { return false }
    if draft.structured {
      guard creationCapabilities?.structuredTypes.contains(selectedStampKind.backendPostType) == true,
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
      if isEventStamp && eventDraft.meetupValidationError != nil { return false }
      if commerceDraft.enabled && commerceDraft.validationError != nil { return false }
    }
    return !mediaItems.isEmpty || draft.structured || draft.hasWriting
  }

  private var resolvedPublishTitle: String {
    if draft.structured { return title }
    let first = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
      .components(separatedBy: "\n").first ?? ""
    // The existing headline column/API has a UTF-16 budget. Never split an emoji.
    var headline = ""
    for character in first {
      let next = String(character)
      guard headline.utf16.count + next.utf16.count <= 180 else { break }
      headline += next
    }
    return headline
  }

  @MainActor
  private func generatePostAssist() async {
    guard !isGeneratingPostAssist else { return }
    activePostDetailSheet = .aiAssist
    isGeneratingPostAssist = true
    postAssistError = nil
    defer { isGeneratingPostAssist = false }

    do {
      postAssistResponse = try await requestPostAssist()
    } catch {
      postAssistError = "Could not create ideas. Try again."
    }
  }

  @MainActor
  private func improveCaptionWithAI() async {
    guard !isGeneratingPostAssist else { return }
    isGeneratingPostAssist = true
    postAssistError = nil
    defer { isGeneratingPostAssist = false }

    do {
      let response = try await requestPostAssist()
      postAssistResponse = response
      if let improved = response.captionSuggestions?
        .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        .first(where: { !$0.isEmpty }) {
        withAnimation(CaptroMotion.feedChromeAnimation(reduceMotion: reduceMotion)) {
          bodyText = improved
        }
      } else {
        postAssistError = "Could not improve this caption. Add a few words and try again."
      }
    } catch {
      postAssistError = "Could not improve this caption. Try again."
    }
  }

  @MainActor
  private func requestPostAssist() async throws -> MIRAPostAssistResponse {
    let cleanedTags = hashtags
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "#")) }
      .filter { !$0.isEmpty }
    let mediaType = mediaItems.isEmpty ? nil : "image"
    let signals = await MIRAAutoCategoryService.analyze(
      mediaItems: mediaItems,
      title: title,
      caption: bodyText,
      hashtags: cleanedTags,
      placeName: selectedPlace?.displayName,
      location: selectedPlace?.addressText ?? broadLocation.label
    )
    let body = MIRAPostAssistBody(
      title: title,
      caption: bodyText,
      mediaType: mediaType,
      postType: selectedStampKind.backendPostType,
      hashtags: cleanedTags,
      location: selectedPlace?.addressText ?? broadLocation.label,
      placeName: selectedPlace?.displayName,
      appleVisionLabels: signals.appleVisionLabels.isEmpty ? nil : signals.appleVisionLabels,
      appleVisionCategoryGuess: signals.appleVisionCategoryGuess,
      appleVisionConfidence: signals.appleVisionConfidence
    )
    return try await api.post("/ai/post-assist", body: body)
  }

  nonisolated static func publicationFailureMessage(_ error: Error, isHome: Bool) -> String {
    let apiError = error as? MIRAAPIError
    if isHome, case let .server(503, code, _)? = apiError, code == "TEXT_SCREENING_UNAVAILABLE" {
      return "Caption screening is temporarily unavailable. Your draft is saved. Tap Post to retry."
    }
    let message = apiError?.errorDescription ?? "Post could not be created."
    return "Publication wasn’t confirmed. Your draft is saved. " + message
  }

  private func submit() async {
    guard !isPosting, !isLoadingMedia, canPost, let visibility = draft.publishVisibility else { return }
    if isEventStamp, let error = eventDraft.meetupValidationError {
      errorMessage = error
      return
    }
    if selectedStampKind.commerceContentType != nil, commerceDraft.enabled,
       let error = commerceDraft.validationError {
      errorMessage = error
      return
    }
    if activityType == nil && selectedAudioTrack != nil && hasVideo && videoClipLimit == nil {
      errorMessage = "Music needs at least one second of readable video. Edit the video or remove the sound."
      return
    }
    isPosting = true
    // Legacy drafts retain their data locally, but Home no longer offers location consent.
    let selectedPlace = activityType == nil ? nil : draft.selectedPlace
    let shouldPublishBroadLocation = activityType != nil && self.shouldPublishBroadLocation
    let submissionScope = MIRALocalJSONCache.currentScopeIdentifier
    errorMessage = nil
    postStage = "Preparing post"
    postUploadFraction = nil
    MIRAPerformanceTimeline.mark("post_upload_start", detail: "post")
    defer {
      isPosting = false
      postUploadFraction = nil
      activeUploadIndex = nil
    }
    do {
      if mediaItems.contains(where: { $0.mediaWriting != nil }) {
        let capabilities: CaptroCreationCapabilities = try await api.get("/posts/creation-capabilities")
        let requiredVersion = draft.isCover ? 2 : 1
        guard (capabilities.mediaWritingVersion ?? 0) >= requiredVersion else {
          throw MIRAAPIError.server(status: 409, code: "MEDIA_WRITING_UNAVAILABLE", detail: "Text on media is not available on this server yet. Your draft is saved; try again later.")
        }
        if let invalid = mediaItems.compactMap({ $0.mediaWriting?.validationMessage }).first {
          throw MIRAAPIError.server(status: 400, code: "MEDIA_WRITING_INVALID", detail: invalid)
        }
      }
      let uploader = postUploader ?? MIRAMediaUploadService(api: api, target: activityType == nil ? .feedPost : .general)
      postUploader = uploader
      let cleanedTags = hashtags
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "#")) }
        .filter { !$0.isEmpty }
      async let autoCategorySignals = MIRAAutoCategoryService.analyze(
        mediaItems: mediaItems,
        title: title,
        caption: bodyText,
        hashtags: cleanedTags,
        placeName: selectedPlace?.displayName,
        location: selectedPlace?.addressText
      )
      var uploaded: [String] = []
      var mediaAssetIds: [String] = []
      var mediaTypes: [String] = []
      var mediaDimensions: [MIRAMediaDimension] = []
      let mediaCount = mediaItems.count
      for (index, item) in mediaItems.enumerated() {
        guard submissionScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
        activeUploadIndex = index
        postStage = "Preparing media \(index + 1) of \(mediaCount)"
        postUploadFraction = nil
        let upload = try await uploader.uploadResult(
          item,
          onUploadProgress: { fraction in
            Task { @MainActor in
              guard activeUploadIndex == index, isPosting,
                    postStage.hasPrefix("Preparing media") || postStage.hasPrefix("Uploading media") else { return }
              postStage = "Uploading media \(index + 1) of \(mediaCount)"
              postUploadFraction = (Double(index) + fraction) / Double(mediaCount)
            }
          },
          onProcessing: {
            Task { @MainActor in
              guard activeUploadIndex == index, isPosting else { return }
              postStage = "Checking media"
              postUploadFraction = nil
            }
          }
        )
        activeUploadIndex = nil
        postUploadFraction = nil
        uploaded.append(upload.url)
        if let mediaAssetId = upload.mediaAssetId, !mediaAssetId.isEmpty {
          mediaAssetIds.append(mediaAssetId)
        }
        mediaTypes.append(item.kind.rawValue)
        var dimensions = await item.postMediaDimension()
        if item.kind == .image, let width = upload.uploadedWidth, let height = upload.uploadedHeight,
           width > 0, height > 0 {
          dimensions.width = width
          dimensions.height = height
          dimensions.ratio = width / height
        }
        dimensions.framing?.mediaId = MIRAPost.mediaIdentity(upload.url)
        mediaDimensions.append(dimensions)
      }
      let tagLine = cleanedTags.isEmpty ? "" : cleanedTags.map { "#\($0)" }.joined(separator: " ")
      let postContent = [bodyText.trimmingCharacters(in: .whitespacesAndNewlines), draft.structured ? tagLine : ""]
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
      let categorySignals = await autoCategorySignals
      let taggedPayload = taggedUsers.map {
        MIRATaggedUserPayload(id: $0.id, username: $0.username, fullName: $0.fullName, profileImage: $0.profileImage)
      }
      let eventInput = activityType != nil && isEventStamp ? eventDraft.input : nil
      let commerceInput = activityType == nil ? nil : commerceDraft.input(
        kind: selectedStampKind,
        title: title,
        description: postContent,
        event: eventInput,
        locationName: selectedPlace?.displayName,
        address: selectedPlace?.addressText,
        city: selectedPlace?.city ?? (shouldPublishBroadLocation ? broadLocation.city : nil),
        timeZone: eventDraft.timeZone
      )
      let music = activityType == nil ? selectedAudioTrack?.adjustedForPost(videoSeconds: videoClipLimit) : nil
      let body = CreatePostBody(
        title: draft.structured ? title : "",
        content: postContent,
        image: uploaded.first,
        images: uploaded,
        mediaTypes: mediaTypes,
        mediaDimensions: mediaDimensions,
        mediaAssetIds: mediaAssetIds.isEmpty ? nil : mediaAssetIds,
        editorOverlays: editorUploadMetadata()?.map { metadata in
          var bound = metadata
          if uploaded.indices.contains(metadata.mediaIndex) {
            bound.mediaId = MIRAPost.mediaIdentity(uploaded[metadata.mediaIndex])
          }
          return bound
        },
        location: selectedPlace?.addressText ?? selectedPlace?.displayName,
        displayCity: shouldPublishBroadLocation ? broadLocation.city : nil,
        displayRegion: shouldPublishBroadLocation ? broadLocation.region : nil,
        displayCountry: shouldPublishBroadLocation ? broadLocation.country : nil,
        displayLocationLabel: shouldPublishBroadLocation ? broadLocation.label : nil,
        displayLocationSource: activityType == nil ? nil : (shouldPublishBroadLocation ? broadLocation.source : "none"),
        displayLocationVisibility: activityType == nil ? nil : (shouldPublishBroadLocation ? "public" : "hidden"),
        postType: selectedStampKind.backendPostType,
        event: eventInput,
        commerce: commerceInput,
        postResponse: nil, // Never resubmit legacy draft response choices.
        placeId: selectedPlace?.providerPlaceId,
        placeName: selectedPlace?.displayName,
        placeProvider: selectedPlace?.provider,
        notesOrigin: activityType == "club" || activityType == "meetup" ? true : nil,
        placeNeighborhood: selectedPlace?.neighborhood,
        placeProviderId: selectedPlace?.providerPlaceId,
        placeFormattedAddress: selectedPlace?.addressText,
        placeCategory: selectedPlace?.category,
        placeCity: selectedPlace?.city,
        placeRegion: selectedPlace?.region,
        placeCountry: selectedPlace?.country,
        placeLat: selectedPlace?.latitude,
        placeLng: selectedPlace?.longitude,
        taggedUsers: taggedPayload.isEmpty ? nil : taggedPayload,
        tags: cleanedTags.isEmpty ? nil : cleanedTags,
        primaryCategory: selectedDiscoverCategory,
        categorySource: selectedDiscoverCategory == nil ? nil : "user_changed_optional",
        categoryStatus: selectedDiscoverCategory == nil ? nil : "classified",
        appleVisionLabels: categorySignals.appleVisionLabels.isEmpty ? nil : categorySignals.appleVisionLabels,
        appleVisionCategoryGuess: categorySignals.appleVisionCategoryGuess,
        appleVisionConfidence: categorySignals.appleVisionConfidence,
        audioProvider: music == nil ? nil : "audius",
        audioTrackId: music?.resolvedTrackId,
        audioTitle: music?.displayTitle,
        audioArtist: music?.displayArtist,
        audioArtworkUrl: music?.artworkUrl,
        audioStreamUrl: music?.streamUrl,
        audioStartTime: music?.clipStart,
        audioDuration: music?.clipDuration,
        voiceAudioId: nil,
        visibility: visibility,
        clientRequestId: postRequestID,
        creationIntent: draft.submittedIntent,
        creationTime: draft.submittedTime
      )
      // New posts use one editorial presentation; legacy variant metadata is
      // still decoded for older posts but is not selectable or rendered.
      postStage = "Publishing post"
      guard submissionScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
      let published: MIRAPost = try await api.post("/posts", body: body)
      guard submissionScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
      if activityType == nil {
        guard api.publications.record(published, expectedScope: submissionScope) else { throw MIRAAPIError.emptyResponse }
      } else {
        // The same server record is the listing; never insert a second Home post.
        api.teaDetails.invalidate()
        onCreated?(published)
      }
      postStage = "Published"
      draftSaveTask?.cancel()
      await MIRAAppCacheStore.shared.clearPostDraft(expectedScope: submissionScope, activityType: activityType)
      guard submissionScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
      MIRAPerformanceTimeline.mark("post_upload_complete", detail: "post")
      close(clearDraft: false)
    } catch {
      guard submissionScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
      MIRAPerformanceTimeline.mark("post_upload_failed", detail: "post")
      let failure = Self.publicationFailureMessage(error, isHome: activityType == nil)
      errorMessage = failure
      await persistComposerDraft(uploadStatus: "failed", errorMessage: failure, includeMedia: true)
    }
  }

  private func close(clearDraft: Bool = true) {
    isClosing = true
    draftSaveTask?.cancel()
    writingFocused = false
    if clearDraft {
      let scope = MIRALocalJSONCache.currentScopeIdentifier
      Task { await MIRAAppCacheStore.shared.clearPostDraft(expectedScope: scope, activityType: activityType) }
    }
    if let onClose {
      onClose()
    } else {
      dismiss()
    }
  }

  @MainActor
  private func handleComposerScenePhaseChange(_ phase: ScenePhase) {
    guard phase == .background, !isPosting else { return }
    cacheComposerDraft(includeMedia: true, immediately: true)
  }

  @MainActor
  private func preparePostComposerForDisplay() async {
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--captro-quality-composer"),
       !ProcessInfo.processInfo.arguments.contains("--captro-composer-resume"), !hasRestoredPostDraft {
      await MIRAAppCacheStore.shared.clearPostDraft()
      UserDefaults.standard.removeObject(forKey: "captro.composer.audience.composer-ui-test")
    }
    #endif
    await restorePostDraftIfNeeded()
    if !didApplyInitialCapture {
      didApplyInitialCapture = true
      let handoff = CaptroComposerMediaHandoff.merge(existing: mediaItems,
        incoming: [initialMedia].compactMap { $0 } + initialAdditionalMedia)
      mediaItems = handoff.media
      pendingInitialCapture = handoff.pending
      if let initialCaption, !initialCaption.isEmpty {
        bodyText = bodyText.isEmpty ? initialCaption : bodyText + "\n\n" + initialCaption
      }
    }
    if mediaItems.contains(where: { $0.postFraming?.isValid != true || ($0.kind == .video && $0.sourceDimension?.durationSeconds == nil) }) {
      await prepareDraftMedia()
    }
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--captro-composer-test-location") {
      selectedPlace = MIRAExactPostPlace(providerPlaceId: nil, name: "Bryant Park", formattedAddress: "Manhattan, NY",
        latitude: nil, longitude: nil, category: nil, city: "New York", region: "NY", country: "US")
    }
    #endif
    if activityType == nil { writingFocused = true }
    await loadBroadLocationDefaultIfNeeded()
  }

  private func retryInitialCapture() {
    guard !pendingInitialCapture.isEmpty, mediaItems.count < CaptroComposerMediaHandoff.maximumItems else { return }
    let previousCount = mediaItems.count
    let handoff = CaptroComposerMediaHandoff.merge(existing: mediaItems, incoming: pendingInitialCapture)
    mediaItems = handoff.media
    pendingInitialCapture = handoff.pending
    guard mediaItems.count > previousCount else { return }
    writingFocused = false
    writingMediaIndex = previousCount
    Task { await prepareDraftMedia() }
  }

  @MainActor
  private func loadPickerItems(_ items: [PhotosPickerItem]) async {
    isLoadingMedia = true
    defer {
      isLoadingMedia = false
      pickerItems = []
    }
    var loaded: [MIRAPickedMedia] = []
    var failedCount = 0
    var firstError: String?
    for item in items {
      do {
        loaded.append(try await CaptroPostMediaPicker.load(item, maximumVideoSeconds: maximumVideoSeconds))
      } catch {
        failedCount += 1
        if firstError == nil { firstError = (error as? MIRAAPIError)?.errorDescription }
      }
    }
    if failedCount > 0 {
      errorMessage = firstError ?? (failedCount == 1 ? "One media item could not be loaded." : "\(failedCount) media items could not be loaded.")
    } else {
      errorMessage = nil
    }
    await appendMedia(loaded)
  }

  @MainActor private func prepareDraftMedia() async {
    for item in mediaItems where item.postFraming?.isValid != true || (item.kind == .video && item.sourceDimension?.durationSeconds == nil) {
      let prepared = await item.preparedForPost()
      if let index = mediaItems.firstIndex(where: { $0.localID == item.localID }) {
        mediaItems[index] = prepared
      }
    }
  }

  @MainActor private func appendMedia(_ incoming: [MIRAPickedMedia]) async {
    let firstNewIndex = mediaItems.count
    var prepared: [MIRAPickedMedia] = []
    for item in incoming {
      var next = await item.preparedForPost()
      guard next.sourceDimension?.originalAspectRatio != nil else {
        errorMessage = "Couldn’t read this item. Select it again."
        continue
      }
      if next.kind == .video, let ratio = (mediaItems.first ?? prepared.first)?.postFraming?.displayAspectRatio {
        next.postFraming?.displayAspectRatio = CaptroPostMediaGeometry.selectedRatio(for: ratio)
      }
      prepared.append(next)
    }
    let result = CaptroComposerMediaHandoff.merge(existing: mediaItems, incoming: prepared)
    mediaItems = result.media
    pendingInitialCapture += result.pending
    if mediaItems.count > firstNewIndex { writingMediaIndex = firstNewIndex }
  }

  private func addCapturedMediaAndContinue(_ media: MIRAPickedMedia) {
    addGalleryMedia([media])
  }

  private func addGalleryMedia(_ media: [MIRAPickedMedia]) {
    guard !media.isEmpty else { return }
    isLoadingMedia = true
    Task { await appendMedia(media); isLoadingMedia = false }
  }

  private func editorUploadMetadata() -> [MIRAEditorUploadMetadata]? {
    let metadata = mediaItems.enumerated().flatMap { index, item -> [MIRAEditorUploadMetadata] in
      var values: [MIRAEditorUploadMetadata] = []
      if let editorMetadata = item.editorMetadata { values.append(MIRAEditorUploadMetadata(mediaIndex: index, metadata: editorMetadata)) }
      if let writing = item.mediaWriting, !writing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        values.append(MIRAEditorUploadMetadata(mediaIndex: index, writing: writing))
      }
      return values
    }
    return metadata.isEmpty ? nil : metadata
  }

  @MainActor
  private func restorePostDraftIfNeeded() async {
    guard !hasRestoredPostDraft else { return }
    hasRestoredPostDraft = true
    guard let draft = await MIRAAppCacheStore.shared.loadPostDraft(activityType: activityType) else { return }
    restoredComposition = true
    let restoredMedia = await MIRAAppCacheStore.shared.loadPostDraftMedia(draft)
    missingDraftMediaCount = max(0, draft.media.count - restoredMedia.count)
    showMissingDraftMedia = missingDraftMediaCount > 0
    isRestoringPostDraft = true
    defer { isRestoringPostDraft = false }
    title = draft.title
    bodyText = draft.bodyText
    if draft.creationIntent == nil,
       (draft.stampType == nil || draft.stampType == CaptroStampKind.social.rawValue),
       !draft.title.isEmpty {
      bodyText = [draft.title, draft.bodyText].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
    self.draft.intent = draft.creationIntent == CaptroWritingIntent.cover.rawValue ? .cover : .free
    self.draft.audience = CaptroCompositionAudience(rawValue: draft.audience ?? "")
      ?? (activityType == nil ? .everyone : .onlyMe)
    self.draft.time = draft.compositionTime
    self.draft.requestID = draft.clientRequestID ?? UUID().uuidString
    initialAudience = self.draft.audience
    hasSelectedStamp = draft.stampType != nil
    selectedStampKind = CaptroStampKind(rawValue: draft.stampType ?? "") ?? .social
    momentType = draft.momentType ?? "Thought"
    eventDraft = draft.eventDraft ?? CaptroEventDraft()
    commerceDraft = draft.commerceDraft ?? CaptroCommerceDraft()
    if selectedStampKind == .event { selectedStampKind = .meetup }
    if selectedStampKind == .meetup {
      eventDraft.hasSchedule = true
      eventDraft.hasEndTime = true
    }
    if selectedStampKind == .deal { commerceDraft.hasExpiration = true }
    postResponse = draft.postResponse
    hashtags = draft.hashtags
    selectedAudioTrack = draft.selectedAudioTrack
    selectedPlace = draft.place.map(MIRAExactPostPlace.init(snapshot:))
    if let broad = draft.broadLocation {
      broadLocation = MIRABroadDisplayLocation(
        city: broad.city,
        region: broad.region,
        country: broad.country,
        label: broad.label,
        source: broad.source,
        visibility: broad.visibility
      )
    }
    showBroadLocation = draft.showBroadLocation
    selectedDiscoverCategory = draft.selectedDiscoverCategory
    mediaItems = restoredMedia
    self.draft.originalMediaItems = await MIRAAppCacheStore.shared.loadPostDraftMedia(draft, snapshots: draft.originalMedia ?? [])
    draftOriginalMediaSnapshots = draft.originalMedia ?? []
    legacyVoiceDraft = draft.voiceDraft
    draftMediaSnapshots = draft.media
    if let message = draft.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
      errorMessage = message
    }
  }

  private func cacheComposerDraft(includeMedia: Bool = false, immediately: Bool = false) {
    guard hasRestoredPostDraft, !isRestoringPostDraft else { return }
    guard !isClosing else { return }
    draftSaveTask?.cancel()
    // Reordering or editing a single item keeps the count unchanged. A subsequent
    // caption edit must still flush the pending media manifest.
    mediaSnapshotDirty = mediaSnapshotDirty || includeMedia || draftMediaSnapshots.count != mediaItems.count
    let needsMediaSnapshot = mediaSnapshotDirty
    draftSaveTask = Task {
      if !immediately { try? await Task.sleep(for: .milliseconds(250)) }
      guard !Task.isCancelled, !isClosing else { return }
      await persistComposerDraft(uploadStatus: "draft", errorMessage: errorMessage, includeMedia: needsMediaSnapshot)
    }
  }

  @MainActor
  private func persistComposerDraft(uploadStatus: String, errorMessage: String?, includeMedia: Bool) async {
    // Do not overwrite the original manifest with a silently shortened draft.
    guard missingDraftMediaCount == 0 else { return }
    guard hasRestoredPostDraft, !isClosing, !Task.isCancelled else { return }
    guard hasUnsavedPost else {
      await MIRAAppCacheStore.shared.clearPostDraft(activityType: activityType)
      draftMediaSnapshots = []
      return
    }

    let mediaSnapshots: [MIRAPostDraftMediaSnapshot]
    if includeMedia {
      do {
        mediaSnapshots = try await MIRAAppCacheStore.shared.storePostDraftMedia(mediaItems)
        let originals = try await MIRAAppCacheStore.shared.storePostDraftMedia(draft.originalMediaItems)
        guard !Task.isCancelled, !isClosing else { return }
        draftOriginalMediaSnapshots = originals
        draftMediaSnapshots = mediaSnapshots
        mediaSnapshotDirty = false
      } catch {
        self.errorMessage = "Could not save this media draft. Keep Captro open and try again."
        return
      }
    } else {
      mediaSnapshots = draftMediaSnapshots
    }
    let snapshot = MIRAPostDraftSnapshot(
      title: title,
      bodyText: bodyText,
      stampType: hasSelectedStamp ? selectedStampKind.rawValue : nil,
      stampVariant: nil,
      momentType: momentType,
      creationIntent: draft.submittedIntent,
      audience: draft.audience.rawValue,
      compositionTime: draft.time,
      clientRequestID: postRequestID,
      eventDraft: eventDraft,
      commerceDraft: commerceDraft,
      postResponse: postResponse,
      hashtags: hashtags,
      selectedDiscoverCategory: selectedDiscoverCategory,
      selectedAudioTrack: selectedAudioTrack,
      place: draftPlaceSnapshot,
      broadLocation: draftBroadLocationSnapshot,
      showBroadLocation: showBroadLocation,
      isEditingPostDetails: false,
      media: mediaSnapshots,
      originalMedia: draftOriginalMediaSnapshots,
      voiceDraft: legacyVoiceDraft,
      uploadStatus: uploadStatus,
      errorMessage: errorMessage,
      savedAt: ISO8601DateFormatter.miraPostDraft.string(from: Date())
    )
    guard !Task.isCancelled, !isClosing else { return }
    await MIRAAppCacheStore.shared.savePostDraft(snapshot, activityType: activityType)
  }

  @MainActor
  private func resetComposerAfterAbandoningDraft() {
    title = ""
    bodyText = ""
    hasSelectedStamp = false
    selectedStampKind = .social
    momentType = "Thought"
    eventDraft = CaptroEventDraft()
    commerceDraft = CaptroCommerceDraft()
    postResponse = nil
    mediaItems = []
    pickerItems = []
    composerUser = nil
    isLoadingMedia = false
    errorMessage = nil
    activePostDetailSheet = nil
    selectedPlace = nil
    broadLocation = MIRABroadDisplayLocation()
    showBroadLocation = false
    broadLocationError = nil
    taggedUsers = []
    hashtags = []
    selectedAudioTrack = nil
    selectedDiscoverCategory = nil
    postAssistResponse = nil
    postAssistError = nil
    draftMediaSnapshots = []
  }

  private var hasDraftContent: Bool {
    !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
      !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
      !mediaItems.isEmpty ||
      selectedAudioTrack != nil ||
      legacyVoiceDraft != nil ||
      !hashtags.isEmpty ||
      selectedPlace != nil ||
      shouldPublishBroadLocation ||
      hasSelectedStamp ||
      commerceDraft.enabled ||
      postResponse != nil
  }

  private var draftPlaceSnapshot: MIRADraftPlaceSnapshot? {
    guard let selectedPlace else { return nil }
    return MIRADraftPlaceSnapshot(
      provider: selectedPlace.provider,
      providerPlaceId: selectedPlace.providerPlaceId,
      name: selectedPlace.name,
      formattedAddress: selectedPlace.formattedAddress,
      latitude: selectedPlace.latitude,
      longitude: selectedPlace.longitude,
      category: selectedPlace.category,
      city: selectedPlace.city,
      region: selectedPlace.region,
      country: selectedPlace.country,
      timeZoneID: selectedPlace.timeZoneID
    )
  }

  private var draftBroadLocationSnapshot: MIRADraftBroadLocationSnapshot? {
    guard broadLocation.label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return nil }
    return MIRADraftBroadLocationSnapshot(
      city: broadLocation.city,
      region: broadLocation.region,
      country: broadLocation.country,
      label: broadLocation.label,
      source: broadLocation.source,
      visibility: broadLocation.visibility
    )
  }

  @MainActor
  private func loadBroadLocationDefaultIfNeeded() async {
    guard !hasLoadedBroadLocation else { return }
    hasLoadedBroadLocation = true
    do {
      let user: MIRAUser = try await api.get("/auth/me")
      composerUser = user
      if activityType == nil, !restoredComposition, !editedAudience,
         let saved = UserDefaults.standard.string(forKey: "captro.composer.audience.\(user.id)"),
         let audience = CaptroCompositionAudience(rawValue: saved) {
        draft.audience = audience
        initialAudience = audience
      }
      // Opening the composer never assigns a location or requests location permission.
    } catch {
      // A failed profile refresh must preserve the location and audience of a restored draft.
    }
    await loadCreationCapabilities()
  }

  @MainActor
  private func loadCreationCapabilities() async {
    guard !loadingCapabilities else { return }
    loadingCapabilities = true
    defer { loadingCapabilities = false }
    do {
      creationCapabilities = try await api.get("/posts/creation-capabilities")
      capabilitiesError = nil
    } catch {
      capabilitiesError = "Creation options couldn’t be verified. Your draft is safe."
    }
  }

  @MainActor
  private func resolveCurrentBroadLocationForPost() async {
    broadLocationError = nil
    let previousLocation = broadLocation
    guard let location = await broadLocationResolver.resolveCurrentLocation() else {
      broadLocation = previousLocation
      broadLocationError = "Allow location to show your city/country."
      return
    }

    let lat = String(format: "%.5f", location.coordinate.latitude)
    let lng = String(format: "%.5f", location.coordinate.longitude)
    do {
      let response: MIRABroadLocationReverseResponse = try await api.get("/mapbox-locations/reverse?lat=\(lat)&lng=\(lng)")
      guard let resolved = response.location?.displayLocation, resolved.hasVisibleLabel else {
        if let fallback = await reverseGeocodeBroadLocationWithApple(location) {
          broadLocation = fallback
          showBroadLocation = true
          broadLocationError = nil
          return
        }
        broadLocation = previousLocation
        broadLocationError = "Could not find your city."
        return
      }
      broadLocation = resolved
      showBroadLocation = true
      broadLocationError = nil
    } catch {
      if let fallback = await reverseGeocodeBroadLocationWithApple(location) {
        broadLocation = fallback
        showBroadLocation = true
        broadLocationError = nil
        return
      }
      broadLocation = previousLocation
      let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
      broadLocationError = message.isEmpty ? "City/country could not load." : message
    }
  }

  private func reverseGeocodeBroadLocationWithApple(_ location: CLLocation) async -> MIRABroadDisplayLocation? {
    do {
      let placemarks = try await CLGeocoder().reverseGeocodeLocation(location)
      guard let place = placemarks.first else { return nil }
      let city = place.locality ?? place.subLocality ?? place.administrativeArea
      let region = place.administrativeArea
      let country = place.country ?? place.isoCountryCode
      let parts = [city, country]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
      guard !parts.isEmpty else { return nil }
      return MIRABroadDisplayLocation(
        city: city,
        region: region,
        country: country,
        label: parts.joined(separator: ", "),
        source: "manual",
        visibility: "public"
      )
    } catch {
      return nil
    }
  }

  private func parseProfileCity(_ value: String?) -> MIRABroadDisplayLocation {
    let clean = value?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: #"\s*,\s*"#, with: ", ", options: .regularExpression) ?? ""
    guard !clean.isEmpty else { return MIRABroadDisplayLocation() }
    let parts = clean
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    return MIRABroadDisplayLocation(
      city: parts.first,
      region: parts.count > 2 ? parts[1] : nil,
      country: parts.count > 1 ? parts.last : nil,
      label: clean,
      source: "user_profile",
      visibility: "public"
    )
  }
}

private extension ISO8601DateFormatter {
  static let miraPostDraft: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
}

private struct PostAIAssistSheet: View {
  let response: MIRAPostAssistResponse?
  let isLoading: Bool
  let errorMessage: String?
  let onGenerate: () -> Void
  let onApplyHeadline: (String) -> Void
  let onApplyCaption: (String) -> Void
  let onClose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        VStack(alignment: .leading, spacing: 5) {
          Text("Post Assist")
            .font(.system(size: 24, weight: .bold))
            .foregroundStyle(MIRATheme.Color.textPrimary)
          Text("Caption, headline, and Discover category ideas.")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(MIRATheme.Color.textMuted)
        }

        Spacer()

        Button(action: onClose) {
          Image(systemName: "xmark")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(MIRATheme.Color.textPrimary)
            .frame(width: 38, height: 38)
            .background(MIRATheme.Color.surfaceSoft)
            .clipShape(Circle())
        }
        .buttonStyle(.plain)
      }

      if isLoading {
        VStack(spacing: 13) {
          ProgressView()
          Text("Creating natural suggestions...")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(MIRATheme.Color.textMuted)
        }
        .frame(maxWidth: .infinity, minHeight: 190)
      } else if let errorMessage {
        VStack(alignment: .leading, spacing: 14) {
          Text(errorMessage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.red.opacity(0.9))
          Button(action: onGenerate) {
            Text("Try again")
              .font(.system(size: 15, weight: .bold))
              .foregroundStyle(.white)
              .padding(.horizontal, 18)
              .frame(height: 42)
              .background(MIRATheme.Color.forest)
              .clipShape(Capsule())
          }
          .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 24)
      } else if let response {
        ScrollView(showsIndicators: false) {
          VStack(alignment: .leading, spacing: 22) {
            categoryRow(response)
            suggestionSection(
              title: "Headlines",
              suggestions: response.headlineSuggestions ?? [],
              applyTitle: "Use headline",
              onApply: onApplyHeadline
            )
            suggestionSection(
              title: "Captions",
              suggestions: response.captionSuggestions ?? [],
              applyTitle: "Use caption",
              onApply: onApplyCaption
            )
          }
          .padding(.bottom, 28)
        }
      } else {
        Button(action: onGenerate) {
          HStack(spacing: 9) {
            Image(systemName: "sparkles")
            Text("Generate ideas")
          }
          .font(.system(size: 16, weight: .bold))
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity)
          .frame(height: 52)
          .background(MIRATheme.Color.forest)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.horizontal, 22)
    .padding(.top, 18)
  }

  private func categoryRow(_ response: MIRAPostAssistResponse) -> some View {
    HStack(spacing: 10) {
      Image(systemName: "sparkles")
        .font(.system(size: 18, weight: .bold))
        .foregroundStyle(MIRATheme.Color.forest)
      VStack(alignment: .leading, spacing: 3) {
        Text("Discover category")
          .font(.system(size: 13, weight: .bold))
          .foregroundStyle(MIRATheme.Color.textMuted)
        Text(response.resolvedCategory.capitalized)
          .font(.system(size: 18, weight: .bold))
          .foregroundStyle(MIRATheme.Color.textPrimary)
      }
      Spacer()
      if let confidence = response.categoryConfidence {
        Text("\(Int(confidence * 100))%")
          .font(.system(size: 12, weight: .bold))
          .foregroundStyle(MIRATheme.Color.forest)
          .padding(.horizontal, 9)
          .frame(height: 28)
          .background(MIRATheme.Color.forestSoft)
          .clipShape(Capsule())
      }
    }
    .padding(14)
    .background(MIRATheme.Color.surfaceSoft.opacity(0.64))
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private func suggestionSection(
    title: String,
    suggestions: [String],
    applyTitle: String,
    onApply: @escaping (String) -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title)
        .font(.system(size: 14, weight: .bold))
        .foregroundStyle(MIRATheme.Color.textMuted)

      ForEach(Array(suggestions.enumerated()), id: \.offset) { _, suggestion in
        VStack(alignment: .leading, spacing: 11) {
          Text(suggestion)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(MIRATheme.Color.textPrimary)
            .fixedSize(horizontal: false, vertical: true)

          Button {
            onApply(suggestion)
          } label: {
            Text(applyTitle)
              .font(.system(size: 13, weight: .bold))
              .foregroundStyle(MIRATheme.Color.forest)
              .frame(height: 32)
              .padding(.horizontal, 12)
              .background(MIRATheme.Color.forestSoft)
              .clipShape(Capsule())
          }
          .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(MIRATheme.Color.surfaceSoft.opacity(0.54))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      }
    }
  }
}

private struct MIRAAudiusMusicPickerSheet: View {
  let api: MIRAAPIClient
  @Binding var selectedTrack: MIRAAudiusTrack?
  let onClose: (() -> Void)?
  var homePost = false
  var video: MIRAPickedMedia?
  var videoIndex: Int?
  var isStory = false
  @State private var playableURL: URL?
  @State private var waveform: [Float] = []
  @State private var waveformFinished = false
  @State private var editedTrack: MIRAAudiusTrack?
  @State private var playableSeconds: Int?
  @State private var measuringFailed = false
  @State private var measurementAttempt = 0
  @State private var previewsSection = false
  @State private var editingClip = false
  @State private var dragStart: Int?
  @State private var dragLength: Int?

  private var pickerSelection: MIRAAudiusTrack? { homePost ? editedTrack : selectedTrack }
  @Environment(\.dismiss) private var dismiss
  @FocusState private var isSearchFocused: Bool
  @State private var query = ""
  @State private var tracks: [MIRAAudiusTrack] = []
  @State private var favoriteTracks: [MIRAAudiusTrack] = []
  @State private var favoritesLoaded = false
  @State private var favoritesError: String?
  @State private var favoritesRevision = 0
  @State private var favoritesScope = MIRALocalJSONCache.currentScopeIdentifier
  @State private var favoriteTrackIds: Set<String> = []
  @State private var favoriteMutationIds: Set<String> = []
  @State private var isLoading = true
  @State private var errorMessage: String?
  @State private var previewPlayer: AVPlayer?
  @State private var previewingTrackId: String?
  @State private var previewLoadingTrackId: String?
  @State private var isShowingFavoritesOnly = false

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: MIRATheme.Space.md) {
          HStack(spacing: MIRATheme.Space.sm) {
            Image(systemName: "magnifyingglass")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(MIRATheme.Color.textMuted)
            TextField("Search Audius music", text: $query)
              .focused($isSearchFocused)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .submitLabel(.search)
              .onSubmit { Task { await searchTracks() } }
            Button {
              query = ""
              Task { await loadTrending() }
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(MIRATheme.Color.textMuted.opacity(query.isEmpty ? 0 : 0.75))
            }
            .disabled(query.isEmpty)
          }
          .padding(.horizontal, MIRATheme.Space.md)
          .frame(height: 46)
          .background(MIRATheme.Color.surfaceSoft.opacity(0.74))
          .clipShape(Capsule())

          if homePost, let selectedTrack {
            Button { selectTrackAndClose(selectedTrack) } label: {
              Label(selectedTrack.displayTitle, systemImage: "slider.horizontal.3")
            }.font(.subheadline).accessibilityHint("Edit selected clip")
          } else if let selectedTrack = pickerSelection {
            VStack(alignment: .leading, spacing: MIRATheme.Space.xs) {
              Text("Selected sound")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(MIRATheme.Color.textMuted)
                .textCase(.uppercase)
              MIRAAudioPreviewButton(api: api, trackId: selectedTrack.resolvedTrackId,
                title: selectedTrack.displayTitle, artist: selectedTrack.displayArtist,
                artworkUrl: selectedTrack.artworkUrl, streamUrl: selectedTrack.streamUrl)
            }
          }

          musicLibraryToggle
        }
        .padding(.horizontal, MIRATheme.Space.md)
        .padding(.top, MIRATheme.Space.md)
        .padding(.bottom, MIRATheme.Space.sm)

        if isLoading && tracks.isEmpty && favoriteTracks.isEmpty {
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(0..<8, id: \.self) { _ in
                musicSkeletonRow
              }
            }
          }
        } else if tracks.isEmpty && favoriteTracks.isEmpty && errorMessage != nil {
          VStack(spacing: MIRATheme.Space.sm) {
            Image(systemName: "music.note.list")
              .font(.system(size: 30, weight: .semibold))
              .foregroundStyle(MIRATheme.Color.forest)
            Text(errorMessage ?? "Search for a song or pick from trending tracks.")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(MIRATheme.Color.textSecondary)
              .multilineTextAlignment(.center)
              .padding(.horizontal, MIRATheme.Space.xl)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              if isShowingFavoritesOnly {
                musicSectionHeader("Favorite sounds")
                if favoriteTracks.isEmpty {
                  emptyFavoritesRow
                } else {
                  ForEach(favoriteTracks) { track in
                    musicTrackRow(track)
                  }
                }
              } else if shouldShowFavoritesSection {
                musicSectionHeader("Favorite sounds")
                if favoriteTracks.isEmpty {
                  emptyFavoritesRow
                } else {
                  ForEach(favoriteTracks) { track in
                    musicTrackRow(track)
                  }
                }

                if !visibleTracks.isEmpty {
                  musicSectionHeader("Trending")
                }
              }

              if homePost && !isShowingFavoritesOnly && query.isEmpty && !tracks.isEmpty {
                musicSectionHeader("Trending")
              }
              if visibleTracks.isEmpty && !shouldShowFavoritesSection && !isShowingFavoritesOnly {
                emptySearchRow
              } else if !isShowingFavoritesOnly {
                ForEach(visibleTracks) { track in
                  musicTrackRow(track)
                }
              }
            }
            .padding(.bottom, MIRATheme.Space.xl)
          }
        }
      }
      .background(MIRATheme.Color.surface.ignoresSafeArea())
      .navigationTitle("Music")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel") { close() }
        }
        if !homePost {
          ToolbarItem(placement: .topBarTrailing) {
            HStack {
              if selectedTrack != nil { Button("Remove") { selectedTrack = nil; stopPreview() } }
              Button("Done") { close() }.fontWeight(.semibold)
            }
          }
        }
      }
      .navigationDestination(isPresented: $editingClip) {
        if let track = editedTrack {
          clipEditor(track)
            .navigationTitle("Edit clip").navigationBarTitleDisplayMode(.inline)
            .task(id: measurementAttempt) { await measureSelection() }
            .onDisappear { previewsSection = false; dragStart = nil }
        }
      }
      .task { await loadInitialMusic() }
      .onDisappear { stopPreview() }
    }
  }

  @MainActor private func measureSelection() async {
    guard homePost, let track = editedTrack else { return }
    playableSeconds = nil
    playableURL = nil
    waveform = []
    waveformFinished = false
    measuringFailed = false
    do {
      let measured: (url: URL, seconds: Int)
      if let direct = track.streamUrl.flatMap(URL.init(string:)),
         let available = try? await playableDuration(direct) {
        measured = (direct, available)
      } else {
        let path = encodedPathComponent(track.resolvedTrackId)
        let fresh: MIRAAudiusTrack = try await api.getFresh("/music/audius/stream/\(path)")
        guard let url = fresh.streamUrl.flatMap(URL.init(string:)) else { throw MIRAAPIError.emptyResponse }
        measured = (url, try await playableDuration(url))
      }
      try Task.checkCancellation()
      guard editedTrack?.resolvedTrackId == track.resolvedTrackId else { return }
      var draftTrack = track
      draftTrack.streamUrl = measured.url.absoluteString
      draftTrack.playableSeconds = measured.seconds
      if video != nil && draftTrack.fillsVideo == nil { draftTrack.fillsVideo = true }
      editedTrack = draftTrack.adjustedForPost(videoSeconds: videoLimit)
      playableURL = measured.url
      playableSeconds = measured.seconds
    } catch {
      if !Task.isCancelled { measuringFailed = true }
    }
  }

  private var videoLimit: Int? {
    if isStory, video == nil { return MIRAStatusPreview.photoSeconds }
    guard let seconds = video?.sourceDimension?.durationSeconds, seconds.isFinite, seconds >= 1 else { return nil }
    return Int(isStory ? min(60, seconds) : seconds)
  }

  private func playableDuration(_ url: URL) async throws -> Int {
    guard url.scheme == "https" else { throw MIRAAPIError.emptyResponse }
    let seconds = try await AVURLAsset(url: url).load(.duration).seconds
    guard seconds.isFinite, seconds >= 1, seconds < Double(Int.max) else { throw MIRAAPIError.emptyResponse }
    return Int(seconds.rounded(.down))
  }

  private func clipEditor(_ track: MIRAAudiusTrack) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        HStack(spacing: 12) {
          CaptroTrackArtwork(url: track.artworkUrl, size: 68)
          VStack(alignment: .leading, spacing: 3) {
            Text(track.displayTitle).font(.headline)
            Text(track.displayArtist).font(.subheadline).foregroundStyle(.secondary)
          }
        }
        if video != nil && videoLimit == nil {
          Text("Music needs at least one second of readable video. Return to Edit media to check the video.")
            .font(.footnote).foregroundStyle(.secondary)
        } else if let total = playableSeconds, let playableURL {
          let length = min(total, track.clipDuration ?? 30)
          let limit = max(0, total - (video == nil ? length : 1))
          let start = min(limit, max(0, track.clipStart ?? 0))
          clipTimeline(start: start, length: length, total: total)
          clipTiming(start: start, length: length, total: total)
          if limit > 0 {
            Text("Drag to choose where the clip starts").font(.footnote).foregroundStyle(.secondary)
              .frame(maxWidth: .infinity)
          }
          if let video, previewsSection {
            CaptroVideoClipPreview(media: video)
              .captroSoundtrack(track: CaptroPostSoundtrack(track, loops: false), api: api, active: true,
                videoSource: video.localID.uuidString)
          }
          Button {
            stopPreview()
            previewsSection.toggle()
          } label: {
            Label(previewsSection ? "Stop preview" : "Preview", systemImage: previewsSection ? "stop.fill" : "play.fill")
              .frame(maxWidth: .infinity, minHeight: 46).background(MIRATheme.Color.surfaceSoft, in: Capsule())
          }.captroSoundtrack(track: video == nil ? CaptroPostSoundtrack(track, loops: !isStory) : nil, api: api,
            active: previewsSection && video == nil)
          .task(id: playableURL) {
            guard video != nil else { return }
            let peaks = await CaptroSongWaveform.peaks(url: playableURL, duration: total)
            guard !Task.isCancelled else { return }
            waveform = peaks
            waveformFinished = true
          }
          Button {
            selectedTrack = editedTrack
            previewsSection = false
            close()
          } label: {
            Text("Done").fontWeight(.semibold).foregroundStyle(.white)
              .frame(maxWidth: .infinity, minHeight: 46).background(MIRATheme.Color.forest, in: Capsule())
          }
        } else if measuringFailed {
          Button("Track length unavailable. Retry") { measurementAttempt += 1 }
        } else { ProgressView("Loading track length…") }
        if selectedTrack != nil {
          Button("Remove sound") { previewsSection = false; selectedTrack = nil; close() }
            .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
        }
      }.buttonStyle(.plain).padding(20)
    }.background(MIRATheme.Color.surface)
  }

  private func clipTimeline(start: Int, length: Int, total: Int) -> some View {
    let limit = total - (video == nil ? length : 1)
    return GeometryReader { geometry in
      let unit = geometry.size.width / CGFloat(max(1, total))
      let width = unit * CGFloat(length)
      ZStack(alignment: .leading) {
        Canvas { context, size in
          let steps = waveform.isEmpty ? 41 : waveform.count
          for i in 0..<steps {
            let x = size.width * (CGFloat(i) + 0.5) / CGFloat(steps)
            let height: CGFloat = waveform.isEmpty ? (i.isMultiple(of: 5) ? 20 : 10)
              : max(1, CGFloat(waveform[i]) * size.height)
            let bar = CGRect(x: x, y: (size.height - height) / 2, width: 2, height: height)
            context.fill(Path(bar), with: .color(.secondary.opacity(0.65)))
          }
        }
        Rectangle().fill(MIRATheme.Color.forest.opacity(0.14))
          .overlay(alignment: .leading) { Capsule().fill(MIRATheme.Color.forest).frame(width: 3) }
          .overlay(alignment: .trailing) { Capsule().fill(MIRATheme.Color.forest).frame(width: 3) }
          .frame(width: width).offset(x: unit * CGFloat(start))
      }
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0).onChanged { value in
        if dragStart == nil { dragStart = start; dragLength = length; previewsSection = false }
        let offset = Int((value.translation.width / max(unit, 0.001)).rounded())
        moveClip(to: min(limit, max(0, (dragStart ?? start) + offset)), length: dragLength ?? length)
      }.onEnded { _ in dragStart = nil; dragLength = nil })
    }.frame(height: 62)
      .accessibilityElement().accessibilityLabel("Clip start")
      .accessibilityValue(clipTime(start))
      .accessibilityAdjustableAction { direction in
        previewsSection = false
        moveClip(to: min(limit, max(0, start + (direction == .increment ? 1 : -1))), length: length)
      }
  }

  private func moveClip(to start: Int, length: Int) {
    guard var track = editedTrack else { return }
    track.clipStart = start
    track.clipDuration = length
    editedTrack = track.adjustedForPost(videoSeconds: videoLimit)
  }

  @ViewBuilder private func clipTiming(start: Int, length: Int, total: Int) -> some View {
    if let videoLimit, video != nil {
      HStack {
        Text("Start \(clipTime(start))")
        Spacer()
        Text("End \(clipTime(start + length))")
      }.font(.subheadline.monospacedDigit())
      let maxLength = min(total - start, videoLimit)
      if maxLength > 1 {
        VStack(alignment: .leading, spacing: 4) {
          Text("Duration \(clipTime(length))").font(.subheadline.monospacedDigit())
          Slider(value: Binding(get: { Double(length) }, set: { newValue in
            previewsSection = false
            editedTrack?.clipDuration = Int(newValue.rounded())
            editedTrack?.fillsVideo = Int(newValue.rounded()) == min(total, videoLimit)
          }), in: 1...Double(maxLength), step: 1)
          .accessibilityLabel("Music duration").accessibilityValue(clipTime(length))
        }
      } else { Text("Duration \(clipTime(length))").font(.subheadline.monospacedDigit()) }
      Text(isStory ? "Story \(clipTime(videoLimit)) · Available audio \(clipTime(total))"
          : "Slide \(videoIndex ?? 1) · Video \(clipTime(videoLimit)) · Available audio \(clipTime(total))")
        .font(.footnote).foregroundStyle(.secondary)
      if waveformFinished && waveform.isEmpty {
        Text("Waveform unavailable · Time ruler").font(.caption).foregroundStyle(.secondary)
      }
    } else {
      HStack { Text(clipTime(start)); Spacer(); Text(clipTime(start + length)) }
        .font(.subheadline.monospacedDigit())
    }
  }

  private func clipTime(_ seconds: Int) -> String {
    String(format: "%d:%02d", seconds / 60, seconds % 60)
  }

  private var musicLibraryToggle: some View {
    HStack(spacing: 8) {
      musicLibraryToggleButton(title: homePost ? "All" : "All music", systemImage: "music.note.list", isSelected: !isShowingFavoritesOnly) {
        isShowingFavoritesOnly = false
      }
      musicLibraryToggleButton(
        title: "Favorites",
        systemImage: "heart.fill",
        isSelected: isShowingFavoritesOnly,
        count: favoriteTracks.count
      ) {
        query = ""
        isSearchFocused = false
        isShowingFavoritesOnly = true
      }
    }
    .accessibilityElement(children: .contain)
  }

  private func musicLibraryToggleButton(
    title: String,
    systemImage: String,
    isSelected: Bool,
    count: Int? = nil,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 7) {
        if !homePost { Image(systemName: systemImage).font(.system(size: 13, weight: .bold)) }
        Text(title)
          .font(.system(size: 13, weight: .bold))
        if !homePost, let count, count > 0 {
          Text("\(count)")
            .font(.system(size: 11, weight: .heavy))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(isSelected ? Color.white.opacity(0.18) : MIRATheme.Color.surface)
            .clipShape(Capsule())
        }
      }
      .foregroundStyle(isSelected ? Color.white : MIRATheme.Color.textPrimary)
      .frame(maxWidth: .infinity)
      .frame(height: 38)
      .background(isSelected ? MIRATheme.Color.forest : MIRATheme.Color.surfaceSoft.opacity(0.84))
      .clipShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
  }

  private var shouldShowFavoritesSection: Bool {
    !homePost && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isShowingFavoritesOnly
  }

  private var visibleTracks: [MIRAAudiusTrack] {
    guard shouldShowFavoritesSection else { return tracks }
    return tracks.filter { !favoriteTrackIds.contains($0.resolvedTrackId) }
  }

  private func musicSectionHeader(_ title: String) -> some View {
    Text(title)
      .font(.system(size: 12, weight: .bold))
      .foregroundStyle(MIRATheme.Color.textMuted)
      .textCase(.uppercase)
      .padding(.horizontal, MIRATheme.Space.md)
      .padding(.top, title.hasPrefix("Favorite") ? MIRATheme.Space.sm : MIRATheme.Space.md)
      .padding(.bottom, 6)
  }

  private var emptyFavoritesRow: some View {
    Button { Task { await loadFavorites() } } label: { HStack(spacing: MIRATheme.Space.sm) {
      Image(systemName: "heart")
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(MIRATheme.Color.forest)
        .frame(width: 42, height: 42)
        .background(MIRATheme.Color.forestSoft.opacity(0.72))
        .clipShape(Circle())
      VStack(alignment: .leading, spacing: 3) {
        Text(favoritesError ?? (favoritesLoaded ? "No favorite sounds yet" : "Loading saved music…"))
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(MIRATheme.Color.textPrimary)
        Text(favoritesError == nil ? "Tap the heart on any track to save it here." : "Your saved favorites have not been removed.")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(MIRATheme.Color.textSecondary)
      }
      Spacer()
    }
    .padding(.horizontal, MIRATheme.Space.md)
    .padding(.vertical, 10)
    }.buttonStyle(.plain)
  }

  private var emptySearchRow: some View {
    VStack(spacing: MIRATheme.Space.xs) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 24, weight: .semibold))
        .foregroundStyle(MIRATheme.Color.forest)
      Text("No tracks found")
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(MIRATheme.Color.textPrimary)
      Text("Try another song, artist, or mood.")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(MIRATheme.Color.textSecondary)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, MIRATheme.Space.xl)
  }

  private var musicSkeletonRow: some View {
    HStack(spacing: MIRATheme.Space.sm) {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(MIRATheme.Color.forestSoft.opacity(0.75))
        .frame(width: 52, height: 52)
      VStack(alignment: .leading, spacing: 8) {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(MIRATheme.Color.surfaceSoft)
          .frame(width: 180, height: 13)
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(MIRATheme.Color.surfaceSoft.opacity(0.72))
          .frame(width: 112, height: 11)
      }
      Spacer()
    }
    .padding(.horizontal, MIRATheme.Space.md)
    .padding(.vertical, 10)
    .redacted(reason: .placeholder)
  }

  @ViewBuilder private func musicTrackRow(_ track: MIRAAudiusTrack) -> some View {
    if homePost {
      let id = track.resolvedTrackId
      HStack(spacing: 12) {
        Button { Task { await togglePreview(track) } } label: {
          CaptroTrackArtwork(url: track.artworkUrl, size: 50)
            .overlay {
              Image(systemName: previewingTrackId == id ? "pause.fill" : "play.fill")
                .font(.caption.bold()).foregroundStyle(.white).padding(5).background(.black.opacity(0.55), in: Circle())
            }
        }.accessibilityLabel("Preview \(track.displayTitle)")
        Button { selectTrackAndClose(track) } label: {
          VStack(alignment: .leading, spacing: 4) {
            Text(track.displayTitle).font(.subheadline.weight(.semibold))
            Text([track.displayArtist, durationText(track.duration)].compactMap { $0 }.joined(separator: " · "))
              .font(.footnote).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
        }
        Button { Task { await toggleFavorite(track) } } label: {
          Image(systemName: favoriteTrackIds.contains(id) ? "heart.fill" : "heart")
            .frame(width: 44, height: 44)
        }.disabled(favoriteMutationIds.contains(id))
          .accessibilityLabel(favoriteTrackIds.contains(id) ? "Remove from favorites" : "Add to favorites")
      }.buttonStyle(.plain).padding(.horizontal, MIRATheme.Space.md).padding(.vertical, 8)
    } else { legacyTrackRow(track) }
  }

  private func legacyTrackRow(_ track: MIRAAudiusTrack) -> some View {
    let trackId = track.resolvedTrackId
    let isSelected = pickerSelection?.resolvedTrackId == trackId
    let isFavorite = favoriteTrackIds.contains(trackId)
    let isMutating = favoriteMutationIds.contains(trackId)
    let isPreviewing = previewingTrackId == trackId
    let isPreviewLoading = previewLoadingTrackId == trackId

    return HStack(spacing: MIRATheme.Space.sm) {
        if let artwork = track.artworkUrl, !artwork.isEmpty {
          RemoteMediaView(url: artwork, isVideo: false)
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(MIRATheme.Color.forestSoft)
            .frame(width: 52, height: 52)
            .overlay {
              Image(systemName: "music.note")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(MIRATheme.Color.forest)
            }
        }

        VStack(alignment: .leading, spacing: 3) {
          Text(track.displayTitle)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(MIRATheme.Color.textPrimary)
            .lineLimit(1)
          HStack(spacing: 6) {
            Text(track.displayArtist)
              .lineLimit(1)
            if let duration = durationText(track.duration) {
              Text("- \(duration)")
            }
          }
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(MIRATheme.Color.textSecondary)
        }

        Spacer(minLength: MIRATheme.Space.sm)

        Button {
          Task { await togglePreview(track) }
        } label: {
          ZStack {
            if isPreviewLoading {
              ProgressView()
                .scaleEffect(0.72)
                .tint(.white)
            } else {
              Image(systemName: isPreviewing ? "pause.fill" : "play.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: isPreviewing ? 0 : 1)
            }
          }
          .frame(width: 38, height: 38)
          .background(MIRATheme.Color.textPrimary)
          .clipShape(Circle())
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(trackId.isEmpty || isPreviewLoading)

        Button {
          Task { await toggleFavorite(track) }
        } label: {
          Image(systemName: isFavorite ? "heart.fill" : "heart")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(isFavorite ? Color.red.opacity(0.86) : MIRATheme.Color.textMuted)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isMutating)

        Button {
          selectTrackAndClose(track)
        } label: {
          Image(systemName: isSelected ? "checkmark.circle.fill" : "plus.circle.fill")
            .font(.system(size: 23, weight: .semibold))
            .foregroundStyle(isSelected ? MIRATheme.Color.forest : MIRATheme.Color.textPrimary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, MIRATheme.Space.md)
      .padding(.vertical, 10)
      .contentShape(Rectangle())
  }

  @MainActor
  private func selectTrackAndClose(_ track: MIRAAudiusTrack) {
    stopPreview()
    if homePost {
      playableSeconds = nil
      measuringFailed = false
      editedTrack = selectedTrack?.resolvedTrackId == track.resolvedTrackId ? selectedTrack : track
      previewsSection = false
      isSearchFocused = false
      editingClip = true
      return
    }
    selectedTrack = track
    CaptroHaptics.light()
    close()
  }

  @MainActor
  private func togglePreview(_ track: MIRAAudiusTrack) async {
    previewsSection = false
    let trackId = track.resolvedTrackId
    guard !trackId.isEmpty else { return }
    if previewingTrackId == trackId {
      stopPreview()
      return
    }

    stopPreview()
    previewLoadingTrackId = trackId
    let stream = await resolvePreviewURL(for: track)
    guard previewLoadingTrackId == trackId, !Task.isCancelled else { return }
    previewLoadingTrackId = nil
    guard let stream, let url = URL(string: stream), url.scheme == "https" else {
      errorMessage = "Could not preview this track."
      return
    }
    let player = AVPlayer(url: url)
    previewPlayer = player
    previewingTrackId = trackId
    player.play()
    CaptroHaptics.light()
  }

  private func resolvePreviewURL(for track: MIRAAudiusTrack) async -> String? {
    let cleanStream = track.streamUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !cleanStream.isEmpty { return cleanStream }
    let encoded = encodedPathComponent(track.resolvedTrackId)
    guard !encoded.isEmpty else { return nil }
    do {
      let resolved: MIRAAudiusTrack = try await api.get("/music/audius/stream/\(encoded)")
      return resolved.streamUrl
    } catch {
      return nil
    }
  }

  @MainActor
  private func stopPreview() {
    previewPlayer?.pause()
    previewPlayer = nil
    previewingTrackId = nil
    previewLoadingTrackId = nil
  }

  @MainActor
  private func loadInitialMusic() async {
    await loadFavorites()
    await loadTrending(force: true)
  }

  @MainActor
  private func loadFavorites() async {
    let scope = favoritesScope
    guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    if !favoritesLoaded, let cached = MIRALocalJSONCache.draft([MIRAAudiusTrack].self,
        key: "music.favorites.v1", scope: scope) {
      favoriteTracks = cached
      favoriteTrackIds = Set(cached.map(\.resolvedTrackId))
    }
    let revision = favoritesRevision
    do {
      let response: MIRAAudiusTrackResponse = try await api.getFresh("/music/audius/favorites")
      guard scope == MIRALocalJSONCache.currentScopeIdentifier, revision == favoritesRevision else { return }
      favoriteTracks = response.tracks
      favoriteTrackIds = Set(response.tracks.map(\.resolvedTrackId))
      favoritesLoaded = true
      favoritesError = nil
      MIRALocalJSONCache.writeDraft(favoriteTracks, key: "music.favorites.v1", scope: scope)
    } catch {
      guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
      favoritesError = "Couldn’t refresh saved music. Tap to retry."
    }
  }

  @MainActor
  private func loadTrending(force: Bool = false) async {
    guard force || !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      let response: MIRAAudiusTrackResponse = try await api.get("/music/audius/trending?limit=24")
      tracks = response.tracks
      errorMessage = nil
    } catch {
      if tracks.isEmpty {
        errorMessage = "Music is temporarily unavailable."
      }
    }
  }

  @MainActor
  private func searchTracks() async {
    let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if clean.count < 2 {
      await loadTrending()
      return
    }
    guard !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    var components = URLComponents()
    components.queryItems = [
      URLQueryItem(name: "q", value: clean),
      URLQueryItem(name: "limit", value: "24"),
    ]
    let queryString = components.percentEncodedQuery ?? ""
    do {
      let response: MIRAAudiusTrackResponse = try await api.get("/music/audius/search?\(queryString)")
      tracks = response.tracks
      errorMessage = nil
    } catch {
      errorMessage = "Could not search music. Try again."
    }
  }

  @MainActor
  private func toggleFavorite(_ track: MIRAAudiusTrack) async {
    let trackId = track.resolvedTrackId
    guard !trackId.isEmpty, !favoriteMutationIds.contains(trackId) else { return }
    guard favoritesScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    favoritesRevision += 1
    favoriteMutationIds.insert(trackId)
    defer { favoriteMutationIds.remove(trackId) }

    let wasFavorite = favoriteTrackIds.contains(trackId)
    if wasFavorite {
      favoriteTrackIds.remove(trackId)
      favoriteTracks.removeAll { $0.resolvedTrackId == trackId }
    } else {
      favoriteTrackIds.insert(trackId)
      favoriteTracks.removeAll { $0.resolvedTrackId == trackId }
      favoriteTracks.insert(track, at: 0)
    }

    do {
      if wasFavorite {
        let encoded = encodedPathComponent(trackId)
        let _: EmptyResponse = try await api.delete("/music/audius/favorites/\(encoded)")
      } else {
        let _: MIRAAudiusFavoriteSaveResponse = try await api.post(
          "/music/audius/favorites",
          body: MIRAAudiusFavoriteBody(track: track)
        )
      }
      guard favoritesScope == MIRALocalJSONCache.currentScopeIdentifier else { return }
      favoritesLoaded = true
      favoritesError = nil
      MIRALocalJSONCache.writeDraft(favoriteTracks, key: "music.favorites.v1", scope: favoritesScope)
      CaptroHaptics.light()
    } catch {
      if wasFavorite {
        favoriteTrackIds.insert(trackId)
        favoriteTracks.removeAll { $0.resolvedTrackId == trackId }
        favoriteTracks.insert(track, at: 0)
        errorMessage = "Could not remove this favorite."
      } else {
        favoriteTrackIds.remove(trackId)
        favoriteTracks.removeAll { $0.resolvedTrackId == trackId }
        errorMessage = "Could not save this favorite."
      }
    }
  }

  private func durationText(_ seconds: Int?) -> String? {
    guard let seconds, seconds > 0 else { return nil }
    return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
  }

  private func encodedPathComponent(_ value: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/?#[]@!$&'()*+,;=")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
  }

  @MainActor
  private func close() {
    stopPreview()
    if let onClose {
      onClose()
    } else {
      dismiss()
    }
  }
}

struct MIRAAudiusFavoriteBody: Encodable {
  let id: String
  let trackId: String
  let title: String
  let artist: String
  let artistId: String?
  let artistHandle: String?
  let artistProfileImage: String?
  let artworkUrl: String?
  let duration: Int?
  let genre: String?
  let playCount: Int?
  let favoriteCount: Int?

  init(track: MIRAAudiusTrack) {
    id = track.resolvedTrackId
    trackId = track.resolvedTrackId
    title = track.displayTitle
    artist = track.displayArtist
    artistId = track.artistId
    artistHandle = track.artistHandle
    artistProfileImage = track.artistProfileImage
    artworkUrl = track.artworkUrl
    duration = track.duration
    genre = track.genre
    playCount = track.playCount
    favoriteCount = track.favoriteCount
  }

  init(post: MIRAPost) {
    let trackId = post.audioTrackId ?? ""
    id = trackId
    self.trackId = trackId
    title = post.audioDisplayTitle ?? "Untitled track"
    artist = post.audioDisplayArtist ?? "Audius artist"
    artistId = nil
    artistHandle = nil
    artistProfileImage = nil
    artworkUrl = post.audioArtworkUrl
    duration = nil
    genre = nil
    playCount = nil
    favoriteCount = nil
  }
}

struct MIRAAudiusFavoriteSaveResponse: Decodable {
  let favorite: Bool
  let track: MIRAAudiusTrack?
}

private struct PostBroadLocationPickerSheet: View {
  let api: MIRAAPIClient
  @Binding var broadLocation: MIRABroadDisplayLocation
  @Binding var showBroadLocation: Bool
  let onClose: (() -> Void)?
  @Environment(\.dismiss) private var dismiss
  @FocusState private var isSearchFocused: Bool
  @State private var query = ""
  @State private var results: [MIRABroadLocationSearchResult] = []
  @State private var isLoading = false
  @State private var errorMessage: String?

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        VStack(spacing: MIRATheme.Space.md) {
          HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
              .foregroundStyle(MIRATheme.Color.textMuted)
            TextField("Search city or country", text: $query)
              .textInputAutocapitalization(.words)
              .autocorrectionDisabled()
              .submitLabel(.search)
              .focused($isSearchFocused)
              .onSubmit { Task { await searchCities(for: cleanQuery) } }
            if !cleanQuery.isEmpty {
              Button {
                query = ""
                results = []
                errorMessage = nil
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .foregroundStyle(MIRATheme.Color.textMuted.opacity(0.75))
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.horizontal, MIRATheme.Space.md)
          .frame(height: 48)
          .background(MIRATheme.Color.surfaceSoft)
          .clipShape(Capsule())

          if let label = broadLocation.label, !label.isEmpty {
            HStack(spacing: 10) {
              Image(systemName: "location.circle.fill")
                .foregroundStyle(MIRATheme.Color.forest)
              Text(label)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(MIRATheme.Color.textPrimary)
                .lineLimit(1)
              Spacer()
              Text(showBroadLocation ? "Visible" : "Hidden")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(showBroadLocation ? MIRATheme.Color.forest : MIRATheme.Color.textMuted)
            }
            .padding(MIRATheme.Space.md)
            .background(MIRATheme.Color.surfaceSoft.opacity(0.72))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
        }
        .padding(MIRATheme.Space.md)

        ScrollView {
          LazyVStack(spacing: 10) {
            if isLoading {
              ProgressView("Finding cities...")
                .tint(MIRATheme.Color.forest)
                .frame(maxWidth: .infinity, minHeight: 64)
            } else if let errorMessage {
              placePickerMessage(errorMessage, systemImage: "exclamationmark.triangle")
            } else if cleanQuery.isEmpty {
              placePickerMessage("Search a broad city/country label like New York, USA. Exact places stay in Add place.", systemImage: "location.circle")
            } else if cleanQuery.count < 2 {
              placePickerMessage("Keep typing to search cities.", systemImage: "text.cursor")
            } else if results.isEmpty {
              placePickerMessage("No city results yet.", systemImage: "mappin.circle")
            }

            ForEach(results) { result in
              Button {
                broadLocation = result.displayLocation
                showBroadLocation = true
                close()
              } label: {
                placeRowTitle(systemImage: "location.circle.fill", name: result.resolvedLabel, subtitle: "City/country label")
              }
              .buttonStyle(.miraPress)
            }
          }
          .padding(.horizontal, MIRATheme.Space.md)
          .padding(.bottom, 28)
        }
      }
      .background(MIRATheme.Color.surface.ignoresSafeArea())
      .navigationTitle("City/country")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel") { close() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Hide") {
            showBroadLocation = false
            close()
          }
          .foregroundStyle(MIRATheme.Color.textMuted)
        }
      }
      .onAppear { isSearchFocused = true }
      .task(id: cleanQuery) {
        let snapshot = cleanQuery
        try? await Task.sleep(nanoseconds: 260_000_000)
        guard !Task.isCancelled else { return }
        await searchCities(for: snapshot)
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }

  private var cleanQuery: String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func placePickerMessage(_ text: String, systemImage: String) -> some View {
    HStack(spacing: MIRATheme.Space.sm) {
      Image(systemName: systemImage)
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(MIRATheme.Color.textMuted)
        .frame(width: 34, height: 34)
        .background(MIRATheme.Color.surfaceSoft)
        .clipShape(Circle())
      Text(text)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(MIRATheme.Color.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer()
    }
    .padding(MIRATheme.Space.md)
    .background(MIRATheme.Color.surface)
    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .stroke(MIRATheme.Color.hairline, lineWidth: 1)
    }
  }

  private func placeRowTitle(systemImage: String, name: String, subtitle: String?) -> some View {
    HStack(spacing: MIRATheme.Space.md) {
      Image(systemName: systemImage)
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(MIRATheme.Color.forest)
        .frame(width: 42, height: 42)
        .background(MIRATheme.Color.forestSoft)
        .clipShape(Circle())
      VStack(alignment: .leading, spacing: 3) {
        Text(name)
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(MIRATheme.Color.textPrimary)
          .lineLimit(1)
        if let subtitle, !subtitle.isEmpty {
          Text(subtitle)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(MIRATheme.Color.textMuted)
            .lineLimit(1)
        }
      }
      Spacer(minLength: MIRATheme.Space.sm)
      Image(systemName: "chevron.right")
        .font(.system(size: 12, weight: .bold))
        .foregroundStyle(MIRATheme.Color.textMuted.opacity(0.65))
    }
    .padding(MIRATheme.Space.md)
    .background(MIRATheme.Color.surface)
    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .stroke(MIRATheme.Color.hairline, lineWidth: 1)
    }
  }

  @MainActor
  private func searchCities(for clean: String) async {
    guard clean.count >= 2 else {
      results = []
      errorMessage = nil
      isLoading = false
      return
    }
    isLoading = true
    do {
      let encoded = clean.addingPercentEncoding(withAllowedCharacters: urlQueryComponentAllowed) ?? clean
      let response: MIRABroadLocationSearchResponse = try await api.get("/mapbox-locations/cities?q=\(encoded)")
      guard !Task.isCancelled, clean == cleanQuery else { return }
      results = response.locations
      errorMessage = nil
      isLoading = false
    } catch {
      guard !Task.isCancelled, clean == cleanQuery else { return }
      results = []
      errorMessage = "City search could not load."
      isLoading = false
    }
  }

  private func close() {
    if let onClose {
      onClose()
    } else {
      dismiss()
    }
  }

  private var urlQueryComponentAllowed: CharacterSet {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&=?+")
    return allowed
  }
}

struct PostLocationPickerSheet: View {
  let meetingSpot: Bool
  @Binding var selectedPlace: MIRAExactPostPlace?
  let onClose: (() -> Void)?
  var choosingArea = false
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @StateObject private var suggestions = CaptroPlaceSuggestions()
  @State private var selection: MKLocalSearchCompletion?
  @State private var retrySelection: MKLocalSearchCompletion?
  @State private var errorMessage: String?
  @State private var activeSearch: MKLocalSearch?
  @FocusState private var isSearchFocused: Bool

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        HStack(spacing: 10) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField(choosingArea ? "Search for an area" : "Search for a place or address", text: $query)
            .textInputAutocapitalization(.words).autocorrectionDisabled()
            .submitLabel(.search).focused($isSearchFocused)
            .accessibilityIdentifier("composer.location.search")
          if selection != nil || suggestions.showProgress {
            ProgressView().controlSize(.small).accessibilityLabel(selection == nil ? "Searching" : "Checking address")
          }
          if !query.isEmpty {
            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
              .accessibilityLabel("Clear search").frame(minWidth: 44, minHeight: 44)
          }
        }
        .font(.body).padding(.leading, 12)
        .frame(minHeight: 44)
        .background(MIRATheme.Color.surfaceSoft, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
        if let message = errorMessage ?? suggestions.errorMessage {
          HStack {
            Text(message).font(.footnote).foregroundStyle(.secondary)
            Spacer()
            if let retrySelection {
              Button("Try again") { select(retrySelection) }.frame(minHeight: 44)
            } else if suggestions.errorMessage != nil {
              Button("Try again") { suggestions.search(cleanQuery) }.frame(minHeight: 44)
            }
          }.padding(.horizontal, 20)
        }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            if suggestions.noMatches {
              Text("No matches yet. Try a few more letters or a different place.")
                .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
            }
            ForEach(suggestions.results, id: \.self) { completion in
              CaptroSelectionRow(
                title: completion.title,
                subtitle: completion.subtitle.isEmpty ? nil : CaptroActivityCreation.suggestionLocation(completion.subtitle),
                symbol: "mappin"
              ) { select(completion) }
              .accessibilityIdentifier("composer.location.suggestion")
              Divider()
            }
            Text("Apple Maps").font(.caption).foregroundStyle(.secondary).padding(.top, 16)
          }.padding(.horizontal, 20).padding(.bottom, 20)
        }.scrollDismissesKeyboard(.never)
      }
      .background(MIRATheme.Color.surface)
      .navigationTitle(choosingArea ? "Choose area" : meetingSpot ? "Meeting spot" : "Location").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { close() } }
        if !meetingSpot && selectedPlace != nil {
          ToolbarItem(placement: .confirmationAction) { Button("Remove", role: .destructive) { selectedPlace = nil; close() } }
        }
      }
      .task { isSearchFocused = true }
      .onChange(of: cleanQuery) { _, fragment in
        cancelSelection()
        suggestions.search(fragment)
      }
      .task(id: selection) {
        if let selection { await resolve(selection, for: cleanQuery) }
      }
      .onDisappear { cancelSelection(); suggestions.cancel() }
    }
    .tint(MIRATheme.Color.forest)
    .presentationDetents([.large]).presentationDragIndicator(.visible)
  }
  private var cleanQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private func close() {
    cancelSelection()
    suggestions.cancel()
    if let onClose { onClose() } else { dismiss() }
  }

  private func cancelSelection() {
    activeSearch?.cancel()
    activeSearch = nil
    selection = nil
    retrySelection = nil
    errorMessage = nil
  }

  private func select(_ completion: MKLocalSearchCompletion) {
    guard suggestions.fragment == cleanQuery, selection !== completion,
          suggestions.results.contains(where: { $0 === completion }) else { return }
    cancelSelection()
    selection = completion
  }

  @MainActor private func resolve(_ completion: MKLocalSearchCompletion, for clean: String) async {
    guard !Task.isCancelled, selection === completion, suggestions.fragment == clean else { return }
    // Resolve the precise row the person tapped, never a best guess for the typed text.
    let request = MKLocalSearch.Request(completion: completion)
    request.resultTypes = [.pointOfInterest, .address]
    let operation = MKLocalSearch(request: request)
    activeSearch = operation
    let timeout = Task {
      try await Task.sleep(for: .seconds(12))
      guard activeSearch === operation else { return }
      cancelSelection()
      retrySelection = completion
      errorMessage = "The address took too long to load."
    }
    defer { timeout.cancel() }
    do {
      let response = try await withTaskCancellationHandler {
        try await operation.start()
      } onCancel: {
        Task { @MainActor in operation.cancel() }
      }
      guard !Task.isCancelled, clean == cleanQuery, activeSearch === operation, selection === completion else { return }
      activeSearch = nil
      selection = nil
      guard let item = response.mapItems.first else {
        errorMessage = "No address was found. Choose another result."
        return
      }
      let place = MIRAExactPostPlace(mapItem: item)
      if meetingSpot {
        guard item.placemark.subThoroughfare?.isEmpty == false,
              item.placemark.thoroughfare?.isEmpty == false, place.isMeetingSpot else {
          errorMessage = "Choose a public place with a building number, street and city."
          return
        }
      }
      selectedPlace = place
      close()
    } catch {
      guard !Task.isCancelled, clean == cleanQuery, activeSearch === operation, selection === completion else { return }
      activeSearch = nil
      selection = nil
      retrySelection = completion
      errorMessage = "Couldn’t check that address. Your draft is unchanged."
    }
  }
}

@MainActor
private final class CaptroPlaceSuggestions: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
  @Published private(set) var results: [MKLocalSearchCompletion] = []
  @Published private(set) var errorMessage: String?
  @Published private(set) var showProgress = false
  @Published private(set) var noMatches = false
  private(set) var fragment = ""
  private var active: MKLocalSearchCompleter?
  private var pending: Task<Void, Never>?

  func search(_ text: String) {
    cancel()
    fragment = text
    results = []
    errorMessage = nil
    noMatches = false
    guard text.count >= 2 else { return }
    pending = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(130))
        guard let self, self.fragment == text else { return }
        // A distinct completer per debounced fragment lets us reject a late callback
        // even if a user typed, erased, and typed the same fragment again.
        let lookup = MKLocalSearchCompleter()
        active = lookup
        lookup.delegate = self
        lookup.resultTypes = [.address, .pointOfInterest]
        lookup.queryFragment = text
        try await Task.sleep(for: .milliseconds(400))
        guard active === lookup else { return }
        showProgress = true
        try await Task.sleep(for: .seconds(10))
        guard active === lookup else { return }
        cancel()
        errorMessage = "Place suggestions took too long to load."
      } catch { return }
    }
  }

  func cancel() {
    pending?.cancel()
    pending = nil
    active?.delegate = nil
    active?.cancel()
    active = nil
    showProgress = false
  }

  func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
    guard completer === active else { return }
    results = completer.results
    noMatches = results.isEmpty
    cancel()
  }

  func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
    guard completer === active else { return }
    cancel()
    errorMessage = "Couldn’t load places. Check your connection and try again."
  }
}

private struct PostPeopleTagSheet: View {
  let api: MIRAAPIClient
  @Binding var selectedUsers: [MIRAUser]
  let onClose: (() -> Void)?
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var users: [MIRAUser] = []
  @State private var isLoading = false
  @State private var pendingUsers: [MIRAUser] = []
  @State private var initialized = false
  @State private var searchError: String?
  @State private var searchGeneration = UUID()
  @State private var retryGeneration = 0
  @State private var limitReached = false

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        HStack(spacing: 10) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(MIRATheme.Color.textMuted)
          TextField("Search people", text: $query)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
        .padding(.horizontal, MIRATheme.Space.md)
        .frame(height: 48)
        .background(MIRATheme.Color.surfaceSoft)
        .clipShape(Capsule())
        .padding(MIRATheme.Space.md)

        List {
          if !pendingUsers.isEmpty {
            Section("Tagged") {
              ForEach(pendingUsers) { user in
                personRow(user, selected: true)
                  .listRowBackground(MIRATheme.Color.surface)
              }
            }
          }

          Section(query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 ? "Results" : "Search") {
            if isLoading {
              ProgressView()
                .frame(maxWidth: .infinity, minHeight: 58)
                .listRowBackground(MIRATheme.Color.surface)
            } else if let searchError {
              VStack(alignment: .leading, spacing: 8) {
                Text(searchError)
                Button("Retry search") { retryGeneration += 1 }
              }
            } else if users.isEmpty && query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 {
              Text("No people found.")
            } else {
              ForEach(users) { user in
                personRow(user, selected: pendingUsers.contains(where: { $0.id == user.id }))
                  .listRowBackground(MIRATheme.Color.surface)
              }
            }
          }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
      }
      .background(MIRATheme.Color.surface.ignoresSafeArea())
      .navigationTitle("Tag People")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel") { close() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") { selectedUsers = pendingUsers; close() }
            .fontWeight(.semibold)
        }
      }
      .onAppear {
        if !initialized { pendingUsers = selectedUsers; initialized = true }
      }
      .alert("You can tag up to 10 people.", isPresented: $limitReached) {
        Button("OK", role: .cancel) { }
      }
      .task(id: "\(query)|\(retryGeneration)") {
        do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
        await searchUsers()
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }

  private func personRow(_ user: MIRAUser, selected: Bool) -> some View {
    Button {
      toggle(user)
    } label: {
      HStack(spacing: MIRATheme.Space.md) {
        RemoteAvatar(url: user.profileImage, size: 44)
        VStack(alignment: .leading, spacing: 3) {
          Text(user.displayName)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(MIRATheme.Color.textPrimary)
          if let fullName = user.fullName, fullName != user.displayName {
            Text(fullName)
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(MIRATheme.Color.textMuted)
          }
        }
        Spacer()
        Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
          .font(.system(size: 22, weight: .semibold))
          .foregroundStyle(selected ? MIRATheme.Color.forest : MIRATheme.Color.textMuted)
      }
      .padding(.vertical, 5)
    }
    .buttonStyle(.plain)
  }

  private func toggle(_ user: MIRAUser) {
    if let index = pendingUsers.firstIndex(where: { $0.id == user.id }) {
      pendingUsers.remove(at: index)
    } else if pendingUsers.count < 10 {
      pendingUsers.append(user)
    } else { limitReached = true }
  }

  private func close() {
    if let onClose {
      onClose()
    } else {
      dismiss()
    }
  }

  @MainActor
  private func searchUsers() async {
    let generation = UUID()
    searchGeneration = generation
    searchError = nil
    let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard clean.count >= 2 else {
      users = []
      isLoading = false
      return
    }
    isLoading = true
    defer { if searchGeneration == generation { isLoading = false } }
    do {
      let result: [MIRAUser] = try await api.get("/users/search/\(clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? clean)")
      guard !Task.isCancelled, searchGeneration == generation, clean == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
      users = result
    } catch {
      guard !Task.isCancelled, searchGeneration == generation else { return }
      searchError = "Unable to search. Check your connection and try again."
    }
  }
}

private struct PostHashtagSheet: View {
  @Binding var hashtags: [String]
  let onClose: (() -> Void)?
  @Environment(\.dismiss) private var dismiss
  @State private var draft = ""

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: MIRATheme.Space.md) {
        HStack(spacing: MIRATheme.Space.sm) {
          TextField("Add tag", text: $draft)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, MIRATheme.Space.md)
            .frame(height: 48)
            .background(MIRATheme.Color.surfaceSoft)
            .clipShape(Capsule())

          Button("Add") {
            addTag()
          }
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 74, height: 48)
          .background(canAddTag ? MIRATheme.Color.forest : MIRATheme.Color.textMuted.opacity(0.45))
          .clipShape(Capsule())
          .disabled(!canAddTag)
        }
        .padding(.horizontal, MIRATheme.Space.md)
        .padding(.top, MIRATheme.Space.md)

        if hashtags.isEmpty {
          MIRAEmptyState(title: "No tags yet", message: "Add a few tags to help people understand the post.", systemImage: "number")
            .padding(.top, MIRATheme.Space.xl)
        } else {
          LazyVStack(spacing: MIRATheme.Space.sm) {
            ForEach(hashtags, id: \.self) { tag in
              HStack {
                Text("#\(tag)")
                  .font(.system(size: 17, weight: .semibold))
                  .foregroundStyle(MIRATheme.Color.textPrimary)
                Spacer()
                Button {
                  hashtags.removeAll { $0 == tag }
                } label: {
                  Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(MIRATheme.Color.textMuted)
                }
                .buttonStyle(.plain)
              }
              .padding(MIRATheme.Space.md)
              .background(MIRATheme.Color.surfaceSoft.opacity(0.7))
              .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
          }
          .padding(.horizontal, MIRATheme.Space.md)
        }

        Spacer()
      }
      .background(MIRATheme.Color.surface.ignoresSafeArea())
      .navigationTitle("Tags")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel") { close() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") { close() }
            .fontWeight(.semibold)
        }
      }
    }
    .presentationDetents([.medium])
    .presentationDragIndicator(.visible)
  }

  private var canAddTag: Bool {
    normalizedDraft.count >= 1 && !hashtags.contains(normalizedDraft)
  }

  private var normalizedDraft: String {
    let raw = draft
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
      .lowercased()
    let allowed = raw.filter { $0.isLetter || $0.isNumber || $0 == "_" }
    return String(allowed.prefix(30))
  }

  private func addTag() {
    let clean = normalizedDraft
    guard !clean.isEmpty, !hashtags.contains(clean), hashtags.count < 12 else { return }
    hashtags.append(clean)
    draft = ""
  }

  private func close() {
    if let onClose {
      onClose()
    } else {
      dismiss()
    }
  }
}

public struct CreateStoryNativeView: View {
  let api: MIRAAPIClient
  private let onClose: (() -> Void)?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var showCamera = true
  @State private var isPosting = false
  @State private var storyUploadStage = "Posting story"
  @State private var storyUploadFraction: Double?
  @State private var errorMessage: String?
  @State private var pendingStoryMedia: MIRAPickedMedia?
  @State private var pendingStoryPhotos: [MIRAPickedMedia] = []
  @State private var selectedAudioTrack: MIRAAudiusTrack?
  @State private var showMusicPicker = false
  @State private var storyCaption = ""
  @FocusState private var isStoryCaptionFocused: Bool
  @State private var storyLocation = ""
  @State private var locationDraft = ""
  @State private var showLocationEntry = false
  @State private var showLinkPicker = false
  @State private var linkedItem: MIRAStoryLinkedItem?
  @State private var managedClubs: [StoryClubChoice] = []
  @State private var selectedClub: StoryClubChoice?
  @State private var showClubPicker = false

  public init(api: MIRAAPIClient, initialMedia: MIRAPickedMedia? = nil, onClose: (() -> Void)? = nil) {
    self.api = api
    self.onClose = onClose
    _showCamera = State(initialValue: initialMedia == nil)
    _pendingStoryMedia = State(initialValue: initialMedia)
    _pendingStoryPhotos = State(initialValue: initialMedia.map { $0.kind == .image ? [$0] : [] } ?? [])
  }

  public var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()

      if pendingStoryMedia != nil {
        storyPublishPage(media: pendingStoryMedia)
      } else {
        VStack {
        HStack {
          Button { close() } label: {
            Image(systemName: "xmark")
              .font(.system(size: 24, weight: .regular))
              .foregroundStyle(.white)
              .frame(width: 48, height: 48)
          }
          .disabled(isPosting)
          .accessibilityLabel("Close status creator")

          Spacer()
        }
        .padding(.horizontal, MIRATheme.Space.md)
        .padding(.top, MIRATheme.Space.sm)

        Spacer()

        VStack(spacing: MIRATheme.Space.md) {
          if isPosting {
            ProgressView()
              .tint(.white)
            Text("Posting story...")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.white.opacity(0.82))
          } else if let errorMessage {
            Text(errorMessage)
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.white.opacity(0.86))
              .multilineTextAlignment(.center)

            Button { showCamera = true } label: {
              Label("Try again", systemImage: "camera")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 20)
                .frame(height: 46)
                .background(.white)
                .clipShape(Capsule())
            }
          } else {
            Color.clear
              .frame(width: 1, height: 1)
          }
        }

        Spacer()
      }
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    .miraHideTabBarOnAppear()
    .navigationBarBackButtonHidden(true)
    .statusBarHidden(true)
    .miraStatusBarHidden(true)
    .miraScreenEnter(.modal)
    .onAppear {
      MIRAPlaybackCoordinator.pauseAll(reason: "story_creation_open")
    }
    .task {
      managedClubs = (try? await api.get("/statuses/clubs/managed")) ?? []
    }
    .task(id: pendingStoryMedia?.localID) {
      guard let media = pendingStoryMedia, media.kind == .video, media.sourceDimension?.durationSeconds == nil else { return }
      let dimension = await media.mediaDimension()
      guard !Task.isCancelled, pendingStoryMedia?.localID == media.localID else { return }
      pendingStoryMedia?.sourceDimension = dimension
    }
    .miraFullScreenOverlay(isPresented: $showCamera, background: .black) { closeCamera in
      MIRAStoryLiveCameraView(
        captureMode: .photoAndVideo,
        showsMusicButton: false,
        showsGridOverlay: false,
        dismissesOnCapture: false,
        dismissesOnCancel: false,
        allowsMultiplePhotoCapture: true,
        showsEditButton: false,
        onCapture: { media in
          closeCamera()
          pendingStoryMedia = media
          pendingStoryPhotos = media.kind == .image ? [media] : []
        },
        onCancel: {
          closeCamera()
          DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.08 : MIRATransitionTiming.fullScreenClose)) {
            if pendingStoryMedia == nil { close() }
          }
        },
        onMusic: {
          showMusicPicker = true
        },
        onGallerySelection: { media in
          guard let first = media.first else { return }
          closeCamera()
          pendingStoryMedia = first
          pendingStoryPhotos = media.filter { $0.kind == .image }
        }
      )
      .ignoresSafeArea()
    }
    .miraBottomSheet(isPresented: $showMusicPicker, preferredHeightFraction: 0.78) { closeSheet in
      MIRAAudiusMusicPickerSheet(api: api, selectedTrack: $selectedAudioTrack, onClose: closeSheet,
        homePost: true, video: pendingStoryMedia?.kind == .video ? pendingStoryMedia : nil, isStory: true)
    }
  }

  private func storyPublishPage(media: MIRAPickedMedia?) -> some View {
    GeometryReader { proxy in
      VStack(spacing: 0) {
        HStack {
          Button {
            errorMessage = nil
            showCamera = true
          } label: {
            Image(systemName: "arrow.left")
              .font(.system(size: 20, weight: .medium))
              .foregroundStyle(MIRATheme.Color.textPrimary)
              .frame(width: 48, height: 48)
          }
          .accessibilityLabel("Back to story camera")
          .disabled(isPosting)
          Spacer()
          Text("Story")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(MIRATheme.Color.textPrimary)
          Spacer()
          if isStoryCaptionFocused {
            Button("Done") { isStoryCaptionFocused = false }
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(MIRATheme.Color.textPrimary)
              .frame(minWidth: 48, minHeight: 48)
              .accessibilityLabel("Finish writing status")
          } else {
            Color.clear.frame(width: 48, height: 48)
          }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)

        ScrollView {
          VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
              Group {
                if let media {
                  LocalMediaThumb(media: media, width: 104, height: 156, cornerRadius: 8)
                } else {
                  ZStack {
                    MIRATheme.Color.surfaceSoft
                    Text(storyCaption.isEmpty ? "Your words" : storyCaption)
                      .font(.system(size: 15, weight: .medium))
                      .foregroundStyle(MIRATheme.Color.textPrimary)
                      .multilineTextAlignment(.center)
                      .lineLimit(5)
                      .padding(9)
                  }
                  .frame(width: 104, height: 156)
                  .clipShape(RoundedRectangle(cornerRadius: 8))
                }
              }
              .accessibilityLabel(media == nil ? "Text story preview" : "Selected story media")
              ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10)
                  .stroke(MIRATheme.Color.editorialBorder, lineWidth: 1)
                if storyCaption.isEmpty {
                  Text(media == nil ? "Write your status..." : "Add a caption...")
                    .font(.system(size: 16))
                    .foregroundStyle(MIRATheme.Color.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 13)
                    .allowsHitTesting(false)
                }
                TextEditor(text: $storyCaption)
                  .font(.system(size: 16))
                  .foregroundStyle(MIRATheme.Color.textPrimary)
                  .scrollContentBackground(.hidden)
                  .focused($isStoryCaptionFocused)
                  .padding(7)
                  .onChange(of: storyCaption) { _, value in
                    if value.count > 500 { storyCaption = String(value.prefix(500)) }
                  }
              }
              .frame(height: 156)
                .accessibilityLabel("Story text")
            }
            .padding(.top, 28)
            .padding(.bottom, 28)

            if pendingStoryPhotos.count > 1 {
              VStack(alignment: .leading, spacing: 8) {
                Text("\(pendingStoryPhotos.count) photos")
                  .font(.subheadline.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                  HStack(spacing: 10) {
                    ForEach(pendingStoryPhotos, id: \.localID) { photo in
                      LocalMediaThumb(media: photo, width: 62, height: 82, cornerRadius: 6)
                        .overlay(alignment: .topTrailing) {
                          Button {
                            pendingStoryPhotos.removeAll { $0.localID == photo.localID }
                            pendingStoryMedia = pendingStoryPhotos.first
                          } label: {
                            Image(systemName: "xmark.circle.fill")
                              .foregroundStyle(.white, .black.opacity(0.75))
                              .frame(width: 32, height: 32)
                          }
                          .accessibilityLabel("Remove photo")
                          .disabled(isPosting)
                        }
                    }
                  }
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.bottom, 18)
            }

            Divider()
            if !managedClubs.isEmpty {
              Button { showClubPicker = true } label: {
                storyDetailRow("Post as", value: selectedClub?.name ?? "You", icon: "person.2")
              }
              .buttonStyle(.plain)
              Divider()
            }
            Button {
              locationDraft = storyLocation
              showLocationEntry = true
            } label: {
              storyDetailRow("Add location", value: storyLocation, icon: "mappin")
            }
            .buttonStyle(.plain)
            Divider()
            Button { showLinkPicker = true } label: {
              storyDetailRow("Link to a Captro item", value: linkedItem?.title ?? "", icon: "link")
            }
            .buttonStyle(.plain)
            Divider()
            if media != nil {
              HStack(spacing: 4) {
                Button {
                  isStoryCaptionFocused = false
                  showMusicPicker = true
                } label: {
                  storyDetailRow("Music", value: selectedAudioTrack.map { "\($0.displayTitle) · \($0.displayArtist)" } ?? "", icon: "music.note")
                }
                .accessibilityIdentifier("story.music")
                if selectedAudioTrack != nil {
                  Button { selectedAudioTrack = nil } label: {
                    Image(systemName: "xmark.circle").frame(width: 44, height: 44)
                  }
                  .accessibilityLabel("Remove sound")
                }
              }
              .buttonStyle(.plain)
              .disabled(isPosting)
              Divider()
            }
            if let errorMessage {
              Text(errorMessage)
                .font(.system(size: 14))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 18)
            }
          }
          .padding(.horizontal, 24)
        }
        .scrollDismissesKeyboard(.interactively)

        if !isStoryCaptionFocused {
          Button {
            Task { await submit(media: media) }
          } label: {
            HStack(spacing: 8) {
              if isPosting { ProgressView().tint(MIRATheme.Color.onPrimary) }
              Text(isPosting ? storyUploadStage : "Post Story")
                .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(MIRATheme.Color.onPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(MIRATheme.Color.forest, in: RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .bottom) {
              if let storyUploadFraction, isPosting {
                ProgressView(value: storyUploadFraction)
                  .tint(MIRATheme.Color.onPrimary)
                  .padding(.horizontal, 8)
                  .accessibilityLabel("Story upload progress")
              }
            }
          }
          .disabled(isPosting || (media == nil && storyCaption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
          .opacity(isPosting || media != nil || !storyCaption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 1 : 0.45)
          .padding(.horizontal, 24)
          .padding(.bottom, max(proxy.safeAreaInsets.bottom + 12, 24))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(MIRATheme.Color.appBackground)
    }
    .alert("Location", isPresented: $showLocationEntry) {
      TextField("City or place", text: $locationDraft)
      Button("Save") { storyLocation = String(locationDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Add an optional location label.")
    }
    .sheet(isPresented: $showLinkPicker) {
      StoryPostLinkPicker(api: api, selected: $linkedItem)
    }
    .confirmationDialog("Post status as", isPresented: $showClubPicker) {
      Button("You") { selectedClub = nil }
      ForEach(managedClubs) { club in
        Button("\(club.name) · Public") { selectedClub = club }
      }
    }
    .statusBarHidden(false)
    .miraStatusBarHidden(false)
  }

  private func storyDetailRow(_ title: String, value: String, icon: String) -> some View {
    HStack(spacing: 16) {
      Image(systemName: icon)
        .font(.system(size: 18, weight: .regular))
        .frame(width: 22)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.system(size: 16))
        if !value.isEmpty {
          Text(value).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Spacer()
      Image(systemName: "chevron.right")
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(MIRATheme.Color.textSecondary)
    }
    .foregroundStyle(MIRATheme.Color.textPrimary)
    .frame(minHeight: 62)
    .contentShape(Rectangle())
  }

  private func submit(media: MIRAPickedMedia?) async {
    guard !isPosting else { return }
    let selection = media == nil ? nil : selectedAudioTrack
    let content = storyCaption.trimmingCharacters(in: .whitespacesAndNewlines)
    guard media != nil || !content.isEmpty else {
      errorMessage = "Add a photo, video, or text before posting."
      return
    }
    isPosting = true
    storyUploadStage = "Preparing story"
    storyUploadFraction = nil
    errorMessage = nil
    MIRAPerformanceTimeline.mark("post_upload_start", detail: "story")
    defer {
      isPosting = false
      storyUploadFraction = nil
    }
    do {
      let items: [MIRAPickedMedia?] = pendingStoryPhotos.count > 1
        ? pendingStoryPhotos.map(Optional.some) : [media]
      for (index, item) in items.enumerated() {
        if items.count > 1 { storyUploadStage = "Posting photo \(index + 1) of \(items.count)" }
        var uploaded: String?
        let capturedVideoDuration = try await item?.validatedVideoDuration()
        let clipLimit = capturedVideoDuration.map { max(1, Int(min($0, 60))) } ?? MIRAStatusPreview.photoSeconds
        let music = selection?.adjustedForPost(videoSeconds: clipLimit)
        if let item {
          uploaded = try await MIRAMediaUploadService(api: api, target: .story).upload(
            item,
            onUploadProgress: { fraction in
              Task { @MainActor in
                guard isPosting else { return }
                storyUploadStage = items.count > 1 ? "Posting photo \(index + 1) of \(items.count)" : "Uploading status"
                storyUploadFraction = fraction
              }
            },
            onProcessing: {
              Task { @MainActor in
                guard isPosting else { return }
                storyUploadStage = "Checking media"
                storyUploadFraction = nil
              }
            }
          )
        }
        storyUploadStage = "Publishing status"
        storyUploadFraction = nil
        let _: MIRAStatusPreview = try await api.post(
          "/statuses",
          body: CreateStatusBody(
            content: content,
            image: uploaded,
            backgroundColor: item == nil ? "#F5F1E8" : "#202020",
            textColor: item == nil ? "#111111" : "#FFFFFF",
            locationName: storyLocation.isEmpty ? nil : storyLocation,
            linkedItem: linkedItem,
            clubId: selectedClub?.id,
            visibility: "public",
            mediaType: item?.kind == .video ? "video" : item == nil ? "text" : "image",
            duration: CaptroCaptureReview.storyDuration(for: capturedVideoDuration),
            editorMetadata: item?.editorMetadata,
            audioProvider: music == nil ? nil : "audius",
            audioTrackId: music?.resolvedTrackId,
            audioTitle: music?.displayTitle,
            audioArtist: music?.displayArtist,
            audioArtworkUrl: music?.artworkUrl,
            audioStartTime: music?.clipStart,
            audioDuration: music?.clipDuration
          )
        )
        // A retry after a later photo fails continues with only unpublished photos.
        if items.count > 1 {
          pendingStoryPhotos.removeAll { $0.localID == item?.localID }
          pendingStoryMedia = pendingStoryPhotos.first
        }
      }
      MIRAPerformanceTimeline.mark("post_upload_complete", detail: "story")
      NotificationCenter.default.post(name: Notification.Name("captroStoryDidChange"), object: nil)
      close()
    } catch {
      MIRAPerformanceTimeline.mark("post_upload_failed", detail: "story")
      if let apiError = error as? MIRAAPIError {
        switch apiError {
        case .badStatus(404), .server(404, _, _):
          errorMessage = "Status posting is not available on Captro’s server yet. Your draft is still here."
        case .server(503, "AI_CREDITS_EXHAUSTED", _):
          errorMessage = "Captro's status safety check is unavailable because its AI service is out of credits. Your draft is still here; please try again after service is restored."
        case .server(503, _, _):
          errorMessage = "Status posting is temporarily unavailable. Your draft is still here."
        default:
          errorMessage = "Status could not be posted. Your draft is still here; please try again."
        }
      } else {
        errorMessage = "Status could not be posted. Your draft is still here; please try again."
      }
    }
  }
  private func close() {
    if let onClose {
      onClose()
    } else {
      dismiss()
    }
  }
}

private struct StoryClubChoice: Decodable, Identifiable {
  let id: String
  let name: String
}

private struct StoryPostLinkPicker: View {
  let api: MIRAAPIClient
  @Binding var selected: MIRAStoryLinkedItem?
  @Environment(\.dismiss) private var dismiss
  @State private var posts: [MIRAPost] = []
  @State private var discoveryTime = Date()
  private var nextDeadline: Date? {
    posts.compactMap(\.listingDeadline).filter { $0 > discoveryTime }.min()
  }
  @State private var isLoading = true
  @State private var loadFailed = false

  var body: some View {
    NavigationStack {
      Group {
        if isLoading {
          ProgressView("Loading Captro posts")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if loadFailed {
          ContentUnavailableView("Posts unavailable", systemImage: "wifi.exclamationmark", description: Text("Try again later."))
        } else {
          List {
            if selected != nil {
              Button("Remove link") {
                selected = nil
                dismiss()
              }
              .foregroundStyle(.red)
            }
            ForEach(posts.filter { $0.canDiscover(at: discoveryTime) }) { post in
              Button {
                let rawType = post.detailKind == .event ? "meetup" : (post.postType ?? "").lowercased()
                let type = ["club", "meetup", "deal"].contains(rawType)
                  ? rawType : (post.placeId == nil ? "post" : "place")
                let title = (post.title?.isEmpty == false ? post.title : post.content) ?? "Captro post"
                selected = MIRAStoryLinkedItem(type: type, id: post.id, postId: post.id, title: String(title.prefix(120)))
                dismiss()
              } label: {
                VStack(alignment: .leading, spacing: 4) {
                  Text((post.title?.isEmpty == false ? post.title : post.content) ?? "Captro post")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                  Text(post.detailKind == .event ? "Meetup" : (post.postType ?? "Post").capitalized)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                .frame(minHeight: 48, alignment: .leading)
              }
            }
          }
          .listStyle(.plain)
        }
      }
      .navigationTitle("Link a Captro item")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() } } }
    }
    .task(id: nextDeadline) {
      guard let deadline = nextDeadline else { return }
      do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
      discoveryTime = max(Date(), deadline)
    }
    .task {
      do {
        posts = try await api.get("/posts/feed?limit=40")
        isLoading = false
      } catch {
        loadFailed = true
        isLoading = false
      }
    }
  }
}

private func composerHeader(_ title: String) -> some View {
  HStack {
    Text(title)
      .font(.system(size: 24, weight: .semibold))
      .foregroundStyle(MIRATheme.Color.textPrimary)
    Spacer()
  }
}

private func composerTool(_ title: String, systemImage: String) -> some View {
  HStack(spacing: 8) {
    Image(systemName: systemImage)
    Text(title)
  }
  .font(.system(size: 14, weight: .semibold))
  .foregroundStyle(MIRATheme.Color.textPrimary)
  .padding(.horizontal, MIRATheme.Space.md)
  .frame(height: 42)
  .background(MIRATheme.Color.surfaceSoft)
  .clipShape(Capsule())
}

private final class LocalVideoPlayerUIView: UIView {
  override static var layerClass: AnyClass { AVPlayerLayer.self }

  var playerLayer: AVPlayerLayer {
    layer as! AVPlayerLayer
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .black
    playerLayer.videoGravity = .resizeAspect
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    backgroundColor = .black
    playerLayer.videoGravity = .resizeAspect
  }
}

private struct LocalAVPlayerLayerView: UIViewRepresentable {
  let player: AVPlayer?

  func makeUIView(context: Context) -> LocalVideoPlayerUIView {
    LocalVideoPlayerUIView()
  }

  func updateUIView(_ uiView: LocalVideoPlayerUIView, context: Context) {
    uiView.playerLayer.player = player
  }
}

private struct LocalVideoPreview: View {
  let media: MIRAPickedMedia
  @Binding var isPlaying: Bool
  @State private var player: AVPlayer?
  @State private var tempURL: URL?
  @State private var failed = false

  private var signature: String {
    "\(media.fileName)-\(media.data.count)"
  }

  var body: some View {
    ZStack {
      if let player {
        LocalAVPlayerLayerView(player: player)
      } else {
        Color.black.opacity(0.9)
        if failed {
          Image(systemName: "video.slash")
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(.white.opacity(0.72))
        } else {
          ProgressView()
            .tint(.white)
        }
      }
    }
    .task(id: signature) {
      await preparePlayer()
    }
    .onChange(of: isPlaying) { _, playing in
      updatePlayback(playing)
    }
    .onDisappear {
      cleanup()
    }
  }

  private func preparePlayer() async {
    cleanup()
    failed = false
    let data = media.data
    let ext = URL(fileURLWithPath: media.fileName).pathExtension.isEmpty ? "mov" : URL(fileURLWithPath: media.fileName).pathExtension
    let preparedURL = await Task.detached(priority: .utility) { () -> URL? in
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("captro-preview-\(UUID().uuidString).\(ext)")
      do {
        try data.write(to: url, options: .atomic)
        return url
      } catch {
        return nil
      }
    }.value

    guard let preparedURL else {
      failed = true
      return
    }

    tempURL = preparedURL
    let item = AVPlayerItem(url: preparedURL)
    let nextPlayer = AVPlayer(playerItem: item)
    nextPlayer.isMuted = true
    nextPlayer.actionAtItemEnd = .pause
    player = nextPlayer
    updatePlayback(isPlaying)
  }

  private func updatePlayback(_ playing: Bool) {
    guard let player else { return }
    if playing {
      player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
      player.play()
    } else {
      player.pause()
    }
  }

  private func cleanup() {
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    if let tempURL {
      try? FileManager.default.removeItem(at: tempURL)
    }
    tempURL = nil
  }
}

struct LocalMediaThumb: View {
  let media: MIRAPickedMedia
  var width: CGFloat = 96
  var height: CGFloat = 96
  var cornerRadius: CGFloat = 18
  var fitsOriginal = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isVideoPlaying = false

  var body: some View {
    ZStack {
      if media.kind == .image, let image = UIImage(data: media.data) {
        Image(uiImage: image)
          .resizable()
          .aspectRatio(contentMode: fitsOriginal ? .fit : .fill)
      } else {
        LocalVideoPreview(media: media, isPlaying: $isVideoPlaying)
        if !isVideoPlaying {
          Circle()
            .fill(.black.opacity(0.44))
            .frame(width: min(58, min(width, height) * 0.54), height: min(58, min(width, height) * 0.54))
          Image(systemName: "play.fill")
            .font(.system(size: min(28, min(width, height) * 0.24), weight: .bold))
            .foregroundStyle(.white)
            .offset(x: 2)
        }
      }
    }
    .frame(width: width, height: height)
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    .onTapGesture {
      guard media.kind == .video else { return }
      CaptroHaptics.light()
      withAnimation(CaptroMotion.feedChromeAnimation(reduceMotion: reduceMotion)) {
        isVideoPlaying.toggle()
      }
    }
  }
}

private extension MIRAPickedMedia {
  var composerHeightToWidthRatio: CGFloat {
    guard kind == .image,
          let image = UIImage(data: data),
          image.size.width > 0,
          image.size.height > 0 else {
      return MIRAMediaSizing.feedPreviewRatio
    }
    return MIRAMediaSizing.boundedFeedHeightToWidthRatio(image.size.height / image.size.width)
  }
}
