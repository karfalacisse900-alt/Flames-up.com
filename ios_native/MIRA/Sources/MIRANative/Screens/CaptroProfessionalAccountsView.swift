import SwiftUI
import UIKit

/// Existing owners reach their records from Your activity.
struct CaptroExistingWorkspaceLinks: View {
  let api: MIRAAPIClient
  @State private var state: CaptroProfessionalState?
  @State private var loadedScope: String?
  @State private var error: String?
  @State private var opening = false
  @State private var editing: CaptroProfessionalRecord?

  var body: some View {
    Group {
      if let state, loadedScope == api.presentationScope {
        let active = state.roles.filter { $0.status == "active" }
        ForEach(active) { role in
          Button("Edit \(role.role.title) public information") { editing = role }
        }
        if state.hasBusinessHistory == true || state.roles.contains(where: { $0.role == .business }) {
          NavigationLink(active.contains(where: { $0.role == .business }) ? "Business management" : "Existing orders & history") {
            CaptroBusinessOwner(api: api)
          }
        }
        if !active.isEmpty, state.studioUrl != nil {
          Button(opening ? "Opening…" : "Open Captro Studio") { Task { await openStudio() } }
            .disabled(opening)
        }
      } else if error == nil {
        ProgressView().accessibilityLabel("Checking existing account records")
      }
      if let error {
        Text(error).font(.footnote)
        if state == nil { Button("Retry") { Task { await load() } } }
      }
    }
    .task(id: api.presentationScope) {
      if state == nil && error == nil || loadedScope != api.presentationScope { await load() }
    }
    .sheet(item: $editing, onDismiss: { Task { await load() } }) { record in
      CaptroProfessionalProfileEditor(api: api, record: record)
    }
  }
  private func load() async {
    let scope = api.presentationScope
    if scope != loadedScope { state = nil; editing = nil; error = nil; loadedScope = scope }
    do {
      let result: CaptroProfessionalState = try await api.getFresh("/professional/me")
      guard !Task.isCancelled, scope == api.presentationScope else { return }
      state = result
      error = nil
    } catch {
      guard !Task.isCancelled, scope == api.presentationScope else { return }
      self.error = "Couldn’t check existing account records."
    }
  }
  private struct Empty: Encodable {}
  private struct Handoff: Decodable { let url: String }
  private func openStudio() async {
    guard !opening else { return }; opening = true; defer { opening = false }
    let scope = api.presentationScope
    do {
      let handoff: Handoff = try await api.post("/professional/studio-handoff", body: Empty())
      guard !Task.isCancelled, scope == api.presentationScope else { return }
      guard let url = URL(string: handoff.url), url.scheme == "https", url.user == nil, url.password == nil,
        url.host == URL(string: state?.studioUrl ?? "")?.host else { throw URLError(.badURL) }
      if !((await UIApplication.shared.open(url))) { error = "Couldn’t open Studio in your browser." }
    } catch { self.error = "Couldn’t open Studio. Retry from Settings; your account is unchanged." }
  }
}

private struct CaptroProfessionalProfileEditor: View {
  let api: MIRAAPIClient
  let kind: CaptroProfessionalKind
  let record: CaptroProfessionalRecord
  @Environment(\.dismiss) private var dismiss
  @State private var data: CaptroProfessionalData
  @State private var links: String
  @State private var busy = false
  @State private var error: String?
  @State private var operationID = UUID().uuidString
  init(api: MIRAAPIClient, record: CaptroProfessionalRecord) {
    self.api = api
    self.record = record
    self.kind = record.role
    _data = State(initialValue: record.publicData)
    _links = State(initialValue: record.publicData.links.joined(separator: "\n"))
  }
  private var submittedData: CaptroProfessionalData {
    var result = data; result.links = links.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }; return result
  }
  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Public display name", text: $data.displayName).textContentType(.name).accessibilityIdentifier("professional.name")
          Picker("Category", selection: $data.category) { ForEach(kind.categories, id: \.self) { Text(CaptroProfessionalKind.label($0)).tag($0) } }
          TextField("What do you do?", text: $data.description, axis: .vertical).lineLimit(3...6).accessibilityIdentifier("professional.description")
          TextField("HTTPS links, one per line (optional)", text: $links, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
          if kind == .business {
            Toggle("Offers pickup", isOn: $data.pickup)
            TextField("City or operating area", text: $data.area)
          }
        } header: { Text("Public information") } footer: { Text("Name, category, description, links and operating area appear on your professional profile. A website is optional. Up to three HTTPS links.") }
        if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier("professional.error") }
        Section {
          Button("Save changes") { Task { await save() } }
            .disabled(busy || !submittedData.valid(for: kind))
          if busy { ProgressView("Saving…") }
        }
      }.navigationTitle(kind.title).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
        .interactiveDismissDisabled(busy)
    }
    .onChange(of: data) { _, _ in operationID = UUID().uuidString }
    .onChange(of: links) { _, _ in operationID = UUID().uuidString }
  }
  private struct Payload: Encodable { let id: String; let version: Int; let `public`: CaptroProfessionalData }
  private struct Response: Decodable { let ok: Bool }
  private func save() async {
    guard !busy else { return }; busy = true; defer { busy = false }; let scope = api.presentationScope
    do {
      let result: Response = try await api.post("/professional/\(kind.id)/edit_public", body: Payload(id: operationID, version: record.version, public: submittedData))
      guard scope == api.presentationScope, !Task.isCancelled else { return }
      if result.ok { dismiss() }
    } catch { self.error = error.localizedDescription }
  }
}

struct CaptroProfessionalProfileInfo: View {
  let roles: [CaptroProfessionalPublicRole]
  let api: MIRAAPIClient
  var body: some View {
    ForEach(roles) { role in
      VStack(alignment: .leading, spacing: 6) {
        Text(CaptroProfessionalKind.label(role.category)).font(.subheadline.weight(.medium))
        if !role.description.isEmpty { Text(role.description).font(.subheadline) }
        if role.role == "business", !role.area.isEmpty { Text(role.area).font(.caption).foregroundStyle(.secondary) }
        ForEach(role.links, id: \.self) { raw in
          if let url = URL(string: raw), url.scheme == "https", let host = url.host {
            Link(host, destination: url).font(.subheadline).frame(minHeight: 44).accessibilityLabel("Open \(host)")
          }
        }
        if role.role == "business" {
          ForEach(role.shops ?? []) { shop in
            NavigationLink("Menu · \(shop.name)") { CaptroProfessionalMenuDestination(api: api, id: shop.id) }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
          }
        }
      }
    }
  }
}
struct CaptroProfessionalProfileHeader: View {
  let user: MIRAUser?
  let api: MIRAAPIClient
  @Binding var selection: String
  var posts: [MIRAPost] = []
  private var roles: [CaptroProfessionalPublicRole] {
    guard user?.privacyLocked != true, user?.viewerHasBlocked != true, user?.viewerBlockedBy != true else { return [] }
    return user?.professional ?? []
  }
  var body: some View {
    let chosen = roles.first { $0.role == "creator" } ?? roles.first
    VStack(alignment: .leading, spacing: 12) {
      CaptroProfileIntroduction(user: user, professionalRole: chosen)
      CaptroProfessionalProfileInfo(roles: roles, api: api)
      if chosen?.role == "creator", let gig = posts.first(where: { post in
        post.isProfilePlan && post.canDiscover(at: Date()) && (CaptroStoryExpiry.date(post.detail?.commerce?.startsAt ?? post.detail?.event?.startsAt) ?? .distantPast) > Date()
      }) {
        NavigationLink { DiscoverPostDetailNativeView(post: gig, api: api) } label: {
          CaptroProfileItemRow(post: gig)
        }.buttonStyle(.plain).accessibilityLabel("View upcoming plan")
      }
    }.onChange(of: roles.map(\.role), initial: true) { _, values in
      if !values.contains(selection), let first = values.first { selection = first }
    }
  }
}
private struct CaptroProfessionalMenuDestination: View {
  let api: MIRAAPIClient; let id: String
  @State private var business: CaptroBusiness?
  @State private var error: String?
  @State private var retry = 0
  
  var body: some View {
    Group {
      if let business { CaptroBusinessStorefront(api: api, business: business, isGuest: false) }
      else if let error { VStack { Text(error); Button("Retry") { retry += 1 } } }
      else { ProgressView("Loading menu…") }
    }.task(id: retry) {
      let scope = api.presentationScope
      do { let result: CaptroBusiness = try await api.get("/businesses/\(id)"); guard scope == api.presentationScope, !Task.isCancelled else { return }; business = result }
      catch { self.error = "This menu is unavailable. Try again later." }
    }
  }
}
