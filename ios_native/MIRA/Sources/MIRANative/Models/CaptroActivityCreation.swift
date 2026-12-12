import Foundation

enum CaptroActivityCreation {
  static func allowsPublicListing(visibility: String, listingAudience: String) -> Bool {
    visibility == "public" && (listingAudience == "anyone" || listingAudience == "approval")
  }
}

struct MIRAExactPostPlace: Identifiable, Hashable {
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

  // Match the server's numbered public street rule before offering a search result.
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
