import XCTest
@testable import MIRANative

final class CaptroPostDetailsTests: XCTestCase {
  func testLegacyCoverWritingDoesNotBecomeDetailCaption() throws {
    var post = try decode(["id": "legacy", "caption": "Cover words", "images": ["https://example.com/photo.jpg"]])
    var writing = CaptroMediaWriting()
    writing.text = "Cover words"
    post.editorOverlays = [CaptroMediaWritingEnvelope(type: "media_writing", mediaIndex: 0, writing: writing)]
    XCTAssertTrue(post.repeatsCoverWriting("Cover words"))
    XCTAssertEqual(post.detailCaption, "")
    XCTAssertFalse(post.repeatsCoverWriting("A different caption"))
  }

  func testCompactStampUsesContentWidthAndCapsLongText() {
    XCTAssertEqual(CaptroHomeStampTextBudget.compactWidth(contentWidth: 80, limit: 260), 100)
    XCTAssertEqual(CaptroHomeStampTextBudget.compactWidth(contentWidth: 400, limit: 260), 260)
  }

  func testEventEditorRoundTripsScheduleAndPriceWithoutTicketFields() throws {
    let post = try decode(["id": "event", "post_type": "meetup", "detail": ["event": [
      "starts_at": "2026-09-12T23:00:00.000Z", "ends_at": "2026-09-13T02:00:00Z",
      "time_zone": "America/New_York", "venue_name": "Rooftop", "price": "12.50", "currency": "USD",
      "attendees_count": 23, "viewer_going": true, "attendance_enabled": true
    ]]])
    let draft = CaptroEventDraft(event: post.detail?.event)
    XCTAssertNil(draft.validationError)
    XCTAssertTrue(draft.hasSchedule)
    XCTAssertTrue(draft.hasEndTime)
    XCTAssertEqual(draft.input.price, "12.50")
    XCTAssertEqual(draft.input.timeZone, "America/New_York")
    XCTAssertEqual(post.detail?.event?.priceLabel, "USD 12.50 · Pay in person")
    let data = try JSONEncoder().encode(draft.input)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertNil(json["attendeesCount"])
    XCTAssertNil(json["viewerGoing"])
    XCTAssertNil(json["ticket"])
    XCTAssertEqual(try JSONDecoder().decode(CaptroEventDraft.self, from: JSONEncoder().encode(draft)), draft)
  }

  func testEventEditorRejectsInvalidPriceAndTimeAndDoesNotInventSchedule() {
    var draft = CaptroEventDraft()
    XCTAssertNil(draft.input.startsAt)
    XCTAssertNil(draft.input.price)
    draft.hasPrice = true
    draft.price = "-2"
    XCTAssertNotNil(draft.validationError)
    draft.price = "12,50"
    XCTAssertNil(draft.validationError)
    XCTAssertEqual(draft.input.price, "12.50")
    draft.hasSchedule = true
    draft.hasEndTime = true
    draft.endsAt = draft.startsAt.addingTimeInterval(-60)
    XCTAssertNotNil(draft.validationError)
  }

  func testExplicitTypesSelectSpecializedLayouts() throws {
    let cases: [(String, CaptroPostDetailKind)] = [
      ("place", .placeReview), ("check_in", .placeReview),
      ("general", .regular), ("video", .regular), ("note", .regular),
      ("meetup", .event), ("event", .event),
      ("concert", .event), ("travel", .travel), ("boarding_pass", .travel),
      ("receipt", .receipt), ("invoice", .invoice),
      ("collection", .collection), ("list", .collection), ("guide", .collection),
    ]
    for (type, expected) in cases {
      let post = try decode(["id": "post", "post_type": type])
      XCTAssertEqual(post.detailKind, expected, type)
    }
  }

  func testTravelAndDocumentStampsContainOnlyPreviewFacts() throws {
    let travel = try decode(["id": "travel", "post_type": "travel", "user_username": "traveler",
      "detail": ["travel": ["operator": "Rail operator", "origin_code": "AAA", "destination_code": "BBB",
        "duration": "1h", "departure": "10:30 AM", "passenger_email": "private@example.com", "code": "PRIVATE"]]])
    XCTAssertEqual(travel.captroStampContent.title, "Rail operator")
    XCTAssertEqual(travel.captroStampContent.metadata, "AAA → BBB")
    XCTAssertFalse(travel.captroStampContent.description?.contains("PRIVATE") ?? true)
    let receipt = try decode(["id": "receipt", "post_type": "receipt", "detail": ["document": [
      "merchant_name": "Market", "total": "20.02", "currency": "USD", "verdict": "Unable to Verify"]]])
    XCTAssertEqual(receipt.captroStampContent.title, "Market")
    XCTAssertEqual(receipt.captroStampContent.description, "USD 20.02\nUnable to Verify")
  }

  func testRegularPostWithTaggedPlaceIsStillRegular() throws {
    let post = try decode(["id": "post", "post_type": "general", "place_name": "Tagged place"])
    XCTAssertEqual(post.detailKind, .regular)
    XCTAssertNotNil(post.detailMapURL)
  }

  func testFullCaptionKeepsEveryLine() throws {
    let caption = String(repeating: "A complete caption line.\n", count: 30).trimmingCharacters(in: .whitespacesAndNewlines)
    let post = try decode(["id": "post", "title": "Title", "caption": caption])
    XCTAssertEqual(post.detailCaption, caption)
    let fallback = try decode(["id": "post", "caption": "  ", "content": caption])
    XCTAssertEqual(fallback.detailCaption, caption)
  }

  func testDetailSurvivesEngagementPinningAndCacheRoundTrip() throws {
    let post = try decode([
      "id": "event", "post_type": "event",
      "detail": [
        "visited_count": 8,
        "event": [
          "starts_at": "2026-09-12T23:00:00Z",
          "attendees_count": 23,
          "viewer_going": true,
          "attendance_enabled": true,
        ],
      ],
    ])
    let updated = post.updating(liked: true, likesCount: 4, saved: true).updatingPinned(at: "2026-09-01T00:00:00Z")
    XCTAssertEqual(updated.detail, post.detail)
    let data = try JSONEncoder().encode(updated)
    let restored = try JSONDecoder().decode(MIRAPost.self, from: data)
    XCTAssertEqual(restored.detail?.event?.attendeesCount, 23)
    XCTAssertEqual(restored.detail?.event?.viewerGoing, true)
  }

  func testMissingEnrichmentDoesNotInventEventFacts() throws {
    let post = try decode(["id": "post", "post_type": "meetup", "caption": "Saturday at seven, 23 going"])
    XCTAssertNil(post.detail?.event?.startsAt)
    XCTAssertNil(post.detail?.event?.attendeesCount)
    XCTAssertNil(post.detail?.event?.attendanceEnabled)
    XCTAssertNil(post.detail?.visitedCount)
    XCTAssertNil(post.detailMapURL)
  }

  func testCollectionUsesRealUniqueChildPosts() throws {
    let post = try decode([
      "id": "collection", "post_type": "collection",
      "detail": ["collection": ["items": [
        ["id": "place-1", "post_type": "place", "place_name": "First place"],
        ["id": "place-1", "post_type": "place"],
        ["id": "collection", "post_type": "collection"],
        ["id": "place-2", "post_type": "place", "place_name": "Second place"],
      ]]],
    ])
    XCTAssertEqual(post.detailCollectionItems.map(\.id), ["place-1", "place-2"])
    XCTAssertEqual(post.detailCollectionItems.first?.placeDisplayName, "First place")
  }

  func testMapLinkSafelyEncodesAddressAndIgnoresInvalidCoordinates() throws {
    let post = try decode([
      "id": "place", "place_name": "Cafe & Bakery",
      "place_formatted_address": "12 Main St #2", "place_lat": 900, "place_lng": 1000,
    ])
    let url = try XCTUnwrap(post.detailMapURL)
    let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
    XCTAssertEqual(components.host, "maps.apple.com")
    XCTAssertEqual(components.queryItems?.first?.value, "Cafe & Bakery, 12 Main St #2")
    XCTAssertFalse(components.queryItems?.contains(where: { $0.name == "ll" }) ?? true)
  }

  func testEventDateSupportsFractionalSecondsAndInvalidDates() throws {
    let post = try decode([
      "id": "event", "detail": ["event": [
        "starts_at": "2026-09-12T23:00:00.000Z", "ends_at": "not-a-date", "time_zone": "America/New_York",
      ]],
    ])
    XCTAssertNotNil(post.detail?.event?.startDate)
    XCTAssertNil(post.detail?.event?.endDate)
    XCTAssertNotNil(post.detail?.event?.calendarDate)
    XCTAssertNotNil(post.detail?.event?.timeRange)
  }

  func testUpdatingAuthorPreservesPostFactsAndChangesAvatar() throws {
    let post = try decode([
      "id": "post", "user_id": "user", "user_username": "oldname",
      "user_profile_image": "https://example.com/old.jpg", "title": "Unchanged title",
    ])
    let userData = try JSONSerialization.data(withJSONObject: [
      "id": "user", "username": "newname", "profile_image": "https://example.com/new.jpg",
    ])
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let user = try decoder.decode(MIRAUser.self, from: userData)
    let updated = post.updating(author: user)
    XCTAssertEqual(updated.userUsername, "newname")
    XCTAssertEqual(updated.userProfileImage, "https://example.com/new.jpg")
    XCTAssertEqual(updated.title, post.title)
    XCTAssertEqual(updated.id, post.id)
  }

  func testTextOnlyResponseDecodesAndSurvivesSharedPostUpdates() throws {
    let post = try decode([
      "id": "text-1", "post_type": "general", "title": "Which day works?",
      "response": ["type": "poll", "options": ["Saturday", "Sunday"],
        "counts": ["Saturday": 3, "Sunday": 2], "total_count": 5,
        "viewer_option": "Saturday"],
    ])
    XCTAssertTrue(post.feedMediaURLs.isEmpty)
    XCTAssertEqual(post.response?.type, "poll")
    XCTAssertEqual(post.response?.viewerOption, "Saturday")
    XCTAssertEqual(post.updating(liked: true).updatingPinned(at: "2026-09-28T00:00:00Z").response, post.response)
  }

  func testLegacyComposerDraftWithoutResponseStillRestores() throws {
    let legacy: [String: Any] = [
      "title": "Earlier draft", "bodyText": "Body", "stampType": "general",
      "hashtags": [], "showBroadLocation": false, "media": [],
      "uploadStatus": "draft", "savedAt": "2026-09-28T12:00:00Z",
    ]
    let draft = try JSONDecoder().decode(MIRAPostDraftSnapshot.self,
      from: JSONSerialization.data(withJSONObject: legacy))
    XCTAssertNil(draft.postResponse)
    XCTAssertEqual(draft.title, "Earlier draft")
  }

  private func decode(_ json: [String: Any]) throws -> MIRAPost {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(MIRAPost.self, from: JSONSerialization.data(withJSONObject: json))
  }
}
