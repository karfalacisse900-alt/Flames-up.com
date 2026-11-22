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
      let fresh: [MIRANotification] = try await api.get("/notifications?limit=60")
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
    do {
      let _: EmptyResponse = try await api.post("/notifications/mark-read", body: ReadBody(ids: [id]))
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
      LazyVStack(spacing: MIRATheme.Space.sm) {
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
          }
          if let error = model.errorMessage { Text(error).font(.footnote) }
        }
      }
      .padding(MIRATheme.Space.md)
    }
    .background(MIRATheme.Color.appBackground)
    .miraScreenEnter(.push)
    .navigationTitle("Notifications")
    .miraNavigationSurface()
    .miraHideTabBarOnAppear()
    .task { await model.load() }
    .refreshable { await model.load(force: true) }
    .navigationDestination(item: $target) { destination in
      switch destination {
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
    guard let destination = CaptroNotificationTarget.resolve(item) else {
      notice = item.body ?? "This activity has no available destination."
      await model.markOpened(item.id)
      return
    }
    do {
      switch destination {
      case .post(let id): targetPost = try await model.api.get("/posts/\(id)")
      case .profile(let id): let _: MIRAUser = try await model.api.get("/users/\(id)")
      case .direct, .group:
        let me: MIRAUser = try await model.api.get("/auth/me"); currentUserID = me.id
      }
      target = destination
      await model.markOpened(item.id)
    } catch { notice = "This activity couldn’t be opened. It may be unavailable, or your connection needs to recover. Try again." }
  }

  private func notificationRow(_ item: MIRANotification) -> some View {
    HStack(spacing: MIRATheme.Space.md) {
      Image(systemName: icon(for: item.type))
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(MIRATheme.Color.forest)
        .frame(width: 44, height: 44)
        .background(MIRATheme.Color.forestSoft)
        .clipShape(Circle())
      VStack(alignment: .leading, spacing: 4) {
        Text(item.title ?? "New activity")
          .font(.body.weight(.semibold))
          .foregroundStyle(MIRATheme.Color.textPrimary)
        if let body = item.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
        Text(body)
          .font(.subheadline)
          .foregroundStyle(MIRATheme.Color.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        if let created = CaptroStoryExpiry.date(item.createdAt) {
          Text(created, style: .relative).font(.caption).foregroundStyle(.secondary)
        }
      }
      Spacer()
      if item.isRead?.value == false {
        Circle().fill(MIRATheme.Color.accent).frame(width: 8, height: 8)
      }
    }
    .padding(MIRATheme.Space.md)
    .miraCardSurface()
  }

  private var notificationSkeleton: some View {
    HStack(spacing: MIRATheme.Space.md) {
      Circle().fill(MIRATheme.Color.surfaceSoft).frame(width: 44, height: 44)
      VStack(alignment: .leading, spacing: 8) {
        RoundedRectangle(cornerRadius: 6).fill(MIRATheme.Color.surfaceSoft).frame(width: 180, height: 14)
        RoundedRectangle(cornerRadius: 6).fill(MIRATheme.Color.surfaceSoft).frame(width: 250, height: 12)
      }
    }
    .padding(MIRATheme.Space.md)
    .miraCardSurface()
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

struct MIRAExactPostPlace: Identifiable, Hashable {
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

  var id: String {
    providerPlaceId ?? [displayName, addressText].compactMap { $0 }.joined(separator: "-")
  }

  var displayName: String {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return clean.isEmpty ? "Place" : clean
  }

  var addressText: String? {
    for value in [formattedAddress, cityCountryText] {
      let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if !clean.isEmpty { return clean }
    }
    return nil
  }

  private var cityCountryText: String? {
    let parts = [city, region, country]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  init(
    provider: String = "apple_mapkit",
    providerPlaceId: String?,
    name: String,
    formattedAddress: String?,
    latitude: Double?,
    longitude: Double?,
    category: String?,
    city: String?,
    region: String?,
    country: String?
  ) {
    self.provider = provider
    self.providerPlaceId = providerPlaceId
    self.name = name
    self.formattedAddress = formattedAddress
    self.latitude = latitude
    self.longitude = longitude
    self.category = category
    self.city = city
    self.region = region
    self.country = country
  }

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
    case startWith, audience, time, add, media, camera, structured, mediaWriting, writingSource, framing
    case detail(PostDetailSheet)
    var id: String {
      switch self {
      case .detail(let detail): return "detail-\(detail.id)"
      default: return String(describing: self)
      }
    }
  }
  @State private var presentation: Presentation?
  @State private var queuedPresentation: Presentation?
  @State private var writingAfterMediaSelection = false
  @State private var writingMediaIndex = 0
  @State private var compositionCardWidth: CGFloat = 320
  @State private var pendingTime = Date()
  @State private var creationCapabilities: CaptroCreationCapabilities?
  @State private var editedAudience = false
  @State private var initialAudience = CaptroCompositionAudience.everyone
  @State private var restoredComposition = false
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
    nonmutating set { draft.mediaItems = newValue }
  }
  @State private var pickerItems: [PhotosPickerItem] = []
  @State private var pendingFramingItems: [MIRAPickedMedia] = []
  @State private var didCommitFraming = false
  @State private var coverMediaRatio = MIRAMediaSizing.feedPreviewRatio
  @State private var composerUser: MIRAUser?
  private var isEditingPostDetails: Bool {
    get { presentation == .structured }
    nonmutating set { if newValue { openPresentation(.structured) } else if presentation == .structured { presentation = nil } }
  }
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
  @State private var editingMedia: MIRAEditorPresentation?
  @State private var editedCameraMedia: MIRAPickedMedia?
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
  @State private var isCameraReviewingMedia = false
  @StateObject private var payoutOnboarding = CaptroPayoutOnboardingCoordinator()
  @StateObject private var sellerIdentity = CaptroSellerIdentityCoordinator()
  @FocusState private var focusedPostDetailsField: PostDetailsFocusField?

  public init(api: MIRAAPIClient, initialMedia: MIRAPickedMedia? = nil, initialAdditionalMedia: [MIRAPickedMedia] = [], initialCaption: String? = nil, activityType: String? = nil, onCreated: ((MIRAPost) -> Void)? = nil, onClose: (() -> Void)? = nil) {
    self.api = api
    self.initialMedia = initialMedia
    self.initialAdditionalMedia = initialAdditionalMedia
    self.initialCaption = initialCaption
    self.onClose = onClose
    self.activityType = activityType.flatMap { ["club", "event", "meetup", "deal"].contains($0) ? $0 : nil }
    self.onCreated = onCreated
    var composition = CaptroCompositionDraft()
    if let type = self.activityType, let kind = CaptroStampKind(rawValue: type) {
      composition.selectedStampKind = kind
      composition.hasSelectedStamp = true
      composition.commerceDraft.enabled = true
      composition.commerceDraft.configureDefaults(for: kind)
      composition.eventDraft.hasSchedule = [.event, .meetup].contains(kind)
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
    .miraFullScreenOverlay(item: $editingMedia, background: .black) { item, closeEditor in
      MIRANativeMediaEditorView(media: item.media, mode: .post, onClose: closeEditor) { edited in
        if item.returnsToCamera {
          editedCameraMedia = edited
        } else if let index = item.replacementIndex, mediaItems.indices.contains(index) {
          let source = mediaItems[index]
          if !draft.originalMediaItems.contains(source) { draft.originalMediaItems.append(source) }
          var updated = mediaItems
          updated[index] = edited
          pendingFramingItems = updated
          writingMediaIndex = index
        } else {
          pendingFramingItems = mediaItems + [edited]
          writingMediaIndex = mediaItems.count
          focusedPostDetailsField = .caption
        }
      }
      .ignoresSafeArea()
    }
    .onChange(of: editingMedia == nil) { _, closed in
      if closed && !pendingFramingItems.isEmpty && presentation != .camera { openPresentation(.framing) }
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
    .task(id: mediaItems.first) {
      guard let cover = mediaItems.first else { return }
      let dimensions = await cover.postMediaDimension()
      coverMediaRatio = 1 / (dimensions.framing?.displayAspectRatio ?? 0.8)
    }
  }

  private var composerPrimaryDraftObservedPage: some View {
    composerLifecyclePage
    .onChange(of: title) { _, _ in cacheComposerDraft() }
    .onChange(of: bodyText) { _, _ in cacheComposerDraft() }
    .onChange(of: mediaItems) { _, _ in cacheComposerDraft(includeMedia: true) }
    .onChange(of: selectedPlace) { _, place in
      if isEventStamp { eventDraft.venueName = place?.displayName ?? ""; eventDraft.address = place?.addressText ?? ""; eventDraft.city = place?.city ?? "" }
      cacheComposerDraft()
    }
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
    .fullScreenCover(isPresented: presentationBinding(.structured)) {
      stampDetailsPage
    }
    .fullScreenCover(isPresented: presentationBinding(.framing), onDismiss: {
      pendingFramingItems = []
      if didCommitFraming && writingAfterMediaSelection {
        writingAfterMediaSelection = false
        openPresentation(.mediaWriting)
      } else { writingAfterMediaSelection = false }
      didCommitFraming = false
    }) {
      CaptroPostFramingEditor(items: pendingFramingItems, selected: writingMediaIndex, coverMode: draft.isCover) { updated in
        for previous in mediaItems where !updated.contains(where: { $0.localID == previous.localID }) && !draft.originalMediaItems.contains(previous) {
          draft.originalMediaItems.append(previous)
        }
        mediaItems = updated; writingMediaIndex = min(writingMediaIndex, max(0, updated.count - 1)); didCommitFraming = true
        if errorMessage == "Review media framing before publishing. Your originals stay unchanged." { errorMessage = nil }
      }
    }
    .fullScreenCover(isPresented: presentationBinding(.mediaWriting)) {
      CaptroMediaWritingEditor(items: mediaItems, initialIndex: writingMediaIndex, coverMode: draft.isCover) { updated in mediaItems = updated }
    }
    .photosPicker(isPresented: presentationBinding(.media), selection: $pickerItems,
      maxSelectionCount: max(1, CaptroComposerMediaHandoff.maximumItems - mediaItems.count), selectionBehavior: .ordered,
      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
    .fullScreenCover(isPresented: presentationBinding(.camera), onDismiss: {
      if !pendingFramingItems.isEmpty {
        openPresentation(.framing)
      }
    }) {
      MIRAStoryLiveCameraView(captureMode: .photoAndVideo, showsMusicButton: false,
        showsGridOverlay: false, simpleCaptureUI: true,
        onCapture: { media in addCapturedMediaAndContinue(media); presentation = nil },
        onCancel: { writingAfterMediaSelection = false; presentation = nil },
        onGallerySelection: { media in addGalleryMedia(media); presentation = nil })
        .ignoresSafeArea()
    }
    .sheet(item: selectionPresentationBinding, onDismiss: {
      if let next = queuedPresentation { queuedPresentation = nil; openPresentation(next) }
    }) { selection in
      let closeSheet: () -> Void = { activePostDetailSheet = nil }
      Group {
      switch selection {
      case .time: timePicker
      case .detail(.location):
        PostLocationPickerSheet(api: api, selectedPlace: $draft.selectedPlace, onClose: closeSheet)
      case .detail(.city):
        PostBroadLocationPickerSheet(api: api, broadLocation: $broadLocation, showBroadLocation: $showBroadLocation, onClose: closeSheet)
      case .detail(.people):
        PostPeopleTagSheet(api: api, selectedUsers: $taggedUsers, onClose: closeSheet)
      case .detail(.tags):
        PostHashtagSheet(hashtags: $hashtags, onClose: closeSheet)
      case .detail(.music):
        MIRAAudiusMusicPickerSheet(api: api, selectedTrack: $selectedAudioTrack, onClose: closeSheet)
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
  private var addPopoverBinding: Binding<Bool> {
    Binding(get: { presentation == .add || presentation == .writingSource }, set: { shown in
      if shown { openPresentation(.add) }
      else if presentation == .add || presentation == .writingSource { presentation = nil }
    })
  }
  private func openPresentation(_ target: Presentation) {
    writingFocused = false
    focusedPostDetailsField = nil
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    presentation = target
  }
  private func transitionFromSelection(to target: Presentation) {
    queuedPresentation = target
    presentation = nil
  }

  private func resumeQueuedPresentation() {
    guard let next = queuedPresentation else { return }
    queuedPresentation = nil
    openPresentation(next)
  }

  private var postDetailSheetHeightFraction: CGFloat {
    switch activePostDetailSheet {
    case .tags: return 0.50
    case .city: return 0.62
    case .music: return 0.78
    case .aiAssist: return 0.70
    default: return 0.76
    }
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
            mediaTool("Location", "mappin", enabled: true) { activePostDetailSheet = .location }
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
        if activityType != nil { Image(systemName: "chevron.down").font(.caption) }
      }.font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
    }
    .buttonStyle(.plain).foregroundStyle(MIRATheme.Color.forest)
    .accessibilityLabel("Audience, \(draft.audience.title)").accessibilityIdentifier("composer.audience")
    .popover(isPresented: presentationBinding(.audience), attachmentAnchor: .point(.bottomLeading), arrowEdge: .top) { audiencePicker }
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
    if let validation = draft.writingValidationMessage { fieldError(validation) }
    if legacyVoiceDraft != nil {
      Text("Your saved voice attachment is retained in the draft and cannot be published.").font(.footnote)
    }
  }

  private var composerPreview: some View {
    GeometryReader { proxy in
      TabView(selection: $writingMediaIndex) {
        ForEach(Array(mediaItems.enumerated()), id: \.element.localID) { index, item in
          CaptroPickedMediaPreview(media: item, size: proxy.size)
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
    }.aspectRatio(1.9, contentMode: .fit).accessibilityIdentifier("composer.preview")
  }

  private var nameLabel: String { selectedStampKind == .deal ? "Deal title" : selectedStampKind.displayName + " name" }

  @ViewBuilder private var activityFields: some View {
    HStack(spacing: 10) {
      RemoteAvatar(url: composerUser?.profileImage, size: 42)
      Text(composerUser?.fullName ?? composerUser?.displayName ?? "You").font(.headline)
      Divider().frame(height: 24)
      audienceControl
    }
    VStack(alignment: .leading, spacing: 5) {
      Text(nameLabel).font(.subheadline).foregroundStyle(.secondary)
      TextField(nameLabel, text: $draft.title).font(.title3).accessibilityLabel(nameLabel)
      if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Text("Required").font(.caption).foregroundStyle(.secondary) }
      if let message = draft.titleValidationMessage { fieldError(message) }
    }
    Divider()
    VStack(alignment: .leading, spacing: 5) {
      Text("Description").font(.subheadline).foregroundStyle(.secondary)
      TextField("Description", text: $draft.bodyText, axis: .vertical).lineLimit(1...)
        .accessibilityIdentifier("activity.description")
      if bodyText.count > draft.bodyCharacterLimit, let message = draft.writingValidationMessage { fieldError(message) }
    }
    Divider()
    if isEventStamp {
      DatePicker("Date and time", selection: $draft.eventDraft.startsAt, displayedComponents: [.date, .hourAndMinute])
        .onChange(of: eventDraft.startsAt) { _, _ in eventDraft.hasSchedule = true }
      if let validation = eventDraft.validationError { fieldError(validation) }
      Divider()
    } else if selectedStampKind == .deal {
      Toggle("Expiration", isOn: $draft.commerceDraft.hasExpiration)
      if commerceDraft.hasExpiration { DatePicker("Ends", selection: $draft.commerceDraft.expiresAt) }
      Divider()
    }
    if selectedStampKind == .club { activityAccess }
    Button { activePostDetailSheet = .location } label: {
      HStack {
        Text(selectedStampKind == .club ? "Location (optional)" : selectedStampKind == .meetup ? "Meeting spot" : selectedStampKind == .deal ? "Redemption location" : "Venue")
        Spacer()
        Text(selectedPlace?.displayName ?? (eventDraft.venueName.isEmpty ? "Add location" : eventDraft.venueName)).foregroundStyle(.secondary)
        Image(systemName: "chevron.right").font(.caption)
      }.frame(minHeight: 44)
    }.buttonStyle(.plain)
    Divider()
    if selectedStampKind == .event { activityAccess }
    DisclosureGroup("More options", isExpanded: $showingMore) {
      VStack(alignment: .leading, spacing: 12) {
        capacitySection
        if selectedStampKind == .deal {
          TextField("Redemption instructions", text: $draft.commerceDraft.redemptionRules, axis: .vertical)
        }
        if selectedStampKind == .club { optionalScheduleSection(label: "Add date (optional)") }
        Button("Add photos or videos") { openPresentation(.media) }.disabled(!canAddMedia)
        if !mediaItems.isEmpty {
          composerPreview
          Button("Edit media") { pendingFramingItems = mediaItems; openPresentation(.framing) }
        }
      }.padding(.top, 10)
    }.frame(minHeight: 44)
    if let validation = commerceDraft.validationError { fieldError(validation) }
    Divider()
    if let capabilitiesError {
      fieldError(capabilitiesError)
      Button("Retry creation access") { Task { await loadCreationCapabilities() } }
    }
  }

  private var activityAccess: some View {
    VStack(alignment: .leading, spacing: 6) {
      DisclosureGroup(isExpanded: $showingAccess) {
        accessSection
      } label: {
        HStack { Text("Access"); Spacer(); Text(commerceDraft.isPaid ? "Paid" : "Free").foregroundStyle(.secondary) }
      }.frame(minHeight: 44).accessibilityIdentifier("activity.access")
      Divider()
    }
  }

  private func fieldError(_ message: String) -> some View {
    Text(message).font(.footnote).foregroundStyle(.red)
  }

  private var intentSelector: some View {
    Button { openPresentation(activityType == nil ? .startWith : .structured) } label: {
      HStack(spacing: 5) {
        Text(draft.structured ? selectedStampKind.displayName : draft.intent.byline)
        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
      }
      .font(.footnote).foregroundStyle(MIRATheme.Color.textSecondary)
      .frame(minHeight: 44, alignment: .leading)
    }
    .accessibilityLabel("Creation intent, \(draft.structured ? selectedStampKind.displayName : draft.intent.byline)")
    .accessibilityIdentifier("composer.intent")
    .popover(isPresented: presentationBinding(.startWith), attachmentAnchor: .point(.bottomLeading), arrowEdge: .top) {
      startWithPicker.onDisappear(perform: resumeQueuedPresentation)
    }
  }

  private var startWithPicker: some View {
    CaptroEditorialMenu(title: "Start with") {
        ForEach([CaptroWritingIntent.free, .cover]) { intent in
          CaptroEditorialMenuRow(title: intent.title, selected: draft.intent == intent && !draft.structured) {
            draft.intent = intent
            selectedStampKind = .social
            hasSelectedStamp = false
            if intent == .cover {
              writingMediaIndex = 0
              writingAfterMediaSelection = mediaItems.isEmpty
              transitionFromSelection(to: mediaItems.isEmpty ? .media : .mediaWriting)
            } else { presentation = nil }
          }
        }
        if missingDraftMediaCount > 0 {
          CaptroEditorialMenuRow(title: "Recover missing attachments") { showMissingDraftMedia = true }
        }
        if loadingCapabilities { ProgressView("Checking creation options…") }
        if let capabilitiesError {
          Text(capabilitiesError).font(.footnote)
          CaptroEditorialMenuRow(title: "Retry creation options") { Task { await loadCreationCapabilities() } }
        }
    }
  }

  private func compositionChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { chipLabel(title, icon: icon) }.buttonStyle(.plain)
  }
  private func chipLabel(_ title: String, icon: String) -> some View {
    Label(title, systemImage: icon).font(.footnote).foregroundStyle(MIRATheme.Color.textSecondary)
      .padding(.horizontal, 12).padding(.vertical, 8)
      .background(MIRATheme.Color.editorialCream)
      .overlay(Rectangle().stroke(MIRATheme.Color.editorialBorder, lineWidth: 0.65))
      .frame(minHeight: 44)
      .contentShape(Rectangle())
  }

  private var composerToolBar: some View {
    HStack {
      Button { openPresentation(.add) } label: {
        Label("Add", systemImage: "plus.circle").font(.subheadline)
          .frame(minHeight: 44)
          .contentShape(Rectangle())
      }.accessibilityIdentifier("composer.add")
        // Add moves down as the composition grows. Let the native presenter
        // choose an edge with space rather than clipping its last rows below it.
        .popover(isPresented: addPopoverBinding, attachmentAnchor: .rect(.bounds), arrowEdge: nil) {
          Group {
            if presentation == .writingSource {
              CaptroEditorialMenu(title: "Text on media") {
                CaptroEditorialMenuRow(title: "Back") { presentation = .add }
                CaptroEditorialMenuRow(title: "Photos & videos") { transitionFromSelection(to: .media) }
                CaptroEditorialMenuRow(title: "Camera") { transitionFromSelection(to: .camera) }
              }
            } else { addPicker }
          }.onDisappear(perform: resumeQueuedPresentation)
        }
      Spacer()
    }
    .buttonStyle(.plain).foregroundStyle(MIRATheme.Color.textSecondary)
  }

  private var addPicker: some View {
    CaptroEditorialMenu(title: "Add") {
      CaptroEditorialMenuRow(title: "Photos & videos") { writingAfterMediaSelection = draft.isCover; transitionFromSelection(to: .media) }
        .disabled(mediaItems.count >= 10 || isLoadingMedia)
      CaptroEditorialMenuRow(title: "Camera") { writingAfterMediaSelection = draft.isCover; transitionFromSelection(to: .camera) }
        .disabled(mediaItems.count >= 10 || isLoadingMedia)
      if !draft.isCover && activityType == nil {
        CaptroEditorialMenuRow(title: "Cover", disclosure: true) {
          draft.intent = .cover
          writingMediaIndex = 0
          writingAfterMediaSelection = mediaItems.isEmpty
          transitionFromSelection(to: mediaItems.isEmpty ? .media : .mediaWriting)
        }
      }
      if !draft.isCover {
        CaptroEditorialMenuRow(title: "Text on media") {
          writingMediaIndex = 0
          writingAfterMediaSelection = mediaItems.isEmpty
          if mediaItems.isEmpty { presentation = .writingSource }
          else { transitionFromSelection(to: .mediaWriting) }
        }.disabled(isLoadingMedia)
      }
    }
  }

  @ViewBuilder private var compositionAttachments: some View {
    if draft.isCover {
      let width = compositionCardWidth
      let index = min(writingMediaIndex, mediaItems.count - 1)
      let item = mediaItems[index]
      let ratio = item.postFraming?.displayAspectRatio ?? 0.8
      VStack(alignment: .leading, spacing: 4) {
        CaptroPickedMediaPreview(media: item, size: CGSize(width: width, height: width / ratio))
        HStack {
          Menu("Edit cover") {
            Button("Headline") { openPresentation(.mediaWriting) }
            Button("Frame media") { pendingFramingItems = mediaItems; openPresentation(.framing) }
          }.accessibilityIdentifier("composer.editCover")
          if mediaItems.count > 1 {
            Spacer()
            Button { writingMediaIndex = (index + 1) % mediaItems.count } label: { Text("\(index + 1) / \(mediaItems.count)").monospacedDigit() }
              .accessibilityLabel("Next cover media")
          }
          Spacer(); Button("Remove", role: .destructive) { removeMedia(at: index); writingMediaIndex = 0 }
        }.font(.caption).frame(minHeight: 44)
      }
    } else {
    ScrollView(.horizontal) {
      HStack(alignment: .top, spacing: 12) {
        ForEach(mediaItems, id: \.localID) { item in
          let index = mediaItems.firstIndex(where: { $0.localID == item.localID }) ?? 0
          VStack(spacing: 4) {
            CaptroPickedMediaPreview(media: item, size: CGSize(width: 150, height: 150 / (item.postFraming?.displayAspectRatio ?? 0.8)))
              .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
              Menu("Edit") {
                Button("Frame media") { pendingFramingItems = mediaItems; writingMediaIndex = index; openPresentation(.framing) }
                Button("Text on media") { writingMediaIndex = index; openPresentation(.mediaWriting) }
                Button("Photo and video adjustments") { editingMedia = MIRAEditorPresentation(media: item, replacementIndex: index) }
              }
              Spacer()
              Button("Remove", role: .destructive) { removeMedia(at: index) }
            }.font(.caption).frame(minHeight: 44)
          }.frame(width: 150)
        }
      }
    }.scrollIndicators(.hidden)
    }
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
  private func stampPickerDetails(for kind: CaptroStampKind) -> (title: String, subtitle: String, icon: String, tint: Color) {
    switch kind {
    case .club: return ("Club", "Club details", "person.3", MIRATheme.Color.textPrimary)
    case .event: return ("Event", "Event details", "calendar", MIRATheme.Color.textPrimary)
    case .meetup: return ("Meetup", "Meetup details", "person.2", MIRATheme.Color.textPrimary)
    case .deal: return ("Deal", "Offer details", "tag", MIRATheme.Color.textPrimary)
    default: return ("Moment", "", "text.alignleft", MIRATheme.Color.textPrimary)
    }
  }
  private var stampSummary: String {
    if isEventStamp && eventDraft.hasSchedule {
      return eventDraft.startsAt.formatted(date: .abbreviated, time: .shortened)
    }
    return commerceDraft.enabled ? (commerceDraft.isPaid ? "Paid access" : "Free access") : selectedStampKind.displayName
  }

  private var stampDetailsPage: some View {
    NavigationStack {
      Form {
        switch selectedStampKind {
        case .social:
          Section {
            TextField("Title (optional)", text: $draft.title)
              .textInputAutocapitalization(.sentences)
          }
          Section("Type (optional)") {
            Picker("Moment type", selection: $draft.momentType) {
              Text("Thought").tag("Thought")
              Text("Meme").tag("Meme")
              Text("Concern").tag("Concern")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
          }

        case .club:
          Section {
            TextField("Club name", text: $draft.title)
          }
          accessSection
          optionalScheduleSection(label: "Add date (optional)")
          capacitySection

        case .event:
          Section {
            TextField("Event name", text: $draft.title)
          }
          scheduleSection(label: "Date & time")
          accessSection
          capacitySection

        case .meetup:
          Section {
            TextField("Meetup name", text: $draft.title)
          }
          scheduleSection(label: "When")
          accessSection
          capacitySection

        case .deal:
          Section {
            TextField("Title", text: $draft.title)
            TextField("Conditions and redemption instructions", text: $draft.commerceDraft.redemptionRules, axis: .vertical).lineLimit(2...5)
          }
          Section {
            if commerceDraft.hasExpiration {
              DatePicker("Expires", selection: $draft.commerceDraft.expiresAt, displayedComponents: [.date, .hourAndMinute])
              Button("Remove expiration", role: .destructive) { commerceDraft.hasExpiration = false }
            } else {
              Button {
                commerceDraft.hasExpiration = true
              } label: {
                Label("Add expiration (optional)", systemImage: "plus")
              }
            }
          }

        default:
          Section {
            TextField("Title", text: $draft.title)
            TextField("Details (optional)", text: $draft.bodyText, axis: .vertical).lineLimit(3...6)
          }
        }
        if let validation = draft.titleValidationMessage {
          Text(validation).font(.footnote).foregroundStyle(.red)
        }
      }
      .scrollContentBackground(.hidden)
      .scrollDismissesKeyboard(.interactively)
      .listSectionSpacing(16)
      .environment(\.defaultMinListRowHeight, 52)
      .background(MIRATheme.Color.appBackground)
      .tint(MIRATheme.Color.forest)
      .navigationTitle(stampPickerDetails(for: selectedStampKind).title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button { isEditingPostDetails = false } label: { Image(systemName: "chevron.left") }
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel("Back to composition")
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") { cacheComposerDraft(); isEditingPostDetails = false }
            .fontWeight(.semibold)
            .disabled(draft.titleValidationMessage != nil || (stampDetailsRequireTitle && (title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              || (isEventStamp && eventDraft.validationError != nil)
              || (commerceDraft.enabled && commerceDraft.validationError != nil))))
        }
      }
    }
  }

  private var stampDetailsRequireTitle: Bool {
    [.club, .event, .meetup, .deal].contains(selectedStampKind)
  }

  private var accessSection: some View {
    Section("Access") {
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
        Picker("Used for", selection: $draft.commerceDraft.isUsedOutsideApp) {
          Text("In person / service").tag(true)
          Text("Digital access").tag(false)
        }
        if !commerceDraft.isUsedOutsideApp {
          Text("US App Store buyers open a secure browser checkout. Other regions may require an App Store product.")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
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

  private func scheduleSection(label: String) -> some View {
    Section(label) {
      DatePicker("Starts", selection: $draft.eventDraft.startsAt, displayedComponents: [.date, .hourAndMinute])
        .labelsHidden()
    }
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

  private var composerStampContent: CaptroStampContent {
    CaptroStampContent(kind: selectedStampKind,
      title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? selectedStampKind.displayName : title,
      metadata: isEventStamp && !eventDraft.venueName.isEmpty ? eventDraft.venueName : selectedPlace?.displayName,
      description: bodyText.isEmpty ? nil : bodyText,
      footer: nil, actionTitle: selectedStampKind.actionTitle, contributors: [],
      variant: nil, terms: composerStampTerms,
      dateMonth: CaptroStampAdapter.datePart(eventDraft.input.startsAt, timeZone: eventDraft.timeZone, format: "MMM"),
      dateDay: CaptroStampAdapter.datePart(eventDraft.input.startsAt, timeZone: eventDraft.timeZone, format: "dd"))
  }

  private var composerStampTerms: String? {
    guard let input = commerceDraft.input(kind: selectedStampKind, title: title, description: bodyText,
      event: isEventStamp ? eventDraft.input : nil, locationName: selectedPlace?.displayName, address: nil, city: nil) else { return nil }
    if selectedStampKind.stampFamily == "deal" {
      let rules = input.publicData.redemptionRules?.trimmingCharacters(in: .whitespacesAndNewlines)
      return rules?.isEmpty == false ? rules : nil
    }
    guard commerceDraft.validationError == nil, let price = input.prices.min(by: { $0.unitAmount < $1.unitAmount }) else { return "View pricing and terms" }
    let lowest = price.unitAmount == 0 ? "Free" : CaptroMoney.format(minorUnits: price.unitAmount, currency: input.currency) + " one time"
    let amount = input.prices.count > 1 ? "From \(lowest)" : lowest
    if selectedStampKind.stampFamily == "club" { return amount }
    return [CaptroStampAdapter.datePart(input.startsAt, timeZone: input.timezone, format: "MMM d jmm"), amount]
      .compactMap { $0 }.joined(separator: " · ")
  }

  private func removeMedia(at index: Int) {
    guard mediaItems.indices.contains(index) else { return }
    withAnimation(CaptroMotion.feedChromeAnimation(reduceMotion: reduceMotion)) {
      mediaItems.remove(at: index)
      if mediaItems.isEmpty {
        isEditingPostDetails = false
      }
    }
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
      if isEventStamp && eventDraft.validationError != nil { return false }
      if commerceDraft.enabled && commerceDraft.validationError != nil { return false }
    }
    return !mediaItems.isEmpty || draft.structured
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

  private func submit() async {
    guard !isPosting, !isLoadingMedia, canPost else { return }
    if isEventStamp, let error = eventDraft.validationError {
      errorMessage = error
      isEditingPostDetails = true
      return
    }
    if selectedStampKind.commerceContentType != nil, commerceDraft.enabled,
       let error = commerceDraft.validationError {
      errorMessage = error
      isEditingPostDetails = true
      return
    }
    isPosting = true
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
      if commerceDraft.enabled && commerceDraft.isPaid && commerceDraft.isUsedOutsideApp {
        guard await preparePayoutAccountForPublishing() else { return }
      }
      let uploader = postUploader ?? MIRAMediaUploadService(api: api, target: .feedPost)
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
      let eventInput = isEventStamp ? eventDraft.input : nil
      let commerceInput = commerceDraft.input(
        kind: selectedStampKind,
        title: title,
        description: postContent,
        event: eventInput,
        locationName: selectedPlace?.displayName,
        address: selectedPlace?.addressText,
        city: selectedPlace?.city ?? (shouldPublishBroadLocation ? broadLocation.city : nil)
      )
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
        displayLocationSource: shouldPublishBroadLocation ? broadLocation.source : "none",
        displayLocationVisibility: shouldPublishBroadLocation ? "public" : "hidden",
        postType: selectedStampKind.backendPostType,
        event: isEventStamp ? eventDraft.input : nil,
        commerce: commerceInput,
        postResponse: nil, // Never resubmit legacy draft response choices.
        placeId: selectedPlace?.providerPlaceId,
        placeName: selectedPlace?.displayName,
        placeProvider: selectedPlace?.provider,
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
        audioProvider: nil,
        audioTrackId: nil,
        audioTitle: nil,
        audioArtist: nil,
        audioArtworkUrl: nil,
        audioStreamUrl: nil,
        audioStartTime: nil,
        audioDuration: nil,
        voiceAudioId: nil,
        visibility: draft.audience.rawValue,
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
      let message = (error as? MIRAAPIError)?.errorDescription ?? "Post could not be created."
      errorMessage = message
      await persistComposerDraft(uploadStatus: "failed", errorMessage: message, includeMedia: true)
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
    cacheComposerDraft(includeMedia: true)
  }

  @MainActor
  private func preparePostComposerForDisplay() async {
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--captro-quality-composer"), !hasRestoredPostDraft {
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
    if mediaItems.contains(where: { $0.postFraming?.isValid != true }) {
      await prepareDraftMedia()
    }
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
    pendingFramingItems = mediaItems
    writingMediaIndex = previousCount
    errorMessage = "Review media framing before publishing. Your originals stay unchanged."
    openPresentation(.framing)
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
        loaded.append(try await CaptroPostMediaPicker.load(item))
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
    for item in mediaItems where item.postFraming?.isValid != true {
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
      if let ratio = (mediaItems.first ?? prepared.first)?.postFraming?.displayAspectRatio {
        next.postFraming?.displayAspectRatio = ratio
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

  private func continueToPostDetails() {
    editedCameraMedia = nil
    isCameraReviewingMedia = false
    focusedPostDetailsField = .caption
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
    self.draft.audience = CaptroCompositionAudience(rawValue: draft.audience ?? "") ?? .everyone
    self.draft.time = draft.compositionTime
    self.draft.requestID = draft.clientRequestID ?? UUID().uuidString
    initialAudience = self.draft.audience
    hasSelectedStamp = draft.stampType != nil
    selectedStampKind = CaptroStampKind(rawValue: draft.stampType ?? "") ?? .social
    momentType = draft.momentType ?? "Thought"
    eventDraft = draft.eventDraft ?? CaptroEventDraft()
    commerceDraft = draft.commerceDraft ?? CaptroCommerceDraft()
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
    isEditingPostDetails = false
    if let message = draft.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
      errorMessage = message
    }
  }

  private func cacheComposerDraft(includeMedia: Bool = false) {
    guard hasRestoredPostDraft, !isRestoringPostDraft else { return }
    guard !isClosing else { return }
    draftSaveTask?.cancel()
    let needsMediaSnapshot = includeMedia || (!mediaItems.isEmpty && draftMediaSnapshots.count != mediaItems.count)
    draftSaveTask = Task {
      try? await Task.sleep(for: .milliseconds(250))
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
        draftOriginalMediaSnapshots = try await MIRAAppCacheStore.shared.storePostDraftMedia(draft.originalMediaItems)
        draftMediaSnapshots = mediaSnapshots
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
      isEditingPostDetails: isEditingPostDetails,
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
    focusedPostDetailsField = nil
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
    isEditingPostDetails = false
    isLoadingMedia = false
    errorMessage = nil
    editingMedia = nil
    editedCameraMedia = nil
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
    isCameraReviewingMedia = false
  }

  private var hasDraftContent: Bool {
    !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
      !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
      !mediaItems.isEmpty ||
      legacyVoiceDraft != nil ||
      !hashtags.isEmpty ||
      selectedPlace != nil ||
      shouldPublishBroadLocation ||
      hasSelectedStamp ||
      commerceDraft.enabled ||
      postResponse != nil
  }

  @MainActor
  private func preparePayoutAccountForPublishing() async -> Bool {
    do {
      let account = try await api.loadPayoutAccount().account
      if account.ready { return true }
      await persistComposerDraft(uploadStatus: "draft", errorMessage: nil, includeMedia: true)
      if account.sellerIdentityPending {
        if account.identityStatus == "processing" {
          errorMessage = "Stripe is reviewing your identity. Your paid-post draft is saved."
        } else {
          startSellerIdentity()
          errorMessage = nil
        }
      } else if account.payoutSchedule != nil && account.payoutSchedule != "manual" {
        errorMessage = "Payout scheduling needs review before this paid post can go live. Your draft is saved."
      } else {
        startPayoutOnboarding()
        errorMessage = nil
      }
      return false
    } catch {
      let message = (error as? MIRAAPIError)?.errorDescription ?? "Could not open secure payout card setup."
      errorMessage = message
      await persistComposerDraft(uploadStatus: "draft", errorMessage: message, includeMedia: true)
      return false
    }
  }

  @MainActor
  private func startPayoutOnboarding() {
    payoutOnboarding.start(api: api) { result in
      switch result {
      case .success(.complete):
        Task {
          do {
            let account = try await api.loadPayoutAccount().account
            if account.ready {
              errorMessage = nil
            } else if account.sellerIdentityPending || account.needsIdentityVerification {
              errorMessage = "Complete the required identity verification before publishing this paid post."
            } else {
              errorMessage = "Finish adding your payout debit card before publishing this paid post."
            }
          } catch {
            errorMessage = (error as? MIRAAPIError)?.errorDescription ?? "Could not refresh payout card setup."
          }
        }
      case .failure(let error):
        errorMessage = error.localizedDescription
      }
    }
  }

  @MainActor
  private func startSellerIdentity() {
    sellerIdentity.start(api: api) { result in
      switch result {
      case .success(.submitted), .success(.processing):
        errorMessage = "Stripe is reviewing your identity. Your paid-post draft is saved."
      case .success(.alreadyVerified):
        errorMessage = "Identity verified. Finish payout setup, then publish your saved draft."
      case .success(.canceled):
        errorMessage = "Your paid-post draft is saved. Complete seller verification when you're ready."
      case .failure(let error):
        errorMessage = error.localizedDescription
      }
      Task {
        if let confirmed = try? await api.loadSellerIdentity(), confirmed.status == "verified" {
          errorMessage = "Identity verified. Finish payout setup, then publish your saved draft."
        }
      }
    }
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
      country: selectedPlace.country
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
      if !restoredComposition, !editedAudience,
         let saved = UserDefaults.standard.string(forKey: "captro.composer.audience.\(user.id)"),
         let audience = CaptroCompositionAudience(rawValue: saved) {
        draft.audience = audience
        initialAudience = audience
      }
      // Opening the composer never assigns a location or requests location permission.
    } catch {
      broadLocation = MIRABroadDisplayLocation()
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
  @Environment(\.dismiss) private var dismiss
  @FocusState private var isSearchFocused: Bool
  @State private var query = ""
  @State private var tracks: [MIRAAudiusTrack] = []
  @State private var favoriteTracks: [MIRAAudiusTrack] = []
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

          if let selectedTrack {
            VStack(alignment: .leading, spacing: MIRATheme.Space.xs) {
              Text("Selected sound")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(MIRATheme.Color.textMuted)
                .textCase(.uppercase)
              MIRAAudioPreviewButton(
                api: api,
                trackId: selectedTrack.resolvedTrackId,
                title: selectedTrack.displayTitle,
                artist: selectedTrack.displayArtist,
                artworkUrl: selectedTrack.artworkUrl,
                streamUrl: selectedTrack.streamUrl
              )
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
        ToolbarItem(placement: .topBarTrailing) {
          HStack(spacing: MIRATheme.Space.xs) {
            if selectedTrack != nil {
              Button("Remove") {
                selectedTrack = nil
                stopPreview()
              }
                .foregroundStyle(.red.opacity(0.85))
            }
            Button("Done") { close() }
              .fontWeight(.semibold)
          }
        }
      }
      .task { await loadInitialMusic() }
      .onDisappear { stopPreview() }
    }
  }

  private var musicLibraryToggle: some View {
    HStack(spacing: 8) {
      musicLibraryToggleButton(title: "All music", systemImage: "music.note.list", isSelected: !isShowingFavoritesOnly) {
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
        Image(systemName: systemImage)
          .font(.system(size: 13, weight: .bold))
        Text(title)
          .font(.system(size: 13, weight: .bold))
        if let count, count > 0 {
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
    query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isShowingFavoritesOnly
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
    HStack(spacing: MIRATheme.Space.sm) {
      Image(systemName: "heart")
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(MIRATheme.Color.forest)
        .frame(width: 42, height: 42)
        .background(MIRATheme.Color.forestSoft.opacity(0.72))
        .clipShape(Circle())
      VStack(alignment: .leading, spacing: 3) {
        Text("No favorite sounds yet")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(MIRATheme.Color.textPrimary)
        Text("Tap the heart on any track to save it here.")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(MIRATheme.Color.textSecondary)
      }
      Spacer()
    }
    .padding(.horizontal, MIRATheme.Space.md)
    .padding(.vertical, 10)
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

  private func musicTrackRow(_ track: MIRAAudiusTrack) -> some View {
    let trackId = track.resolvedTrackId
    let isSelected = selectedTrack?.resolvedTrackId == trackId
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
    selectedTrack = track
    CaptroHaptics.light()
    close()
  }

  @MainActor
  private func togglePreview(_ track: MIRAAudiusTrack) async {
    let trackId = track.resolvedTrackId
    guard !trackId.isEmpty else { return }
    if previewingTrackId == trackId {
      stopPreview()
      return
    }

    stopPreview()
    previewLoadingTrackId = trackId
    defer { previewLoadingTrackId = nil }
    guard let stream = await resolvePreviewURL(for: track), let url = URL(string: stream) else {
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
    do {
      let response: MIRAAudiusTrackResponse = try await api.get("/music/audius/favorites")
      favoriteTracks = response.tracks
      favoriteTrackIds = Set(response.tracks.map(\.resolvedTrackId))
    } catch {
      favoriteTracks = []
      favoriteTrackIds = []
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

private struct MIRAAudiusFavoriteBody: Encodable {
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
}

private struct MIRAAudiusFavoriteSaveResponse: Decodable {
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

private struct PostLocationPickerSheet: View {
  let api: MIRAAPIClient
  @Binding var selectedPlace: MIRAExactPostPlace?
  let onClose: (() -> Void)?
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var places: [MIRAExactPostPlace] = []
  @State private var isLoading = false
  @State private var errorMessage: String?
  @State private var activeSearch: MKLocalSearch?
  @FocusState private var isSearchFocused: Bool

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        HStack(spacing: 10) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Search places or addresses", text: $query)
            .textInputAutocapitalization(.words).autocorrectionDisabled()
            .submitLabel(.search).focused($isSearchFocused)
            .accessibilityIdentifier("composer.location.search")
          if !query.isEmpty {
            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
              .accessibilityLabel("Clear search").frame(minWidth: 44, minHeight: 44)
          }
        }
        .font(.body).padding(.leading, 12)
        .frame(minHeight: 44)
        .background(MIRATheme.Color.surfaceSoft, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            if isLoading {
              HStack(spacing: 8) { ProgressView(); Text("Searching…").font(.footnote).foregroundStyle(.secondary) }
                .frame(minHeight: 44)
            } else if let errorMessage {
              Text(errorMessage).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
              Button("Try again") { Task { await searchPlaces(for: cleanQuery) } }.frame(minHeight: 44)
            } else if cleanQuery.isEmpty {
              Text("Search for a place or address.").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
            } else if cleanQuery.count < 2 {
              Text("Keep typing to search.").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
            } else if places.isEmpty {
              Text("No places found. Try adding a city.").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
            }
            ForEach(places) { place in
              CaptroSelectionRow(title: place.displayName, subtitle: place.addressText) {
                selectedPlace = place
                close()
              }
              Divider()
            }
            Text("Apple Maps").font(.caption).foregroundStyle(.secondary).padding(.top, 16)
          }.padding(.horizontal, 20).padding(.bottom, 20)
        }.scrollDismissesKeyboard(.interactively)
      }
      .background(MIRATheme.Color.surface)
      .navigationTitle("Location").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { close() } }
        if selectedPlace != nil {
          ToolbarItem(placement: .confirmationAction) { Button("Remove", role: .destructive) { selectedPlace = nil; close() } }
        }
      }
      .task { isSearchFocused = true }
      .onChange(of: query) { _, _ in
        activeSearch?.cancel()
        places = []; errorMessage = nil; isLoading = cleanQuery.count >= 2
      }
      .task(id: cleanQuery) {
        let snapshot = cleanQuery
        do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
        guard !Task.isCancelled else { return }
        await searchPlaces(for: snapshot)
      }
      .onDisappear { activeSearch?.cancel() }
    }
    .tint(MIRATheme.Color.forest)
    .presentationDetents([.large]).presentationDragIndicator(.visible)
  }
  private var cleanQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private func close() { if let onClose { onClose() } else { dismiss() } }

  @MainActor private func searchPlaces(for clean: String) async {
    guard clean.count >= 2 else { isLoading = false; return }
    activeSearch?.cancel()
    let request = MKLocalSearch.Request()
    request.naturalLanguageQuery = clean
    request.resultTypes = [.pointOfInterest, .address]
    let operation = MKLocalSearch(request: request)
    activeSearch = operation
    isLoading = true
    do {
      let response = try await withTaskCancellationHandler {
        try await operation.start()
      } onCancel: {
        Task { @MainActor in operation.cancel() }
      }
      guard !Task.isCancelled, clean == cleanQuery else { return }
      places = response.mapItems.map(MIRAExactPostPlace.init(mapItem:))
      errorMessage = nil; isLoading = false
    } catch {
      guard !Task.isCancelled, clean == cleanQuery else { return }
      places = []; isLoading = false
      errorMessage = "Places couldn’t load. Check your connection and try again."
    }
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
  @State private var storyUploadStage = "Posting status"
  @State private var storyUploadFraction: Double?
  @State private var errorMessage: String?
  @State private var pendingStoryMedia: MIRAPickedMedia?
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
    .miraFullScreenOverlay(isPresented: $showCamera, background: .black) { closeCamera in
      MIRAStoryLiveCameraView(
        captureMode: .photoAndVideo,
        showsMusicButton: false,
        showsGridOverlay: false,
        dismissesOnCapture: false,
        dismissesOnCancel: false,
        showsEditButton: false,
        onCapture: { media in
          closeCamera()
          pendingStoryMedia = media
        },
        onCancel: {
          closeCamera()
          DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.08 : MIRATransitionTiming.fullScreenClose)) {
            if pendingStoryMedia == nil { close() }
          }
        },
        onMusic: {
          showMusicPicker = true
        }
      )
      .ignoresSafeArea()
    }
    .miraBottomSheet(isPresented: $showMusicPicker, preferredHeightFraction: 0.78) { closeSheet in
      MIRAAudiusMusicPickerSheet(api: api, selectedTrack: $selectedAudioTrack, onClose: closeSheet)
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
          Text("New status")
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
              .accessibilityLabel(media == nil ? "Text status preview" : "Selected status media")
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
              .accessibilityLabel("Status text")
            }
            .padding(.top, 28)
            .padding(.bottom, 28)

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
              Button { showMusicPicker = true } label: {
                storyDetailRow("Music", value: selectedAudioTrack?.displayTitle ?? "", icon: "music.note")
              }
              .buttonStyle(.plain)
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
              Text(isPosting ? storyUploadStage : "Post Status")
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
                  .accessibilityLabel("Status upload progress")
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
    let content = storyCaption.trimmingCharacters(in: .whitespacesAndNewlines)
    guard media != nil || !content.isEmpty else {
      errorMessage = "Add a photo, video, or text before posting."
      return
    }
    isPosting = true
    storyUploadStage = "Preparing status"
    storyUploadFraction = nil
    errorMessage = nil
    MIRAPerformanceTimeline.mark("post_upload_start", detail: "story")
    defer {
      isPosting = false
      storyUploadFraction = nil
    }
    do {
      var uploaded: String?
      let capturedVideoDuration = try await media?.validatedVideoDuration()
      if let media {
        uploaded = try await MIRAMediaUploadService(api: api).upload(
          media,
          onUploadProgress: { fraction in
            Task { @MainActor in
              guard isPosting, storyUploadStage == "Preparing status" || storyUploadStage == "Uploading status" else { return }
              storyUploadStage = "Uploading status"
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
          backgroundColor: media == nil ? "#F5F1E8" : "#202020",
          textColor: media == nil ? "#111111" : "#FFFFFF",
          locationName: storyLocation.isEmpty ? nil : storyLocation,
          linkedItem: linkedItem,
          clubId: selectedClub?.id,
          visibility: "public",
          mediaType: media?.kind == .video ? "video" : media == nil ? "text" : "image",
          duration: CaptroCaptureReview.storyDuration(for: capturedVideoDuration),
          editorMetadata: media?.editorMetadata,
          audioProvider: selectedAudioTrack == nil ? nil : "audius",
          audioTrackId: selectedAudioTrack?.resolvedTrackId,
          audioTitle: selectedAudioTrack?.displayTitle,
          audioArtist: selectedAudioTrack?.displayArtist,
          audioArtworkUrl: selectedAudioTrack?.artworkUrl,
          audioStreamUrl: selectedAudioTrack?.streamUrl,
          audioStartTime: selectedAudioTrack == nil ? nil : 0,
          audioDuration: selectedAudioTrack.map { min(max($0.duration ?? 15, 5), 30) }
        )
      )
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
            ForEach(posts) { post in
              Button {
                let rawType = (post.postType ?? "").lowercased()
                let type = ["club", "event", "meetup", "deal"].contains(rawType)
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
                  Text((post.postType ?? "Post").capitalized)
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
