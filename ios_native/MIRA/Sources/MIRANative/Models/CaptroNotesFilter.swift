import Foundation

enum CaptroNotesFilter: String, Codable {
  case all = "All"
  case clubs = "Club"
  case openCalls = "Open Call"
  case meetups = "Meetup"

  static let tabs: [Self] = [.all, .clubs, .openCalls, .meetups]

  static func restore(_ saved: String) -> Self {
    saved == "Clubs" ? .clubs : Self(rawValue: saved) ?? .all
  }

  var kind: String { rawValue.lowercased().replacingOccurrences(of: " ", with: "_") }
}

struct CaptroNotesArea: Codable, Equatable {
  let label, city, region: String
  let lat, lng: Double
  // Viewport diagnostics may print their identifier. Keep the area out of it.
  var cacheID = UUID()
  var cityLabel: String {
    let nyc = ["bronx", "the bronx", "manhattan", "queens", "brooklyn", "staten island", "new york", "new york city", "nyc"]
    return ["ny", "new york"].contains(region.lowercased()) && nyc.contains(city.lowercased()) ? "NYC" : city
  }
}
