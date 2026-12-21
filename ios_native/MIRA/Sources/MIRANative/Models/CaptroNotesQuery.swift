import Foundation

struct CaptroNotesQuery: Codable, Equatable {
  var filter: CaptroNotesFilter = .all
  var area: CaptroNotesArea?
  private static let key = "timeline.notes.selection.v2"
  static var saved: Self {
    MIRALocalJSONCache.draft(Self.self, key: key, scope: MIRALocalJSONCache.currentScopeIdentifier) ?? Self()
  }
  func save() {
    MIRALocalJSONCache.writeDraft(self, key: Self.key, scope: MIRALocalJSONCache.currentScopeIdentifier)
  }
  var cacheKey: String {
    guard let area else { return "timeline.notes.v2." + filter.kind }
    return "timeline.notes.v2.\(filter.kind).\(area.cacheID.uuidString)"
  }
  struct Body: Encodable {
    struct Origin: Encodable {
      let city, region: String
      let lat, lng: Double
    }
    let kind: String
    let area: Origin?
    let cursor: String?
  }
  func request(cursor: String?) -> Body {
    Body(kind: filter.kind, area: area.map { .init(city: $0.city, region: $0.region, lat: $0.lat, lng: $0.lng) }, cursor: cursor)
  }
}

struct CaptroDiscoveryRow: Codable, Identifiable {
  var note: CaptroTeaConversation?
  var listing: CaptroTeaEntry?
  var cityFallback = false
  var placeLabel: String?
  var id: String { note?.id ?? listing?.id ?? "" }
}

struct CaptroDiscoveryPage: Codable {
  let items: [CaptroDiscoveryRow]
  let nextCursor: String?
}
