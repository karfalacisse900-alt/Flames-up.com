import SwiftUI

extension Notification.Name {
  static let captroAlertsChanged = Notification.Name("captro.alerts.changed")
}

/// Keep the tap through cold startup. Only the authenticated API resolves a destination.
@MainActor public final class CaptroPushInbox: ObservableObject {
  public static let shared = CaptroPushInbox()
  struct Notice: Identifiable { let id: String }
  @Published var pending: Notice?
  public func receive(_ id: String) {
    guard id.hasPrefix("nearby-") || id.hasPrefix("interest-"),
          id.count <= 120, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return }
    pending = Notice(id: id)
  }
  public func changed() { NotificationCenter.default.post(name: .captroAlertsChanged, object: nil) }
}

@MainActor struct CaptroAlertsLink: View {
  let api: MIRAAPIClient
  private struct Unread: Decodable { let count: Int }
  @State private var count = 0
  @State private var version = 0
  @Environment(\.scenePhase) private var phase

  var body: some View {
    NavigationLink { NotificationNativeView(api: api) } label: {
      Image(systemName: "bell").font(.body.weight(.semibold)).foregroundStyle(MIRATheme.Color.textPrimary)
        .frame(width: 44, height: 44).contentShape(Rectangle())
        .overlay(alignment: .topTrailing) {
          if count > 0 {
            Text(count > 99 ? "99+" : String(count)).font(.caption2.bold()).monospacedDigit()
              .padding(.horizontal, 4).frame(minWidth: 17, minHeight: 17)
              .foregroundStyle(.white).background(CaptroTeaStyle.accent, in: Capsule()).allowsHitTesting(false)
          }
        }
    }.buttonStyle(.miraPress).accessibilityLabel("Notifications").accessibilityValue("\(count) unread")
      .onReceive(NotificationCenter.default.publisher(for: .captroAlertsChanged)) { _ in version += 1 }
      .onChange(of: phase) { _, next in if next == .active { version += 1 } }
      .task(id: version) {
        let owner = api.presentationScope
        if let value: Unread = try? await api.getFresh("/notifications/unread-count"),
           !Task.isCancelled, owner == api.presentationScope { count = value.count }
      }
  }
}

@MainActor struct CaptroNoticeDetail: View {
  let id: String
  let api: MIRAAPIClient
  private struct Destination: Decodable {
    let viewer: String
    let peer, noteId: String?
    let entry: CaptroTeaEntry?
  }
  @State private var destination: Destination?
  @State private var note: CaptroTeaConversation?
  @State private var failed = false
  @State private var attempt = 0

  var body: some View {
    Group {
      if let destination {
        if let peer = destination.peer {
          ConversationNativeView(peerId: peer, title: "Conversation", api: api, currentUserId: destination.viewer)
        } else if let entry = destination.entry {
          CaptroListingDestination(entry: entry, api: api, viewerID: destination.viewer, signIn: {})
        } else if let note {
          CaptroTeaConversationDetail(post: note, api: api, viewerID: destination.viewer, signIn: {})
        }
      } else if failed {
        VStack(spacing: 12) {
          Text("This activity may be unavailable. Check your connection or try again.")
          Button("Retry") { attempt += 1 }
        }.padding()
      } else { ProgressView().accessibilityLabel("Opening activity") }
    }.task(id: attempt) { await open() }
  }

  private func open() async {
    guard destination == nil else { return }
    let scope = api.presentationScope
    failed = false
    do {
      let target: Destination = try await api.getFresh("/notifications/open/" + id)
      guard !Task.isCancelled, scope == api.presentationScope else { return }
      if let noteId = target.noteId, UUID(uuidString: noteId) != nil {
        let value: CaptroTeaConversation = try await api.getFresh("/tea/conversations/" + noteId)
        guard !Task.isCancelled, scope == api.presentationScope else { return }
        note = value
      }
      guard note != nil || target.entry != nil || target.peer != nil else { failed = true; return }
      destination = target
      let _: EmptyResponse = try await api.post("/notifications/mark-read", body: ["ids":[id]])
      CaptroPushInbox.shared.changed()
    } catch { if scope == api.presentationScope && !Task.isCancelled { failed = true } }
  }
}
