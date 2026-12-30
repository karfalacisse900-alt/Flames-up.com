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
  var call: CaptroOpenCall? = nil
  var discoveryDeadline: Date? {
    if let call { return captroTeaDate(call.deadline) }
    return CaptroListingTime.deadline(kind: kind, end: endsAt, expiry: expiresAt)
  }
  func discoverable(at now: Date) -> Bool {
    if kind == "open_call" { return status == "active" && (call?.spots ?? 0) > 0 && (discoveryDeadline ?? .distantPast) > now }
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
    case "open_call": return "Open Call"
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

  @State private var query = CaptroNotesQuery.saved
  @State private var choosingArea = false
  @State private var creatingCall = false
  @State private var pendingCall = false
  @State private var path = NavigationPath()
  @State private var composing = false
  @State private var created: CaptroTeaConversation?
  @State private var creatingActivity: CaptroStampKind?
  @State private var pendingNote = false
  @State private var pendingActivity: CaptroStampKind?
  @State private var createdActivity: MIRAPost?
  @State private var choosingActivity = false
  @ScaledMetric(relativeTo: .subheadline) private var filterSize: CGFloat = 14
  private var filter: CaptroNotesFilter { query.filter }
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Namespace private var filterIndicator
  @Environment(\.scenePhase) private var listScenePhase
  private struct ReadingPosition: Codable {
    var anchor: CaptroFeedViewport.Anchor?
  }

  init(api: MIRAAPIClient, viewerID: String?, signIn: @escaping () -> Void, close: @escaping () -> Void, rootTab: Bool = false, isActive: Bool = true) {
    self.api = api; self.viewerID = viewerID; self.signIn = signIn; self.close = close
    self.rootTab = rootTab; self.isActive = isActive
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
      .sheet(isPresented: $creatingCall, onDismiss: finishActivityCreation) {
        CaptroOpenCallComposer(api: api) { createdActivity = $0 }
      }
      .sheet(isPresented: $choosingArea) {
        CaptroNotesAreaPicker { area in
          select(CaptroNotesQuery(filter: filter, area: area))
          choosingArea = false
        }
      }
      .onChange(of: listScenePhase) { _, phase in if phase != .active { saveReadingPosition() } }
      .onChange(of: isActive) { _, active in if !active { saveReadingPosition() } }
      .tint(CaptroTeaStyle.accent)
      .onChange(of: viewerID) { _, _ in
        query = CaptroNotesQuery.saved
        path = NavigationPath(); created = nil; composing = false
        choosingArea = false; creatingCall = false; pendingCall = false
        creatingActivity = nil; pendingNote = false; pendingActivity = nil; createdActivity = nil; choosingActivity = false
        api.teaConversations.invalidate()
        api.teaConversations.notesList().change(to: query)
      }
  }

  private var activityTypePicker: some View {
    CaptroActivityTypePicker(api: api, chooseCall: {
      pendingCall = true; choosingActivity = false
    }) { kind in
      if let kind { pendingActivity = kind } else { pendingNote = true }
      choosingActivity = false
    }
  }

  private func openSelectedActivity() {
    // Wait for the type sheet's actual dismissal, not a guessed animation delay.
    if pendingCall { pendingCall = false; creatingCall = viewerID != nil; return }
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
        CaptroListingDestination(entry: entry, api: api, viewerID: viewerID, signIn: signIn)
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
        Button { choosingArea = true } label: {
          HStack(spacing: 5) {
            Image(systemName: "mappin.and.ellipse").foregroundStyle(CaptroTeaStyle.accent)
              .accessibilityHidden(true)
            Text(query.area?.label ?? "All places").lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2).accessibilityHidden(true)
            Spacer()
          }.font(.subheadline).contentShape(Rectangle())
            .frame(minHeight: 44).padding(.horizontal, MIRATheme.Layout.listInset)
        }.buttonStyle(.miraPress)
          .accessibilityLabel("Choose Notes area")
          .accessibilityValue(query.area?.label ?? "All places")
        ViewThatFits(in: .horizontal) {
          filterTabs(expanded: true)
          ScrollView(.horizontal, showsIndicators: false) { filterTabs(expanded: false) }
        }
        MIRAHairline(color: CaptroTeaStyle.separator)
        CaptroTeaConversationsList(
          api: api, active: isActive && path.isEmpty, viewerID: viewerID, signIn: signIn,
          created: created, query: query,
          showAllTypes: { select(CaptroNotesQuery(filter: .all, area: query.area)) },
          openActivity: { if path.isEmpty { path.append($0) } }
        ) { post in
          if path.isEmpty { path.append(post) }
        }
        .id(api.presentationScope + query.cacheKey)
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
        let selected = filter == item
        Button { select(CaptroNotesQuery(filter: item, area: query.area)) } label: {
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
        .accessibilityIdentifier("tea.filter." + (item == .clubs ? "clubs" : item.kind))
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: CaptroMotion.Duration.pageTab), value: filter)
    .padding(.horizontal, 12)
  }

  private func select(_ newQuery: CaptroNotesQuery) {
    guard query != newQuery else { return }
    saveReadingPosition()
    api.teaConversations.notesList().change(to: newQuery)
    query = newQuery
  }

  private var postButton: some View {
    Button {
      if viewerID == nil { signIn() }
      else { choosingActivity = true }
    } label: {
      Image(systemName: "plus.circle.fill").font(.system(size: 28, weight: .medium))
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
    api.teaConversations.notesList().invalidateFreshness()
    api.teaDetails.invalidate()
    path.append(post)
  }
  private var backButton: some View {
    Button(action: close) {
      Image(systemName: "chevron.backward").frame(minWidth: 44, minHeight: 44)
    }.accessibilityLabel("Back to Home").accessibilityIdentifier("tea.back.home")
      .foregroundStyle(MIRATheme.Color.textPrimary)
  }

  private func saveReadingPosition() {
    let position = ReadingPosition(anchor: api.teaConversations.listViewport.savedAnchor(for: query.cacheKey))
    MIRALocalJSONCache.writeDraft(position, key: query.cacheKey + ".position", scope: MIRALocalJSONCache.currentScopeIdentifier)
  }

  static func restorePosition(_ query: CaptroNotesQuery, in viewport: CaptroFeedViewport) {
    if let saved = MIRALocalJSONCache.draft(ReadingPosition.self, key: query.cacheKey + ".position",
      scope: MIRALocalJSONCache.currentScopeIdentifier), let anchor = saved.anchor {
      viewport.restoreSavedAnchor(anchor, for: query.cacheKey)
    }
  }
}

private struct CaptroActivityTypePicker: View {
  let api: MIRAAPIClient
  let chooseCall: () -> Void
  @State private var canCreateCall = false
  let choose: (CaptroStampKind?) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var activityChoices: [CaptroStampKind]?
  @State private var loadError: String?
  @State private var attempt = 0

  var body: some View {
    NavigationStack {
      List {
        Button("Write a Note") { choose(nil) }
        if let loadError {
          Text(loadError).foregroundStyle(.secondary)
          Button("Retry") { attempt += 1 }
        } else if let activityChoices {
          if activityChoices.contains(.club) { Button("Create a Club") { choose(.club) } }
          if canCreateCall { Button("Create an Open Call", action: chooseCall) }
          if activityChoices.contains(.meetup) { Button("Host a Meetup") { choose(.meetup) } }
        } else {
          ProgressView("Checking available activities…")
        }
      }
      .navigationTitle("Post")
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
        canCreateCall = capabilities.structuredTypes.contains("open_call")
        activityChoices = [.club, .meetup].filter { capabilities.structuredTypes.contains($0.backendPostType) }
      } catch {
        guard !Task.isCancelled, owner == api.presentationScope else { return }
        loadError = (error as? MIRAAPIError)?.errorDescription ?? "Couldn’t check creation access. Try again."
      }
    }
  }

}

@MainActor struct CaptroListingDestination: View {
  let entry: CaptroTeaEntry
  let api: MIRAAPIClient
  let viewerID: String?
  let signIn: () -> Void

  var body: some View {
    if entry.kind == "open_call" {
      CaptroOpenCallDetail(id: entry.destination.id, api: api, seed: entry, signIn: signIn)
    } else if entry.destination.source == "post", let post = entry.post {
      CaptroListingPostDetail(post: post, entry: entry, api: api, viewerID: viewerID, signIn: signIn)
    } else if entry.kind == "club", entry.destination.source == "activity" {
      CaptroTeaClubDestination(entry: entry, api: api, viewerID: viewerID, signIn: signIn).tint(MIRATheme.Color.accent)
    } else {
      CaptroTeaDetailView(entry: entry, api: api, viewerID: viewerID, signIn: signIn).tint(MIRATheme.Color.accent)
    }
  }
}

struct CaptroTeaRow: View {
  let entry: CaptroTeaEntry
  var showsChevron = true
  var placeLabel: String? = nil

  var body: some View {
    HStack(alignment: .top, spacing: MIRATheme.Layout.avatarGap) {
      CaptroTeaIdentity(name: entry.creatorName ?? entry.name, photo: entry.creatorPhoto, size: MIRATheme.Layout.rowAvatar)
      VStack(alignment: .leading, spacing: MIRATheme.Space.textGap) {
        Text(entry.name).miraText(.rowTitle).fixedSize(horizontal: false, vertical: true)
        if let summary = entry.summary, !summary.isEmpty {
          Text(summary).miraText(.preview).lineLimit(2)
        }
        if let call = entry.call {
          Text(call.spotLabel + " · Reply by " + call.dateLabel(call.deadline)).miraText(.metadata)
        }
        if let placeLabel, !placeLabel.isEmpty { Text(placeLabel).miraText(.metadata).foregroundStyle(.secondary).lineLimit(1) }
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
    .padding(.top, 12).padding(.bottom, 10)
    .contentShape(Rectangle())
    .overlay(alignment: .bottom) { MIRAHairline(color: CaptroTeaStyle.separator) }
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
              NavigationLink(value: event) { CaptroTeaRow(entry: event) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tea.linked." + event.id)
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
