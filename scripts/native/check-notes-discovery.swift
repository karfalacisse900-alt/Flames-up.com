// Run the shipping Notes list, query and decoders against deterministic transport
// and storage adapters on macOS. No tokens, production traffic or iOS simulator.
@_exported import Combine
import Foundation

enum MIRAAPIError: Error { case server(Int, String?, String?), badStatus(Int), decodingFailed, emptyResponse }
struct MIRAPost: Codable, Hashable { let id: String }
struct CaptroProfileLink { static func parse(_ url: URL) -> Self? { nil } }
enum CaptroMoney { static func format(minorUnits: Int, currency: String) -> String { "" } }
enum MIRAPerformanceTimeline { static func markOnce(_ name: String, detail: String) {} }

enum MIRALocalJSONCache {
  static var currentScopeIdentifier = "guest"
  static var disk: [String:Data] = [:]
  static func draft<T: Decodable>(_ type: T.Type, key: String, scope: String) -> T? {
    disk[scope+key].flatMap { try? JSONDecoder().decode(type, from: $0) }
  }
  static func writeDraft<T: Encodable>(_ value: T, key: String, scope: String) {
    disk[scope+key] = try! JSONEncoder().encode(value)
  }
  static func load<T: Decodable>(_ type: T.Type, key: String, maxAge: Double, expectedScopeIdentifier: String) async -> T? {
    draft(type, key: key, scope: expectedScopeIdentifier)
  }
  static func save<T: Encodable>(_ value: T, key: String, expectedScopeIdentifier: String) async {
    writeDraft(value, key: key, scope: expectedScopeIdentifier)
  }
  static func remove(key: String, expectedScopeIdentifier: String) async { disk[expectedScopeIdentifier+key] = nil }
}

@MainActor final class CaptroTeaConversationStore {
  struct Listing { let items: [CaptroTeaConversation]; let cursor: String?; let receivedAt: Date }
  var listViewport: CaptroTeaConversationStore { self }
  func preserveForContentRefresh(survivingIDs: Set<String>) {}
  func saveListing(_ items: [CaptroTeaConversation], cursor: String?, receivedAt: Date) {}
  func signal(for note: CaptroTeaConversation) -> CaptroTeaConversationStore { self }
  func hydrate(_ post: CaptroTeaConversation, readStartedAt: Date) {}
}

@MainActor final class MIRAAPIClient {
  var presentationScope: String { MIRALocalJSONCache.currentScopeIdentifier }
  let teaConversations = CaptroTeaConversationStore()
  var status = 200, legacyStatus = 200
  var reads = [String]()
  var page = #"{"items":[]}"#
  var suspended: CheckedContinuation<Void, Never>?
  var hold = false
  func post<T: Decodable, Body: Encodable>(_ path: String, body: Body) async throws -> T {
    precondition(path == "/tea/discovery")
    let data = page
    if hold {
      hold = false
      await withCheckedContinuation { suspended = $0 }
    }
    if status == 404 { throw MIRAAPIError.badStatus(status) }
    if status != 200 { throw MIRAAPIError.server(status, nil, nil) }
    return try JSONDecoder().decode(T.self, from: Data(data.utf8))
  }
  func getFresh<T: Decodable>(_ path: String) async throws -> T {
    reads.append(path)
    if legacyStatus != 200 { throw MIRAAPIError.badStatus(legacyStatus) }
    if path == "/tea/conversations" {
      return try JSONDecoder().decode(T.self, from: Data(#"{"items":[\#(note)]}"#.utf8))
    }
    precondition(path == "/tea?include_posts=1")
    let rows = ["club","deal","event","business"].map { entry.replacingOccurrences(of: "club", with: $0) }
    return try JSONDecoder().decode(T.self, from: Data(#"{"items":[\#(rows.joined(separator: ","))]}"#.utf8))
  }
}

let entry = #"{"id":"club:1","kind":"club","status":"active","timestamp":"2026-12-20T00:00:00Z","color":"sage","name":"Club","destination":{"source":"post","id":"1"}}"#
let note = #"{"id":"n","title":"Note","body":"An idea","links":[],"author":{"id":"a","name":"A","username":"author"},"createdAt":"2026-12-19T00:00:00Z","version":1,"isAuthor":false,"following":false}"#

@main struct DiscoveryChecks {
  @MainActor static func main() async throws {
    let fordham = CaptroNotesArea(label:"Fordham",city:"Bronx",region:"NY",lat:40.862,lng:-73.898)
    let nearby = CaptroNotesQuery(area: fordham)
    let calls = CaptroNotesQuery(filter: .openCalls, area: fordham)
    let global = CaptroNotesQuery()
    for account in ["guest", "reader"] {
      for status in [404,503] {
        MIRALocalJSONCache.currentScopeIdentifier = account
        MIRALocalJSONCache.disk = [:]
        let api = MIRAAPIClient()
        api.status = status
        let model = CaptroTeaNotesListModel(api: api, cached: nil)
        model.change(to: nearby)
        await model.load(reset: true)
        precondition(api.reads.count == 2 && model.error == nil && model.legacy != nil)
        precondition(model.rows.map(\.id) == ["club:1","n"] && model.rows.allSatisfy { $0.displaySection == .allPlaces })
        precondition(CaptroNotesQuery.saved == nearby)
        model.change(to: calls)
        await model.load(reset:true)
        precondition(model.rows.isEmpty && model.error != nil && api.reads.count == 2)
        api.status = 200
        await model.retry()
        precondition(model.loaded && model.rows.isEmpty && model.error == nil)
        model.change(to: CaptroNotesQuery(filter: .clubs, area: fordham))
        api.status = status
        await model.load(reset:true)
        precondition(model.rows.map(\.id) == ["club:1"] && api.reads.count == 3)
        model.change(to: nearby)
        api.status = 200
        api.page = #"{"items":[{"listing":\#(entry),"cityFallback":false,"section":"farther"},{"note":\#(note),"cityFallback":false,"section":"all_places"}]}"#
        await model.load(reset:true)
        precondition(model.rows.map(\.displaySection) == [.farther,.allPlaces] && model.legacy == nil)
        api.status = status
        let reopened = CaptroTeaNotesListModel(api: api,cached:nil)
        await reopened.load(reset:true)
        precondition(reopened.rows.map(\.id) == ["club:1","n"] && api.reads.count == 3 && reopened.legacy == nil)
        MIRALocalJSONCache.currentScopeIdentifier = "other"
        await reopened.load(reset:true)
        precondition(reopened.query == global && reopened.legacy != nil && api.reads.count == 5)
        for denied in [401,403] {
          api.status = denied
          await reopened.load(reset:true,force:true)
          precondition(reopened.rows.isEmpty && reopened.error != nil && api.reads.count == 5)
        }
        api.status = status
        api.legacyStatus = 403
        await reopened.load(reset:true,force:true)
        precondition(reopened.rows.isEmpty && reopened.error != nil)
        print("PASS",account,status,"fallback, filter, scoped cache, empty, denial and account change")
      }
    }
    let api = MIRAAPIClient()
    let list = CaptroTeaNotesListModel(api:api,cached:nil)
    list.change(to: nearby)
    api.page = #"{"items":[{"note":\#(note),"cityFallback":false}]}"#
    api.hold = true
    let slow = Task { await list.load(reset:true) }
    while api.suspended == nil { await Task.yield() }
    list.change(to: CaptroNotesQuery(area:.init(label:"Queens",city:"Queens",region:"NY",lat:40.747,lng:-73.869)))
    api.page = #"{"items":[{"listing":\#(entry),"cityFallback":false}]}"#
    await list.load(reset:true)
    api.suspended?.resume()
    await slow.value
    precondition(list.rows.map(\.id) == ["club:1"] && list.query.area?.city == "Queens")
    print("PASS superseded area response cannot replace selected feed")
  }
}
