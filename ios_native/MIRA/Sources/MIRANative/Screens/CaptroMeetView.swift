import SwiftUI

private let meetBoroughs = ["Bronx", "Brooklyn", "Queens", "Manhattan", "Staten Island"]
private let meetZone = TimeZone(identifier: "America/New_York") ?? .current

struct CaptroMeetSnapshot: Decodable {
  struct Photo: Decodable, Identifiable, Hashable {
    let id, url: String
  }
  struct Profile: Decodable, Identifiable, Hashable {
    let id, name, username, borough: String
    let avatarUrl, bio: String?
    let photos: [Photo]
  }
  struct Invite: Decodable, Identifiable {
    let id, senderId, recipientId, respondentId: String
    let peer: Profile
    let activity, place, address, startsAt, status: String
    let note: String?
    let revision: Int
    func canRespond(_ viewer: String) -> Bool { status == "pending" && viewer == respondentId }
    func canWithdraw(_ viewer: String) -> Bool { status == "pending" && viewer == senderId }
  }
  let profiles: [Profile]
  let me: Profile?
  let enrolled: Bool
  let availablePhotos: [Photo]
  let invitations: [Invite]

  var editablePhotos: [Photo] {
    var seen = Set<String>()
    return ((me?.photos ?? []) + availablePhotos).filter { seen.insert($0.id).inserted }
  }

  func excluding(_ id: String) -> Self {
    .init(profiles: profiles.filter { $0.id != id }, me: me, enrolled: enrolled, availablePhotos: availablePhotos,
          invitations: invitations.filter { $0.peer.id != id })
  }
}

private typealias Person = CaptroMeetSnapshot.Profile
private typealias Invitation = CaptroMeetSnapshot.Invite

@MainActor
private final class MeetStore: ObservableObject {
  struct Enrollment: Encodable { let borough: String; let photoIds: [String] }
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
    await update(write: false) { try await api.getFresh("/meet") }
  }

  func save(_ profile: Enrollment) async -> Bool {
    await update(write: true) { try await api.put("/meet/profile", body: profile) }
  }

  func send(_ request: Request) async -> Bool {
    await update(write: true) { try await api.post("/meet/invitations", body: request) }
  }

  func respond(_ invite: Invitation, _ action: String, at date: Date? = nil) async -> Bool {
    let body = Response(action: action, revision: invite.revision, startsAt: date.map { ISO8601DateFormatter().string(from: $0) })
    return await update(write: true) { try await api.post("/meet/invitations/\(invite.id)", body: body) }
  }

  func chatPeer(_ id: String) async -> Person? {
    guard let invite = snapshot?.invitations.first(where: { $0.id == id && $0.status == "accepted" }),
          scope == api.presentationScope, !saving else { return nil }
    saving = true
    defer { saving = false }
    do {
      let chat: Chat = try await api.getFresh("/meet/invitations/\(id)/chat")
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
      BoroughRooms(api: api, viewer: viewerID, active: active)
    } else {
      Button("Sign in to Meet", action: signIn).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

private struct BoroughRooms: View {
  @StateObject private var store: MeetStore
  @Environment(\.scenePhase) private var phase
  @State private var editing = false
  @State private var verticalPosition: String?
  let active: Bool

  init(api: MIRAAPIClient, viewer: String, active: Bool) {
    _store = StateObject(wrappedValue: MeetStore(api: api, viewer: viewer))
    self.active = active
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        if let data = store.snapshot {
          HStack {
            Button(data.enrolled ? "Edit Meet profile" : "Join Meet") { editing = true }
            Spacer()
            NavigationLink {
              InvitationsView(store: store)
            } label: {
              let count = data.invitations.filter { $0.canRespond(store.viewer) }.count
              Text(count == 0 ? "Invitations" : "Invitations (\(count))")
            }
          }.font(.subheadline.weight(.semibold)).frame(minHeight: 44).padding(.horizontal, 16)
          ForEach(meetBoroughs, id: \.self) { borough in
            let people = data.profiles.filter { $0.borough == borough }
            if !people.isEmpty {
              BoroughRow(borough: borough, people: people, store: store)
            }
          }
          if data.profiles.isEmpty {
            Text("No profiles to show yet. People appear here when they choose a borough and join Meet.")
              .foregroundStyle(.secondary).padding(.horizontal)
          }
        } else if store.error == nil {
          ProgressView().frame(maxWidth: .infinity).padding().accessibilityLabel("Loading Meet")
        }
        if let message = store.error {
          VStack(alignment: .leading) {
            Text(message).font(.subheadline)
            Button("Retry") { Task { await store.load() } }.frame(minHeight: 44)
          }.padding(.horizontal)
        }
      }.scrollTargetLayout().padding(.bottom, 100)
    }
    .scrollPosition(id: $verticalPosition)
    .refreshable { await store.load() }
    .task(id: active && phase == .active) {
      if active && phase == .active { await store.load() }
    }
    .sheet(isPresented: $editing) { MeetEnrollment(store: store) }
  }
}

private struct BoroughRow: View {
  let borough: String
  let people: [Person]
  @ObservedObject var store: MeetStore
  @State private var position: String?
  @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 76

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(borough).font(.headline).padding(.horizontal, 16).accessibilityAddTraits(.isHeader)
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(alignment: .top, spacing: 16) {
          ForEach(people) { person in
            NavigationLink {
              MeetProfile(store: store, personID: person.id)
            } label: {
              VStack(spacing: 7) {
                RemoteAvatar(url: person.avatarUrl, size: diameter)
                Text(person.name).font(.subheadline).lineLimit(2).multilineTextAlignment(.center)
              }.frame(width: diameter + 6).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(person.name)
          }
        }.scrollTargetLayout().padding(.horizontal, 16)
      }.scrollPosition(id: $position)
    }
  }
}

private struct MeetEnrollment: View {
  @ObservedObject var store: MeetStore
  @Environment(\.dismiss) private var dismiss
  @State private var borough: String
  @State private var photos: [String]

  init(store: MeetStore) {
    self.store = store
    _borough = State(initialValue: store.snapshot?.me?.borough ?? "")
    _photos = State(initialValue: store.snapshot?.me?.photos.map(\.id) ?? [])
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text("Choose a borough to show your public profile in Meet. Captro doesn’t use your live location.")
          Picker("Borough", selection: $borough) {
            Text("Choose a borough").tag("")
            ForEach(meetBoroughs, id: \.self) { Text($0).tag($0) }
          }.pickerStyle(.menu)
          Divider()
          Text("Public photos · \(photos.count) of 6").font(.headline)
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], spacing: 8) {
            ForEach(store.snapshot?.editablePhotos ?? []) { photo in
              let selected = photos.contains(photo.id)
              Button {
                if selected { photos.removeAll { $0 == photo.id } }
                else { photos.append(photo.id) }
              } label: {
                Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                  MIRACachedImage(url: photo.url, maxPixelSize: 360) { image in
                    image.resizable().scaledToFill()
                  } placeholder: { MIRATheme.Color.surfaceSoft }
                }.clipped().overlay(alignment: .topTrailing) {
                  if selected { Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, CaptroTeaStyle.accent).padding(6) }
                }
              }.disabled(!selected && photos.count >= 6).accessibilityLabel(selected ? "Remove photo" : "Select photo")
            }
          }
          if store.snapshot?.enrolled == true {
            Button("Leave Meet", role: .destructive) { save(leave: true) }.frame(minHeight: 44)
          }
          if let message = store.error { Text(message).font(.footnote).foregroundStyle(.red) }
        }.padding()
      }
      .navigationTitle("Meet profile").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button("Save") { save(leave: false) }.disabled(borough.isEmpty) }
      }
      .disabled(store.saving)
    }.interactiveDismissDisabled(store.saving).tint(CaptroTeaStyle.accent)
  }

  private func save(leave: Bool) {
    Task {
      if await store.save(.init(borough: leave ? "" : borough, photoIds: leave ? [] : photos)) { dismiss() }
    }
  }
}

private struct MeetProfile: View {
  @ObservedObject var store: MeetStore
  let personID: String
  @State private var inviting = false
  @State private var joining = false
  @State private var reporting = false
  @State private var showInvitations = false
  @Environment(\.dismiss) private var dismiss

  private var person: Person? {
    store.snapshot?.profiles.first { $0.id == personID }
      ?? store.snapshot?.invitations.first { $0.peer.id == personID }?.peer
  }

  var body: some View {
    if let person {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          HStack(spacing: 14) {
            RemoteAvatar(url: person.avatarUrl, size: 88)
            VStack(alignment: .leading, spacing: 5) {
              Text(person.name).font(.title3.bold())
              Text(person.borough).foregroundStyle(.secondary)
            }
          }
          if let bio = person.bio, !bio.isEmpty { Text(bio) }
          let pending = store.snapshot?.invitations.contains { $0.peer.id == person.id && $0.status == "pending" } == true
          Button {
            if pending { showInvitations = true }
            else if store.snapshot?.me == nil { joining = true }
            else { inviting = true }
          } label: {
            Text(pending ? "View invitation" : "Invite to do something").frame(maxWidth: .infinity, minHeight: 36)
          }.buttonStyle(.borderedProminent)
          ForEach(person.photos) { photo in
            MIRACachedImage(url: photo.url, allowsRetry: true) { image in
              image.resizable().scaledToFit()
            } placeholder: { MIRATheme.Color.surfaceSoft.aspectRatio(1, contentMode: .fit) }
          }
        }.padding().padding(.bottom, 90)
      }
      .navigationTitle(person.name).navigationBarTitleDisplayMode(.inline)
      .navigationDestination(isPresented: $showInvitations) { InvitationsView(store: store) }
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button("Report or block", role: .destructive) { reporting = true }
          } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }.accessibilityLabel("Profile options")
        }
      }
      .sheet(isPresented: $reporting) {
        MIRAReportSheet(target: MIRAReportTarget(targetType: "profile", targetId: person.id,
          ownerUserId: person.id, title: "Report profile", subtitle: person.name), api: store.api, onSubmitted: { result in
          if result.blocked {
            store.removePeer(person.id)
            reporting = false
            dismiss()
            Task { await store.load() }
          }
        }, onClose: { reporting = false })
      }
      .sheet(isPresented: $joining, onDismiss: { if store.snapshot?.me != nil { inviting = true } }) {
        MeetEnrollment(store: store)
      }
      .sheet(isPresented: $inviting) { InviteForm(store: store, person: person) }
    } else {
      Text("This profile is no longer available.").foregroundStyle(.secondary)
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
