import SwiftUI
import TikTokOpenAuthSDK
import TikTokOpenSDKCore

private struct CaptroBadgeApplication: Decodable {
  let status, displayName, reviewerMessage: String
  let links: [String]
  let version: Int
}
private struct BadgeProvider: Decodable {
  let clientKey, redirectUri: String
}
private struct CaptroBadgeState: Decodable {
  let application: CaptroBadgeApplication?
  let isVerified: Bool
  let profileName: String?
  let tiktok: BadgeProvider?
}
private struct CaptroBadgeRequest: Encodable {
  let id: String
  let version: Int
  let displayName, reason: String
  let links: [String]
  let tiktokProof: String?
}
private struct ConnectedProfile: Decodable {
  let handle, profileUrl, proof: String
}

@MainActor struct CaptroVerificationView: View {
  static let returnURL = "https://captro-site.pages.dev/verification/tiktok/return"
  static func handleReturn(_ url: URL) -> Bool {
    guard url.scheme == "https", url.host == "captro-site.pages.dev", url.path == "/verification/tiktok/return" else { return false }
    _ = TikTokURLHandler.handleOpenURL(url)
    return true
  }
  let api: MIRAAPIClient
  @State private var state: CaptroBadgeState?
  @State private var profileName = ""
  @State private var link = ""
  @State private var enteringLink = false
  @State private var connected: ConnectedProfile?
  @State private var auth: TikTokAuthRequest?
  @State private var busy = false
  @State private var error: String?
  @State private var pending: CaptroBadgeRequest?
  @State private var owner: String?

  private var provider: BadgeProvider? {
    guard let value = state?.tiktok, value.redirectUri == Self.returnURL,
          Bundle.main.object(forInfoDictionaryKey: "TikTokClientKey") as? String == value.clientKey,
          Bundle.main.object(forInfoDictionaryKey: "CaptroBadgeReturnURL") as? String == Self.returnURL else { return nil }
    return value
  }
  private var editable: Bool {
    guard let state else { return false }
    return !state.isVerified && !["under_review","approved"].contains(state.application?.status ?? "")
  }
  private var showLink: Bool { enteringLink || provider == nil }
  private var linkURL: URL? { CaptroTeaLink(link.trimmingCharacters(in:.whitespacesAndNewlines))?.url }
  private var status: String {
    if state?.isVerified == true { return "Approved" }
    switch state?.application?.status {
    case "under_review": return "Under review"
    case "approved": return "Approved"
    case "needs_changes": return "More info needed"
    case "declined": return "Not approved"
    case "revoked": return "Badge removed"
    default: return ""
    }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text(connected != nil ? "Review your request" : editable || state == nil ? "Request a badge" : status)
          .font(.title.bold())
        if !status.isEmpty && editable { Text(status).font(.headline) }
        if let message = state?.application?.reviewerMessage, !message.isEmpty { Text(message) }
        if editable {
          Text(connected != nil ? "Confirm this is the profile you want us to review." : showLink
               ? "Share a public link to your profile or work." : "Connect your TikTok profile so we can confirm you manage it.")
            .foregroundStyle(.secondary)
          Divider()
          if let connected {
            HStack {
              VStack(alignment: .leading) {
                Text("TikTok account connected").font(.headline)
                Text("@" + connected.handle).foregroundStyle(.secondary)
              }
              Spacer()
              Button("Change") { self.connected = nil; startConnection() }
                .disabled(busy || pending != nil)
            }
          } else {
            LabeledContent("Profile name", value: profileName)
            if showLink {
              TextField("https://", text: $link).keyboardType(.URL).textInputAutocapitalization(.never)
                .autocorrectionDisabled().accessibilityLabel("Public profile or work link")
                .accessibilityIdentifier("verification.link").disabled(busy || pending != nil)
            }
          }
          Divider()
          Label("Your request is private.", systemImage: "lock").foregroundStyle(.secondary)
        }
        if let error { Text(error).foregroundStyle(.secondary).accessibilityIdentifier("verification.error") }
        if state == nil {
          if busy { ProgressView() } else { Button("Retry") { Task { await load() } } }
        }
      }.padding(20).frame(maxWidth:.infinity,alignment:.leading)
    }
    .safeAreaInset(edge:.bottom) {
      if editable {
        VStack(spacing: 8) {
          Button {
            if showLink || connected != nil { Task { await submit() } } else { startConnection() }
          } label: {
            Text(pending != nil ? "Retry request" : connected != nil || showLink ? "Send request" : "Connect TikTok")
              .font(.headline).frame(maxWidth:.infinity,minHeight:48)
          }.buttonStyle(.borderedProminent).tint(.primary)
            .disabled(busy || (showLink && connected == nil && linkURL == nil) || profileName.isEmpty)
          if provider != nil && connected == nil {
            Button(showLink ? "Connect TikTok instead" : "Use a public link instead") {
              cancelConnection()
              enteringLink.toggle(); error = nil
            }.frame(minHeight:44).disabled(pending != nil || (busy && auth == nil))
          }
        }.padding(.horizontal,20).padding(.vertical,8).background(MIRATheme.Color.appBackground)
      }
    }
    .background(MIRATheme.Color.appBackground).navigationTitle("Account verification").navigationBarTitleDisplayMode(.inline)
    .task(id: api.presentationScope) {
      cancelConnection(); state = nil; pending = nil; connected = nil; link = ""; profileName = ""; enteringLink = false
      owner = api.presentationScope; await load()
    }
    .onDisappear { cancelConnection() }
  }
  private func cancelConnection() {
    if let auth { TikTokAPI.remove(requestID: auth.requestID); self.auth = nil; busy = false }
  }
  private func load() async {
    let scope = api.presentationScope
    busy = true; error = nil
    defer { if scope == api.presentationScope { busy = false } }
    do {
      let result: CaptroBadgeState = try await api.getFresh("/verification/me")
      var name = result.profileName ?? result.application?.displayName
      if name?.isEmpty != false {
        let user: MIRAUser = try await api.getFresh("/auth/me")
        name = user.fullName?.isEmpty == false ? user.fullName : user.displayName
      }
      guard scope == api.presentationScope, !Task.isCancelled else { return }
      state = result; profileName = name ?? ""
      if link.isEmpty { link = result.application?.links.first ?? "" }
    } catch { if scope == api.presentationScope { self.error = "Couldn’t load verification. Try again." } }
  }
  private func startConnection() {
    guard let provider, !busy, owner == api.presentationScope else { return }
    connected = nil; error = nil; busy = true
    let scope = api.presentationScope
    let request = TikTokAuthRequest(scopes:["user.info.basic","user.info.profile"],redirectURI:provider.redirectUri)
    auth = request
    Task {
      do {
        struct Start: Decodable { let state: String }
        let result: Start = try await api.post("/verification/tiktok/start",body:["challenge":request.pkce.codeChallenge])
        guard auth === request, scope == api.presentationScope else { return }
        request.state = result.state
        let opened = request.send { response in
          Task { @MainActor in
            guard auth === request, scope == api.presentationScope else { return }
            guard let response = response as? TikTokAuthResponse, response.errorCode == .noError,
                  response.state == result.state, let code = response.authCode, !code.isEmpty else {
              cancelConnection(); self.error = "TikTok wasn’t connected. Try again or use a public link."; return
            }
            do {
              let profile: ConnectedProfile = try await api.post("/verification/tiktok/finish",
                body:["state":result.state,"code":code,"verifier":request.pkce.codeVerifier])
              guard auth === request, scope == api.presentationScope else { return }
              connected = profile; cancelConnection()
            } catch {
              guard auth === request, scope == api.presentationScope else { return }
              cancelConnection(); self.error = "Couldn’t confirm the TikTok profile. Try again or use a public link."
            }
          }
        }
        if !opened { cancelConnection(); self.error = "Couldn’t open TikTok. Try again or use a public link." }
      } catch {
        guard auth === request, scope == api.presentationScope else { return }
        cancelConnection(); self.error = "Couldn’t start the connection. Try again or use a public link."
      }
    }
  }
  private func submit() async {
    guard editable, !busy, owner == api.presentationScope else { return }
    let scope = api.presentationScope
    if pending == nil {
      guard let url = connected?.profileUrl ?? linkURL?.absoluteString else { return }
      pending = .init(id: UUID().uuidString,version:state?.application?.version ?? 0,displayName:profileName,
        reason:"Public profile submitted for review.",links:[url],tiktokProof:connected?.proof)
    }
    guard let request = pending else { return }
    busy = true; error = nil
    do {
      struct Result: Decodable { let ok: Bool }
      let result: Result = try await api.post("/verification/apply",body:request)
      guard scope == api.presentationScope else { return }
      guard result.ok else { throw MIRAAPIError.emptyResponse }
      pending = nil; connected = nil; state = nil; await load()
    } catch {
      guard scope == api.presentationScope else { return }
      busy = false
      if case MIRAAPIError.server(let status,_,_) = error, [400,403,409].contains(status) {
        pending = nil; connected = nil; await load()
        if editable { self.error = "Check your link or reconnect your profile before sending again." }
      } else { self.error = "Submission wasn’t confirmed. Retry to send the same request." }
    }
  }
}
