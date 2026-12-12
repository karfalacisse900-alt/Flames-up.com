import SwiftUI

@MainActor struct CaptroInterestButton: View {
  let entry: CaptroTeaEntry
  let api: MIRAAPIClient
  let viewerID: String?
  let signIn: () -> Void

  var body: some View {
    let creator = entry.creatorID ?? entry.post?.userId
    if (viewerID == nil || viewerID != creator),
       let draft = CaptroListingInterest(source: entry.destination.source, id: entry.destination.id,
                                         kind: entry.kind, scope: api.presentationScope, deadline: entry.discoveryDeadline) {
      InterestAction(entry: entry, draft: draft, api: api, receipts: api.teaDetails.interestReceipts,
                     signedIn: viewerID != nil, signIn: signIn)
        .id(entry.destination)
    }
  }
}

@MainActor private struct InterestAction: View {
  let entry: CaptroTeaEntry
  let draft: CaptroListingInterest
  let api: MIRAAPIClient
  @ObservedObject var receipts: CaptroInterestReceipts
  let signedIn: Bool
  let signIn: () -> Void
  @State private var showing = false

  var body: some View {
    let sent = receipts.sent.contains(entry.destination)
    TimelineView(.explicit([Date()] + [draft.deadline].compactMap { $0 }.filter { $0 > Date() })) { _ in
      Button {
        guard entry.discoverable(at: Date()), !sent else { return }
        if signedIn { showing = true } else { signIn() }
      } label: {
        Text(sent ? "Sent" : "Interested")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(sent ? MIRATheme.Color.textSecondary : CaptroTeaStyle.accent)
          .padding(.horizontal, 12).padding(.vertical, 5)
          .overlay { Capsule().stroke(CaptroTeaStyle.accent.opacity(0.32), lineWidth: 1) }
          .frame(minHeight: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(sent || !entry.discoverable(at: Date()))
      .accessibilityHint(sent ? "Private note sent" : "Write a private note to the creator")
      .accessibilityIdentifier("tea.interest." + entry.id)
    }
    .sheet(isPresented: $showing) {
      InterestSheet(draft: receipts.restoring(draft, for: entry.destination), api: api, entry: entry,
                    onAttempt: { receipts.remember($0, for: entry.destination) }) {
        receipts.confirm(entry.destination)
        showing = false
      }
    }
  }
}

@MainActor private struct InterestSheet: View {
  @State var draft: CaptroListingInterest
  let api: MIRAAPIClient
  let entry: CaptroTeaEntry
  let onAttempt: (CaptroListingInterest) -> Void
  let onSent: () -> Void
  @State private var message: String
  @State private var sending = false
  @State private var error: String?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize

  init(draft: CaptroListingInterest, api: MIRAAPIClient, entry: CaptroTeaEntry,
       onAttempt: @escaping (CaptroListingInterest) -> Void, onSent: @escaping () -> Void) {
    _draft = State(initialValue: draft)
    _message = State(initialValue: draft.pending?.message ?? draft.suggestion)
    self.onAttempt = onAttempt
    self.api = api
    self.entry = entry
    self.onSent = onSent
  }

  var body: some View {
    TimelineView(.explicit([Date()] + [draft.deadline].compactMap { $0 }.filter { $0 > Date() })) { _ in
      let available = entry.discoverable(at: Date())
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          Text("Interested").font(.title2.bold()).accessibilityAddTraits(.isHeader)
          Text("Only the creator can see your note.").foregroundStyle(MIRATheme.Color.textSecondary)
          TextField("Write a private note", text: $message, axis: .vertical)
            .lineLimit(4...6).font(.body)
            .padding(12)
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(MIRATheme.Color.textMuted, lineWidth: 0.7) }
            .padding(.vertical, 8).disabled(sending)
            .accessibilityIdentifier("tea.interest.message")
          if !available {
            Text("This listing has ended.").font(.footnote)
          } else if message.count > 500 || message.utf16.count > 1800 {
            Text("Please shorten your note to 500 characters or fewer.").font(.footnote)
          } else if let error {
            Text(error).font(.footnote).foregroundStyle(.red)
          }
          HStack(spacing: 10) {
            Button("Cancel") { dismiss() }
              .frame(maxWidth: .infinity, minHeight: 48)
              .overlay { RoundedRectangle(cornerRadius: 16).stroke(MIRATheme.Color.hairline) }
              .disabled(sending)
            Button { send() } label: {
              Text(sending ? "Sending…" : "Send")
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(.white)
                .background(CaptroTeaStyle.accent, in: RoundedRectangle(cornerRadius: 16))
            }
            .disabled(sending || !available || !draft.canSend(message, scope: api.presentationScope, at: Date()))
            .accessibilityIdentifier("tea.interest.send")
          }.buttonStyle(.plain).font(.body.weight(.semibold))
        }.padding(.horizontal, 20).padding(.top, 30).padding(.bottom, 12)
      }.scrollDismissesKeyboard(.interactively)
    }
    .foregroundStyle(MIRATheme.Color.textPrimary)
    .tint(CaptroTeaStyle.accent)
    .background(MIRATheme.Color.appBackground.ignoresSafeArea())
    .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(335), .large])
    .presentationDragIndicator(.visible)
    .interactiveDismissDisabled(sending)
  }

  private func send() {
    guard !sending, entry.discoverable(at: Date()),
          let body = draft.request(message, scope: api.presentationScope, at: Date()) else { return }
    onAttempt(draft)
    sending = true
    error = nil
    Task {
      defer { sending = false }
      guard draft.scope == api.presentationScope else { dismiss(); return }
      do {
        let response: CaptroListingInterest.Confirmation = try await api.post("/tea/interest", body: body)
        guard draft.scope == api.presentationScope else { dismiss(); return }
        guard response.verifies(creator: entry.creatorID ?? entry.post?.userId) else {
          throw MIRAAPIError.decodingFailed
        }
        onSent()
      } catch {
        guard draft.scope == api.presentationScope else { dismiss(); return }
        switch error {
        case MIRAAPIError.server(401, _, _): self.error = "Sign in again to send your note."
        case MIRAAPIError.server(403, _, _): self.error = "You can’t send this creator a private note."
        case MIRAAPIError.server(404, "TEA_UNAVAILABLE", _), MIRAAPIError.server(410, _, _):
          self.error = "This listing is no longer available."
        case MIRAAPIError.badStatus(404), MIRAAPIError.server(404, _, _):
          self.error = "Private replies are unavailable right now. Your note is saved here."
        case MIRAAPIError.server(409, _, _):
          self.error = "Check Messages before trying again. This request already belongs to another note."
        case MIRAAPIError.server(429, _, _): self.error = "Please wait a moment before sending again."
        case MIRAAPIError.server(400, _, _): self.error = "Please check your note and try again."
        default: self.error = "Sending wasn’t confirmed. Tap Send to retry the same note."
        }
      }
    }
  }
}

/// Only the Notes listing route adds this action to legacy post details.
@MainActor struct CaptroListingPostDetail: View {
  let post: MIRAPost
  let entry: CaptroTeaEntry
  let api: MIRAAPIClient
  let viewerID: String?
  let signIn: () -> Void
  var body: some View {
    DiscoverPostDetailNativeView(post: post, api: api)
      .safeAreaInset(edge: .bottom, spacing: 0) {
        CaptroInterestButton(entry: entry, api: api, viewerID: viewerID, signIn: signIn)
          .frame(maxWidth: .infinity).background(MIRATheme.Color.appBackground)
      }
  }
}
