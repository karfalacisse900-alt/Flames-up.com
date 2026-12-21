import Foundation

enum CaptroActivityCreation {
  static func allowsPublicListing(visibility: String, listingAudience: String) -> Bool {
    visibility == "public" && (listingAudience == "anyone" || listingAudience == "approval")
  }

  // MapKit gives us text fragments until a result is selected. Keep the original
  // completion for lookup, shortening only familiar city/state subtitles.
  static func suggestionLocation(_ subtitle: String) -> String {
    var parts = subtitle.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    if let country = parts.last, ["United States", "United States of America", "USA", "US"].contains(country) {
      parts.removeLast()
    }
    guard parts.count >= 2, let last = parts.last else { return subtitle }
    let state = last.replacingOccurrences(of: #"\s+\d{5}(?:-\d{4})?$"#, with: "", options: .regularExpression)
    guard state.range(of: #"^[A-Z]{2}$"#, options: .regularExpression) != nil else { return subtitle }
    return parts[parts.count - 2] + ", " + state
  }
}

struct MIRAExactPostPlace: Identifiable, Hashable, Codable {
  var neighborhood: String?
  var timeZoneID: String?
  let provider: String
  let providerPlaceId: String?
  let name: String
  let formattedAddress: String?
  let latitude: Double?
  let longitude: Double?
  let category: String?
  let city: String?
  let region: String?
  let country: String?

  var id: String {
    providerPlaceId ?? [displayName, addressText].compactMap { $0 }.joined(separator: "-")
  }

  var displayName: String {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return clean.isEmpty ? "Place" : clean
  }

  var addressText: String? {
    for value in [formattedAddress, cityCountryText] {
      let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if !clean.isEmpty { return clean }
    }
    return nil
  }

  // Match the server's numbered public street rule on the resolved selection only.
  // A city, ZIP code, POI name, or old free-text address cannot stand in for a Maps pick.
  var isMeetingSpot: Bool {
    guard provider == "apple_mapkit", providerPlaceId?.isEmpty == false,
          let latitude, let longitude, (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude),
          let city, city.range(of: #"\p{L}{2}"#, options: .regularExpression) != nil,
          let formattedAddress, let street = formattedAddress.split(separator: ",").first else { return false }
    let privateAddress = #"\b(home|apartment|apt|unit|private residence|residential)\b"#
    guard "\(name) \(formattedAddress)".range(of: privateAddress, options: [.regularExpression, .caseInsensitive]) == nil else { return false }
    let number = #"^\d{1,6}(?:-\d{1,6})?[a-z]?\s+"#
    let road = #"(?:[\p{L}\p{M}\d.'’ -]+\s+(?:street|st|avenue|ave|av|road|rd|lane|ln|drive|dr|court|ct|way|boulevard|blvd|place|pl|plaza|square|sq|parkway|pkwy|highway|hwy|terrace|ter|trail|trl|circle|cir|row|walk|turnpike|tpke|park|concourse)|(?:[ewns]\.?\s+)?broadway|avenue\s+[a-z])"#
    let suffix = #"\.?(?:\s+(?:north|east|south|west|n|e|s|w|ne|nw|se|sw))?$"#
    return street.trimmingCharacters(in: .whitespacesAndNewlines)
      .range(of: number + road + suffix, options: [.regularExpression, .caseInsensitive]) != nil
  }

  private var cityCountryText: String? {
    let parts = [city, region, country]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  init(
    provider: String = "apple_mapkit",
    providerPlaceId: String?,
    name: String,
    formattedAddress: String?,
    latitude: Double?,
    longitude: Double?,
    category: String?,
    city: String?,
    region: String?,
    country: String?
  ) {
    self.provider = provider
    self.providerPlaceId = providerPlaceId
    self.name = name
    self.formattedAddress = formattedAddress
    self.latitude = latitude
    self.longitude = longitude
    self.category = category
    self.city = city
    self.region = region
    self.country = country
  }
}
