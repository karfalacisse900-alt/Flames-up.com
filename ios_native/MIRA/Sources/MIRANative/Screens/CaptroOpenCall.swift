import SwiftUI

struct CaptroOpenCall: Codable, Hashable {
  let role: String
  let paid: Bool
  let spots: Int
  let deadline: String
  let when, payDetails: String?
  let timeZone: String
  var spotLabel: String { spots == 1 ? "1 spot open" : "\(spots) spots open" }
  func dateLabel(_ value: String) -> String {
    guard let date = captroTeaDate(value) else { return value }
    let format = DateFormatter()
    format.timeZone = TimeZone(identifier: timeZone) ?? .current
    format.setLocalizedDateFormatFromTemplate("MMM d yyyy jmm z")
    return format.string(from: date)
  }
}

struct CaptroCallDraft: Codable, Equatable {
  var title = "", summary = "", role = "", payDetails = ""
  var paid: Bool?
  var spots = 1
  var deadline = Date().addingTimeInterval(7 * 86400)
  var scheduled = false
  var when = Date().addingTimeInterval(8 * 86400)
  var place: MIRAExactPostPlace?
  var requestID = UUID().uuidString.lowercased()

  func issue(at now: Date) -> String? {
    for (text, limit, name) in [(title,160,"title"), (summary,500,"description"), (role,100,"role")] {
      if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a \(name)." }
      if text.utf16.count > limit { return "Keep the \(name) within \(limit) characters." }
    }
    if paid == nil { return "Choose Paid or Unpaid." }
    if paid == true && payDetails.utf16.count > 200 { return "Keep pay details within 200 characters." }
    if deadline <= now { return "Choose a future reply deadline." }
    return nil
  }

  struct Payload: Encodable {
    let postType = "open_call", visibility = "public"
    let notesOrigin = true
    let clientRequestId, title, content: String
    let openCall: CaptroOpenCall
    let placeName, placeProvider, placeProviderId, placeFormattedAddress: String?
    let placeNeighborhood, placeCity, placeRegion, placeCountry, placeCategory: String?
    let placeLat, placeLng: Double?
  }

  var payload: Payload {
    let details = payDetails.trimmingCharacters(in: .whitespacesAndNewlines)
    let call = CaptroOpenCall(role: role, paid: paid == true, spots: spots, deadline: deadline.ISO8601Format(),
      when: scheduled ? when.ISO8601Format() : nil, payDetails: paid == true && !details.isEmpty ? details : nil,
      timeZone: place?.timeZoneID ?? TimeZone.current.identifier)
    return Payload(clientRequestId: requestID, title: title, content: summary, openCall: call,
      placeName: place?.name, placeProvider: place?.provider, placeProviderId: place?.providerPlaceId,
      placeFormattedAddress: place?.formattedAddress, placeNeighborhood: place?.neighborhood, placeCity: place?.city,
      placeRegion: place?.region, placeCountry: place?.country, placeCategory: place?.category,
      placeLat: place?.latitude, placeLng: place?.longitude)
  }
}

@MainActor struct CaptroOpenCallComposer: View {
  private static let key = "tea.composer.open-call.v1"
  let api: MIRAAPIClient
  let created: (MIRAPost) -> Void
  private let scope: String
  @State private var draft: CaptroCallDraft
  @State private var author: MIRAUser?
  @State private var moreOptions = false
  @State private var saving = false
  @State private var locating = false
  @State private var issue: String?
  @Environment(\.dismiss) private var dismiss

  init(api: MIRAAPIClient, created: @escaping (MIRAPost) -> Void) {
    self.api = api; self.created = created
    let key = MIRALocalJSONCache.currentScopeIdentifier
    scope = key
    _draft = State(initialValue: MIRALocalJSONCache.draft(CaptroCallDraft.self, key: Self.key, scope: key) ?? CaptroCallDraft())
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          HStack(spacing: 10) {
            RemoteAvatar(url: author?.profileImage, size: 42)
            Text(author?.fullName ?? author?.displayName ?? "You").font(.headline)
            Divider().frame(height: 24)
            Label("Public", systemImage: "globe").font(.subheadline.weight(.medium)).foregroundStyle(MIRATheme.Color.forest)
          }
          TextField("Title", text: $draft.title).font(.headline)
          Divider()
          TextField("Short description", text: $draft.summary, axis: .vertical).lineLimit(2...6)
          Divider()
          TextField("Role", text: $draft.role)
          Stepper("Spots · \(draft.spots)", value: $draft.spots, in: 1...9999)
          HStack(spacing: 24) {
            ForEach([true, false], id: \.self) { paid in
              Button { draft.paid = paid } label: {
                Label(paid ? "Paid" : "Unpaid", systemImage: draft.paid == paid ? "checkmark.circle.fill" : "circle")
                  .frame(minHeight: 44)
              }.accessibilityAddTraits(draft.paid == paid ? .isSelected : [])
            }
          }
          if draft.paid == true { TextField("Pay details (optional)", text: $draft.payDetails, axis: .vertical) }
          DatePicker("Reply by", selection: $draft.deadline, in: Date()...)
          Divider()
          DisclosureGroup("More options", isExpanded: $moreOptions) {
          HStack {
            Button { locating = true } label: {
              Label(draft.place?.displayName ?? "Add area or place (optional)", systemImage: "mappin.and.ellipse")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            if draft.place != nil {
              Button { draft.place = nil } label: { Image(systemName: "xmark.circle").frame(width: 44, height: 44) }
                .accessibilityLabel("Remove place")
            }
          }
          Toggle("Add date and time", isOn: $draft.scheduled)
          if draft.scheduled { DatePicker("When", selection: $draft.when) }
          }
          if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
        }
        .environment(\.timeZone, draft.place?.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current)
        .padding(.horizontal, 18).padding(.vertical, 12).disabled(saving)
      }
      .background(MIRATheme.Color.appBackground).scrollDismissesKeyboard(.interactively)
      .navigationTitle("Create Open Call").navigationBarTitleDisplayMode(.inline).miraNavigationSurface()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
        ToolbarItem(placement: .confirmationAction) { Button("Publish", action: send).disabled(saving) }
      }
      .task {
        moreOptions = draft.place != nil || draft.scheduled
        author = try? await api.get("/auth/me")
      }
      .sheet(isPresented: $locating) {
        PostLocationPickerSheet(meetingSpot: false, selectedPlace: $draft.place, onClose: nil)
      }
      .onChange(of: draft) { _, value in
        MIRALocalJSONCache.writeDraft(value, key: Self.key, scope: scope)
      }
    }.interactiveDismissDisabled(saving).tint(CaptroTeaStyle.accent)
  }

  private func send() {
    guard !saving, scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
    issue = draft.issue(at: Date())
    guard issue == nil else { return }
    saving = true
    MIRALocalJSONCache.writeDraft(draft, key: Self.key, scope: scope)
    Task {
      defer { saving = false }
      do {
        let post: MIRAPost = try await api.post("/posts", body: draft.payload)
        guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
        MIRALocalJSONCache.writeDraft(Optional<CaptroCallDraft>.none, key: Self.key, scope: scope)
        created(post)
        dismiss()
      } catch {
        issue = (error as? MIRAAPIError)?.errorDescription ?? "Publish wasn’t confirmed. Your draft is saved. Try again."
      }
    }
  }
}

struct CaptroCallAction: ViewModifier {
  func body(content: Content) -> some View {
    content.font(.headline).foregroundStyle(Color(uiColor: .systemBackground))
      .padding(.horizontal, 20).frame(minHeight: 44)
      .background(Color.primary, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
  }
}

@MainActor struct CaptroOpenCallDetail: View {
  struct Response: Decodable {
    let item: CaptroTeaEntry
    let viewerId: String?
  }
  let id: String
  let api: MIRAAPIClient
  var seed: CaptroTeaEntry? = nil
  var signIn: (() -> Void)? = nil
  @State private var response: Response?
  @State private var spots = 1
  @State private var busy = false
  @State private var failure: String?
  @State private var unavailable = false
  @State private var managing = false
  @State private var confirm = false
  @Environment(\.scenePhase) private var phase

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if unavailable {
          Text("This Open Call is no longer available.")
        } else if let item = response?.item ?? seed, let call = item.call {
          HStack {
            CaptroTeaIdentity(name: item.creatorName ?? "", photo: item.creatorPhoto, size: MIRATheme.Layout.rowAvatar)
            VStack(alignment: .leading, spacing: 3) {
              Text(item.creatorName ?? "").miraText(.rowTitle)
              TeaConversationTime(value: item.timestamp)
            }
          }
          Text(item.name).font(.title.bold()).fixedSize(horizontal: false, vertical: true)
          Text(item.summary ?? "").font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
          Divider()
          VStack(alignment: .leading, spacing: 5) {
            Text(call.role + " · " + (call.spots == 0 ? "Filled" : call.spotLabel)).font(.headline)
            let place = [item.locationName, item.address].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            let context = [place, call.when.map(call.dateLabel)].compactMap { $0 }.filter { !$0.isEmpty }
            if !context.isEmpty {
              Text(context.joined(separator: " · ")).foregroundStyle(.secondary)
            }
            Text((call.paid ? "Paid" : "Unpaid") + " · Reply by " + call.dateLabel(call.deadline)).foregroundStyle(.secondary)
            if let details = call.payDetails, call.paid { Text(details) }
          }.font(.subheadline).fixedSize(horizontal: false, vertical: true)
          if let response, failure == nil {
            TimelineView(.explicit([Date()] + [item.discoveryDeadline].compactMap { $0 }.filter { $0 > Date() })) { _ in
              controls(response)
            }
          }
        } else if failure == nil { CaptroNotesPlaceholder(label: "Opening Open Call") }
        if let failure {
          Text(failure).font(.footnote)
          Button("Retry") { Task { await load() } }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
    }
    .navigationTitle("Open Call").navigationBarTitleDisplayMode(.inline).miraNavigationSurface()
    .background(MIRATheme.Color.appBackground).tint(CaptroTeaStyle.accent)
    .task(id: phase) { if phase == .active { await load() } }
    .confirmationDialog("Mark this Open Call filled?", isPresented: $confirm) {
      Button("Mark Filled") { Task { await load(update: 0) } }
      Button("Cancel", role: .cancel) {}
    }
  }

  @ViewBuilder private func controls(_ data: Response) -> some View {
    let item = data.item
    if !item.discoverable(at: Date()) {
      Text(item.status == "filled" ? "Filled" : "This Open Call has expired").font(.headline)
    } else if let viewer = data.viewerId, viewer == item.creatorID {
      Button { managing.toggle() } label: {
        Text("Manage call").modifier(CaptroCallAction())
      }.buttonStyle(.plain).disabled(busy)
      if managing {
        VStack {
          Stepper("Available spots · \(spots)", value: $spots, in: 1...9999)
          HStack {
            Button("Mark Filled") { confirm = true }
            Spacer()
            Button("Save spots") { Task { await load(update: spots) } }.disabled(spots == item.call?.spots)
          }.frame(minHeight: 44)
        }.disabled(busy)
      }
    } else if data.viewerId != nil || signIn != nil {
      CaptroInterestButton(entry: item, api: api, viewerID: data.viewerId, signIn: { signIn?() })
    } else { Text("Sign in to reply") }
  }

  private func load(update: Int? = nil) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    let owner = api.presentationScope
    do {
      let path = "/tea/calls/" + id
      let result: Response
      if let update { result = try await api.put(path, body: ["spots":update]) }
      else { result = try await api.getFresh(path) }
      guard owner == api.presentationScope else { return }
      if update != nil { managing = false }
      response = result; spots = result.item.call?.spots ?? 1
      unavailable = false; failure = nil
      if update != nil || !result.item.discoverable(at: Date()) {
        api.teaConversations.notesList().updateCall(result.item)
      }
    } catch {
      guard owner == api.presentationScope, !CaptroRefreshFailure.isCancellation(error) else { return }
      if case MIRAAPIError.server(404, _, _) = error, update == nil {
        unavailable = true; response = nil
      } else { failure = "Couldn’t confirm the latest spots." }
    }
  }
}
