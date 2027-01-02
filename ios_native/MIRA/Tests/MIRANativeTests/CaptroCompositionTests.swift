import XCTest
@testable import MIRANative

final class CaptroCompositionTests: XCTestCase {
  func testHomeCaptionScreeningOutageOffersRetryWithoutAmbiguousConfirmation() {
    let outage = MIRAAPIError.server(status: 503, code: "TEXT_SCREENING_UNAVAILABLE", detail: "Screening is unavailable.")
    XCTAssertEqual(CreatePostNativeView.publicationFailureMessage(outage, isHome: true),
                   "Caption screening is temporarily unavailable. Your draft is saved. Tap Post to retry.")
    XCTAssertTrue(CreatePostNativeView.publicationFailureMessage(MIRAAPIError.emptyResponse, isHome: true)
      .contains("wasn’t confirmed"))
  }

  func testCaptureHandoffRetainsFullDraftAndKeepsCaptureForRetry() {
    let existing = (0..<10).map { captureMedia("draft-\($0).jpg") }
    let capture = captureMedia("captured.jpg")
    let full = CaptroComposerMediaHandoff.merge(existing: existing, incoming: [capture])
    XCTAssertEqual(full.media, existing, "Never remove or replace saved draft media.")
    XCTAssertEqual(full.pending, [capture], "Do not silently drop the new capture.")
    let retried = CaptroComposerMediaHandoff.merge(existing: Array(full.media.dropLast()), incoming: full.pending)
    XCTAssertEqual(retried.media.count, 10)
    XCTAssertEqual(retried.media.last?.localID, capture.localID)
    XCTAssertTrue(retried.pending.isEmpty)
    XCTAssertEqual(retried.media.first?.localID, existing.first?.localID)
  }

  func testCaptureHandoffDoesNotDuplicateRestoredCaptureAndBoundsAdditionalMedia() {
    let original = captureMedia("capture.jpg")
    let restored = captureMedia("capture.jpg") // Older disk snapshots recreate localID.
    let duplicate = CaptroComposerMediaHandoff.merge(existing: [restored], incoming: [original])
    XCTAssertEqual(duplicate.media, [restored])
    XCTAssertTrue(duplicate.pending.isEmpty)
    let incoming = (0..<12).map { captureMedia("capture-\($0).jpg") }
    let result = CaptroComposerMediaHandoff.merge(existing: [], incoming: incoming)
    XCTAssertEqual(result.media, Array(incoming.prefix(10)))
    XCTAssertEqual(result.pending, Array(incoming.suffix(2)))
  }

  private func captureMedia(_ name: String) -> MIRAPickedMedia {
    MIRAPickedMedia(data: Data([1]), kind: .image, fileName: name, mimeType: "image/jpeg")
  }

  func testOrdinaryWritingPublishesWithoutMediaAndPreservesLegacyDrafts() {
    var draft = CaptroCompositionDraft()
    draft.bodyText = "Keep this saved text."
    draft.postResponse = CaptroPostResponseDraft(type: "poll", options: ["Yes", "No"])
    XCTAssertNil(draft.mediaRequirementMessage)
    draft.mediaItems = [MIRAPickedMedia(data: Data([1]), kind: .image, fileName: "photo.jpg", mimeType: "image/jpeg")]
    XCTAssertNil(draft.mediaRequirementMessage)
    XCTAssertEqual(draft.bodyText, "Keep this saved text.")
    XCTAssertEqual(draft.postResponse?.options, ["Yes", "No"], "Retain old draft data, not new poll UI")
    draft.mediaItems = []
    draft.bodyText = ""
    XCTAssertEqual(draft.mediaRequirementMessage, "Add writing, a photo or a video to publish.")
    draft.selectedStampKind = .club
    XCTAssertNil(draft.mediaRequirementMessage, "Do not remove legitimate image-free structured creation")
  }

  func testHomeEligibilityRetainsEveryStructuredKindAndLegacyStoredContent() throws {
    let decoder = JSONDecoder()
    func post(_ type: String, image: String? = nil) throws -> MIRAPost {
      var json: [String: Any] = ["id": type, "postType": type, "content": "Original writing"]
      if let image { json["image"] = image }
      return try decoder.decode(MIRAPost.self, from: JSONSerialization.data(withJSONObject: json))
    }
    for type in ["general", "social", "text", "note", "photo", "video"] {
      let legacy = try post(type)
      XCTAssertTrue(legacy.isLegacyOrdinaryTextPost, type)
      XCTAssertEqual(legacy.content, "Original writing")
      XCTAssertFalse(try post(type, image: "https://example.com/photo.jpg").isLegacyOrdinaryTextPost)
    }
    for type in ["place", "club", "group", "group_access", "meetup", "event", "party",
      "ticket", "access_pass", "booking", "reservation", "deal", "offer", "local_offer",
      "guide", "collection", "travel", "boarding_pass", "receipt", "invoice"] {
      XCTAssertFalse(try post(type).isLegacyOrdinaryTextPost, type)
    }
  }

  func testStoryStampInventoryDoesNotInventPricesOrPurchaseOnOpen() throws {
    let cases = ["club": "Club", "group_access": "Group", "meetup": "Meetup",
      "event": "Meetup", "party": "Party", "ticket": "Ticket", "booking": "Booking",
      "deal": "Deal", "local_offer": "Offer", "place": "Place", "guide": "Collection",
      "travel": "Trip"]
    for type in ["receipt", "invoice"] {
      let json: [String: Any] = ["id": "story", "linkedItem": [
        "id": "document", "postId": "former-receipt-post", "type": type, "title": "Original title"]]
      let story = try JSONDecoder().decode(MIRAStatusPreview.self, from: JSONSerialization.data(withJSONObject: json))
      let linked = try XCTUnwrap(story.linkedItem)
      XCTAssertTrue(linked.isRetiredBuyerDocument)
      XCTAssertNil(linked.destinationPostID)
      XCTAssertNil(CaptroStoryStampPresentation.make(story: story))
    }
    for (type, label) in cases {
      let json: [String: Any] = ["id": "story", "linkedItem": [
        "id": "attachment-not-post-id", "type": type, "title": "Original title"]]
      let story = try JSONDecoder().decode(MIRAStatusPreview.self, from: JSONSerialization.data(withJSONObject: json))
      let stamp = try XCTUnwrap(CaptroStoryStampPresentation.make(story: story))
      XCTAssertEqual(stamp.label, label.uppercased())
      XCTAssertEqual(stamp.action, "View " + label.lowercased())
      XCTAssertNil(stamp.context, "Do not fabricate prices or locations")
    }
    let empty = try JSONDecoder().decode(MIRAStatusPreview.self, from: Data(#"{"id":"empty"}"#.utf8))
    XCTAssertNil(CaptroStoryStampPresentation.make(story: empty))
  }

  func testCoverDefaultsAndTypographyAreRealNativeFonts() throws {
    let writing = CaptroMediaWriting.cover(sourceAspectRatio: 9.0 / 16)
    XCTAssertEqual(writing.y, 0.46); XCTAssertEqual(writing.alignment, "center")
    XCTAssertEqual(writing.showsStamp, false); XCTAssertEqual(writing.characterLimit, 70)
    XCTAssertEqual(writing.homeAspectRatio ?? 0, 4.0 / 5, accuracy: 0.001)
    XCTAssertEqual(writing.color, "black"); XCTAssertTrue(writing.readability)
    XCTAssertEqual(writing.font(mediaWidth: 390).fontName, "WalterTurncoat-Regular", "The licensed hand-lettered face must load, without the old brush script")
    XCTAssertEqual(writing.font(mediaWidth: 390).pointSize, 22.23, accuracy: 0.1)
    var short = writing; short.text = "FRIDAY NIGHT\nIN NYC"
    XCTAssertNil(short.validationMessage)
    XCTAssertLessThan(short.measuredSize(mediaWidth: 390).width + 14, 390 * 0.60,
      "A short headline must have a content-sized label, not a full-width banner")
    XCTAssertEqual(short.font(mediaWidth: 390).pointSize, writing.font(mediaWidth: 390).pointSize,
      "Short phrases must not scale larger than long ones")
    for phrase in ["NIGHTLIFE FRIDAY IN NYC", "INTIMATE JAZZ CLUBS WORTH SAVING",
      "NEIGHBORHOOD THAI RESTAURANTS", "THE NEW YORK GIFT GUIDE",
      "COZY ITALIAN\nRESTAURANTS\nWITH HANDMADE\nPASTA TO KNOW\nIN NEW YORK"] {
      short.text = phrase
      XCTAssertNil(short.validationMessage, "The automatic Cover treatment must fit \(phrase)")
    }
    short.text = String(repeating: "a", count: 71)
    XCTAssertNotNil(short.validationMessage); XCTAssertEqual(short.text.count, 71)
    let restored = try JSONDecoder().decode(CaptroMediaWriting.self, from: JSONEncoder().encode(writing))
    XCTAssertEqual(restored, writing)
  }
  func testFeedMixesCoversOtherMediaAndTextWithoutLosingRankWithinEachFormat() {
    let ranked = ["cover-1", "cover-2", "cover-3", "photo-1", "photo-2", "text-1", "text-2"]
    let mixed = CaptroFeedFormatMixer.mix(ranked) { item in String(item.split(separator: "-")[0]) }
    XCTAssertEqual(mixed, ["cover-1", "photo-1", "text-1", "cover-2", "photo-2", "text-2", "cover-3"])
    XCTAssertEqual(CaptroFeedFormatMixer.mix(["cover-1", "cover-2"]) { _ in "cover" }, ["cover-1", "cover-2"])
  }
  func testCoverCropKeepsMediaAndWritingInTheSameCoordinateSpace() {
    var writing = CaptroMediaWriting.cover(sourceAspectRatio: 9.0 / 16)
    writing.text = "LITTLE MOMENTS"; writing.cropY = 0.7
    let canvas = CGSize(width: 390, height: 390 / (writing.homeAspectRatio ?? 1))
    let source = writing.sourceRect(in: canvas, fill: true)
    let text = writing.textRect(in: canvas, fill: true)
    XCTAssertEqual(source.minY, (canvas.height - source.height) * 0.7, accuracy: 0.001)
    XCTAssertEqual(text.midY, source.minY + source.height * writing.y, accuracy: 0.001)
    XCTAssertLessThan(source.minY, 0, "Home preview crops; original metadata is preserved")
    XCTAssertEqual(MIRAMediaSizing.homeHeightToWidthRatios.count, 4)
    XCTAssertEqual(MIRAMediaSizing.homeDisplayRatio(16.0 / 9), 5.0 / 4, accuracy: 0.001)
    XCTAssertEqual(MIRAMediaSizing.homeDisplayRatio(9.0 / 16), 9.0 / 16, accuracy: 0.001)
    XCTAssertEqual(MIRAMediaSizing.homeDisplayRatio(1), 1, accuracy: 0.001)
    XCTAssertEqual(MIRAMediaSizing.homeDisplayRatio(5.0 / 4), 5.0 / 4, accuracy: 0.001)
    XCTAssertEqual(MIRAMediaSizing.homeDisplayRatio(4.0 / 3), 4.0 / 3, accuracy: 0.001)
    XCTAssertGreaterThan(MIRAMediaSizing.homeDisplayRatio(4.0 / 3), MIRAMediaSizing.homeDisplayRatio(1))
  }
  func testNewMediaLimitsDoNotTruncateDraftOrReduceTextOnlyAndStructuredDescriptions() {
    var draft = CaptroCompositionDraft()
    draft.bodyText = String(repeating: "a", count: 500)
    XCTAssertNil(draft.writingValidationMessage)
    draft.mediaItems = [MIRAPickedMedia(data: Data([1]), kind: .image, fileName: "test.jpg", mimeType: "image/jpeg")]
    XCTAssertEqual(draft.bodyCharacterLimit, 220)
    XCTAssertNotNil(draft.writingValidationMessage)
    XCTAssertEqual(draft.bodyText.count, 500, "Preserve pasted/restored writing for correction")
    draft.bodyText = String(repeating: "👨‍👩‍👧‍👦", count: 220)
    XCTAssertNil(draft.writingValidationMessage)
    draft.title = String(repeating: "a", count: 61)
    XCTAssertNotNil(draft.titleValidationMessage)
    draft.title = "An actual title"
    draft.selectedStampKind = .club
    draft.bodyText = String(repeating: "a", count: 500)
    XCTAssertEqual(draft.bodyCharacterLimit, 500)
    XCTAssertNil(draft.writingValidationMessage)
  }
  func testDefaultAndIntentChangesKeepWritingAttachmentsAndSchedule() {
    var draft = CaptroCompositionDraft()
    XCTAssertEqual(draft.intent, .free)
    XCTAssertEqual(CaptroWritingIntent.allCases.count, 5)
    XCTAssertEqual(draft.intent.byline, "")
    draft.bodyText = "A designer and developer."
    let attachment = MIRAPickedMedia(data: Data([1, 2, 3]), kind: .image,
      fileName: "draft-test.jpg", mimeType: "image/jpeg")
    draft.mediaItems = [attachment]
    draft.originalMediaItems = [attachment]
    draft.time = Date(timeIntervalSince1970: 1_800_000_000)
    let id = draft.requestID
    draft.intent = .concern
    XCTAssertNil(draft.submittedTime)
    XCTAssertNotNil(draft.time)
    XCTAssertEqual(draft.bodyText, "A designer and developer.")
    XCTAssertEqual(draft.mediaItems, [attachment])
    XCTAssertEqual(draft.originalMediaItems, [attachment])
    XCTAssertEqual(draft.requestID, id)
    draft.intent = .lookingFor
    XCTAssertNotNil(draft.submittedTime)
    XCTAssertNil(draft.submittedIntent)
    draft.selectedStampKind = .event
    XCTAssertNil(draft.submittedIntent)
    XCTAssertNil(draft.submittedTime)
  }
  func testWhitespaceAndGraphemeCounting() {
    var draft = CaptroCompositionDraft()
    draft.bodyText = " \n "
    XCTAssertFalse(draft.hasWriting)
    let emoji = "👨‍👩‍👧‍👦"
    XCTAssertEqual(emoji.count, 1)
    draft.bodyText = String(repeating: emoji, count: 500)
    XCTAssertEqual(draft.bodyText.count, 500)
    XCTAssertTrue(draft.hasWriting)
  }
  func testDraftRoundTripKeepsRequestIntentAudienceTime() throws {
    let old = #"{"title":"","bodyText":"hello","hashtags":[],"showBroadLocation":false,"media":[],"uploadStatus":"draft","savedAt":"2026-10-04T12:00:00Z"}"#
    var snapshot = try JSONDecoder().decode(MIRAPostDraftSnapshot.self, from: Data(old.utf8))
    XCTAssertNil(snapshot.creationIntent)
    snapshot.creationIntent = "looking_for"
    snapshot.audience = "friends"
    snapshot.compositionTime = Date(timeIntervalSince1970: 1_800_000_000)
    snapshot.clientRequestID = UUID().uuidString
    let restored = try JSONDecoder().decode(MIRAPostDraftSnapshot.self, from: JSONEncoder().encode(snapshot))
    XCTAssertEqual(restored, snapshot)
  }
  func testTypingLimitNeverTruncatesRestoredTextOrComposition() {
    XCTAssertFalse(CaptroCompositionTextView.permitsChange(from: String(repeating: "a", count: 500),
      to: String(repeating: "a", count: 501)))
    let restored = String(repeating: "a", count: 550)
    XCTAssertFalse(CaptroCompositionTextView.permitsChange(from: restored, to: restored + "b"))
    XCTAssertTrue(CaptroCompositionTextView.permitsChange(from: restored, to: String(restored.dropLast())))
    XCTAssertTrue(CaptroCompositionTextView.permitsChange(from: String(repeating: "a", count: 499),
      to: String(repeating: "a", count: 499) + "👨‍👩‍👧‍👦"))
    XCTAssertTrue(CaptroCompositionTextView.permitsChange(from: "hello", to: restored, composing: true))
  }
}
