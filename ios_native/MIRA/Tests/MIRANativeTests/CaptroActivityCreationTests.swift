import XCTest
@testable import MIRANative

final class CaptroActivityCreationTests: XCTestCase {
  private func result(
    _ address: String?, venue: String = "Library", city: String? = "New York",
    provider: String = "apple_mapkit", id: String? = "apple-mapkit-test", latitude: Double? = 40.75
  ) -> MIRAExactPostPlace {
    MIRAExactPostPlace(provider: provider, providerPlaceId: id, name: venue, formattedAddress: address,
      latitude: latitude, longitude: -73.98, category: nil, city: city, region: "NY", country: "US")
  }

  func testPublicStreetSuggestionsIncludeNumberedStreetsAndQueensAddresses() {
    for address in ["476 5th Ave, New York, NY", "45-20 46th Street, Queens, NY", "1500 Broadway, New York, NY", "23 Avenue B, New York, NY"] {
      XCTAssertTrue(result(address).isMeetingSpot, address)
    }
  }

  func testSuggestionCityAndStateDoesNotRequireACompleteStreet() {
    XCTAssertEqual(CaptroActivityCreation.suggestionLocation("Bronx, NY 10466, United States"), "Bronx, NY")
    XCTAssertEqual(CaptroActivityCreation.suggestionLocation("476 5th Ave, New York, NY 10018-2788, USA"), "New York, NY")
    XCTAssertEqual(CaptroActivityCreation.suggestionLocation("Queens, NY"), "Queens, NY")
    XCTAssertEqual(CaptroActivityCreation.suggestionLocation("London, United Kingdom"), "London, United Kingdom")
    XCTAssertEqual(CaptroActivityCreation.suggestionLocation("Brooklyn"), "Brooklyn")
    XCTAssertEqual(CaptroActivityCreation.suggestionLocation(""), "")
  }

  func testUnresolvedFragmentsCannotBeSavedButSelectedStreetCan() {
    XCTAssertFalse(result("3525").isMeetingSpot)
    XCTAssertFalse(result("3525 Grac").isMeetingSpot)
    XCTAssertTrue(result("3525 Grace Ave, Bronx, NY", city: "Bronx").isMeetingSpot)
  }

  func testIncompleteOrPrivateAddressCannotBecomeAMeetingSpot() {
    for address in ["NYC", "Bronx", "Brooklyn, NY", "10001", "10001 New York", "Library, New York, NY",
                    "5th Ave, New York", "12 West St Apt 2, New York", "10010 Times Square Hotel, New York"] {
      XCTAssertFalse(result(address).isMeetingSpot, address)
    }
    let address = "42 West St, New York, NY"
    XCTAssertFalse(result(nil).isMeetingSpot)
    XCTAssertFalse(result(address, venue: "Private residence").isMeetingSpot)
    XCTAssertFalse(result(address, city: nil).isMeetingSpot)
    XCTAssertFalse(result(address, provider: "manual").isMeetingSpot)
    XCTAssertFalse(result(address, id: nil).isMeetingSpot)
    XCTAssertFalse(result(address, latitude: nil).isMeetingSpot)
    XCTAssertFalse(result(address, latitude: 91).isMeetingSpot)
  }

  func testPublicVisibilityIsIndependentOfJoinApproval() {
    for audience in ["anyone", "approval"] {
      XCTAssertTrue(CaptroActivityCreation.allowsPublicListing(visibility: "public", listingAudience: audience))
      for visibility in ["followers", "friends", "private", ""] {
        XCTAssertFalse(CaptroActivityCreation.allowsPublicListing(visibility: visibility, listingAudience: audience))
      }
    }
    XCTAssertFalse(CaptroActivityCreation.allowsPublicListing(visibility: "public", listingAudience: "followers"))
  }
}
