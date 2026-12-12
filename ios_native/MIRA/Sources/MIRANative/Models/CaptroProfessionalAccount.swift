import Foundation

/// Old application bookmarks only select a screen. They cannot choose an account or submit data.
enum CaptroSettingsLink {
  static func matches(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "captro", let host = url.host?.lowercased(),
          url.user == nil, url.password == nil, url.port == nil else { return false }
    let parts = [host] + url.path.split(separator: "/").map { $0.lowercased() }
    let route = (parts.first == "settings" ? Array(parts.dropFirst()) : parts)
    if route.isEmpty { return true }
    if let first = route.first, ["professional", "professional-account", "professional-accounts", "payments", "purchases", "receipts", "receipt", "payment-methods", "add-card", "saved-cards"].contains(first) {
      return true
    }
    return [["creator","apply"], ["gig","apply"], ["business","apply"]].contains(route)
  }
}


enum CaptroProfessionalKind: String, CaseIterable, Identifiable, Codable {
  case creator, business
  var id: String { rawValue }
  var title: String { self == .creator ? "Creator / Gig" : "Business" }
  var categories: [String] { self == .creator
    ? ["musician", "performer", "artist", "photographer", "filmmaker", "freelancer", "other_creative"]
    : ["coffee_bakery", "street_food", "shop", "small_brand", "service", "other_business"] }
  static func label(_ value: String) -> String {
    ["musician": "Independent musician", "coffee_bakery": "Café / bakery", "street_food": "Street vendor",
     "other_creative": "Creative professional", "other_business": "Business", "small_brand": "Small brand",
     "service": "Service business"][value] ?? value.capitalized
  }
}
struct CaptroProfessionalData: Codable, Hashable {
  var displayName = ""
  var category = ""
  var description = ""
  var links: [String] = []
  var pickup = false
  var area = ""
  var portfolioPostIds: [String] = []
  func valid(for kind: CaptroProfessionalKind) -> Bool {
    !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && displayName.count <= 80 &&
    kind.categories.contains(category) && !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
    description.count <= 500 && (kind != .business || !area.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) &&
    links.count <= 3 && links.allSatisfy { raw in
      guard let url = URLComponents(string: raw) else { return false }
      return url.scheme == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }
  }
}
struct CaptroProfessionalRecord: Decodable, Identifiable {
  let role: CaptroProfessionalKind
  let status: String
  let publicData: CaptroProfessionalData
  let version: Int
  var reviewerMessage: String?
  var applicantMessage: String?
  var statusMessage: String?
  var id: String { role.rawValue }
  var statusLabel: String { ["draft":"Draft", "under_review":"Under review", "needs_changes":"Needs changes", "approved":"Approved", "declined":"Declined", "active":"Approved", "suspended":"Suspended", "removed":"Removed"][status] ?? "Unavailable" }
}
struct CaptroProfessionalState: Decodable {
  var applications: [CaptroProfessionalRecord]
  var roles: [CaptroProfessionalRecord]
  var studioUrl: String?
  var hasBusinessHistory: Bool?
}
public struct CaptroProfessionalPublicRole: Codable, Hashable, Identifiable {
  public let role: String
  public let displayName: String
  public let category: String
  public let description: String
  public let links: [String]
  public let area: String
  public let pickup: Bool
  public var shops: [Shop]?
  public var portfolio: [MIRAPost]?
  public var id: String { role }
  public struct Shop: Codable, Hashable, Identifiable { public let id: String; public let name: String }
}

func captroProfessionalMoments(_ posts: [MIRAPost], user: MIRAUser?, publicAt date: Date? = nil) -> [MIRAPost] {
  let portfolio = user?.professional?.first { $0.role == "creator" }?.portfolio ?? []
  var seen = Set<String>()
  return (portfolio + posts).filter { post in
    (date.map { post.canDiscover(at: $0) } ?? true) && seen.insert(post.id).inserted && !post.isLegacyOrdinaryTextPost && !post.isProfilePlan && post.captroEditorialCardContent.type != .club
  }
}
