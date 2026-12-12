import XCTest
@testable import MIRANative

final class CaptroMeetPreviewTests: XCTestCase {
  func testCounterproposalMovesResponseWithoutMovingWithdrawal() {
    let peer = CaptroMeetSnapshot.Profile(id: "b", name: "B", username: "b", avatarUrl: nil, bio: nil, photos: [])
    let invite = CaptroMeetSnapshot.Invite(id: "1", senderId: "a", recipientId: "b", respondentId: "a",
      peer: peer, activity: "Draw", place: "Library", address: "476 5th Ave, New York, NY",
      startsAt: "2026-12-12T15:00:00Z", status: "pending", note: nil, revision: 1)
    XCTAssertTrue(invite.canRespond("a"))
    XCTAssertTrue(invite.canWithdraw("a"))
    XCTAssertFalse(invite.canRespond("b"))
    XCTAssertFalse(invite.canWithdraw("b"))
  }

  func testMeetPreviewUsesSavedChoiceAndFallsBackWithoutReplacingVideo() throws {
    let json = """
      {"profiles":[
        {"id":"a","name":"A","username":"alpha","photos":[]},
        {"id":"b","name":"B","username":"beta","photos":[{"id":"photo","url":"still"}],
          "video":{"id":"clip","url":"video","posterUrl":"poster","durationSeconds":14},"previewId":"clip"}
      ],"availablePhotos":[],"invitations":[],"enrolled":true}
      """
    let data = try JSONDecoder().decode(CaptroMeetSnapshot.self, from: Data(json.utf8))
    XCTAssertNil(data.selectedProfile(id: nil)?.preview)
    var person = try XCTUnwrap(data.selectedProfile(id: "b"))
    let video = try XCTUnwrap(person.video)
    let photo = try XCTUnwrap(person.photos.first)
    XCTAssertEqual(person.preview, .video(video))
    person.previewId = photo.id
    XCTAssertEqual(person.preview, .photo(photo))
    XCTAssertEqual(person.video, video)
    person.previewId = "removed"
    XCTAssertEqual(person.preview, .photo(photo))
    person.previewId = nil
    XCTAssertEqual(person.preview, .photo(photo))
    XCTAssertEqual(data.excluding("b").selectedProfile(id: "b")?.id, "a")
    let onlyVideo = CaptroMeetSnapshot.Profile(id: "v", name: "V", username: "v",
      avatarUrl: nil, bio: nil, photos: [], video: video)
    XCTAssertEqual(onlyVideo.preview, .video(video))
    XCTAssertEqual(video.timeLabel, "0:14")
  }

  func testMeetStoryBelongsToSelectedAccountAndHasNotExpired() throws {
    let json = """
      [{"userId":"a","ownerType":"club","clubId":"c","statuses":[
        {"id":"club","userId":"a","content":"club","expiresAt":"2035-01-01T11:00:00Z"}]},
       {"userId":"a","ownerType":"user","statuses":[
        {"id":"deleted","userId":"a","expiresAt":"2035-01-01T11:00:00Z"},
        {"id":"different","userId":"b","content":"other","expiresAt":"2035-01-01T11:00:00Z"},
        {"id":"old","userId":"a","image":"still","expiresAt":"2035-01-01T09:00:00Z"},
        {"id":"current","userId":"a","image":"still","audioProvider":"audius","audioTrackId":"track",
         "audioStartTime":5,"expiresAt":"2035-01-01T11:00:00Z"}]}]
      """
    let groups = try JSONDecoder().decode([MIRAStoryGroup].self, from: Data(json.utf8))
    let now = try XCTUnwrap(CaptroStoryExpiry.date("2035-01-01T10:00:00Z"))
    let visible = CaptroStoryExpiry.meetGroup(groups, owner: "a", at: now)
    XCTAssertEqual(visible?.statuses?.map(\.id), ["current"])
    XCTAssertEqual(visible?.statuses?.first?.audioStartTime, 5)
    XCTAssertNil(CaptroStoryExpiry.meetGroup(groups, owner: "b", at: now))
    XCTAssertNil(CaptroStoryExpiry.meetGroup(groups, owner: "a", at: now.addingTimeInterval(3600)))
    XCTAssertNil(CaptroStoryExpiry.meetGroup([], owner: "a", at: now))
  }
}
