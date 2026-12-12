import SwiftUI

private let meetZone = TimeZone(identifier: "America/New_York") ?? .current

private typealias Person = CaptroMeetSnapshot.Profile
private typealias Invitation = CaptroMeetSnapshot.Invite

@MainActor
final class MeetStore: ObservableObject {
  struct Enrollment: Encodable {
    let enrolled: Bool
    let bio: String
    let photoIds: [String]
    let videoId: String?
    let previewId: String?
  }
  struct Request: Encodable {
    let id, recipientId, activity, place, address, startsAt, note: String
  }
  struct Response: Encodable { let action: String; let revision: Int; let startsAt: String? }
  private struct Chat: Decodable { let peerId: String }
  @Published private(set) var snapshot: CaptroMeetSnapshot?
  @Published private(set) var saving = false
  @Published var error: String?
  let api: MIRAAPIClient
  let viewer: String
  private let scope: String
  private var requestID = UUID()

  init(api: MIRAAPIClient, viewer: String) {
    self.api = api
    self.viewer = viewer
    scope = api.presentationScope
  }

  // Only hold private invitations in this account's live view. A refresh that
  // started before an action must never reverse the result of that action.
  @discardableResult
  private func update(write: Bool, _ operation: () async throws -> CaptroMeetSnapshot) async -> Bool {
    guard !saving, scope == api.presentationScope else { return false }
    let id = UUID()
    requestID = id
    saving = write
    error = nil
    defer { if requestID == id { saving = false } }
    do {
      let result = try await operation()
      guard scope == api.presentationScope, requestID == id, !Task.isCancelled else { return false }
      snapshot = result
      return true
    } catch {
      guard scope == api.presentationScope, requestID == id, !Task.isCancelled else { return false }
      if CaptroRefreshFailure.deniesFeedAccess(error) { snapshot = nil }
      if let apiError = error as? MIRAAPIError, case .server(404, _, _) = apiError { snapshot = nil }
      self.error = (error as? MIRAAPIError)?.errorDescription ?? "Check your connection and try again."
      return false
    }
  }

  func removePeer(_ id: String) {
    requestID = UUID()
    saving = false
    snapshot = snapshot?.excluding(id)
  }

  func load() async {
    await update(write: false) { try await api.getFresh("/meet?version=2") }
  }

  func save(_ build: () async throws -> Enrollment) async -> Bool {
    await update(write: true) {
      let body = try await build()
      try Task.checkCancellation()
      guard scope == api.presentationScope else { throw CancellationError() }
      return try await api.put("/meet/profile?version=2", body: body)
    }
  }

  func send(_ request: Request) async -> Bool {
    await update(write: true) { try await api.post("/meet/invitations?version=2", body: request) }
  }

  fileprivate func respond(_ invite: Invitation, _ action: String, at date: Date? = nil) async -> Bool {
    let body = Response(action: action, revision: invite.revision, startsAt: date.map { ISO8601DateFormatter().string(from: $0) })
    return await update(write: true) { try await api.post("/meet/invitations/\(invite.id)?version=2", body: body) }
  }

  fileprivate func chatPeer(_ id: String) async -> Person? {
    guard let invite = snapshot?.invitations.first(where: { $0.id == id && $0.status == "accepted" }),
          scope == api.presentationScope, !saving else { return nil }
    saving = true
    defer { saving = false }
    do {
      let chat: Chat = try await api.getFresh("/meet/invitations/\(id)/chat?version=2")
      guard chat.peerId == invite.peer.id, scope == api.presentationScope else { return nil }
      return invite.peer
    } catch {
      if CaptroRefreshFailure.deniesFeedAccess(error) { snapshot = nil }
      if let apiError = error as? MIRAAPIError, case .server(404, _, _) = apiError { removePeer(invite.peer.id) }
      self.error = "Chat is unavailable. Refresh invitations and try again."
      return nil
    }
  }
}

struct CaptroMeetView: View {
  let api: MIRAAPIClient
  let viewerID: String?
  let active: Bool
  let signIn: () -> Void

  var body: some View {
    if let viewerID {
      MeetDiscovery(api: api, viewer: viewerID, active: active)
    } else {
      Button("Sign in to Meet", action: signIn).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

private struct MeetDiscovery: View {
  @StateObject private var store: MeetStore
  @Environment(\.scenePhase) private var phase
  @State private var editing = false
  @State private var selectedID: String?
  @State private var profileID: String?
  @State private var viewingInvitations = false
  @State private var rowPosition: String?
  @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 56
  let active: Bool

  init(api: MIRAAPIClient, viewer: String, active: Bool) {
    _store = StateObject(wrappedValue: MeetStore(api: api, viewer: viewer))
    self.active = active
  }

  private var browsing: Bool {
    active && phase == .active && !editing && profileID == nil && !viewingInvitations
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if let data = store.snapshot {
          if let person = data.selectedProfile(id: selectedID) {
            people(data.profiles, selected: person.id)
            preview(person)
          } else {
            Text("No profiles to show yet.").font(.headline)
              .padding(.horizontal, 16).padding(.vertical, 24)
          }
          accountActions(data)
        } else if store.error == nil {
          ProgressView().frame(maxWidth: .infinity).padding().accessibilityLabel("Loading Meet")
        }
        if let message = store.error {
          VStack(alignment: .leading) {
            Text(message).font(.subheadline)
            Button("Retry") { Task { await store.load() } }.frame(minHeight: 44)
          }.padding(.horizontal)
        }
      }.padding(.bottom, 100)
    }
    .background(MIRATheme.Color.appBackground)
    .navigationDestination(item: $profileID) { id in MeetProfile(store: store, personID: id) }
    .navigationDestination(isPresented: $viewingInvitations) { InvitationsView(store: store) }
    .refreshable { await store.load() }
    .task(id: active && phase == .active) {
      if active && phase == .active { await store.load() }
    }
    .onChange(of: store.snapshot?.profiles.map(\.id)) { _, ids in
      if let selectedID, ids?.contains(selectedID) != true { self.selectedID = nil }
    }
    .sheet(isPresented: $editing) { MeetEnrollment(store: store) }
  }

  private func people(_ profiles: [Person], selected: String) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: 10) {
        ForEach(profiles) { person in
          let isSelected = selected == person.id
          Button {
            selectedID = person.id
          } label: {
            VStack(spacing: 7) {
              RemoteAvatar(url: person.avatarUrl, size: diameter)
              Text(person.displayName.split(separator: " ").first.map(String.init) ?? person.username)
                .font(.subheadline.weight(.semibold)).lineLimit(1)
              Rectangle().fill(isSelected ? CaptroTeaStyle.accent : Color.clear)
                .frame(width: diameter, height: 2).accessibilityHidden(true)
            }
            .frame(width: diameter + 6)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(person.displayName)
          .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
      }.scrollTargetLayout().padding(.horizontal, 13)
    }
    .scrollPosition(id: $rowPosition)
    .padding(.top, 24).padding(.bottom, 20)
  }

  private func preview(_ person: Person) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(person.displayName).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
      if let bio = person.bio, !bio.isEmpty {
        Text(bio).font(.body).lineLimit(3).padding(.top, 6)
      }
      if let media = person.preview {
        MeetMediaTile(media: media, active: browsing, ratio: 2.14)
          .id(person.id).padding(.top, 16)
      }
      Button("View profile") { profileID = person.id }
        .font(.body.weight(.medium)).foregroundStyle(CaptroTeaStyle.accent)
        .frame(maxWidth: .infinity, minHeight: 48)
        .accessibilityIdentifier("meet.viewProfile")
    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
  }

  private func accountActions(_ data: CaptroMeetSnapshot) -> some View {
    let count = data.invitations.filter { $0.canRespond(store.viewer) }.count
    return HStack {
      Button(data.enrolled ? "Edit Meet profile" : "Join Meet") { editing = true }.frame(minHeight: 44)
      Spacer()
      Button(count == 0 ? "Invitations" : "Invitations (\(count))") { viewingInvitations = true }
        .frame(minHeight: 44)
    }.font(.subheadline.weight(.medium)).padding(.horizontal, 16)
  }
}

private struct MeetMediaTile: View {
  let media: CaptroMeetSnapshot.Preview
  let active: Bool
  let ratio: CGFloat
  @Environment(\.scenePhase) private var phase
  @State private var playing = false
  @State private var replay = 0

  var body: some View {
    Color.clear.aspectRatio(ratio, contentMode: .fit).overlay {
      switch media {
      case .photo(let photo):
        MIRACachedImage(url: photo.url, allowsRetry: true) { image in
          image.resizable().scaledToFill()
        } placeholder: { MIRATheme.Color.surfaceSoft }
      case .video(let video):
        movie(video)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .onChange(of: active && phase == .active) { _, visible in if !visible { playing = false } }
    .onChange(of: media) { _, _ in playing = false }
    .onDisappear { playing = false }
  }

  private func movie(_ video: CaptroMeetSnapshot.Video) -> some View {
    let play = playing && active && phase == .active
    return RemoteMediaView(url: video.url, isVideo: true, placeholderURL: video.posterUrl,
      contentMode: play ? .fit : .fill, shouldPlay: play, showsVideoPlaceholderIcon: false,
      placeholderColor: play ? .black : MIRATheme.Color.surfaceSoft, plainBackground: true,
      onMediaFailure: { playing = false },
      onVideoEnded: { playing = false; replay += 1 })
      .id(replay)
      .overlay {
        Button {
          playing.toggle()
        } label: {
          ZStack {
            Color.clear
            if !play {
              Image(systemName: "play.fill").font(.title2).padding(.leading, 3)
                .foregroundStyle(.white).frame(width: 52, height: 52)
                .background(.black.opacity(0.65), in: Circle())
            }
          }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!active)
        .accessibilityLabel(play ? "Pause profile video" : "Play profile video")
        .accessibilityValue(video.timeLabel)
      }
      .overlay(alignment: .bottomTrailing) {
        if !play {
          Text(video.timeLabel).font(.subheadline.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, 8).padding(.vertical, 5)
            .foregroundStyle(.white).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
            .padding(9).allowsHitTesting(false).accessibilityHidden(true)
        }
      }
  }
}

private struct MeetProfile: View {
  @ObservedObject var store: MeetStore
  let personID: String
  @State private var inviting = false
  @State private var joining = false
  @State private var report: MIRAReportTarget?
  @State private var queuedReport: MIRAReportTarget?
  @State private var showInvitations = false
  @State private var story: MIRAStoryGroup?
  @State private var viewing: MIRAStoryGroup?
  @State private var checkingStory = false
  @State private var refreshID = UUID()
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase

  private var person: Person? {
    store.snapshot?.profiles.first { $0.id == personID }
      ?? store.snapshot?.invitations.first { $0.peer.id == personID }?.peer
  }

  private var available: Bool {
    phase == .active && !inviting && !joining && !showInvitations && report == nil && viewing == nil
  }

  var body: some View {
    if let person {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          identity(person)
          inviteButton(person)
          if let video = person.video {
            MeetMediaTile(media: .video(video), active: available && !checkingStory, ratio: 1.87)
              .id(video.id)
          }
          ForEach(person.photos) { photo in
            MIRACachedImage(url: photo.url, allowsRetry: true) { image in
              image.resizable().scaledToFit()
            } placeholder: { MIRATheme.Color.surfaceSoft.aspectRatio(1.87, contentMode: .fit) }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
          }
        }.padding(16).padding(.bottom, 90)
      }
      .background(MIRATheme.Color.appBackground)
      .navigationTitle(person.displayName).navigationBarTitleDisplayMode(.inline)
      .navigationDestination(isPresented: $showInvitations) { InvitationsView(store: store) }
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button("Report or block", role: .destructive) {
              report = MIRAReportTarget(targetType: "profile", targetId: person.id,
                ownerUserId: person.id, title: "Report profile", subtitle: person.displayName)
            }
          } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }.accessibilityLabel("Profile options")
        }
      }
      .sheet(item: $report) { target in
        MIRAReportSheet(target: target, api: store.api, onSubmitted: { result in
          if result.blocked {
            store.removePeer(person.id)
            report = nil
            dismiss()
            Task { await store.load() }
          }
        }, onClose: { report = nil })
      }
      .sheet(isPresented: $joining, onDismiss: { if store.snapshot?.me != nil { inviting = true } }) {
        MeetEnrollment(store: store)
      }
      .sheet(isPresented: $inviting) { InviteForm(store: store, person: person) }
      .fullScreenCover(item: $viewing, onDismiss: {
        report = queuedReport
        queuedReport = nil
        refreshID = UUID()
        Task { await store.load() }
      }) { group in
        StoryViewerNativeView(group: group, allGroups: [group], api: store.api,
          onClose: { viewing = nil },
          onReportStory: { target in queuedReport = target; viewing = nil },
          signedInUserID: store.viewer)
      }
      .task(id: available ? refreshID : nil) {
        if available { await refreshStories() }
        else { story = nil; checkingStory = false }
      }
      .onReceive(NotificationCenter.default.publisher(for: Notification.Name("captroStoryDidChange"))) { _ in
        story = nil
        refreshID = UUID()
      }
      .onDisappear { story = nil; checkingStory = false }
    } else {
      Text("This profile is no longer available.").foregroundStyle(.secondary)
    }
  }

  private func identity(_ person: Person) -> some View {
    HStack(alignment: .center, spacing: 16) {
      Button {
        guard story != nil, !checkingStory else { return }
        checkingStory = true
        refreshID = UUID()
      } label: {
        RemoteAvatar(url: person.avatarUrl, size: 80).padding(4)
          .overlay { if story != nil { Circle().stroke(CaptroTeaStyle.accent, lineWidth: 2) } }
      }
      .buttonStyle(.plain).disabled(story == nil || checkingStory)
      .accessibilityLabel(story != nil ? "View \(person.displayName)’s Story" : person.displayName)
      VStack(alignment: .leading, spacing: 4) {
        Text(person.displayName).font(.title2.bold())
        if let bio = person.bio, !bio.isEmpty { Text(bio).font(.body).fixedSize(horizontal: false, vertical: true) }
      }
    }
  }

  private func inviteButton(_ person: Person) -> some View {
    let pending = store.snapshot?.invitations.contains { $0.peer.id == person.id && $0.status == "pending" } == true
    return Button {
      if pending { showInvitations = true }
      else if store.snapshot?.me == nil { joining = true }
      else { inviting = true }
    } label: {
      Text(pending ? "View invitation" : "Invite to do something")
        .font(.body.weight(.medium)).foregroundStyle(MIRATheme.Color.appBackground)
        .frame(maxWidth: .infinity, minHeight: 48)
        .background(MIRATheme.Color.textPrimary, in: Capsule())
    }.buttonStyle(.plain)
  }

  // The server is the audience authority. Recheck on every tap, even if the ring
  // was visible a moment ago. Never substitute public Stories on a failed request.
  @MainActor private func refreshStories() async {
    let scope = store.api.presentationScope
    let request = refreshID
    let user = personID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    guard !user.isEmpty else { return }
    while !Task.isCancelled && available {
      let groups: [MIRAStoryGroup]? = try? await store.api.getFresh("/statuses?author_id=\(user)")
      guard !Task.isCancelled, available, request == refreshID, scope == store.api.presentationScope else { return }
      story = CaptroStoryExpiry.meetGroup(groups ?? [], owner: personID, at: Date())
      if checkingStory {
        checkingStory = false
        if let story { viewing = story; return }
      }
      let expiry = story.flatMap { CaptroStoryExpiry.next([$0]) }
      let delay = min(30, max(0, expiry?.timeIntervalSinceNow ?? 30))
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard !Task.isCancelled, request == refreshID else { return }
      if let group = story { story = CaptroStoryExpiry.meetGroup([group], owner: personID, at: Date()) }
    }
  }
}

private struct InviteForm: View {
  @ObservedObject var store: MeetStore
  let person: Person
  @Environment(\.dismiss) private var dismiss
  @State private var activity = ""
  @State private var place: MIRAExactPostPlace?
  @State private var choosingPlace = false
  @State private var starts = Date().addingTimeInterval(86400)
  @State private var note = ""
  @State private var reviewing = false
  @State private var requestID = UUID().uuidString.lowercased()

  private var ready: Bool {
    let name = activity.trimmingCharacters(in: .whitespacesAndNewlines)
    return !name.isEmpty && name.count <= 80 && note.count <= 280 && place?.formattedAddress != nil && starts > Date()
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text("Only you and \(person.name) can see this invitation.").font(.subheadline).foregroundStyle(.secondary)
          if reviewing {
            Text(activity).font(.headline)
          } else {
            TextField("Activity", text: $activity)
            if activity.count > 80 { Text("Use up to 80 characters.").foregroundStyle(.red) }
          }
          Divider()
          if !reviewing {
            Button(place == nil ? "Choose a public place" : "Change public place") { choosingPlace = true }
              .frame(minHeight: 44)
          }
          if let place {
            Text(place.displayName).font(.headline)
            Text(place.formattedAddress ?? "").foregroundStyle(.secondary)
          }
          Divider()
          if reviewing {
            Text(starts, format: .dateTime.month().day().year().hour().minute().timeZone())
            if !note.isEmpty { Text(note) }
          } else {
            DatePicker("New York time", selection: $starts, in: Date()...)
            TextField("Short note (optional)", text: $note, axis: .vertical).lineLimit(2...6)
            if note.count > 280 { Text("Use up to 280 characters.").foregroundStyle(.red) }
          }
          if let message = store.error { Text(message).font(.footnote).foregroundStyle(.red) }
          Button(reviewing ? "Send invitation" : "Review invitation") {
            if reviewing { send() } else { reviewing = true }
          }.buttonStyle(.borderedProminent).disabled(!ready)
          if reviewing { Button("Edit invitation") { reviewing = false }.frame(minHeight: 44) }
        }.padding()
      }
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle(reviewing ? "Review invitation" : "Invite \(person.name)").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .sheet(isPresented: $choosingPlace) {
        PostLocationPickerSheet(publicVenuesOnly: true, api: store.api, selectedPlace: $place, onClose: nil)
      }
      .disabled(store.saving)
    }.environment(\.timeZone, meetZone).interactiveDismissDisabled(store.saving).tint(CaptroTeaStyle.accent)
  }

  private func send() {
    guard let place, let address = place.formattedAddress, ready else { return }
    let request = MeetStore.Request(id: requestID, recipientId: person.id, activity: activity,
      place: place.displayName, address: address, startsAt: ISO8601DateFormatter().string(from: starts), note: note)
    Task { if await store.send(request) { dismiss() } }
  }
}

private struct InvitationsView: View {
  @ObservedObject var store: MeetStore
  @State private var chat: Person?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if let message = store.error {
          Text(message).font(.subheadline).foregroundStyle(.red)
          Button("Refresh invitations") { Task { await store.load() } }
        }
        if store.snapshot?.invitations.isEmpty == true {
          Text("No invitations yet.").foregroundStyle(.secondary)
        }
        ForEach(store.snapshot?.invitations ?? []) { invite in
          InvitationRow(invite: invite, store: store) { chat = $0 }
          Divider()
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding().padding(.bottom, 90)
    }.navigationTitle("Invitations").navigationBarTitleDisplayMode(.inline)
      .navigationDestination(item: $chat) { peer in
        ConversationNativeView(peerId: peer.id, title: peer.name, api: store.api,
          currentUserId: store.viewer, initialAvatarURL: peer.avatarUrl)
      }
      .task { await store.load() }
      .refreshable { await store.load() }
  }
}

private struct InvitationRow: View {
  let invite: Invitation
  @ObservedObject var store: MeetStore
  let openChat: (Person) -> Void
  @State private var suggesting = false
  @State private var proposed = Date().addingTimeInterval(86400)

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      NavigationLink {
        MeetProfile(store: store, personID: invite.peer.id)
      } label: {
        HStack {
          RemoteAvatar(url: invite.peer.avatarUrl, size: 40)
          Text(invite.peer.name).font(.headline)
        }
      }.buttonStyle(.plain)
      Text(invite.activity).font(.headline)
      Text(invite.place + "\n" + invite.address)
      if let label = CaptroListingTime.label(start: invite.startsAt, end: nil, zone: meetZone.identifier) { Text(label) }
      if let note = invite.note { Text(note) }
      if invite.status == "accepted" {
        Button("Open chat") { Task { await showChat() } }.buttonStyle(.borderedProminent)
      } else if invite.status == "pending" {
        if invite.canRespond(store.viewer) {
          HStack {
            Button("Accept") {
              Task { if await store.respond(invite, "accept") { await showChat() } }
            }.buttonStyle(.borderedProminent)
            Button("Pass") { Task { _ = await store.respond(invite, "pass") } }.frame(minWidth: 60, minHeight: 44)
          }
          if suggesting {
            DatePicker("New York time", selection: $proposed, in: Date()...).environment(\.timeZone, meetZone)
            Button("Send new time") {
              Task { if await store.respond(invite, "suggest", at: proposed) { suggesting = false } }
            }.frame(minHeight: 44)
          }
          Button(suggesting ? "Cancel" : "Suggest another time") { suggesting.toggle() }.frame(minHeight: 44)
        } else { Text("Waiting for a response").foregroundStyle(.secondary) }
        if invite.canWithdraw(store.viewer) {
          Button("Withdraw invitation", role: .destructive) { Task { _ = await store.respond(invite, "withdraw") } }.frame(minHeight: 44)
        }
      } else { Text(invite.status.capitalized).foregroundStyle(.secondary) }
    }.disabled(store.saving)
  }

  private func showChat() async {
    if let peer = await store.chatPeer(invite.id) { openChat(peer) }
  }
}
