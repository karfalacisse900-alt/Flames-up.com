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
  func matches(_ row: CaptroDiscoveryRow, at date: Date) -> Bool {
    if let entry = row.listing {
      return ["club", "open_call", "meetup"].contains(entry.kind)
        && (filter == .all || filter.kind == entry.kind) && entry.discoverable(at: date)
    }
    return row.note != nil && filter == .all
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

enum CaptroNotesSection: String, Codable {
  case nearby, farther, allPlaces = "all_places"

  var title: String {
    switch self {
    case .nearby: return "Nearby"
    case .farther: return "A little farther"
    case .allPlaces: return "All places"
    }
  }
}

struct CaptroDiscoveryRow: Codable, Identifiable {
  var note: CaptroTeaConversation?
  var listing: CaptroTeaEntry?
  var cityFallback = false
  var placeLabel: String?
  var section: CaptroNotesSection?

  // Snapshots from 970.1 predate the section field.
  var displaySection: CaptroNotesSection { section ?? (cityFallback ? .farther : .nearby) }
  var id: String { note?.id ?? listing?.id ?? "" }
}

struct CaptroDiscoveryPage: Codable {
  let items: [CaptroDiscoveryRow]
  let nextCursor: String?
  var legacy: CaptroLegacyNotesCursor?
}

// The two legacy endpoints have independent cursors. Neither may be sent to discovery.
struct CaptroLegacyNotesCursor: Codable {
  let notes: String?
  let activities: String?

  var pageID: String? {
    guard notes != nil || activities != nil else { return nil }
    return (notes ?? "") + ":" + (activities ?? "")
  }
}
