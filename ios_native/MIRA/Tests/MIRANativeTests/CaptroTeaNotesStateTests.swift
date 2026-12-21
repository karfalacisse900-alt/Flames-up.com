import XCTest
@testable import MIRANative

@MainActor final class CaptroTeaNotesStateTests: XCTestCase {
  func testOlderOpenClubBetweenNewNotesAndStablePagination() {
    let rank = CaptroTeaDiscoveryRanking()
    let now = rank.referenceDate
    let yesterday = now.addingTimeInterval(-2 * 86_400)
    let fortnight = now.addingTimeInterval(-14 * 86_400)
    let fresh = CaptroTeaDiscoveryRanking.Candidate(id: "new", created: now,
      score: rank.noteScore(created: now, engaged: 0, replies: 0))
    let club = CaptroTeaDiscoveryRanking.Candidate(id: "club", created: fortnight,
      score: rank.listingScore(created: fortnight, open: true, starts: nil), creatorID: "organizer", isActivity: true)
    let quiet = CaptroTeaDiscoveryRanking.Candidate(id: "quiet", created: yesterday,
      score: rank.noteScore(created: yesterday, engaged: 0, replies: 0))
    XCTAssertEqual(rank.order([quiet, club, fresh], freeze: true), ["new", "club", "quiet"])
    let popular = CaptroTeaDiscoveryRanking.Candidate(id: "popular", created: yesterday,
      score: rank.noteScore(created: yesterday, engaged: 20, replies: 6))
    XCTAssertGreaterThan(popular.score, fresh.score)
    XCTAssertEqual(rank.order([popular, quiet, fresh, club], freeze: true), ["new", "club", "quiet", "popular"])
    XCTAssertEqual(rank.order([popular, quiet, fresh], freeze: true), ["new", "quiet", "popular"])
    rank.reset()
    XCTAssertEqual(rank.order([popular, quiet, fresh], freeze: true).first, "popular")
  }

  private func candidate(_ id: String, _ author: String, _ score: Double, activity: Bool = false) -> CaptroTeaDiscoveryRanking.Candidate {
    .init(id: id, created: .distantPast, score: score, creatorID: author, isActivity: activity)
  }

  func testReopenRestoresMixedOrderAsEachScopedCacheArrives() {
    let rank = CaptroTeaDiscoveryRanking()
    let a = candidate("note-a", "a", 1), b = candidate("note-b", "b", 2)
    let club = candidate("club", "c", 8, activity: true)
    rank.restore(["note-a", "club", "removed", "note-b"])
    XCTAssertEqual(rank.order([b, a], freeze: true, awaitingFirstPage: true), ["note-a", "note-b"])
    XCTAssertEqual(rank.order([club, b, a], freeze: true), ["note-a", "club", "note-b"])
    XCTAssertEqual(rank.order([b, a], freeze: true), ["note-a", "note-b"])
  }

  func testClusterOfThreeClubsAndMeetupLooksAheadAcrossPages() {
    let rank = CaptroTeaDiscoveryRanking()
    let activities = [candidate("club1", "christopher", 20, activity: true),
                      candidate("club2", "other-organizer", 19, activity: true),
                      candidate("club3", "christopher", 18, activity: true),
                      candidate("meetup", "christopher", 17, activity: true)]
    let first = activities + [candidate("n1", "a", 9), candidate("n2", "b", 8)]
    XCTAssertEqual(first.sorted { $0.score > $1.score }.prefix(4).map(\.id), ["club1", "club2", "club3", "meetup"])
    let page = rank.order(first, freeze: true, moreNotes: true)
    XCTAssertEqual(page, ["club1", "n1", "club2", "n2", "club3"])
    XCTAssertEqual(rank.order(first, freeze: true, moreNotes: true), page)
    let all = first + [candidate("n3", "c", 14), candidate("n4", "d", 13), candidate("n5", "b", 12)]
    let result = rank.order(all + [all[0]], freeze: true)
    XCTAssertEqual(Array(result.prefix(page.count)), page)
    XCTAssertEqual(Set(result), Set(all.map(\.id)))
    XCTAssertEqual(result.count, all.count)
    let items = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    for i in result.indices where i > 0 {
      let row = items[result[i]]!, last = items[result[i-1]]!
      XCTAssertFalse(row.isActivity && last.isActivity)
      XCTAssertNotEqual(row.creatorID, last.creatorID)
      if i > 1 { XCTAssertNotEqual(row.creatorID, items[result[i-2]]!.creatorID) }
    }
  }

  func testSparseSourcesRelaxOnlyTheMissingConstraint() {
    let rank = CaptroTeaDiscoveryRanking()
    let clubs = [candidate("club", "x", 10, activity: true), candidate("meetup", "x", 9, activity: true),
                 candidate("deal", "y", 8, activity: true)]
    XCTAssertEqual(rank.order(clubs, freeze: true, moreNotes: true), ["club"])
    XCTAssertEqual(rank.order(clubs, freeze: true), ["club", "deal", "meetup"])
    rank.reset()
    let oneAuthor = [clubs[0], clubs[1], candidate("note", "x", 2)]
    XCTAssertEqual(rank.order(oneAuthor, freeze: true), ["club", "note", "meetup"])
    rank.reset()
    let initial = rank.order(clubs, freeze: true, awaitingFirstPage: true)
    XCTAssertEqual(initial, ["club"])
    XCTAssertEqual(rank.order(clubs + [candidate("late", "z", 50)], freeze: true).prefix(2), ["club", "late"])
  }

  func testDoesNotSpendTheOnlyCompatibleSeparatorTooEarly() {
    let rank = CaptroTeaDiscoveryRanking()
    let rows = [candidate("club-a", "x", 6, activity: true), candidate("club-b", "x", 5, activity: true),
                candidate("meetup", "y", 4, activity: true), candidate("note-x", "x", 3),
                candidate("note-y", "y", 2), candidate("note-z", "z", 1)]
    let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
    let ordered = rank.order(rows, freeze: true).compactMap { byID[$0] }
    XCTAssertEqual(ordered.count, rows.count)
    for (before, after) in zip(ordered, ordered.dropFirst()) {
      XCTAssertNotEqual(before.creatorID, after.creatorID)
      XCTAssertFalse(before.isActivity && after.isActivity)
    }
  }

  func testSingleCreatorCanKeepScrollingBeforeTheFinalCursor() {
    let rank = CaptroTeaDiscoveryRanking()
    let sameAuthor = (0..<60).map { candidate("note-\($0)", "x", Double(60 - $0)) }
    let first = rank.order(Array(sameAuthor.prefix(20)), freeze: true, moreNotes: true)
    XCTAssertEqual(first, ["note-0"])
    let buffered = rank.order(sameAuthor, freeze: true, moreNotes: true)
    XCTAssertGreaterThanOrEqual(buffered.count, 20)
    XCTAssertLessThan(buffered.count, sameAuthor.count)
    let final = rank.order(sameAuthor + [candidate("another", "y", -1)], freeze: true)
    XCTAssertEqual(Array(final.prefix(buffered.count)), buffered)
    XCTAssertEqual(final[buffered.count], "another")
    XCTAssertEqual(Set(final).count, 61)
  }

  private func client() -> (MIRAAPIClient, URLSession) {
    NotesStateProtocol.reset()
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [NotesStateProtocol.self]
    let session = URLSession(configuration: config)
    return (MIRAAPIClient(session: session), session)
  }
  func testUnrelatedDeleteKeepsFortyLoadedNotesAndReplyDraft() async throws {
    let (api, session) = client(); defer { session.invalidateAndCancel() }
    api.teaConversations.saveListing((1...40).map(NotesStateProtocol.note), cursor: "old40", receivedAt: Date())
    let list = api.teaConversations.notesList()
    let detail = api.teaConversations.model(for: NotesStateProtocol.note(1))
    detail.draft = "Unfinished isolated reply"
    let _: EmptyResponse = try await api.delete("/favorites/collections/fixture")
    print("READINESS delete_cached_rows=\(list.items.count) draft_retained=\(!detail.draft.isEmpty) list_requests=\(NotesStateProtocol.counts().list)")
    XCTAssertEqual(list.items.count, 40)
    XCTAssertEqual(list.nextCursor, "old40")
    XCTAssertEqual(detail.draft, "Unfinished isolated reply")
    XCTAssertTrue(detail.valid)
    await list.load(reset: true)
    XCTAssertEqual(NotesStateProtocol.counts().list, 0, "Fresh tab return must not refetch because an unrelated collection was removed")
  }
  func testBlockAndUnknownDeleteStillErasePrivateDiscussionState() async throws {
    for path in ["/users/fixture/block", "/tea/conversations/1", "/unknown-access-route/fixture"] {
      let (api, session) = client(); defer { session.invalidateAndCancel() }
      api.teaConversations.saveListing([NotesStateProtocol.note(1)], cursor: nil, receivedAt: Date())
      let list = api.teaConversations.notesList()
      let detail = api.teaConversations.model(for: NotesStateProtocol.note(1))
      detail.draft = "Private draft"
      let _: EmptyResponse = try await api.delete(path)
      XCTAssertTrue(list.items.isEmpty, path)
      XCTAssertFalse(detail.valid, path)
      XCTAssertEqual(detail.draft, "", path)
    }
  }
  func testPagedRefreshIsAtomicKeepsTailAndDeduplicatesConcurrentReaders() async throws {
    let (api, session) = client(); defer { session.invalidateAndCancel() }
    api.teaConversations.saveListing((1...40).map(NotesStateProtocol.note), cursor: "old40", receivedAt: Date().addingTimeInterval(-700))
    XCTAssertEqual(api.teaConversations.cachedListing()?.items.count, 40, "Age must not erase presentable content")
    let model = api.teaConversations.notesList()
    let refresh = Task { await model.load(reset: true) }
    await Task.yield()
    XCTAssertEqual(model.items.count, 40, "Keep pages visible while refreshing")
    async let duplicate: Void = model.load(reset: true)
    await refresh.value; await duplicate
    XCTAssertEqual(model.items.first?.id, "0")
    XCTAssertTrue(model.items.contains { $0.id == "40" }, "New first-page insertions must not discard the old tail")
    XCTAssertEqual(Set(model.items.map(\.id)).count, model.items.count)
    XCTAssertEqual(NotesStateProtocol.counts().list, 3)
    await model.load(reset: true)
    XCTAssertEqual(NotesStateProtocol.counts().list, 3, "Fresh repeat/tab/resume shares the existing list")
    XCTAssertTrue(model === api.teaConversations.notesList())
  }
  func testOfflineLaterPageLeavesAllCachedRowsAndCursorThenRecovers() async throws {
    let (api, session) = client(); defer { session.invalidateAndCancel() }
    api.teaConversations.saveListing((1...40).map(NotesStateProtocol.note), cursor: "old40", receivedAt: Date().addingTimeInterval(-700))
    let model = api.teaConversations.notesList()
    NotesStateProtocol.setFailure(true)
    await model.load(reset: true)
    XCTAssertEqual(model.items.map(\.id), (1...40).map(String.init)); XCTAssertEqual(model.nextCursor, "old40")
    XCTAssertNotNil(model.error)
    NotesStateProtocol.setFailure(false)
    await model.retry()
    XCTAssertNil(model.error); XCTAssertTrue(model.items.contains { $0.id == "40" })
    XCTAssertEqual(model.items.first?.id,"0", "Retry must refresh the head, not append the next page")
  }
  func testSlowInterestAcknowledgmentDoesNotBlockUndoOrOverwriteTheLatestTap() async throws {
    let (api, session) = client(); defer { session.invalidateAndCancel() }
    let note = NotesStateProtocol.note(1), started = Date()
    let first = api.teaConversations.signal(for: note)
    XCTAssertTrue(first === api.teaConversations.signal(for: note))
    NotesStateProtocol.holdNextInterestResponse()
    let write = first.choose("interested")
    XCTAssertEqual(first.interest, "interested", "Selection changes synchronously")
    guard await waitForHeldInterestResponse() else { XCTFail("Expected a held interest response"); return }
    first.choose("pass")
    XCTAssertEqual(first.interest, "pass")
    first.choose("pass")
    XCTAssertNil(first.interest, "Tapping the selected reaction again clears it while the server is still busy")
    first.hydrate("interested", readStartedAt: started)
    XCTAssertNil(first.interest, "A stale feed response cannot replace the visible target")
    XCTAssertEqual(NotesStateProtocol.counts().choices, ["interested"])
    NotesStateProtocol.releaseInterestResponse()
    await write?.value
    XCTAssertNil(first.interest)
    XCTAssertEqual(first.engagementCount, 0)
    XCTAssertEqual(NotesStateProtocol.counts().choices, ["interested", "null"], "Only send the latest queued target")
  }

  func testFailedOlderInterestWriteStillSendsLatestUndo() async throws {
    let (api, session) = client(); defer { session.invalidateAndCancel() }
    let signal = api.teaConversations.signal(for: NotesStateProtocol.note(1))
    NotesStateProtocol.holdNextInterestResponse()
    NotesStateProtocol.loseNextAcknowledgment()
    let write = signal.choose("interested")
    guard await waitForHeldInterestResponse() else { XCTFail("Expected a held interest response"); return }
    signal.choose("interested")
    XCTAssertNil(signal.interest)
    NotesStateProtocol.releaseInterestResponse()
    await write?.value
    XCTAssertEqual(NotesStateProtocol.counts().choices, ["interested", "null"])
    XCTAssertNil(signal.error)
    XCTAssertNil(signal.interest)
  }

  private func waitForHeldInterestResponse() async -> Bool {
    for _ in 0..<100 {
      if NotesStateProtocol.isHoldingInterestResponse() { return true }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
  }
  func testOpensOnlyFromDetailAndAccountSwitchErasesPrivateStateDraftsAndPages() async throws {
    MIRALocalJSONCache.setAccountScope(userId:"notes-a")
    defer { MIRALocalJSONCache.setAccountScope(userId:nil) }
    let (api, session) = client(); defer { session.invalidateAndCancel() }
    let note = NotesStateProtocol.note(1)
    let signal = api.teaConversations.signal(for:note)
    let list = api.teaConversations.notesList()
    await list.load(reset:true)
    XCTAssertEqual(NotesStateProtocol.counts().opens,0)
    await signal.qualifyRead(isAuthor:false,authenticated:true,wait: { _ in })
    await signal.qualifyRead(isAuthor:false,authenticated:true,wait: { _ in })
    XCTAssertEqual(NotesStateProtocol.counts().opens,1)
    await signal.choose("interested")?.value
    let detail = api.teaConversations.model(for:note); detail.draft="Half written reply"
    MIRALocalJSONCache.setAccountScope(userId:"notes-b")
    _ = api.teaConversations.notesList()
    XCTAssertTrue(list.items.isEmpty); XCTAssertNil(signal.interest); XCTAssertFalse(signal.valid)
    XCTAssertEqual(detail.draft,""); XCTAssertNil(detail.post)
  }
  func testUncertainInterestRetryRepeatsAbsoluteIntentInsteadOfTogglingTwice() async throws {
    let (api,session) = client(); defer { session.invalidateAndCancel() }
    let signal = api.teaConversations.signal(for:NotesStateProtocol.note(1))
    NotesStateProtocol.loseNextAcknowledgment()
    await signal.choose("interested")?.value
    XCTAssertNil(signal.interest); XCTAssertNotNil(signal.error)
    await signal.choose("interested")?.value
    XCTAssertEqual(signal.interest,"interested"); XCTAssertNil(signal.error)
    XCTAssertEqual(NotesStateProtocol.counts().choices,["interested","interested"])
    await signal.choose("interested")?.value; XCTAssertNil(signal.interest)
  }
  func testFourSecondsAndBackgroundResetDoNotAccumulateButFiveContinuousSecondsQualify() async throws {
    let (api,session)=client(); defer { session.invalidateAndCancel() }
    let signal=api.teaConversations.signal(for:NotesStateProtocol.note(1))
    let quick=Task { await signal.qualifyRead(isAuthor:false,authenticated:true) }
    try await Task.sleep(nanoseconds:4_000_000_000)
    XCTAssertEqual(NotesStateProtocol.counts().opens,0)
    quick.cancel(); await quick.value
    // The detail's scenePhase task is cancelled on inactive/background and a
    // fresh task begins on return. Four seconds cannot carry into that task.
    let resumed=Task { await signal.qualifyRead(isAuthor:false,authenticated:true) }
    try await Task.sleep(nanoseconds:4_000_000_000)
    XCTAssertEqual(NotesStateProtocol.counts().opens,0)
    await resumed.value
    XCTAssertEqual(NotesStateProtocol.counts().starts,2)
    XCTAssertEqual(NotesStateProtocol.counts().opens,1)
    XCTAssertEqual(signal.engagementCount,1)
    await signal.qualifyRead(isAuthor:false,authenticated:true)
    XCTAssertEqual(NotesStateProtocol.counts().starts,2,"Qualified revisit needs no new read request")
    await signal.choose("interested")?.value; await signal.choose("pass")?.value
    XCTAssertEqual(signal.engagementCount,1,"The server's qualified-read union survives removing plus")
  }
  func testGuestDoesNotStartReadAndOldCountResponseCannotOverwriteNewerOne() async throws {
    let (api,session)=client(); defer { session.invalidateAndCancel() }
    let signal=api.teaConversations.signal(for:NotesStateProtocol.note(1))
    await signal.qualifyRead(isAuthor:false,authenticated:false)
    XCTAssertEqual(NotesStateProtocol.counts().starts,0)
    signal.acceptEngagement(12,at:"2026-11-20T10:00:01.000Z")
    signal.acceptEngagement(9,at:"2026-11-20T10:00:00.000Z")
    XCTAssertEqual(signal.engagementCount,12)
    signal.acceptEngagement(10,at:"2026-11-20T10:00:02.000Z")
    XCTAssertEqual(signal.engagementCount,10,"A newer removal must be allowed to lower the count")
  }
}

private final class NotesStateProtocol: URLProtocol, @unchecked Sendable {
  struct Counts { var list=0; var writes=0; var opens=0; var starts=0; var choices:[String]=[] }
  private static let lock=NSLock()
  private static var state=Counts()
  private static var fail=false
  private static var loseAcknowledgment=false
  private static var holdInterest=false
  private static var heldInterest: DispatchWorkItem?
  private var delivery: DispatchWorkItem?
  static func reset() {
    lock.withLock {
      state=Counts(); fail=false; loseAcknowledgment=false; holdInterest=false
      heldInterest?.cancel(); heldInterest=nil
    }
  }
  static func holdNextInterestResponse() { lock.withLock { holdInterest=true } }
  static func isHoldingInterestResponse() -> Bool { lock.withLock { heldInterest != nil } }
  static func releaseInterestResponse() {
    let item = lock.withLock { let item=heldInterest; heldInterest=nil; return item }
    if let item { DispatchQueue.global().async(execute: item) }
  }
  static func loseNextAcknowledgment() { lock.withLock { loseAcknowledgment=true } }
  static func counts() -> Counts { lock.withLock { state } }
  static func setFailure(_ value:Bool) { lock.withLock { fail=value } }
  static func note(_ number:Int) -> CaptroTeaConversation {
    CaptroTeaConversation(id:String(number),title:"Note \(number)",body:"A real-shaped fixture caption.",links:[],
      author:CaptroTeaAuthor(id:"author",name:"Author",username:"author"),createdAt:"2026-11-19T12:00:00Z",version:1,isAuthor:false,following:false)
  }
  override class func canInit(with request:URLRequest)->Bool { true }
  override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
  override func startLoading() {
    let url=request.url!, path=url.path
    var data=Data(), status=200
    if request.httpMethod == "DELETE" {
      data = Data("{}".utf8)
    } else if path.hasSuffix("/interest") {
      var bytes=request.httpBody ?? Data()
      if bytes.isEmpty,let stream=request.httpBodyStream {
        stream.open(); defer { stream.close() }; var buffer=[UInt8](repeating:0,count:1024)
        while stream.hasBytesAvailable { let count=stream.read(&buffer,maxLength:buffer.count); if count<=0 { break }; bytes.append(buffer,count:count) }
      }
      let value=(try? JSONSerialization.jsonObject(with:bytes)) as? [String:Any] ?? [:]
      let choice=value["interest"] as? String
      Self.lock.withLock { Self.state.writes+=1; Self.state.choices.append(choice ?? "null") }
      data=try! JSONSerialization.data(withJSONObject:["interest":choice as Any? ?? NSNull(),"engagementCount":choice == "interested" || Self.counts().opens > 0 ? 1 : 0])
      if Self.lock.withLock({ let lose=Self.loseAcknowledgment; Self.loseAcknowledgment=false; return lose }) {
        status=503; data=Data(#"{"detail":"Lost acknowledgment"}"#.utf8)
      }
    } else if path.hasSuffix("/read-start") {
      Self.lock.withLock { Self.state.starts+=1 }; data=Data(#"{"qualified":false,"token":"read-token","engagementCount":0}"#.utf8)
    } else if path.hasSuffix("/read-qualify") {
      Self.lock.withLock { Self.state.opens+=1 }; data=Data(#"{"qualified":true,"engagementCount":1}"#.utf8)
    } else {
      Self.lock.withLock { Self.state.list+=1 }
      var bytes=request.httpBody ?? Data()
      if bytes.isEmpty,let stream=request.httpBodyStream {
        stream.open(); defer { stream.close() }; var buffer=[UInt8](repeating:0,count:1024)
        while stream.hasBytesAvailable { let count=stream.read(&buffer,maxLength:buffer.count); if count<=0 { break }; bytes.append(buffer,count:count) }
      }
      let value=(try? JSONSerialization.jsonObject(with:bytes)) as? [String:Any] ?? [:]
      let cursor = value["cursor"] as? String
      let offset=Int(cursor ?? "0") ?? 0
      if offset>0 && Self.lock.withLock({ Self.fail }) { status=503; data=Data(#"{"detail":"Offline"}"#.utf8) }
      else {
        let notes=(offset..<min(60,offset+20)).map(Self.note)
        let rows=try! JSONSerialization.jsonObject(with:JSONEncoder().encode(notes.map { CaptroDiscoveryRow(note: $0) }))
        data=try! JSONSerialization.data(withJSONObject:["items":rows,"nextCursor":offset<40 ? String(offset+20) as Any : NSNull()])
      }
    }
    let response=HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:["Content-Type":"application/json"])!
    let bytes=data
    let item=DispatchWorkItem { [weak self] in
      guard let self else { return }; self.client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
      self.client?.urlProtocol(self,didLoad:bytes); self.client?.urlProtocolDidFinishLoading(self)
    }
    delivery=item
    let held = path.hasSuffix("/interest") && Self.lock.withLock {
      guard Self.holdInterest else { return false }
      Self.holdInterest=false; Self.heldInterest=item
      return true
    }
    if !held { DispatchQueue.global().asyncAfter(deadline:.now()+0.05,execute:item) }
  }
  override func stopLoading() { delivery?.cancel() }
}
