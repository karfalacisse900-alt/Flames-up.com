import XCTest
@testable import MIRANative

final class CaptroMeetupTests: XCTestCase {
  func testRestrictedActivityDraftNeedsAnExplicitDecisionAndHomeKeepsItsAudience() {
    for kind in [CaptroStampKind.club, .deal, .meetup, .event] {
      var draft = CaptroCompositionDraft()
      draft.selectedStampKind = kind
      XCTAssertEqual(draft.publishVisibility, "public")
      draft.audience = .onlyMe
      draft.commerceDraft.audience = "followers"
      XCTAssertNil(draft.publishVisibility)
      XCTAssertEqual(draft.audience, .onlyMe)
      XCTAssertEqual(draft.commerceDraft.audience, "followers")
      draft.confirmPublicActivity()
      XCTAssertEqual(draft.publishVisibility, "public")
      XCTAssertEqual(draft.commerceDraft.audience, "anyone")
    }
    var home = CaptroCompositionDraft()
    home.audience = .friends
    home.confirmPublicActivity()
    XCTAssertEqual(home.publishVisibility, "friends")
  }

  func testSelectingMeetingSpotSynchronizesPublicationAndPreservesTheDraft() throws {
    var draft = CaptroCompositionDraft()
    draft.selectedStampKind = .meetup
    draft.title = "Walk"
    draft.bodyText = "Bring a sketchbook."
    draft.eventDraft.hasSchedule = true
    draft.eventDraft.hasEndTime = true
    draft.eventDraft.address = "123 Old St, New York"
    XCTAssertFalse(draft.hasSelectedMeetingSpot, "Typed legacy text still needs a Maps selection")
    let snapshot = MIRADraftPlaceSnapshot(provider: "apple_mapkit", providerPlaceId: "apple-mapkit-library",
      name: "Library", formattedAddress: "476 5th Ave, New York, NY", latitude: 40.75, longitude: -73.98,
      category: nil, city: "New York", region: "NY", country: "US", timeZoneID: "America/New_York")
    let data = try JSONEncoder().encode(snapshot)
    let restored = try JSONDecoder().decode(MIRADraftPlaceSnapshot.self, from: data)
    draft.selectActivityPlace(MIRAExactPostPlace(snapshot: restored))
    XCTAssertTrue(draft.hasSelectedMeetingSpot)
    XCTAssertEqual(draft.eventDraft.input.venueName, snapshot.name)
    XCTAssertEqual(draft.eventDraft.input.address, snapshot.formattedAddress)
    XCTAssertEqual(draft.eventDraft.input.city, snapshot.city)
    XCTAssertEqual(draft.eventDraft.input.timeZone, snapshot.timeZoneID)
    draft.selectActivityPlace(nil)
    XCTAssertTrue(draft.hasSelectedMeetingSpot)
    XCTAssertEqual(draft.title, "Walk")
    XCTAssertEqual(draft.bodyText, "Bring a sketchbook.")
    draft.eventDraft.address = "Brooklyn"
    XCTAssertFalse(draft.hasSelectedMeetingSpot)
  }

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
