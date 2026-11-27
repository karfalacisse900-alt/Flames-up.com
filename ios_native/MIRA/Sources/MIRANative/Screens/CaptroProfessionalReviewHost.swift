#if DEBUG
import Foundation
import SwiftUI

/// Isolated transport around shipping Settings and visitor profile screens.
public struct CaptroProfessionalReviewHost: View {
  private static let accountScope = "professional-review-\(UUID().uuidString)"
  private let api: MIRAAPIClient
  @StateObject private var session: MIRAAuthSession
  public init() {
    let defaults = UserDefaults(suiteName: "captro.professional.review")!
    defaults.removePersistentDomain(forName: "captro.professional.review")
    let auth = MIRAAuthSession(keychain: ProfessionalReviewStorage(), defaults: defaults)
    _session = StateObject(wrappedValue: auth)
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ProfessionalReviewProtocol.self]
    MIRALocalJSONCache.setAccountScope(userId: Self.accountScope)
    api = MIRAAPIClient(baseURL: URL(string: "https://localhost/api")!, sessionProvider: auth, session: URLSession(configuration: config))
  }
  public var body: some View {
    NavigationStack {
      if ProcessInfo.processInfo.arguments.contains("--professional-profile") {
        UserProfileNativeView(userId: "sample", api: api)
      } else { SettingsNativeView(api: api, authSession: session) }
    }
    .environmentObject(MIRALocalization.shared)
    .environment(\.captroSupportViewerID, "viewer")
    .environment(\.captroSupportRuntime, CaptroSupportRuntime(enabled: true, currentStorefront: { "USA" }, openBrowser: { _ in false }))
    .preferredColorScheme(.light)
    .dynamicTypeSize(ProcessInfo.processInfo.arguments.contains("--professional-large-text") ? .accessibility1 : .large)
  }
}
private final class ProfessionalReviewStorage: MIRAAuthSessionStorage, @unchecked Sendable {
  func accessToken() async -> String? { "professional-test-only" }
  func refreshToken() async -> String? { nil }
  func saveSession(accessToken: String, refreshToken: String?) {}
  func clearSession() {}
}
private final class ProfessionalReviewProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let path = request.url!.path.replacingOccurrences(of: "/api", with: "")
    let flags = ProcessInfo.processInfo.arguments
    let creator = flags.contains("--professional-creator")
    let business = flags.contains("--professional-business")
    let data: [String:Any] = ["displayName":creator ? "Sam Rivera" : "Sample Coffee", "category":creator ? "photographer" : "coffee_bakery", "description":creator ? "Portraits, live shows and the city between them." : "Coffee and fresh pastries in Brooklyn.", "area":"Brooklyn", "links":[], "pickup":!creator, "portfolioPostIds":[]]
    var payload: Any = [String:Any]()
    if path == "/auth/me" || path == "/users/sample" {
      payload = ["id":path == "/auth/me" ? "viewer" : "sample", "username":"sample_profile", "fullName":"Sam Rivera", "bio":"Sharing everyday moments.", "followersCount":12, "followingCount":8, "postsCount":0, "professional":creator || business ? [["role":creator ? "creator" : "business"].merging(data) { _,n in n }] : []]
    } else if path == "/professional/me" { payload = ["applications": [], "roles": []]
    } else if path.hasPrefix("/creator-support/eligibility/") { payload=["visible":creator,"enabled":false,"mode":"test","reason":"rollout_disabled"] }
    else if path.hasSuffix("/showcase") { payload=["clubs":[]] }
    else if path.hasSuffix("/posts") || path == "/blocks" { payload=[] as [String] }
    guard let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"application/json"]), let bytes = try? JSONSerialization.data(withJSONObject: payload) else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed); client?.urlProtocol(self, didLoad: bytes); client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
#endif
