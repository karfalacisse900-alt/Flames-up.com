import XCTest
@testable import MIRANative

final class CaptroMeetupTests: XCTestCase {
  func testVenueAndTimeValidation() {
    var draft = CaptroEventDraft()
    draft.hasSchedule = true
    draft.hasEndTime = true
    for invalid in ["NYC", "Brooklyn", "10451", "Bryant Park", "42 West St"] {
      draft.address = invalid
      XCTAssertNotNil(draft.meetupValidationError)
    }
    draft.address = "476 5th Ave, New York, NY"
    XCTAssertNil(draft.meetupValidationError)
    draft.endsAt = draft.startsAt
    XCTAssertNotNil(draft.meetupValidationError)
    XCTAssertEqual(CaptroStampKind.event.backendPostType, "meetup")
    XCTAssertFalse(CaptroStampKind.creationCases.contains(.event))
  }

  func testDiscoveryBoundaryAndPrices() throws {
    var listing = CaptroTeaEntry(id: "1", kind: "meetup", name: "Walk", status: "active",
      color: "", timestamp: "", icon: nil, destination: .init(source: "activity", id: "1"))
    listing.startsAt = "2026-12-12T15:00:00Z"
    listing.endsAt = "2026-12-12T16:00:00Z"
    let end = try XCTUnwrap(listing.discoveryDeadline)
    XCTAssertFalse(listing.discoverable(at: end.addingTimeInterval(-1)))
    listing.address = "476 5th Ave, New York, NY"
    XCTAssertTrue(listing.discoverable(at: end.addingTimeInterval(-1)))
    XCTAssertFalse(listing.discoverable(at: end))
    listing.paymentModel = "free"
    XCTAssertEqual(listing.paymentLabel, "Free")
    listing.paymentModel = "paid"
    listing.collectionPrice = 1500
    listing.collectionCurrency = "USD"
    XCTAssertTrue(listing.paymentLabel?.hasSuffix(" · Pay in person") == true)
    XCTAssertNil(CaptroListingTime.deadline(kind: "club", end: listing.endsAt, expiry: nil))
    XCTAssertEqual(CaptroListingTime.deadline(kind: "offer", end: nil, expiry: listing.endsAt), end)
  }
}
