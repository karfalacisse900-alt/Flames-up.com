import XCTest
import UIKit
import SwiftUI
import AVFoundation
@testable import MIRANative

final class CaptroStampTests: XCTestCase {
  @MainActor func testHomeReturnClaimsSameSilentPlayerOnlyOnceAndRejectsClearedSession() async throws {
    CaptroNextSound.clear()
    defer { CaptroNextSound.clear() }
    let api = MIRAAPIClient()
    guard let session = CaptroNextSound.playbackSession(api: api) else {
      throw XCTSkip("Silent media preparation disabled by device policy")
    }
    let post = try JSONDecoder().decode(MIRAPost.self, from: Data(
      #"{"id":"back","audioProvider":"audius","audioTrackId":"return-track","images":["https://example.com/p.jpg"]}"#.utf8))
    let track = try XCTUnwrap(CaptroPostSoundtrack(post))
    let url = try XCTUnwrap(Bundle(for: CaptroStampTests.self).url(forResource: "composer-clip", withExtension: "mp4"))
    let audio = CaptroPreparedAudio(url: url)
    defer { audio.stop() }
    try await audio.loop.prepare(audio.player, start: 0, duration: 1, bufferSilently: true)
    let item = try XCTUnwrap(audio.player.currentItem)
    audio.player.isMuted = false
    CaptroNextSound.park(audio, track: track, session: session)
    XCTAssertTrue(audio.player.isMuted)
    XCTAssertEqual(audio.player.rate, 0)
    let first = try XCTUnwrap(CaptroNextSound.candidate(track, api: api))
    let returning = try await first.task.value
    let second = try XCTUnwrap(CaptroNextSound.candidate(track, api: api))
    XCTAssertTrue(returning === audio && returning.player.currentItem === item)
    XCTAssertTrue(CaptroNextSound.claim(second, for: track))
    XCTAssertFalse(CaptroNextSound.claim(first, for: track))
    CaptroNextSound.clear()
    XCTAssertNotEqual(CaptroNextSound.playbackSession(api: api), session)
    CaptroNextSound.park(returning, track: track, session: session)
    XCTAssertNil(CaptroNextSound.candidate(track, api: api))
  }

  func testNarrowMediaStampLeavesPhotoVisibleAndScalesForAccessibility() {
    for width in [CGFloat(320), 390, 402, 430] {
      let stamp = CaptroFeedStampGeometry.stampWidth(mediaWidth: width, accessibility: false)
      XCTAssertEqual(stamp / width, 0.70, accuracy: 0.001)
      XCTAssertGreaterThan(width - CaptroFeedStampGeometry.leadingInset(width: width) - stamp, width * 0.20)
      let accessible = CaptroFeedStampGeometry.stampWidth(mediaWidth: width, accessibility: true)
      XCTAssertGreaterThan(accessible, stamp)
      XCTAssertLessThanOrEqual(CaptroFeedStampGeometry.leadingInset(width: width) + accessible, width - 66 + 0.01)
    }
  }
  func testMediaFeedPreservesCompleteOriginalWritingAndOfferConditions() throws {
    let text = String(repeating: "Original complete sentence. ", count: 40)
    let json: [String: Any] = ["id": "long", "title": "An original title that wraps across multiple lines",
      "content": text, "images": [], "postType": "general"]
    let post = try JSONDecoder().decode(MIRAPost.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertEqual(post.captroMediaFeedCardContent.description, text.trimmingCharacters(in: .whitespacesAndNewlines))
    XCTAssertEqual(post.captroMediaFeedCardContent.title, json["title"] as? String)
    XCTAssertEqual(post.detailCaption, text.trimmingCharacters(in: .whitespacesAndNewlines))
  }
  func testHomeContextHidesBroadGeographyWithoutInventingNeighborhoods() {
    for generic in ["New York, United States", "NYC, United States", "New York, NY, United States", "United States"] {
      XCTAssertNil(CaptroHomeStampContext.specific(generic))
    }
    XCTAssertEqual(CaptroHomeStampContext.specific("West Village, New York, United States"), "West Village")
    XCTAssertEqual(CaptroHomeStampContext.specific("Williamsburg"), "Williamsburg")
    XCTAssertEqual(CaptroHomeStampContext.specific("The Bronx"), "The Bronx")
  }
  func testHomeOmitsGeneratedTitlesAndTaxonomyButKeepsAuthoredTitlesAndFullCopy() throws {
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    let titleless = try decoder.decode(MIRAPost.self, from: Data(#"{"id":"empty","post_type":"general","caption":"My words","display_location_label":"New York, United States","display_location_visibility":"public"}"#.utf8))
    XCTAssertEqual(titleless.captroMediaFeedCardContent.title, "")
    XCTAssertNil(titleless.captroMediaFeedCardContent.subtitle)
    XCTAssertEqual(titleless.captroMediaFeedCardContent.description, "My words")
    XCTAssertEqual(titleless.captroMediaFeedCardContent.homeStampMetadata, "")
    let authored = try decoder.decode(MIRAPost.self, from: Data(#"{"id":"authored","post_type":"general","title":"Moment","caption":"Not a generated label"}"#.utf8))
    XCTAssertEqual(authored.captroMediaFeedCardContent.title, "Moment", "Never delete a user's actual title")
    let intent = try decoder.decode(MIRAPost.self, from: Data(#"{"id":"intent","post_type":"general","title":"A generated headline","content":"A generated headline","creation_intent":"want_to"}"#.utf8))
    XCTAssertEqual(intent.captroMediaFeedCardContent.title, "")
    XCTAssertEqual(intent.captroMediaFeedCardContent.description, "A generated headline")
    XCTAssertEqual(intent.updating(liked: true).creationIntent, "want_to")
  }
  private func homeStamp(_ post: MIRAPost, width: CGFloat = 390, height: CGFloat = 490,
                         accessibility: Bool = false) -> CaptroHomeStamp {
    CaptroHomeStamp(post: post, mediaSize: CGSize(width: width, height: height), clearance: 36,
      accessibility: accessibility, captionSize: accessibility ? 32 : 14,
      creatorSize: accessibility ? 28 : 12.5, soundSize: accessibility ? 28 : 12)
  }

  func testCaptionAndAuthorFitContentWithoutDuplicatingLegacyTitleOrChangingDetails() throws {
    let short = try JSONDecoder().decode(MIRAPost.self, from: Data(
      #"{"id":"short","title":"Legacy title","userUsername":"author","caption":"Hi"}"#.utf8))
    let stamp = homeStamp(short)
    XCTAssertEqual(stamp.caption, "Hi")
    XCTAssertEqual(stamp.username, "@author")
    XCTAssertEqual(stamp.placement, .overlay)
    XCTAssertLessThan(stamp.width, 390 * 0.70)
    let long = try JSONDecoder().decode(MIRAPost.self, from: Data(
      #"{"id":"long","userUsername":"author","caption":"First line\nThen a much longer second line that exceeds the width of this phone."}"#.utf8))
    let compact = homeStamp(long)
    XCTAssertFalse(try XCTUnwrap(compact.caption).contains("\n"))
    XCTAssertEqual(compact.width, 390 * 0.70, accuracy: 0.01)
    XCTAssertEqual(long.detailCaption, "First line\nThen a much longer second line that exceeds the width of this phone.")
  }

  private func musicPost(_ title: String?, author: String = "author", caption: String = "Hi",
                         cover: Bool = false) throws -> MIRAPost {
    var values = ["id": "clip", "userUsername": author, "caption": caption]
    if cover { values["creationIntent"] = "cover" }
    if let title {
      values["audioProvider"] = "audius"
      values["audioTrackId"] = "track"
      values["audioTitle"] = title
    }
    return try JSONDecoder().decode(MIRAPost.self, from: JSONSerialization.data(withJSONObject: values))
  }

  func testStampRetainsInlineMusicAndReservesSpaceForBothLongLabels() throws {
    let title = String(repeating: "A long track title ", count: 4) + "end"
    let post = try musicPost(title, author: "the_longest_visible_username")
    for width in [CGFloat(320), 375, 390, 430] {
      for large in [false, true] {
        let stamp = homeStamp(post, width: width, height: width * 9 / 16, accessibility: large)
        XCTAssertEqual(stamp.inlineSound, title, "The Sound action gets the untruncated title")
        XCTAssertEqual(stamp.placement, .overlay)
        XCTAssertGreaterThan(stamp.authorWidth, 60)
        XCTAssertGreaterThanOrEqual(stamp.soundWidth, 44)
        XCTAssertLessThanOrEqual(stamp.authorWidth + 10 + stamp.soundWidth + 20, stamp.width + 0.01)
        XCTAssertLessThanOrEqual(stamp.inset + stamp.width, width - 66 + 0.01)
      }
    }
    let short = homeStamp(try musicPost("Orbit"))
    XCTAssertEqual(short.inlineSound, "Orbit")
    XCTAssertLessThan(short.width, 390 * 0.70)
    let blank = homeStamp(try musicPost("Orbit", caption: " "))
    XCTAssertNil(blank.caption)
    XCTAssertEqual(blank.inlineSound, "Orbit")
    XCTAssertEqual(blank.username, "@author")
  }

  func testIntentionalCoverRetainsOptOutAndSongKeepsCompactAuthorLine() throws {
    let silent = homeStamp(try musicPost(nil, cover: true))
    XCTAssertEqual(silent.placement, .hidden)
    let musical = homeStamp(try musicPost("Orbit", cover: true))
    XCTAssertNil(musical.caption)
    XCTAssertEqual(musical.placement, .overlay)
    XCTAssertEqual(musical.inlineSound, "Orbit")
  }

  @MainActor func testWideMediaStampHeightDoesNotGrowForLongMusicOrCaption() throws {
    let size = CGSize(width: 320, height: 180)
    let post = try musicPost(String(repeating: "Very long track name ", count: 15), author: "long_username",
      caption: String(repeating: "A caption that would normally wrap. ", count: 10))
    let stamp = homeStamp(post, width: size.width, height: size.height, accessibility: true)
    let host = UIHostingController(rootView: CaptroFeedMediaStamp(stamp: stamp, avatarURL: nil,
      onSound: {}, onOpen: {}))
    let measured = host.sizeThatFits(in: size)
    XCTAssertEqual(measured.width, stamp.width, accuracy: 1)
    XCTAssertGreaterThanOrEqual(measured.height, 44)
    XCTAssertLessThanOrEqual(measured.height + stamp.clearance + 64, size.height,
      "The entire stamp must fit between the top controls and carousel dots.")
  }

  func testNativeCatalogAndFontMeasurements() throws {
    XCTAssertEqual(CaptroStampTemplate.catalog.count, 15)
    for template in CaptroStampTemplate.catalog.values {
      for layout in [template.compact, template.full] {
        XCTAssertEqual(layout.width, 640)
        XCTAssertFalse(layout.layers.isEmpty)
        for field in layout.fields {
          let (text, size) = field.fitted(String(repeating: "Long price condition ", count: 20))
          XCTAssertTrue(field.fits(text, size: size), "\(template.id) \(field.key)")
        }
      }
    }
  }
  func testOneTimeAndRecurringRemainDifferent() throws {
    func price(_ period: String) throws -> CaptroCommercePrice {
      let json: [String: Any] = ["id":"price", "label":"Access", "unitAmount":800,
        "currency":"USD", "billingPeriod":period, "active":true]
      return try JSONDecoder().decode(CaptroCommercePrice.self, from: JSONSerialization.data(withJSONObject: json))
    }
    XCTAssertTrue(try XCTUnwrap(price("one_time").stampPrice).contains("one time"))
    XCTAssertTrue(try XCTUnwrap(price("month").stampPrice).contains("/month"))
    XCTAssertNil(try price("unknown").stampPrice)
  }
  func testUnknownVariantAndSavedExpiredDealDoNotOverwriteTerms() {
    let content = CaptroStampContent(kind: .deal, title: "20% off", metadata: nil, description: nil,
      footer: nil, actionTitle: nil, contributors: [], variant: "club-oval", terms: "$20 minimum spend",
      availability: "Expired", relationship: "Saved", postID: "post", attachmentID: "offer")
    XCTAssertEqual(content.resolvedVariant, "deal-coupon")
    XCTAssertEqual(content.displayFields["compactText"], "$20 minimum spend")
    XCTAssertTrue(content.accessibleStampLabel.contains("Expired"))
    XCTAssertTrue(content.accessibleStampLabel.contains("Saved"))
    XCTAssertNotEqual(content.postID, content.attachmentID)
  }
  func testLegacyPostAndVariantSurviveReload() throws {
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    let post = try decoder.decode(MIRAPost.self, from: Data(#"{"id":"post","post_type":"club","stamp_variant":"club-tag"}"#.utf8))
    XCTAssertEqual(post.captroStampContent.resolvedVariant,"club-tag")
    let restored = try JSONDecoder().decode(MIRAPost.self, from: JSONEncoder().encode(post))
    XCTAssertEqual(restored.stampVariant,"club-tag")
    XCTAssertEqual(post.updating(liked: true).stampVariant,"club-tag")
  }
  func testMomentDoesNotRepeatAuthorOrDateAndFeedSizingStaysResponsive() {
    let moment = CaptroStampContent(kind: .social, title: "NYC Ferry", metadata: nil,
      description: nil, footer: "@captro · Sep 20", actionTitle: nil, contributors: [])
    XCTAssertEqual(moment.displayFields["compactText"], "")
    XCTAssertFalse(moment.displayFields.values.contains(where: { $0.contains("@captro") }))
    XCTAssertEqual(CaptroStampLayout.feedWidth(for: 320), 184)
    XCTAssertEqual(CaptroStampLayout.feedWidth(for: 390), 210.6, accuracy: 0.01)
    XCTAssertEqual(CaptroStampLayout.feedWidth(for: 430), 214)
  }
  func testImportantEventTitleCanUseTwoLinesWithoutEllipsis() throws {
    let template = try XCTUnwrap(CaptroStampTemplate.catalog["event-ticket"])
    let title = try XCTUnwrap(template.compact.fields.first(where: { $0.key == "title" }))
    let lines = try XCTUnwrap(title.fittedLines("Bronx Run Club", maximumLines: 2))
    XCTAssertEqual(lines.map(\.0).joined(separator: " "), "Bronx Run Club")
    XCTAssertEqual(lines.count, 2)
    XCTAssertFalse(lines.contains(where: { $0.0.contains("…") }))
    let club = try XCTUnwrap(CaptroStampTemplate.catalog["club-oval"]?.compact.fields.first(where: { $0.key == "title" }))
    XCTAssertTrue(club.fits("Yoga NYC", size: club.size))
  }

  func testEditorialCardUsesOneDesignForMomentAndAttachedKinds() {
    let mappings: [(CaptroStampKind, CaptroEditorialCardType)] = [
      (.social, .moment), (.place, .place), (.club, .club), (.event, .event),
      (.meetup, .meetup), (.deal, .deal)
    ]
    for (kind, expected) in mappings {
      XCTAssertEqual(CaptroEditorialCardType(stampKind: kind), expected)
    }
    XCTAssertEqual(CaptroEditorialCardType(stampKind: .travel), .moment)
    XCTAssertEqual(CaptroEditorialCardLayout.width(for: 320), 233.6, accuracy: 0.01)
    XCTAssertEqual(CaptroEditorialCardLayout.width(for: 390), 284.7, accuracy: 0.01)
    XCTAssertTrue(CaptroEditorialCardLayout.isCondensed(mediaWidth: 390, mediaHeight: 219))
    XCTAssertFalse(CaptroEditorialCardLayout.isCondensed(mediaWidth: 390, mediaHeight: 488))
  }

  func testEditorialPlaceUsesPostDataAndDoesNotInventMissingCounts() throws {
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    let withCount = try decoder.decode(MIRAPost.self, from: Data(#"{"id":"post","post_type":"place","place_name":"Ruffian","display_location_label":"East Village","saves_count":469,"caption":"An intimate wine bar.","user_username":"atlanta_gao"}"#.utf8))
    let card = withCount.captroEditorialCardContent
    XCTAssertEqual(card.type, .place)
    XCTAssertEqual(card.title, "Ruffian")
    XCTAssertEqual(card.chipText, "469 SAVES")
    XCTAssertEqual(card.username, "@atlanta_gao")
    let noCount = try decoder.decode(MIRAPost.self, from: Data(#"{"id":"post","post_type":"place","place_name":"Ruffian"}"#.utf8))
    XCTAssertNil(noCount.captroEditorialCardContent.chipText)
  }

  func testEditorialDealDoesNotInventBenefitOrLoseConditions() throws {
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    let json = #"{"id":"post","post_type":"deal","detail":{"commerce":{"id":"offer","content_type":"deal","fulfillment_type":"redemption","payment_model":"free","commerce_class":"commerce","title":"Joe's Pizza","description":"Offer details","joined_count":0,"refund_policy":"none","approval_required":false,"pass_required":false,"status":"expired","audience":"public","public_data":{"benefits":["20% Off"],"redemption_rules":"Spend $20+"},"prices":[]}}}"#
    let post = try decoder.decode(MIRAPost.self, from: Data(json.utf8))
    let card = post.captroEditorialCardContent
    XCTAssertEqual(card.title, "Joe's Pizza")
    XCTAssertEqual(card.chipText, "Expired")
    XCTAssertEqual(card.supportingText, "Spend $20+")
    XCTAssertEqual(card.availabilityText, "Expired")
    XCTAssertEqual(card.priceText, "View offer")
  }

  func testEventMeetupAndDealListingFactsComeFromStructuredData() throws {
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    let eventJSON = #"""
    {"id":"event-post","post_type":"event","detail":{"commerce":{"id":"event-1","content_type":"event","fulfillment_type":"ticket","payment_model":"paid","commerce_class":"commerce","title":"Rooftop Movie Night","description":"Outdoor movie night with limited seating.","location_name":"Rooftop Cinema","city":"Brooklyn","starts_at":"2026-09-28T23:00:00Z","ends_at":"2026-09-29T02:00:00Z","time_zone":"America/New_York","joined_count":0,"refund_policy":"none","approval_required":false,"pass_required":true,"status":"active","audience":"public","prices":[{"id":"general","label":"General","unit_amount":1200,"currency":"USD","billing_period":"one_time","active":true}]}}}
    """#
    let eventPost = try decoder.decode(MIRAPost.self, from: Data(eventJSON.utf8))
    let event = eventPost.captroEditorialCardContent
    XCTAssertEqual(eventPost.detail?.commerce?.resolvedLowestPrice?.unitAmount, 1200)
    XCTAssertEqual(event.type, .meetup)
    XCTAssertEqual(event.title, "Rooftop Movie Night")
    XCTAssertNotNil(event.scheduleText)
    XCTAssertTrue(event.priceText?.contains("$12") == true)
    XCTAssertEqual(event.locationText, "Rooftop Cinema · Brooklyn")
    XCTAssertEqual(event.summaryText, "Outdoor movie night with limited seating.")

    let meetupJSON = #"""
    {"id":"meetup-post","post_type":"meetup","detail":{"commerce":{"id":"meetup-1","content_type":"meetup","fulfillment_type":"attendance","payment_model":"free","commerce_class":"commerce","title":"NYC Photography Walk","description":"Walk through Greenwich Village together.","location_name":"Washington Square Park","starts_at":"2026-09-26T20:00:00Z","joined_count":4,"remaining":8,"refund_policy":"none","approval_required":false,"pass_required":false,"status":"active","audience":"public","prices":[]}}}
    """#
    let meetup = try decoder.decode(MIRAPost.self, from: Data(meetupJSON.utf8)).captroEditorialCardContent
    XCTAssertEqual(meetup.type, .meetup)
    XCTAssertEqual(meetup.priceText, "Free · 8 SPOTS LEFT")
    XCTAssertEqual(meetup.locationText, "Washington Square Park")
    XCTAssertNotNil(meetup.scheduleText)

    let dealJSON = #"""
    {"id":"deal-post","post_type":"deal","detail":{"commerce":{"id":"deal-1","content_type":"deal","fulfillment_type":"redemption","payment_model":"free","commerce_class":"commerce","title":"Café Luna","description":"A neighborhood café offer.","city":"SoHo","expires_at":"2099-09-30T23:00:00Z","joined_count":0,"refund_policy":"none","approval_required":false,"pass_required":false,"status":"active","audience":"public","public_data":{"benefits":["20% off"],"redemption_rules":"Spend $20+"},"prices":[]}}}
    """#
    let deal = try decoder.decode(MIRAPost.self, from: Data(dealJSON.utf8)).captroEditorialCardContent
    XCTAssertEqual(deal.type, .deal)
    XCTAssertEqual(deal.headline, "20% off")
    XCTAssertEqual(deal.priceText, "Claim free")
    XCTAssertEqual(deal.locationText, "Café Luna · SoHo")
    XCTAssertEqual(deal.summaryText, "Spend $20+")
    XCTAssertNotNil(deal.scheduleText)
    let longRules = String(repeating: "Minimum spend and eligibility apply. ", count: 4)
    let cautiousJSON = dealJSON.replacingOccurrences(of: "Spend $20+", with: longRules)
    let cautious = try decoder.decode(MIRAPost.self, from: Data(cautiousJSON.utf8)).captroEditorialCardContent
    XCTAssertNil(cautious.headline)
    XCTAssertEqual(cautious.priceText, "View offer")
    XCTAssertEqual(cautious.summaryText, "Full qualifying conditions in details")
  }
  func testLegacyVoiceRecordsStayDecodableWithoutVoicePresentation() throws {
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    let moment = try decoder.decode(MIRAPost.self, from: Data(#"{"id":"voice","post_type":"general","caption":"Walking home","detail":{"voice":{"id":"audio-1","duration_ms":42000}}}"#.utf8))
    XCTAssertEqual(moment.captroEditorialCardContent.type, .moment)
    XCTAssertEqual(moment.captroEditorialCardContent.title, "")
    XCTAssertEqual(moment.detail?.voice?.id, "audio-1")
    XCTAssertTrue(moment.isLegacyOrdinaryTextPost)
    XCTAssertEqual(moment.captroEditorialCardContent.description, "Walking home")

    for kind in CaptroStampKind.creationCases {
      let body = CreatePostBody(title: "Test", content: "A recorded post", image: nil,
        images: [], mediaTypes: [], mediaDimensions: [], postType: kind.backendPostType,
        voiceAudioId: "audio-1", visibility: "public", clientRequestId: "request-1")
      XCTAssertEqual(body.postType, kind.backendPostType)
      XCTAssertEqual(body.voiceAudioId, "audio-1")
    }
  }
}
