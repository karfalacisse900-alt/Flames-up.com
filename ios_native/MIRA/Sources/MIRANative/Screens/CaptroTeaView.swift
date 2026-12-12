import SwiftUI
import UIKit

struct CaptroTeaDestination: Codable, Hashable {
  let source: String
  let id: String

  var detailPath: String? {
    guard ["activity", "business"].contains(source), UUID(uuidString: id) != nil else { return nil }
    return "/tea/\(source)/\(id)"
  }
}

struct CaptroTeaEntry: Codable, Hashable, Identifiable {
  let id, kind, name, status, color, timestamp: String
  var collectionPrice: Int?
  var collectionCurrency: String?
  var collectionFrom: Bool?
  var onlineUnavailable: Bool?
  var timeZone: String?
  var locationName: String?
  var address: String?
  var paymentModel: String?
  var paymentLabel: String? {
    if let collectionPrice, collectionPrice > 0, let collectionCurrency {
      return (collectionFrom == true ? "From " : "") + CaptroMoney.format(minorUnits: collectionPrice, currency: collectionCurrency) + " · Pay in person"
    }
    if onlineUnavailable == true || paymentModel == "paid" { return "Pay in person" }
    return paymentModel == "free" || collectionPrice == 0 ? "Free" : nil
  }
  var creatorID: String? = nil
  var creatorName: String? = nil
  var creatorPhoto: String? = nil
  var summary: String? = nil
  var startsAt: String? = nil
  var endsAt: String? = nil
  var expiresAt: String? = nil
  var discoveryDeadline: Date? {
    CaptroListingTime.deadline(kind: kind, end: endsAt, expiry: expiresAt)
  }
  func discoverable(at now: Date) -> Bool {
    if ["event", "meetup"].contains(kind) {
      guard let start = startsAt.flatMap(captroTeaDate), let end = discoveryDeadline, end > start,
            !(address ?? "").isEmpty else { return false }
    }
    if ["offer", "deal"].contains(kind), discoveryDeadline == nil { return false }
    return (discoveryDeadline ?? .distantFuture) > now && !["expired", "ended"].contains(status)
  }
  let icon: String?
  let destination: CaptroTeaDestination
  var post: MIRAPost? = nil // Authorized legacy listing without a purchasable.

  var typeLabel: String {
    switch kind {
    case "club": return "Club"
    case "event": return "Meetup"
    case "meetup": return "Meetup"
    case "offer", "deal": return "Deal"
    case "reservation": return "Reservation"
    default: return "Business"
    }
  }

  var statusLabel: String? {
    switch status {
    case "sold_out": return "Sold out"
    case "paused": return "Orders paused"
    default: return nil
    }
  }

}

struct CaptroTeaPage: Codable {
  let items: [CaptroTeaEntry]
  let nextCursor: String?
}

struct CaptroTeaDetails: Decodable {
  let item: CaptroTeaEntry
  let post: MIRAPost?
  let commerce: CaptroCommerceDetails?
  let business: CaptroBusiness?
  let linkedEvents: [CaptroTeaEntry]?
}

enum CaptroTeaPalette: String {
  case sage, navy, lilac, sand, sky

  var color: Color {
    switch self {
    case .sage: return Color(red: 0.57, green: 0.73, blue: 0.53)
    case .navy: return Color(red: 0.13, green: 0.22, blue: 0.42)
    case .lilac: return Color(red: 0.89, green: 0.79, blue: 0.92)
    case .sand: return Color(red: 0.95, green: 0.91, blue: 0.84)
    case .sky: return Color(red: 0.80, green: 0.88, blue: 0.97)
    }
  }

  var ink: Color { self == .navy ? .white : Color(white: 0.07) }
  var iconBackground: Color { .white.opacity(self == .navy ? 0.22 : 0.80) }
}

@MainActor struct CaptroTeaView: View {
  let api: MIRAAPIClient
  let viewerID: String?
  let signIn: () -> Void
  let close: () -> Void
  let rootTab: Bool
  let isActive: Bool

  @State private var entries: [CaptroTeaEntry] = []
  @State private var path = NavigationPath()
  @State private var composing = false
  @State private var created: CaptroTeaConversation?
  @State private var creatingActivity: CaptroStampKind?
  @State private var pendingNote = false
  @State private var pendingActivity: CaptroStampKind?
  @State private var createdActivity: MIRAPost?
  @State private var choosingActivity = false
  @State private var cursor: String?
  @State private var loading = false
  @State private var didLoad = false
  @State private var error: String?
  @State private var receivedAt: Date?
  @ScaledMetric(relativeTo: .subheadline) private var filterSize: CGFloat = 14
  @State private var filter: CaptroNotesFilter = .all
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Namespace private var filterIndicator
  @State private var requestID: UUID?
  @Environment(\.scenePhase) private var listScenePhase
  @State private var restoredScope: String?
  private struct ReadingPosition: Codable {
    var filter: String
    var mixedOrder: [String]
    var anchor: CaptroFeedViewport.Anchor?
  }

  private var queryKey: String { api.presentationScope + ":" }
  private var activityViewportKey: String { "tea-list:" + queryKey + ":" + filter.rawValue }


  init(api: MIRAAPIClient, viewerID: String?, signIn: @escaping () -> Void, close: @escaping () -> Void, rootTab: Bool = false, isActive: Bool = true) {
    self.api = api; self.viewerID = viewerID; self.signIn = signIn; self.close = close
    self.rootTab = rootTab; self.isActive = isActive
    let cached = api.teaDetails.cachedListing()
    _entries = State(initialValue: cached?.entries ?? [])
    _cursor = State(initialValue: cached?.cursor)
    _didLoad = State(initialValue: cached != nil)
    _receivedAt = State(initialValue: cached?.receivedAt)
  }

  @State private var discoveryDate = Date()
  private var nextExpiry: Date? {
    guard filter != .all, isActive else { return nil }
    return entries.compactMap(\.discoveryDeadline).filter { $0 > discoveryDate }.min()
  }

  private var discoveryEntries: [CaptroTeaEntry] {
    entries.filter { entry in
      guard entry.destination.source != "business", entry.discoverable(at: max(discoveryDate, Date())) else { return false }
      if filter == .clubs { return entry.kind == "club" }
      return true
    }
  }

  var body: some View {
    NavigationStack(path: $path) { activityPresentation }
    #if DEBUG
    // Tea is a full-screen presentation: inject the isolated fixture size here,
    // since the presenting Home host's override is not inherited on every OS.
    .transformEnvironment(\.dynamicTypeSize) { size in
      if ProcessInfo.processInfo.arguments.contains("--captro-tea-review"),
         ProcessInfo.processInfo.arguments.contains("--captro-quality-large-text") { size = .accessibility2 }
    }
    #endif
  }

  private var activityPresentation: some View {
    routedContent
      .sheet(isPresented: $choosingActivity, onDismiss: openSelectedActivity) { activityTypePicker }
      .fullScreenCover(item: $creatingActivity, onDismiss: finishActivityCreation) { kind in
        CreatePostNativeView(api: api, activityType: kind.rawValue,
          onCreated: { createdActivity = $0 }, onClose: { creatingActivity = nil })
      }
      .task(id: api.presentationScope) { await restoreReadingPosition() }
      .task(id: nextExpiry) {
        guard let nextExpiry else { return }
        try? await Task.sleep(for: .seconds(max(0, nextExpiry.timeIntervalSinceNow)))
        if !Task.isCancelled { discoveryDate = Date() }
      }
      .onChange(of: listScenePhase) { _, phase in
        if phase == .active { discoveryDate = Date() }
        if phase != .active { saveReadingPosition() }
      }
      .onChange(of: isActive) { _, active in if !active { saveReadingPosition() } }
      .task(id: queryKey + String(isActive) + (restoredScope ?? "")) {
        guard restoredScope == api.presentationScope else { return }
        if isActive, receivedAt.map({ Date().timeIntervalSince($0) >= 30 }) != false {
          await load(reset: true)
        }
      }
      .tint(CaptroTeaStyle.accent)
      .onChange(of: viewerID) { _, _ in
        restoredScope = nil; requestID = nil; loading = false; filter = .all
        path = NavigationPath(); entries = []; cursor = nil; didLoad = false; receivedAt = nil; created = nil; composing = false
        creatingActivity = nil; pendingNote = false; pendingActivity = nil; createdActivity = nil; choosingActivity = false
        api.teaConversations.invalidate()
      }
  }

  private var activityTypePicker: some View {
    CaptroActivityTypePicker(api: api, includesNotes: filter == .all) { kind in
      if let kind { pendingActivity = kind } else { pendingNote = true }
      choosingActivity = false
    }
  }

  private func openSelectedActivity() {
    // Wait for the type sheet's actual dismissal, not a guessed animation delay.
    if pendingNote {
      pendingNote = false
      if viewerID != nil { created = nil; composing = true }
      return
    }
    guard viewerID != nil, let kind = pendingActivity else { return }
    pendingActivity = nil
    creatingActivity = kind
  }

  private var routedContent: some View {
    listContent
      .navigationTitle("")
      .miraNavigationSurface()
      .navigationBarTitleDisplayMode(.inline)
      .toolbar(.visible, for: .navigationBar)
      .toolbar {
        ToolbarItem(placement: .principal) { CaptroTeaHeading() }
        if #available(iOS 26.0, *) {
          ToolbarItem(placement: .topBarTrailing) { postButton }.sharedBackgroundVisibility(.hidden)
          if !rootTab { ToolbarItem(placement: .topBarLeading) { backButton }.sharedBackgroundVisibility(.hidden) }
        } else {
          ToolbarItem(placement: .topBarTrailing) { postButton }
          if !rootTab { ToolbarItem(placement: .topBarLeading) { backButton } }
        }
      }

      .navigationDestination(for: CaptroTeaEntry.self) { entry in
        if entry.destination.source == "post", let post = entry.post {
          CaptroListingPostDetail(post: post, entry: entry, api: api, viewerID: viewerID, signIn: signIn)
        } else if entry.kind == "club", entry.destination.source == "activity" {
          CaptroTeaClubDestination(entry: entry, api: api, viewerID: viewerID, signIn: signIn).tint(MIRATheme.Color.accent)
        } else { CaptroTeaDetailView(entry: entry, api: api, viewerID: viewerID, signIn: signIn).tint(MIRATheme.Color.accent) }
      }
      .navigationDestination(for: CaptroTeaConversation.self) { post in
        CaptroTeaConversationDetail(post: post, api: api, viewerID: viewerID, signIn: signIn)
      }
      .sheet(isPresented: $composing, onDismiss: {
        if let created { path.append(created) }
      }) {
        CaptroTeaComposer(api: api) { post in created = post }
      }
      .navigationDestination(for: MIRAPost.self) { post in
        DiscoverPostDetailNativeView(post: post, api: api)
      }
  }

  private var listContent: some View {
      VStack(spacing: 0) {
        ViewThatFits(in: .horizontal) {
          filterTabs(expanded: true)
          ScrollView(.horizontal, showsIndicators: false) { filterTabs(expanded: false) }
        }
        MIRAHairline(color: CaptroTeaStyle.separator)
        if filter != .all {
          HStack {
            if filter == .activities {
              Text("All activities").font(.subheadline.weight(.semibold))
            }
            Spacer()
            Button(filter == .activities ? "Back to Clubs" : "All activities") {
              filter = filter == .activities ? .clubs : .activities
            }
            .font(.subheadline).frame(minHeight: 44)
            .accessibilityIdentifier("tea.activities")
          }
          .padding(.horizontal, MIRATheme.Layout.listInset)
        }
        // Keep both lists mounted so a tab change never resets either scroll view.
        ZStack {
          activityList
          CaptroTeaConversationsList(
            api: api, active: isActive && path.isEmpty && filter == .all,
            viewerID: viewerID, signIn: signIn, created: created,
            activities: entries, activityCursor: cursor, activitiesLoaded: didLoad,
            activityError: error, loadActivities: { reset in await load(reset: reset) },
            openActivity: { if path.isEmpty { path.append($0) } }
          ) { post in
            if path.isEmpty { path.append(post) }
          }
          .id(api.presentationScope)
          .opacity(filter == .all ? 1 : 0)
          .allowsHitTesting(filter == .all)
          .accessibilityHidden(filter != .all)
        }
      }.background(MIRATheme.Color.appBackground)
      #if DEBUG
      .overlay(alignment: .bottomLeading) {
        if ProcessInfo.processInfo.arguments.contains("--tea-avatar-fixture") {
          VStack {
            Button("Recheck access") { api.teaConversations.invalidate() }.accessibilityIdentifier("tea.test.invalidate")
            TeaReviewRequestCounter()
          }.padding()
        }
      }
      #endif
  }

  private func filterTabs(expanded: Bool) -> some View {
    HStack(spacing: 0) {
      ForEach(CaptroNotesFilter.tabs, id: \.self) { item in
        let selected = filter.selectedTab == item
        Button { filter = item } label: {
          Text(item.rawValue)
            .font(.system(size: filterSize, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? CaptroTeaStyle.accent : MIRATheme.Color.textPrimary)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8).padding(.vertical, 10)
            .frame(maxWidth: expanded ? .infinity : nil, minHeight: 44)
            .overlay(alignment: .bottom) {
              if selected {
                Rectangle().fill(CaptroTeaStyle.accent)
                  .frame(width: 24, height: 2)
                  .matchedGeometryEffect(id: expanded, in: filterIndicator)
                  .accessibilityHidden(true)
              }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("tea.filter." + item.rawValue.lowercased())
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: CaptroMotion.Duration.pageTab), value: filter.selectedTab)
    .padding(.horizontal, 12)
  }

  private var activityList: some View {
      let visible = discoveryEntries
      return List {
        // Keep the inactive list mounted for scroll restoration, but do not
        // expose its initial loading/error status while conversations are shown.
        if filter != .all, visible.isEmpty {
          if error == nil && !didLoad {
            listRow { CaptroNotesPlaceholder(label: filter == .clubs ? "Loading clubs" : "Loading activities") }
          } else if let error {
            listRow { status(message: error, button: "Retry") { Task { await load(reset: true) } } }
          } else if cursor == nil {
            listRow { Text(filter == .clubs ? "No clubs to show yet." : "No activities to show yet.").foregroundStyle(.secondary).padding(.vertical, 16) }
          }
        }
        ForEach(visible) { entry in
          listRow {
            CaptroTeaRow(entry: entry, api: api, viewerID: viewerID, signIn: signIn,
                         open: { if path.isEmpty { path.append(entry) } })
              .background(CaptroFeedViewportMarker(owner: api.teaDetails.listViewport,
                postID: entry.id, feed: activityViewportKey).allowsHitTesting(false))
          }
        }
        if let cursor, error == nil {
          listRow {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
              .accessibilityLabel("Loading more activities")
              .task(id: cursor + filter.rawValue + queryKey) { if filter != .all { await load(reset: false) } }
          }
        } else if !visible.isEmpty, let error {
          listRow { status(message: error, button: "Retry") { Task { await load(reset: cursor == nil) } } }
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(MIRATheme.Color.appBackground)
      .accessibilityIdentifier("tea.list")
      .refreshable { await load(reset: true) }
      .onAppear {
        api.teaDetails.listViewport.select(activityViewportKey)
        api.teaDetails.listViewport.updateOrder(visible.map(\.id))
        api.teaDetails.listViewport.setActive(filter != .all)
      }
      .onDisappear { api.teaDetails.listViewport.setActive(false) }
      .onChange(of: filter) { _, newFilter in api.teaDetails.listViewport.setActive(newFilter != .all) }
      .onChange(of: entries) { _, _ in api.teaDetails.listViewport.updateOrder(visible.map(\.id)) }
      .onChange(of: activityViewportKey) { _, key in
        api.teaDetails.listViewport.select(key)
        api.teaDetails.listViewport.updateOrder(visible.map(\.id))
      }
      .opacity(filter != .all ? 1 : 0)
      .allowsHitTesting(filter != .all)
      .accessibilityHidden(filter == .all)
  }

  private var postButton: some View {
    Button {
      if viewerID == nil { signIn() }
      else { choosingActivity = true }
    } label: {
      Image(systemName: "square.and.pencil").font(.system(size: 20, weight: .medium))
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel("Create a note")
      .accessibilityIdentifier(filter == .all ? "tea.compose" : "tea.createActivity")
      .foregroundStyle(CaptroTeaStyle.accent)
  }
  private func finishActivityCreation() {
    guard let post = createdActivity else { return }
    createdActivity = nil
    // Open the owner's existing details route, including private listings.
    // Refresh through discovery authorization; never insert a private listing.
    requestID = nil; loading = false; receivedAt = nil
    api.teaDetails.invalidate()
    path.append(post)
    Task { await load(reset: true) }
  }
  private var backButton: some View {
    Button(action: close) {
      Image(systemName: "chevron.backward").frame(minWidth: 44, minHeight: 44)
    }.accessibilityLabel("Back to Home").accessibilityIdentifier("tea.back.home")
      .foregroundStyle(MIRATheme.Color.textPrimary)
  }

  private func saveReadingPosition() {
    guard restoredScope == api.presentationScope else { return }
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    let all = filter == .all
    let anchor = all ? api.teaConversations.listViewport.savedAnchor(for: "tea-list")
                     : api.teaDetails.listViewport.savedAnchor(for: activityViewportKey)
    let position = ReadingPosition(filter: filter.rawValue,
      mixedOrder: api.teaConversations.notesList().discovery.committed, anchor: anchor)
    Task { await MIRALocalJSONCache.save(position, key: "timeline.notes.reading.v1", expectedScopeIdentifier: scope) }
  }

  private func restoreReadingPosition() async {
    let owner = api.presentationScope, scope = MIRALocalJSONCache.currentScopeIdentifier
    guard restoredScope != owner else { return }
    let saved = await MIRALocalJSONCache.load(ReadingPosition.self, key: "timeline.notes.reading.v1",
      maxAge: 86400, expectedScopeIdentifier: scope)
    guard !Task.isCancelled, owner == api.presentationScope else { return }
    restoredScope = owner
    guard path.isEmpty, filter == .all, let saved else { return }
    filter = CaptroNotesFilter.restore(saved.filter)
    let model = api.teaConversations.notesList()
    model.discovery.restore(saved.mixedOrder)
    model.objectWillChange.send()
    if filter.rawValue == saved.filter, let anchor = saved.anchor {
      if filter == .all { api.teaConversations.listViewport.restoreSavedAnchor(anchor, for: "tea-list") }
      else { api.teaDetails.listViewport.restoreSavedAnchor(anchor, for: activityViewportKey) }
    }
  }

  private func listRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    content()
      .listRowInsets(EdgeInsets(top: 0, leading: MIRATheme.Layout.listInset, bottom: 0, trailing: MIRATheme.Layout.listInset))
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
  }

  private func status(message: String, button: String, retry: @escaping () -> Void) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(message).font(.subheadline).foregroundStyle(.secondary)
      Button(button, action: retry).frame(minHeight: 44)
    }.padding(.vertical, 10)
  }

  @MainActor private func load(reset: Bool) async {
    guard !loading, reset || cursor != nil else { return }
    loading = true
    let token = UUID(); requestID = token
    let expectedQuery = queryKey
    let owner = api.presentationScope
    let diskScope = MIRALocalJSONCache.currentScopeIdentifier
    let diskKey = "timeline.activities.v1:"
    error = nil
    defer { if requestID == token { loading = false; requestID = nil } }
    if reset, !didLoad, entries.isEmpty,
       let cached = await MIRALocalJSONCache.load(CaptroTeaPage.self, key: diskKey, maxAge: 86400, expectedScopeIdentifier: diskScope) {
      guard owner == api.presentationScope, requestID == token, queryKey == expectedQuery else { return }
      entries = cached.items; cursor = cached.nextCursor; didLoad = true
    }
    guard owner == api.presentationScope, requestID == token, queryKey == expectedQuery else { return }
    var params: [URLQueryItem] = [URLQueryItem(name: "include_posts", value: "1")]
    if !reset, let cursor { params.append(URLQueryItem(name: "cursor", value: cursor)) }
    var path = URLComponents()
    path.path = "/tea"
    if !params.isEmpty { path.queryItems = params }
    do {
      var result: CaptroTeaPage = try await api.getFresh(path.string ?? "/tea")
      var refreshed = result.items
      var visited = Set<String>()
      // Refresh the loaded range atomically. Replacing a paged list with only
      // page one clamps UIKit's offset before the remaining pages arrive.
      while reset, refreshed.count < entries.count, let next = result.nextCursor {
        guard owner == api.presentationScope, requestID == token, queryKey == expectedQuery else { return }
        try Task.checkCancellation()
        guard visited.insert(next).inserted, visited.count <= 16 else { throw MIRAAPIError.decodingFailed }
        var nextPath = URLComponents(); nextPath.path = "/tea"
        nextPath.queryItems = [URLQueryItem(name: "include_posts", value: "1"), URLQueryItem(name: "cursor", value: next)]
        result = try await api.getFresh(nextPath.string ?? "/tea")
        refreshed += result.items
      }
      try Task.checkCancellation()
      guard owner == api.presentationScope, requestID == token, queryKey == expectedQuery else { return }
      var seen = Set(reset ? [] : entries.map(\.id))
      let unique = refreshed.filter { seen.insert($0.id).inserted }
      entries = reset ? unique : entries + unique
      cursor = result.nextCursor
      didLoad = true
      receivedAt = Date()
      api.teaDetails.saveListing(entries, cursor: cursor)
      await MIRALocalJSONCache.save(CaptroTeaPage(items: entries, nextCursor: cursor), key: diskKey, expectedScopeIdentifier: diskScope)
    } catch is CancellationError {
    } catch MIRAAPIError.server(_, let code, _) where code == "TEA_INVALID_PAGE" && !reset {
      guard requestID == token, queryKey == expectedQuery else { return }
      cursor = nil
      error = "Refresh Notes to load more activities."
    } catch {
      guard owner == api.presentationScope, requestID == token, queryKey == expectedQuery, !Task.isCancelled, !CaptroRefreshFailure.isCancellation(error) else { return }
      if CaptroRefreshFailure.deniesFeedAccess(error) {
        entries = []; cursor = nil; didLoad = false
        await MIRALocalJSONCache.remove(key: diskKey, expectedScopeIdentifier: diskScope)
        guard owner == api.presentationScope, requestID == token else { return }
      }
      self.error = CaptroRefreshFailure.message(error, content: "activities", cached: !entries.isEmpty)
    }
  }
}

private struct CaptroActivityTypePicker: View {
  let api: MIRAAPIClient
  let includesNotes: Bool
  let choose: (CaptroStampKind?) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var activityChoices: [CaptroStampKind]?
  @State private var loadError: String?
  @State private var attempt = 0

  var body: some View {
    NavigationStack {
      List {
        if includesNotes {
          Button("Write a Note") { choose(nil) }
        }
        if let loadError {
          Text(loadError).foregroundStyle(.secondary)
          Button("Retry") { attempt += 1 }
        } else if let activityChoices {
          ForEach(activityChoices) { kind in
            Button(includesNotes ? postChoiceTitle(kind) : kind.displayName) { choose(kind) }
              .frame(minHeight: 44)
          }
          if activityChoices.isEmpty && !includesNotes {
            Text("Activity creation is not available for this account.").foregroundStyle(.secondary)
          }
        } else {
          ProgressView("Checking available activities…")
        }
      }
      .navigationTitle(includesNotes ? "Post" : "Create activity")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
    .presentationDetents([.medium, .large])
    .tint(CaptroTeaStyle.accent)
    .task(id: attempt) {
      let owner = api.presentationScope
      loadError = nil
      do {
        let capabilities: CaptroCreationCapabilities = try await api.getFresh("/posts/creation-capabilities")
        guard !Task.isCancelled, owner == api.presentationScope else { return }
        activityChoices = [.club, .deal, .meetup].filter { capabilities.structuredTypes.contains($0.backendPostType) }
      } catch {
        guard !Task.isCancelled, owner == api.presentationScope else { return }
        loadError = (error as? MIRAAPIError)?.errorDescription ?? "Couldn’t check creation access. Try again."
      }
    }
  }

  private func postChoiceTitle(_ kind: CaptroStampKind) -> String {
    switch kind {
    case .club: return "Create a Club"
    case .deal: return "Post a Deal"
    case .meetup: return "Host a Meetup"
    default: return kind.displayName
    }
  }
}

@MainActor struct CaptroTeaRow: View {
  let entry: CaptroTeaEntry
  let api: MIRAAPIClient
  let viewerID: String?
  let signIn: () -> Void
  var showsChevron = true
  var open: (() -> Void)? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let open {
        Button(action: open) { summary }
          .buttonStyle(.plain)
          .accessibilityHint("Opens \(entry.typeLabel.lowercased()) details")
          .accessibilityIdentifier((showsChevron ? "tea.row." : "tea.listing.") + entry.id)
      } else {
        NavigationLink(value: entry) { summary }
          .buttonStyle(.plain)
          .accessibilityIdentifier("tea.linked." + entry.id)
      }
      CaptroInterestButton(entry: entry, api: api, viewerID: viewerID, signIn: signIn)
        .padding(.leading, MIRATheme.Layout.rowAvatar + MIRATheme.Layout.avatarGap)
    }
    .padding(.top, 12).padding(.bottom, 6)
    .overlay(alignment: .bottom) { MIRAHairline(color: CaptroTeaStyle.separator) }
  }

  private var summary: some View {
    HStack(alignment: .top, spacing: MIRATheme.Layout.avatarGap) {
      CaptroTeaIdentity(name: entry.creatorName ?? entry.name, photo: entry.creatorPhoto, size: MIRATheme.Layout.rowAvatar)
      VStack(alignment: .leading, spacing: MIRATheme.Space.textGap) {
        Text(entry.name).miraText(.rowTitle).fixedSize(horizontal: false, vertical: true)
        if let summary = entry.summary, !summary.isEmpty {
          Text(summary).miraText(.preview).lineLimit(2)
        }
        if let label = entry.paymentLabel { Text(label).miraText(.metadata) }
        TeaLinkFlow(spacing: 5) {
          if let name = entry.creatorName, !name.isEmpty { Text(name).miraText(.metadata) }
          TeaConversationTime(value: entry.timestamp)
          Text(entry.typeLabel.uppercased()).miraText(.metadata).foregroundStyle(CaptroTeaStyle.accent)
          if let status = entry.statusLabel { Text(status).miraText(.metadata) }
        }.foregroundStyle(MIRATheme.Color.textSecondary)
      }.frame(maxWidth: .infinity, alignment: .leading)
      if showsChevron {
        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
          .foregroundStyle(MIRATheme.Color.textMuted).padding(.top, 3).accessibilityHidden(true)
      }
    }
    .foregroundStyle(MIRATheme.Color.textPrimary)
    .contentShape(Rectangle())
  }
}

struct TeaIcon: View {
  let symbol: String
  let palette: CaptroTeaPalette
  var body: some View {
    Image(systemName: symbol).font(.subheadline.weight(.semibold))
      .foregroundStyle(palette.ink)
      .frame(width: 29, height: 29)
      .background(palette.color, in: Circle())
      .accessibilityHidden(true)
  }
}

private struct TeaTimestamp: View {
  let entry: CaptroTeaEntry
  var showsStatus = true
  var body: some View {
    if showsStatus, let status = entry.statusLabel {
      Text(status).font(.caption)
    } else if let date = captroBusinessDate(entry.timestamp) {
      Text(date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
        .font(.caption)
    }
  }
}

@MainActor
struct CaptroTeaDetailView: View {
  let entry: CaptroTeaEntry
  let api: MIRAAPIClient
  let viewerID: String?
  let signIn: () -> Void
  @State private var detail: CaptroTeaDetails?
  @State private var commerceModel: PostDetailModel?
  @State private var verified = false
  @State private var detailRequest: UUID?
  @State private var error: String?
  @State private var unavailable = false
  private let viewport: CaptroFeedViewport
  @Environment(\.scenePhase) private var scenePhase

  init(entry: CaptroTeaEntry, api: MIRAAPIClient, viewerID: String?, signIn: @escaping () -> Void) {
    self.entry = entry; self.api = api; self.viewerID = viewerID; self.signIn = signIn
    viewport = api.teaDetails.viewport(for: entry)
    let cached = api.teaDetails.snapshot(for: entry)
    _detail = State(initialValue: cached)
    _unavailable = State(initialValue: api.teaDetails.wasUnavailable(entry))
    _commerceModel = State(initialValue: cached.flatMap { Self.model(for: $0, api: api, viewerID: viewerID) })
  }

  private var displayedEntry: CaptroTeaEntry {
    guard let detail else { return entry }
    var item = detail.item
    item.creatorID = item.creatorID ?? entry.creatorID ?? detail.post?.userId
    item.creatorName = item.creatorName ?? entry.creatorName
    item.creatorPhoto = item.creatorPhoto ?? entry.creatorPhoto
    item.startsAt = detail.commerce?.startsAt ?? item.startsAt ?? entry.startsAt
    item.endsAt = detail.commerce?.endsAt ?? item.endsAt ?? entry.endsAt
    item.address = detail.commerce?.address ?? item.address ?? entry.address
    item.timeZone = detail.commerce?.timeZone ?? item.timeZone ?? entry.timeZone
    item.locationName = detail.commerce?.locationName ?? item.locationName ?? entry.locationName
    item.expiresAt = detail.commerce?.expiresAt ?? item.expiresAt ?? entry.expiresAt
    if let description = detail.commerce?.description, !description.isEmpty {
      item.summary = description
    } else {
      item.summary = item.summary ?? entry.summary
    }
    return item
  }

  private static func model(for detail: CaptroTeaDetails, api: MIRAAPIClient, viewerID: String?) -> PostDetailModel? {
    guard let post = detail.post, let commerce = detail.commerce else { return nil }
    let model = PostDetailModel(post: post, api: api)
    model.commerce = commerce; model.currentUserId = viewerID; model.didAttemptCurrentUserLoad = true
    return model
  }

  var body: some View {
    // List owns a native refresh control even when this detail fits on one page.
    // Keep the facts in one unstyled row so their geometry stays unchanged.
    List {
      VStack(alignment: .leading, spacing: 12) {
        if unavailable {
          Text("This activity is no longer available.").foregroundStyle(MIRATheme.Color.textSecondary).padding(.top, 12)
        } else if let business = detail?.business {
          TeaEntityCard(entry: displayedEntry, location: nil, typeLabel: business.categoryName, showsStatus: verified)
          VStack(spacing: 0) {
          if !business.pickupAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Button {
            captroBusinessDirections(business.name, business.latitude, business.longitude)
          } label: {
            TeaFact(symbol: "location", value: business.pickupAddress, palette: .sky, link: true)
          }.buttonStyle(.plain).accessibilityHint("Opens walking directions")
          }
          if !business.hours.isEmpty {
            TeaFact(symbol: "clock", value: business.hours, palette: .sand)
          }
          }
          NavigationLink {
            CaptroBusinessStorefront(api: api, business: business, isGuest: viewerID == nil)
          } label: {
            Text("View Business").modifier(TeaPrimary()).accessibilityIdentifier("tea.business-action")
          }.buttonStyle(.plain).disabled(!verified)
        } else if let commerceModel {
          TeaActivityContent(entry: displayedEntry, model: commerceModel, verified: verified, viewerID: viewerID, signIn: signIn)
          CaptroInterestButton(entry: displayedEntry, api: api, viewerID: viewerID, signIn: signIn)
            .disabled(!verified)
          if verified, let events = detail?.linkedEvents, !events.isEmpty {
            TimelineView(.explicit([Date()] + events.compactMap(\.discoveryDeadline).filter { $0 > Date() }.sorted())) { _ in
              let current = events.filter { $0.discoverable(at: Date()) }
              if !current.isEmpty { Text("Club meetups").font(.headline).accessibilityAddTraits(.isHeader) }
              ForEach(current) { event in
                CaptroTeaRow(entry: event, api: api, viewerID: viewerID, signIn: signIn)
              }
            }
          }
        } else {
          let info = displayedEntry
          TeaEntityCard(entry: info, location: detail?.commerce?.city, showsStatus: false)
          if let date = CaptroListingTime.label(start: info.startsAt, end: info.endsAt ?? info.expiresAt, zone: info.timeZone) {
            TeaFact(symbol: "calendar", value: date, palette: .lilac)
          }
          if let label = info.paymentLabel { TeaFact(symbol: "ticket", value: label, palette: .sand) }
          if let location = info.address ?? info.locationName {
            TeaFact(symbol: "location", value: location, palette: .sky)
          }
          CaptroInterestButton(entry: info, api: api, viewerID: viewerID, signIn: signIn).disabled(true)
        }
        if let error {
          Text(error).font(.subheadline).foregroundStyle(MIRATheme.Color.textSecondary)
          Button("Retry") { Task { await load() } }.frame(minHeight: 44)
            .accessibilityIdentifier("tea.detail.retry")
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .buttonStyle(.plain)
      .listRowInsets(EdgeInsets())
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
      .background(CaptroFeedViewportMarker(owner: viewport, postID: entry.id,
        feed: entry.destination.detailPath ?? entry.id).allowsHitTesting(false))
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .contentMargins(.vertical, 0, for: .scrollContent)
    .background(MIRATheme.Color.appBackground)
    .accessibilityIdentifier("tea.detail")
    .navigationTitle(entry.typeLabel)
    .navigationBarTitleDisplayMode(.inline)
    .miraNavigationSurface()
    .miraHideTabBarOnAppear()
    .task(id: scenePhase == .background) {
      guard scenePhase != .background else { verified = false; return }
      await load()
    }
    .onAppear { viewport.setActive(true) }
    .onDisappear { viewport.setActive(false); detailRequest = nil; verified = false }
    .refreshable { await load() }
    #if DEBUG
    .overlay(alignment: .bottomLeading) { TeaReviewRequestCounter() }
    #endif
  }

  @MainActor private func load() async {
    let token = UUID(), owner = api.presentationScope
    detailRequest = token
    verified = false
    error = nil
    do {
      let response = try await api.teaDetails.load(entry, force: true)
      guard !Task.isCancelled, detailRequest == token, owner == api.presentationScope else { return }
      guard response.item.destination == entry.destination else {
        unavailable = true
        return
      }
      if let commerceModel, let commerce = response.commerce {
        // Preserve the existing action model and selections during refresh.
        if !commerceModel.isUpdatingCommerce { commerceModel.commerce = commerce }
      } else {
        commerceModel = Self.model(for: response, api: api, viewerID: viewerID)
      }
      unavailable = false
      detail = response
      verified = true
    } catch is CancellationError {
      guard !Task.isCancelled, detailRequest == token, owner == api.presentationScope else { return }
      error = "Details changed. Try again."
    } catch MIRAAPIError.server(let status, _, _) where [401, 403, 404, 410].contains(status) {
      guard detailRequest == token, owner == api.presentationScope else { return }
      detail = nil; commerceModel = nil; unavailable = true
    } catch MIRAAPIError.badStatus(let status) where [401, 403, 404, 410].contains(status) {
      guard detailRequest == token, owner == api.presentationScope else { return }
      detail = nil; commerceModel = nil; unavailable = true
    } catch {
      guard !Task.isCancelled, detailRequest == token, owner == api.presentationScope else { return }
      self.error = "Couldn’t verify the latest details."
    }
  }
}

private struct TeaActivityContent: View {
  let entry: CaptroTeaEntry
  @ObservedObject var model: PostDetailModel
  let verified: Bool
  let viewerID: String?
  let signIn: () -> Void

  var body: some View {
    if let commerce = model.commerce {
      TeaEntityCard(entry: entry, location: commerce.city, showsStatus: verified)
      VStack(spacing: 0) {
      if let schedule = commerce.scheduleLabel {
        TeaFact(symbol: "calendar", value: schedule, palette: .lilac)
      }
      if let label = commerce.listingPrice {
        TeaFact(symbol: "ticket", value: label, palette: .sand)
      }
      if verified && commerce.joinedCount > 0 && ["event", "meetup", "club"].contains(entry.kind) {
        TeaFact(symbol: "person.3.fill", value: "\(commerce.joinedCount.formatted()) \(entry.kind == "club" ? "joined" : "going")", palette: .sky)
      }
      if verified, let remaining = commerce.remaining {
        TeaFact(symbol: "number", value: remaining == 0 ? "Sold out" : "\(remaining) spots left", palette: .sage)
      }
      if let name = entry.locationName, name != entry.address {
        TeaFact(symbol: "mappin", value: name, palette: .sky)
      }
      if let address = entry.address, !address.isEmpty {
        TeaFact(symbol: "location", value: address, palette: .sky)
        if let url = CaptroListingTime.directions(address: address, city: commerce.city) {
          Link("Get directions", destination: url).frame(minHeight: 44)
        }
      }
      }
      .overlay(alignment: .bottom) { Rectangle().fill(MIRATheme.Color.divider).frame(height: 0.5).accessibilityHidden(true) }
      if verified {
        if viewerID == nil {
          TimelineView(.explicit([Date()] + [commerce.deadline].compactMap { $0 }.filter { $0 > Date() })) { _ in
            if let message = commerce.endedMessage { Text(message).font(.subheadline.weight(.semibold)) }
            else if !commerce.isPaid {
              Button("Sign in to continue", action: signIn)
                .buttonStyle(.plain)
                .modifier(TeaPrimary())
            }
          }
        } else {
          CaptroCommerceDetailSection(model: model, teaStyle: true)
        }
      }
      if entry.summary?.isEmpty != false, !commerce.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Divider().padding(.top, 6)
        Text("Details").miraText(.rowTitle).accessibilityAddTraits(.isHeader)
        Text(commerce.description).miraText(.body)
      }
    }
  }

}

private struct TeaEntityCard: View {
  let entry: CaptroTeaEntry
  let location: String?
  var typeLabel: String? = nil
  var showsStatus = true

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .center, spacing: 8) {
          title.fixedSize(horizontal: true, vertical: false)
          Spacer(minLength: 2)
          TeaTimestamp(entry: entry, showsStatus: showsStatus)
        }
        VStack(alignment: .leading, spacing: 8) {
          title
          TeaTimestamp(entry: entry, showsStatus: showsStatus)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      if let creator = entry.creatorName {
        HStack(spacing: 8) {
          CaptroTeaIdentity(name: creator, photo: entry.creatorPhoto, size: 28)
          Text(creator).miraText(.metadata)
        }
      }
      if let summary = entry.summary, !summary.isEmpty { Text(summary).miraText(.body) }
    }
    .foregroundStyle(MIRATheme.Color.textPrimary)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
  }

  private var title: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(entry.name).miraText(.screenTitle).accessibilityAddTraits(.isHeader)
      Text([typeLabel ?? entry.typeLabel, location].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        .font(.subheadline)
        .foregroundStyle(MIRATheme.Color.textSecondary)
    }
  }
}

private struct TeaFact: View {
  let symbol: String
  let value: String
  let palette: CaptroTeaPalette
  var link = false

  var body: some View {
    HStack(spacing: 10) {
      TeaIcon(symbol: symbol, palette: palette)
      Text(value).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
      if link { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true) }
    }
    .foregroundStyle(MIRATheme.Color.textPrimary)
    .padding(.vertical, 7)
    .frame(minHeight: 44)
    .contentShape(Rectangle())
  }
}

private struct TeaPrimary: ViewModifier {
  func body(content: Content) -> some View {
    content.font(.body.weight(.semibold)).foregroundStyle(MIRATheme.Color.onPrimary)
      .frame(maxWidth: .infinity, minHeight: 48)
      .background(MIRATheme.Color.forest, in: RoundedRectangle(cornerRadius: MIRATheme.Radius.small))
  }
}
