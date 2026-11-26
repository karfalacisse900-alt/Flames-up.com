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
  var paymentLabel: String? {
    if let collectionPrice, let collectionCurrency {
      return (collectionFrom == true ? "From " : "") + CaptroMoney.format(minorUnits: collectionPrice, currency: collectionCurrency) + " · Pay in person"
    }
    return onlineUnavailable == true ? "Online payments aren’t available yet." : nil
  }
  var creatorID: String? = nil
  var creatorName: String? = nil
  var creatorPhoto: String? = nil
  var summary: String? = nil
  var startsAt: String? = nil
  var endsAt: String? = nil
  var expiresAt: String? = nil
  var discoveryDeadline: Date? {
    let expiry = expiresAt.flatMap(captroTeaDate)
    let end = ["event", "meetup"].contains(kind) ? (endsAt ?? startsAt).flatMap(captroTeaDate) : nil
    return [expiry, end].compactMap { $0 }.min()
  }
  let icon: String?
  let destination: CaptroTeaDestination
  var post: MIRAPost? = nil // Authorized legacy listing without a purchasable.

  var typeLabel: String {
    switch kind {
    case "club": return "Club"
    case "event": return "Event"
    case "meetup": return "Meetup"
    case "offer": return "Offer"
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

  var palette: CaptroTeaPalette { CaptroTeaPalette(rawValue: color) ?? .sand }
  var symbol: String {
    switch icon {
    case "people": return "person.3.fill"
    case "calendar": return "calendar"
    case "ticket": return "ticket"
    case "storefront": return "storefront"
    default: return "mappin"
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
  @State private var section = "Conversations"
  @State private var composing = false
  @State private var created: CaptroTeaConversation?
  @State private var creatingActivity: CaptroStampKind?
  @State private var pendingNote = false
  @State private var pendingActivity: CaptroStampKind?
  @State private var createdActivity: MIRAPost?
  @State private var activityChoices: [CaptroStampKind] = []
  @State private var choosingActivity = false
  @State private var checkingCreation = false
  @State private var creationError: String?
  @State private var cursor: String?
  @State private var loading = false
  @State private var didLoad = false
  @State private var error: String?
  @State private var receivedAt: Date?
  @ScaledMetric(relativeTo: .subheadline) private var filterSize: CGFloat = 14
  @State private var filter = "All"
  @State private var city = ""
  @State private var cityDraft = ""
  @State private var choosingCity = false
  @State private var requestID: UUID?
  @State private var citySnapshots: [String: ActivitySnapshot] = [:]
  @Environment(\.scenePhase) private var listScenePhase
  @State private var restoredScope: String?
  private struct ReadingPosition: Codable {
    var filter, city: String
    var mixedOrder: [String]
    var anchor: CaptroFeedViewport.Anchor?
  }

  private struct ActivitySnapshot {
    let entries: [CaptroTeaEntry]
    let cursor: String?
    let receivedAt: Date?
    let loaded: Bool
  }
  private var queryKey: String { api.presentationScope + ":" + city }
  private var activityViewportKey: String { "tea-list:" + queryKey + ":" + filter }


  init(api: MIRAAPIClient, viewerID: String?, signIn: @escaping () -> Void, close: @escaping () -> Void, rootTab: Bool = false, isActive: Bool = true) {
    self.api = api; self.viewerID = viewerID; self.signIn = signIn; self.close = close
    self.rootTab = rootTab; self.isActive = isActive
    let cached = api.teaDetails.cachedListing()
    _entries = State(initialValue: cached?.entries ?? [])
    _cursor = State(initialValue: cached?.cursor)
    _didLoad = State(initialValue: cached != nil)
    _receivedAt = State(initialValue: cached?.receivedAt)
  }

  private var discoveryEntries: [CaptroTeaEntry] {
    entries.filter { entry in
      guard entry.destination.source != "business" else { return false }
      if filter == "Clubs" { return entry.kind == "club" }
      if filter == "Events" { return ["event", "meetup"].contains(entry.kind) }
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
      .alert("Create activity", isPresented: Binding(get: { creationError != nil }, set: { if !$0 { creationError = nil } })) {
        Button("Retry") { Task { await chooseActivity() } }
        Button("Cancel", role: .cancel) {}
      } message: { Text(creationError ?? "") }
      .task(id: api.presentationScope) { await restoreReadingPosition() }
      .onChange(of: listScenePhase) { _, phase in
        if phase != .active { saveReadingPosition() }
      }
      .onChange(of: isActive) { _, active in if !active { saveReadingPosition() } }
      .task(id: section + queryKey + String(isActive) + (restoredScope ?? "")) {
        guard restoredScope == api.presentationScope else { return }
        if isActive, receivedAt.map({ Date().timeIntervalSince($0) >= 30 }) != false {
          await load(reset: true)
        }
      }
      .alert("Activities by city", isPresented: $choosingCity) {
        TextField("City", text: $cityDraft)
        Button("Cancel", role: .cancel) {}
        Button("Show activities") {
          let value = cityDraft.trimmingCharacters(in: .whitespacesAndNewlines)
          if !value.isEmpty { switchCity(value); filter = "Nearby"; section = "Clubs & Events" }
        }
      } message: { Text("Choose a city for clubs, events and activities. This does not request your precise location or filter conversation posts.") }
      .tint(CaptroTeaStyle.accent)
      .onChange(of: viewerID) { _, _ in
        restoredScope = nil; requestID = nil; loading = false; citySnapshots = [:]; city = ""; filter = "All"; section = "Conversations"
        path = NavigationPath(); entries = []; cursor = nil; didLoad = false; receivedAt = nil; created = nil; composing = false
        creatingActivity = nil; pendingNote = false; pendingActivity = nil; createdActivity = nil; activityChoices = []; choosingActivity = false; creationError = nil
        api.teaConversations.invalidate()
      }
  }

  private var activityTypePicker: some View {
    NavigationStack {
      List {
        if section == "Conversations" {
          Button("Write a Note") { pendingNote = true; choosingActivity = false }
        }
        ForEach(activityChoices) { kind in
        Button(section == "Conversations" ? postChoiceTitle(kind) : kind.displayName) {
          pendingActivity = kind
          choosingActivity = false
        }.frame(minHeight: 44)
        }
      }
      .navigationTitle(section == "Conversations" ? "Post" : "Create activity")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) {
        Button("Cancel") { pendingActivity = nil; choosingActivity = false }
      } }
    }
    .presentationDetents([.medium])
    .tint(CaptroTeaStyle.accent)
  }

  private func postChoiceTitle(_ kind: CaptroStampKind) -> String {
    switch kind {
    case .club: return "Create a Club"
    case .deal: return "Post a Deal"
    case .event: return "Create an Event"
    case .meetup: return "Host a Meetup"
    default: return kind.displayName
    }
  }

  private func openSelectedActivity() {
    // Wait for the type sheet's actual dismissal, not a guessed animation delay.
    if pendingNote { pendingNote = false; if viewerID != nil { composing = true }; return }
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
          DiscoverPostDetailNativeView(post: post, api: api)
        } else if entry.kind == "club", entry.destination.source == "activity" {
          CaptroTeaClubDestination(entry: entry, api: api, viewerID: viewerID, signIn: signIn).tint(MIRATheme.Color.accent)
        } else { CaptroTeaDetailView(entry: entry, api: api, viewerID: viewerID, signIn: signIn).tint(MIRATheme.Color.accent) }
      }
      .navigationDestination(for: CaptroTeaConversation.self) { post in
        CaptroTeaConversationDetail(post: post, api: api, viewerID: viewerID, signIn: signIn)
      }
      .sheet(isPresented: $composing) {
        CaptroTeaComposer(api: api) { post in created = post; path.append(post) }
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
        if section != "Conversations" {
        HStack {
          Text(city.isEmpty ? "Clubs & Events" : "Activities in " + city)
            .font(.caption).foregroundStyle(.secondary)
          Spacer()
          if section != "Conversations", !city.isEmpty { Button("Change city") { cityDraft = city; choosingCity = true }.font(.caption).frame(minHeight: 44) }
          else if section != "Conversations", filter != "Activities" {
            Button("All activities") { showAllActivities() }
              .font(.caption).frame(minHeight: 44).accessibilityIdentifier("tea.activities")
          }
        }.padding(.horizontal, 16).padding(.bottom, 4)
        }
        ZStack {
          activityList
      CaptroTeaConversationsList(api: api, active: isActive && path.isEmpty && section == "Conversations", viewerID: viewerID, signIn: signIn, created: created,
        activities: city.isEmpty ? entries : [], activityCursor: cursor, activitiesLoaded: didLoad,
        activityError: error, loadActivities: { reset in await load(reset: reset) },
        openActivity: { if path.isEmpty { path.append($0) } }) { post in
        if path.isEmpty { path.append(post) }
      }
        .id(api.presentationScope)
        .opacity(section == "Conversations" ? 1 : 0)
        .allowsHitTesting(section == "Conversations")
        .accessibilityHidden(section != "Conversations")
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
      ForEach(["All", "Clubs", "Events", "Nearby"], id: \.self) { item in
        Button { selectFilter(item) } label: {
          Text(item == "Nearby" ? "Activities by city" : item).font(.system(size: filterSize, weight: filter == item ? .semibold : .regular))
            .foregroundStyle(filter == item ? CaptroTeaStyle.accent : MIRATheme.Color.textPrimary)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8).padding(.vertical, 10)
            .frame(maxWidth: expanded ? .infinity : nil, minHeight: 44)
            .overlay(alignment: .bottom) {
              if filter == item { Rectangle().fill(CaptroTeaStyle.accent).frame(width: 24, height: 2).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(filter == item ? .isSelected : [])
          .accessibilityIdentifier("tea.filter." + item.lowercased())
      }
    }.padding(.horizontal, 12)
  }

  private var activityList: some View {
      List {
        // Keep the inactive list mounted for scroll restoration, but do not
        // expose its initial loading/error status while conversations are shown.
        if section == "Clubs & Events", discoveryEntries.isEmpty {
          if loading || (!didLoad && error == nil) {
            listRow { ProgressView("Loading Tea").frame(maxWidth: .infinity).padding(.vertical, 16) }
          } else if let error {
            listRow { status(message: error, button: "Retry") { Task { await load(reset: true) } } }
          } else if cursor == nil {
            listRow { Text("No activities to show yet.").foregroundStyle(.secondary).padding(.vertical, 16) }
          }
        }
        ForEach(discoveryEntries) { entry in
          listRow {
            Button { if path.isEmpty { path.append(entry) } } label: { CaptroTeaRow(entry: entry, nearby: !city.isEmpty) }
              .background(CaptroFeedViewportMarker(owner: api.teaDetails.listViewport,
                postID: entry.id, feed: activityViewportKey).allowsHitTesting(false))
              .buttonStyle(.plain)
              .accessibilityHint("Opens \(entry.typeLabel.lowercased()) details")
              .accessibilityIdentifier("tea.row." + entry.id)
          }
        }
        if let cursor, error == nil {
          listRow {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
              .accessibilityLabel("Loading more activities")
              .task(id: cursor + section + queryKey) { if section == "Clubs & Events" { await load(reset: false) } }
          }
        } else if !discoveryEntries.isEmpty, let error {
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
        api.teaDetails.listViewport.updateOrder(discoveryEntries.map(\.id))
        api.teaDetails.listViewport.setActive(section == "Clubs & Events")
      }
      .onDisappear { api.teaDetails.listViewport.setActive(false) }
      .onChange(of: section) { _, section in api.teaDetails.listViewport.setActive(section == "Clubs & Events") }
      .onChange(of: entries) { _, _ in api.teaDetails.listViewport.updateOrder(discoveryEntries.map(\.id)) }
      .onChange(of: activityViewportKey) { _, key in
        api.teaDetails.listViewport.select(key)
        api.teaDetails.listViewport.updateOrder(discoveryEntries.map(\.id))
      }
      .opacity(section == "Clubs & Events" ? 1 : 0)
      .allowsHitTesting(section == "Clubs & Events")
      .accessibilityHidden(section != "Clubs & Events")
  }

  private var postButton: some View {
    Button {
      if viewerID == nil { signIn() }
      else if section == "Conversations" { choosingActivity = true; Task { await chooseActivity() } }
      else { Task { await chooseActivity() } }
    } label: {
      Text(checkingCreation ? "Checking…" : section == "Conversations" ? "Post" : "Create").font(.subheadline.weight(.semibold))
        .padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .disabled(checkingCreation)
      .accessibilityLabel(section == "Conversations" ? "Post to Tea" : "Create activity")
      .accessibilityIdentifier(section == "Conversations" ? "tea.compose" : "tea.createActivity")
      .foregroundStyle(CaptroTeaStyle.accent)
  }
  private func showAllActivities() {
    switchCity(""); filter = "Activities"; section = "Clubs & Events"
  }
  private func chooseActivity() async {
    guard !checkingCreation, viewerID != nil else { return }
    checkingCreation = true
    activityChoices = []
    let scope = api.presentationScope
    defer { checkingCreation = false }
    do {
      let capabilities: CaptroCreationCapabilities = try await api.get("/posts/creation-capabilities")
      guard scope == api.presentationScope else { return }
      activityChoices = [.club, .deal, .event, .meetup].filter { capabilities.structuredTypes.contains($0.backendPostType) }
      if section == "Conversations" { return }
      if activityChoices.isEmpty { creationError = "Activity creation is not available for this account." }
      else { choosingActivity = true }
    } catch {
      guard scope == api.presentationScope else { return }
      creationError = (error as? MIRAAPIError)?.errorDescription ?? "Couldn’t check creation access. Try again."
    }
  }
  private func finishActivityCreation() {
    guard let post = createdActivity else { return }
    createdActivity = nil
    // Open the owner's existing details route, including private listings.
    // Refresh through discovery authorization; never insert a private listing.
    requestID = nil; loading = false; receivedAt = nil; citySnapshots = [:]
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
    let all = section == "Conversations"
    let anchor = all ? api.teaConversations.listViewport.savedAnchor(for: "tea-list")
                     : api.teaDetails.listViewport.savedAnchor(for: activityViewportKey)
    let position = ReadingPosition(filter: filter, city: city,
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
    guard path.isEmpty, filter == "All", let saved,
          ["All", "Clubs", "Events", "Activities", "Nearby"].contains(saved.filter),
          saved.filter != "Nearby" || !saved.city.isEmpty else { return }
    switchCity(saved.filter == "Nearby" ? saved.city : "")
    filter = saved.filter
    section = filter == "All" ? "Conversations" : "Clubs & Events"
    let model = api.teaConversations.notesList()
    model.discovery.restore(saved.mixedOrder)
    model.objectWillChange.send()
    if let anchor = saved.anchor {
      if filter == "All" { api.teaConversations.listViewport.restoreSavedAnchor(anchor, for: "tea-list") }
      else { api.teaDetails.listViewport.restoreSavedAnchor(anchor, for: activityViewportKey) }
    }
  }

  private func selectFilter(_ item: String) {
    if item == "Nearby" { cityDraft = city; choosingCity = true; return }
    switchCity("")
    filter = item
    section = item == "All" ? "Conversations" : "Clubs & Events"
  }

  private func switchCity(_ next: String) {
    let normalized = next.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard city != normalized else { return }
    if citySnapshots.count >= 8, let oldest = citySnapshots.keys.sorted().first { citySnapshots.removeValue(forKey: oldest) }
    citySnapshots[city] = ActivitySnapshot(entries: entries, cursor: cursor, receivedAt: receivedAt, loaded: didLoad)
    requestID = nil; loading = false; error = nil
    city = normalized
    let snapshot = citySnapshots[city]
    entries = snapshot?.entries ?? []; cursor = snapshot?.cursor
    receivedAt = snapshot?.receivedAt; didLoad = snapshot?.loaded ?? false
  }

  private func listRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    content()
      .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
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
    let diskKey = "timeline.activities.v1:" + city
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
    if !city.isEmpty { params.append(URLQueryItem(name: "city", value: city)) }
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
        if !city.isEmpty { nextPath.queryItems?.append(URLQueryItem(name: "city", value: city)) }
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
      if city.isEmpty { api.teaDetails.saveListing(entries, cursor: cursor) }
      await MIRALocalJSONCache.save(CaptroTeaPage(items: entries, nextCursor: cursor), key: diskKey, expectedScopeIdentifier: diskScope)
    } catch is CancellationError {
    } catch MIRAAPIError.server(_, let code, _) where code == "TEA_INVALID_PAGE" && !reset {
      guard requestID == token, queryKey == expectedQuery else { return }
      cursor = nil
      error = "Refresh Tea to start again."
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

private struct CaptroTeaRow: View {
  let entry: CaptroTeaEntry
  var nearby = false

  var body: some View {
    HStack(spacing: 10) {
      TeaIcon(symbol: entry.symbol, palette: entry.palette)
      VStack(alignment: .leading, spacing: 4) {
        Text(entry.name).miraText(.rowTitle).fixedSize(horizontal: false, vertical: true)
        if let label = entry.paymentLabel { Text(label).miraText(.metadata) }
        TeaLinkFlow(spacing: 5) {
          TeaTimestamp(entry: entry)
          Text("·").font(.footnote).foregroundStyle(MIRATheme.Color.textSecondary).accessibilityHidden(true)
          Text(entry.typeLabel).font(.footnote).foregroundStyle(CaptroTeaStyle.accent)
          if nearby {
            Text("·").font(.footnote).foregroundStyle(MIRATheme.Color.textSecondary).accessibilityHidden(true)
            Text("Nearby").font(.footnote).foregroundStyle(CaptroTeaStyle.accent)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true)
    }
    .foregroundStyle(MIRATheme.Color.textPrimary)
    .padding(.vertical, 16)
    .frame(minHeight: 64)
    .overlay(alignment: .bottom) { Rectangle().fill(CaptroTeaStyle.separator).frame(height: 1).accessibilityHidden(true) }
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
    item.creatorName = item.creatorName ?? entry.creatorName
    item.creatorPhoto = item.creatorPhoto ?? entry.creatorPhoto
    item.startsAt = detail.commerce?.startsAt ?? item.startsAt ?? entry.startsAt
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
          if verified, let events = detail?.linkedEvents, !events.isEmpty {
            Text("Club events").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(events) { event in
              NavigationLink(value: event) { CaptroTeaRow(entry: event) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tea.linked." + event.id)
            }
          }
        } else {
          let info = displayedEntry
          TeaEntityCard(entry: info, location: detail?.commerce?.city, showsStatus: false)
          if let date = (info.startsAt ?? info.expiresAt).flatMap(captroTeaDate) {
            TeaFact(symbol: "calendar", value: date.formatted(date: .abbreviated, time: .shortened), palette: .lilac)
          }
          if let label = info.paymentLabel { TeaFact(symbol: "ticket", value: label, palette: .sand) }
          if let location = detail?.commerce?.address ?? detail?.commerce?.locationName {
            TeaFact(symbol: "location", value: location, palette: .sky)
          }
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
    .navigationTitle("Tea")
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
      if commerce.paymentModel == "free" {
        TeaFact(symbol: "ticket", value: "Free", palette: .sand)
      } else if let price = commerce.resolvedLowestPrice, let terms = price.stampPrice {
        let amount = ["one_time", "one-time", "once"].contains(price.billingPeriod) ? price.money : terms
        let label = commerce.prices.count > 1 ? "From \(amount)" : (entry.kind == "event" ? "\(amount) Entry" : amount)
        TeaFact(symbol: "ticket", value: commerce.collectionTime == nil ? label : (commerce.listingPrice ?? label), palette: .sand)
      }
      if verified && commerce.joinedCount > 0 && ["event", "meetup", "club"].contains(entry.kind) {
        TeaFact(symbol: "person.3.fill", value: "\(commerce.joinedCount.formatted()) \(entry.kind == "club" ? "joined" : "going")", palette: .sky)
      }
      if verified, let remaining = commerce.remaining {
        TeaFact(symbol: "number", value: remaining == 0 ? "Sold out" : "\(remaining) spots left", palette: .sage)
      }
      if let location = commerce.address ?? commerce.locationName, !location.isEmpty {
        Button {
          let query = [location, commerce.city].compactMap { $0 }.joined(separator: ", ")
          var maps = URLComponents(string: "https://maps.apple.com/")!
          maps.queryItems = [URLQueryItem(name: "daddr", value: query)]
          if let url = maps.url { UIApplication.shared.open(url) }
        } label: { TeaFact(symbol: "location", value: location, palette: .sky, link: true) }
          .buttonStyle(.plain)
          .accessibilityHint("Opens directions")
      }
      if let end = commerce.expiresAt.flatMap(captroBusinessDate) {
        TeaFact(symbol: "clock", value: "Ends \(end.formatted(date: .abbreviated, time: .shortened))", palette: .sand)
      }
      }
      .overlay(alignment: .bottom) { Rectangle().fill(MIRATheme.Color.divider).frame(height: 0.5).accessibilityHidden(true) }
      if verified {
        if viewerID == nil && commerce.isPaid {
          Text(commerce.paymentNotice(organizer: model.post.userFullName ?? "The organizer"))
            .font(.subheadline).foregroundStyle(.secondary)
        } else if viewerID == nil {
          Button("Sign in to continue", action: signIn)
            .buttonStyle(.plain)
            .modifier(TeaPrimary())
        } else {
          CaptroCommerceDetailSection(model: model, teaStyle: true)
            .sheet(item: $model.paymentConfiguration, onDismiss: refreshCheckout) { configuration in
              if let purchase = model.commercePurchase {
                CaptroPaymentSheetView(api: model.api, configuration: configuration, purchase: purchase)
              }
            }
            .sheet(item: $model.checkoutDestination, onDismiss: refreshCheckout) { destination in
              CaptroCheckoutBrowser(url: destination.url).ignoresSafeArea()
            }
        }
      }
      if entry.summary?.isEmpty != false, !commerce.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Divider().padding(.top, 6)
        Text("Details").miraText(.rowTitle).accessibilityAddTraits(.isHeader)
        Text(commerce.description).miraText(.body)
      }
    }
  }

  private func refreshCheckout() { Task { await model.refreshCommerceAfterCheckout() } }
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
