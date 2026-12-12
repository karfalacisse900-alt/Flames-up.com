import XCTest
@testable import MIRANative

final class CaptroNotesNavigationTests: XCTestCase {
  func testRetiredAndUnknownFiltersAlwaysReturnToAll() {
    XCTAssertEqual(CaptroNotesFilter.tabs.map(\.rawValue), ["All", "Clubs"])
    for previous in ["Meet", "Events", "Nearby", "", "unknown"] {
      XCTAssertEqual(CaptroNotesFilter.restore(previous), .all)
    }
  }

  func testExistingFiltersAndActivityNavigation() {
    XCTAssertEqual(CaptroNotesFilter.restore("All"), .all)
    XCTAssertEqual(CaptroNotesFilter.restore("Clubs"), .clubs)
    XCTAssertEqual(CaptroNotesFilter.restore("Activities"), .activities)
    XCTAssertEqual(CaptroNotesFilter.activities.selectedTab, .clubs)
  }

  func testStoryTrayKeepsMusicAndDropsExpiredItems() throws {
    let json = """
      [{"userId":"a","ownerType":"user","statuses":[
        {"id":"old","userId":"a","image":"still","expiresAt":"2035-01-01T09:00:00Z"},
        {"id":"current","userId":"a","image":"still","audioProvider":"audius","audioTrackId":"track",
         "audioStartTime":5,"expiresAt":"2035-01-01T11:00:00Z"}]}]
      """
    let groups = try JSONDecoder().decode([MIRAStoryGroup].self, from: Data(json.utf8))
    let now = try XCTUnwrap(CaptroStoryExpiry.date("2035-01-01T10:00:00Z"))
    let active = CaptroStoryExpiry.groups(groups, at: now)
    XCTAssertEqual(active.first?.statuses?.map(\.id), ["current"])
    XCTAssertEqual(active.first?.statuses?.first?.audioStartTime, 5)
    XCTAssertTrue(CaptroStoryExpiry.groups(groups, at: now.addingTimeInterval(3600)).isEmpty)
  }

  func testInterestIsOnlyADraftUntilSend() throws {
    for (kind, suggestion) in [
      ("club", "I’m interested in joining this club."),
      ("offer", "I’m interested in this deal. Is it still available?"),
      ("meetup", "I’m interested in coming to this meetup.")
    ] {
      let draft = try XCTUnwrap(CaptroListingInterest(source: "activity", id: "listing", kind: kind, scope: "signed-in", deadline: nil))
      XCTAssertEqual(draft.suggestion, suggestion)
      XCTAssertNil(draft.pending)
    }
    XCTAssertNil(CaptroListingInterest(source: "post", id: "note", kind: "note", scope: "a", deadline: nil))
    XCTAssertNil(CaptroListingInterest(source: "business", id: "b", kind: "club", scope: "a", deadline: nil))
  }

  func testEditedInterestRetriesWithoutClientChosenRecipient() throws {
    let now = Date()
    var draft = try XCTUnwrap(CaptroListingInterest(source: "post", id: "legacy", kind: "deal", scope: "a", deadline: now.addingTimeInterval(30)))
    XCTAssertNil(draft.request("   ", scope: "a", at: now))
    XCTAssertNil(draft.request(String(repeating: "x", count: 501), scope: "a", at: now))
    XCTAssertNil(draft.request("Available?", scope: "b", at: now))
    XCTAssertNil(draft.request("Available?", scope: "a", at: now.addingTimeInterval(30)))
    XCTAssertNil(draft.pending)
    let request = try XCTUnwrap(draft.request(" Available? ", scope: "a", at: now))
    XCTAssertEqual(request, draft.request("Available?", scope: "a", at: now))
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    let json = try JSONDecoder().decode([String:String].self, from: encoder.encode(request))
    XCTAssertEqual(json, ["source":"post", "id":"legacy", "message":"Available?", "client_request_id":request.clientRequestId])
    XCTAssertNotEqual(draft.request("Can I come?", scope: "a", at: now)?.clientRequestId, request.clientRequestId)
  }
}
