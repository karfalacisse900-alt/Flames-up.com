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
}
