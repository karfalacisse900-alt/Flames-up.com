import XCTest
@testable import MIRANative

final class CaptroNotesNavigationTests: XCTestCase {
  func testRetiredAndUnknownFiltersAlwaysReturnToAll() {
    XCTAssertEqual(CaptroNotesFilter.tabs.map(\.rawValue), ["All", "Club", "Open Call", "Meetup"])
    for previous in ["Meet", "Events", "Deal", "Deals", "Nearby", "", "unknown"] {
      XCTAssertEqual(CaptroNotesFilter.restore(previous), .all)
    }
  }

  func testExistingFiltersAndActivityNavigation() {
    XCTAssertEqual(CaptroNotesFilter.restore("All"), .all)
    XCTAssertEqual(CaptroNotesFilter.restore("Clubs"), .clubs)
    XCTAssertEqual(CaptroNotesFilter.restore("Activities"), .all)
    XCTAssertEqual(CaptroNotesFilter.tabs.map(\.kind), ["all","club","open_call","meetup"])
    let area = CaptroNotesArea(label: "Fordham", city: "Bronx", region: "NY", lat: 40.86, lng: -73.89)
    XCTAssertEqual(area.cityLabel, "NYC")
  }

  func testOpenCallRequiresRoleAndPayChoiceAndDoesNotInheritTheReaderArea() throws {
    let now = Date()
    var draft = CaptroCallDraft()
    draft.title = "Poster collaboration"
    draft.summary = "Help us illustrate a neighborhood print."
    XCTAssertNotNil(draft.issue(at: now))
    draft.role = "Illustrator"
    XCTAssertNotNil(draft.issue(at: now))
    draft.paid = false
    XCTAssertNil(draft.issue(at: now))
    XCTAssertEqual(draft.payload.openCall.spots, 1)
    XCTAssertEqual(draft.payload.visibility, "public")
    XCTAssertNil(draft.payload.placeLat)
    XCTAssertNil(draft.payload.placeLng)
    XCTAssertNotNil(draft.issue(at: draft.deadline))

    let restored = try JSONDecoder().decode(CaptroCallDraft.self, from: JSONEncoder().encode(draft))
    XCTAssertEqual(restored.requestID, draft.requestID)
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    let object = try JSONSerialization.jsonObject(with: encoder.encode(restored.payload)) as? [String: Any]
    XCTAssertEqual(object?["post_type"] as? String, "open_call")
    XCTAssertEqual(object?["client_request_id"] as? String, draft.requestID)
    XCTAssertNil(object?["place_lat"])
    let call = try XCTUnwrap(object?["open_call"] as? [String: Any])
    XCTAssertEqual(call["role"] as? String, draft.role)
    XCTAssertEqual(call["paid"] as? Bool, false)
    XCTAssertEqual(call["deadline"] as? String, draft.deadline.ISO8601Format())
  }

  func testCallReplyIncludesOnlySelectedSampleAndRetriesSameOperation() throws {
    let now = Date()
    var reply = try XCTUnwrap(CaptroListingInterest(source: "post", id: "call", kind: "open_call",
      scope: "account1", deadline: now.addingTimeInterval(60)))
    XCTAssertNil(reply.request("", scope: "account1", at: now))
    let original = try XCTUnwrap(reply.request("I illustrate", scope: "account1", at: now, workSampleId: "p1"))
    XCTAssertEqual(original.openCall, true)
    XCTAssertEqual(original.workSampleId, "p1")
    XCTAssertEqual(reply.request("I illustrate", scope: "account1", at: now, workSampleId: "p1"), original)
    XCTAssertNil(reply.request("I illustrate", scope: "account2", at: now))
    XCTAssertNil(reply.request("I illustrate", scope: "account1", at: now.addingTimeInterval(60)))
    XCTAssertNotEqual(reply.request("I illustrate", scope: "account1", at: now)?.clientRequestId, original.clientRequestId)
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

  func testInterestDraftAndRequestIDSurviveReopeningOnlyForTheSameSessionAndPost() throws {
    let now = Date()
    var draft = try XCTUnwrap(CaptroListingInterest(source: "post", id: "one", kind: "club", scope: "a", deadline: nil))
    let pending = try XCTUnwrap(draft.request("Can I come on Saturday?", scope: "a", at: now))
    for (scope, id) in [("a","one"), ("a","two"), ("b","one")] {
      var reopened = try XCTUnwrap(CaptroListingInterest(source: "post", id: id, kind: "club", scope: scope, deadline: nil))
      reopened.restore(pending, from: draft.scope)
      if scope == "a", id == "one" {
        XCTAssertEqual(reopened.pending?.message, pending.message)
        XCTAssertEqual(reopened.request(pending.message, scope: scope, at: now), pending)
      } else { XCTAssertNil(reopened.pending) }
    }
    let receipt = CaptroListingInterest.Confirmation(sent: true, messageId: "saved", receiverId: "creator")
    XCTAssertTrue(receipt.verifies(creator: "creator"))
    XCTAssertFalse(receipt.verifies(creator: "different"))
    XCTAssertFalse(CaptroListingInterest.Confirmation(sent: false, messageId: "saved", receiverId: "creator").verifies(creator: "creator"))
  }

  func testNearbyAlertResolvesByAccountScopedNoticeInsteadOfRawPostLink() throws {
    let decoder = JSONDecoder()
    let notice = try decoder.decode(MIRANotification.self, from: Data(
      #"{"id":"nearby-00000000-0000-4000-8000-000000000001","type":"nearby_activity","data":{"post_id":"untrusted"}}"#.utf8))
    XCTAssertEqual(CaptroNotificationTarget.resolve(notice), .nearby(notice.id))
    let invalid = try decoder.decode(MIRANotification.self, from: Data(
      #"{"id":"nearby-../other","type":"nearby_activity"}"#.utf8))
    XCTAssertNil(CaptroNotificationTarget.resolve(invalid))
  }

  func testHomeWindowTracksDirectionAndReducesSpeculativeDownloads() {
    var window = CaptroHomeMediaWindow()
    window.focus(0)
    XCTAssertEqual(window.imageIndices(around: 0, count: 9, lightweight: false), [0,1,2,3,4])
    window.focus(7)
    window.focus(6)
    XCTAssertEqual(window.imageIndices(around: 6, count: 9, lightweight: false), [6,5,4,7,3,2,8])
    XCTAssertEqual(window.imageIndices(around: 6, count: 9, lightweight: true), [6,5,7])
    XCTAssertEqual(window.imageIndices(around: 0, count: 0, lightweight: false), [])
  }

  func testInterestNotificationOpensSenderAndContextRoutesOnlyToThatPost() throws {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let notice = try decoder.decode(MIRANotification.self, from: Data(
      #"{"id":"interest-m1","type":"message","data":{"message_id":"m1","sender_id":"sender","conversation_id":"sender","post_id":"p1"}}"#.utf8))
    XCTAssertEqual(CaptroNotificationTarget.resolve(notice), .direct("sender"))
    let message = try decoder.decode(MIRAMessage.self, from: Data(
      #"{"id":"m1","sender_id":"sender","receiver_id":"creator","interest":{"post_id":"p1","title":"Saturday walk","url":"https://captro.app/post/p1","message":"Can a friend come too?"}}"#.utf8))
    let attachment = try XCTUnwrap(message.interest)
    XCTAssertTrue(attachment.isValid)
    XCTAssertEqual(attachment.message, "Can a friend come too?")
    XCTAssertEqual(message.updating(status: "read").interest, attachment)
    let cached = try JSONDecoder().decode(MIRAMessage.self, from: JSONEncoder().encode(message))
    XCTAssertEqual(cached.interest, attachment)
    XCTAssertFalse(CaptroInterestContext(postId:"p1", title:"t", url:"https://captro.app/post/other", message:"hi").isValid)
    XCTAssertNil(try decoder.decode(MIRAMessage.self, from: Data(#"{"id":"m2","content":"Re: fake"}"#.utf8)).interest)
  }
}
