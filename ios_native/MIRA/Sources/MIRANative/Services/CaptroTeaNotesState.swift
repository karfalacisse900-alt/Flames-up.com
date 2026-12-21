import Foundation

/// One in-memory list per account, owned by Captro's existing Tea store.
/// Freshness controls requests, not whether previously loaded content can render.
@MainActor final class CaptroTeaNotesListModel: ObservableObject {
  @Published private(set) var rows: [CaptroDiscoveryRow]
  var items: [CaptroTeaConversation] { rows.compactMap(\.note) }
  private(set) var query = CaptroNotesQuery.saved
  @Published private(set) var nextCursor: String?
  @Published private(set) var loading = false
  @Published private(set) var loaded: Bool
  @Published private(set) var error: String?
  @Published private(set) var revision = 0
  private(set) var receivedAt: Date?
  private unowned let api: MIRAAPIClient
  private var scope: String
  private var flight: Task<Void, Never>?
  private var flightID: UUID?
  private var failedReset = true
  static let freshness: TimeInterval = 120

  init(api: MIRAAPIClient, cached: CaptroTeaConversationStore.Listing?) {
    self.api = api; scope = api.presentationScope
    let cached = query == CaptroNotesQuery() ? cached : nil
    rows = cached?.items.map { CaptroDiscoveryRow(note: $0) } ?? []; nextCursor = cached?.cursor
    receivedAt = cached?.receivedAt; loaded = cached != nil
  }
  func clear() {
    flight?.cancel(); flight = nil; flightID = nil; revision += 1
    rows = []; nextCursor = nil; receivedAt = nil; loaded = false; loading = false; error = nil
    if scope != api.presentationScope { query = .saved }
    scope = api.presentationScope
  }
  func update(_ post: CaptroTeaConversation, insert: Bool = false) {
    guard scope == api.presentationScope else { return }
    if let index = rows.firstIndex(where: { $0.note?.id == post.id }) { rows[index].note = post }
    else if insert, query == CaptroNotesQuery() { rows.insert(CaptroDiscoveryRow(note: post), at: 0) }
    save()
  }

  func change(to newQuery: CaptroNotesQuery) {
    guard newQuery != query else { return }
    clear()
    query = newQuery
    query.save()
  }

  func invalidateFreshness() {
    flight?.cancel(); flight = nil; flightID = nil; loading = false
    receivedAt = nil; revision += 1
  }

  func updateCall(_ entry: CaptroTeaEntry) {
    guard scope == api.presentationScope else { return }
    if let i = rows.firstIndex(where: { $0.id == entry.id }) {
      if entry.discoverable(at: Date()) { rows[i].listing = entry } else { rows.remove(at: i) }
      let snapshot = CaptroDiscoveryPage(items: rows, nextCursor: nextCursor)
      let key = query.cacheKey, account = MIRALocalJSONCache.currentScopeIdentifier
      Task { await MIRALocalJSONCache.save(snapshot, key: key, expectedScopeIdentifier: account) }
    }
    invalidateFreshness()
  }

  private func save() {
    guard scope == api.presentationScope, query == CaptroNotesQuery(), let receivedAt else { return }
    api.teaConversations.saveListing(items, cursor: nextCursor, receivedAt: receivedAt)
  }
  func retry() async { await load(reset: failedReset || nextCursor == nil, force: true) }
  func load(reset: Bool, force: Bool = false) async {
    if scope != api.presentationScope { clear() }
    if let flight { await flight.value; return }
    guard reset || nextCursor != nil else { return }
    if reset, !force, let receivedAt, Date().timeIntervalSince(receivedAt) < Self.freshness { return }
    let token = UUID(), owner = scope, expectedRevision = revision
    let diskScope = MIRALocalJSONCache.currentScopeIdentifier
    let diskKey = query.cacheKey
    flightID = token
    let task = Task { [weak self] in
      guard let self else { return }
      loading = true; error = nil
      defer { if flightID == token { loading = false } }
      do {
        if reset, !loaded, rows.isEmpty,
           let cached = await MIRALocalJSONCache.load(CaptroDiscoveryPage.self,
             key: diskKey, maxAge: 86400, expectedScopeIdentifier: diskScope) {
          guard flightID == token, owner == api.presentationScope, revision == expectedRevision else { return }
          rows = cached.items; nextCursor = cached.nextCursor; loaded = true
          if !rows.isEmpty { MIRAPerformanceTimeline.markOnce("time_to_first_notes_row", detail: "disk") }
        }
        guard flightID == token, owner == api.presentationScope, revision == expectedRevision else { return }
        let started = Date(), count = rows.count, tail = rows.last?.id
        var page: CaptroDiscoveryPage = try await api.post("/tea/discovery",
          body: query.request(cursor: reset ? nil : nextCursor))
        var refreshed = page.items, cursors = Set<String>()
        // Revalidate the loaded range before replacing anything, including a
        // page beyond that range when a removed tail no longer exists.
        while reset, let cursor = page.nextCursor,
          refreshed.count < count || (tail != nil && !refreshed.contains { $0.id == tail } && cursors.count < (count + 19) / 20) {
          guard flightID == token, owner == api.presentationScope, revision == expectedRevision else { return }
          try Task.checkCancellation()
          guard Date().timeIntervalSince(started) < 30 else { throw URLError(.timedOut) }
          guard cursors.insert(cursor).inserted, cursors.count <= 64 else { throw MIRAAPIError.decodingFailed }
          page = try await api.post("/tea/discovery", body: query.request(cursor: cursor))
          refreshed += page.items
        }
        guard flightID == token, owner == api.presentationScope, revision == expectedRevision, !Task.isCancelled else { return }
        var seen = Set(reset ? [] : rows.map(\.id))
        let existing = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let unique = refreshed.filter { seen.insert($0.id).inserted }.map { incoming in
          if let current = existing[incoming.id], let note = incoming.note, current.version > note.version {
            return CaptroDiscoveryRow(note: current)
          }
          return incoming
        }
        if reset { api.teaConversations.listViewport.preserveForContentRefresh(survivingIDs: Set(unique.map(\.id))) }
        rows = reset ? unique : rows + unique
        nextCursor = page.nextCursor; receivedAt = Date(); loaded = true
        for post in unique.compactMap(\.note) { api.teaConversations.signal(for: post).hydrate(post, readStartedAt: started) }
        save()
        if !rows.isEmpty { MIRAPerformanceTimeline.markOnce("time_to_first_notes_row", detail: "network") }
        let snapshot = CaptroDiscoveryPage(items: rows, nextCursor: nextCursor)
        await MIRALocalJSONCache.save(snapshot, key: diskKey, expectedScopeIdentifier: diskScope)
      } catch {
        guard flightID == token, owner == api.presentationScope, revision == expectedRevision,
              !Task.isCancelled, !CaptroRefreshFailure.isCancellation(error) else { return }
        failedReset = reset
        if case MIRAAPIError.server(400, _, _) = error { nextCursor = nil; receivedAt = nil }
        if CaptroRefreshFailure.deniesFeedAccess(error) {
          rows = []; nextCursor = nil; receivedAt = Date(); loaded = false
          save()
          await MIRALocalJSONCache.remove(key: diskKey, expectedScopeIdentifier: diskScope)
          guard flightID == token, owner == api.presentationScope else { return }
        }
        self.error = CaptroRefreshFailure.message(error, content: "Notes", cached: !rows.isEmpty)
      }
    }
    flight = task; await task.value
    if flightID == token { flight = nil; flightID = nil }
  }
}

struct CaptroTeaInsights: Decodable {
  let qualifiedReads: Int
  let activePlus: Int
  let uniqueRepliers: Int
}
struct CaptroTeaInterestPayload: Codable {
  let interest: String?
  var engagementCount: Int? = nil
  var engagementUpdatedAt: String? = nil
  enum CodingKeys: String, CodingKey { case interest, engagementCount, engagementUpdatedAt }
  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(interest, forKey: .interest) // Explicit null means undo.
  }
}

/// Feed and detail observe one server-owned union count and private selection.
@MainActor final class CaptroTeaNoteSignal: ObservableObject {
  @Published private(set) var interest: String?
  @Published private(set) var engagementCount: Int?
  @Published private(set) var error: String?
  @Published private(set) var insights: CaptroTeaInsights?
  @Published private(set) var insightsError: String?
  @Published private(set) var loadingInsights = false
  private unowned let api: MIRAAPIClient
  let id: String
  private let scope: String
  private var invalidated = false
  private var mutationStarted = Date.distantPast
  private var confirmedInterest: String?
  private var pending: CaptroTeaInterestPayload?
  private var interestWrite: Task<Void, Never>?
  private var didQualify = false
  private var engagementAt: Date?
  private var insightsAt: Date?
  init(post: CaptroTeaConversation, api: MIRAAPIClient) {
    id = post.id; interest = post.interest; self.api = api; scope = api.presentationScope
    confirmedInterest = post.interest
    engagementCount = post.engagementCount
    engagementAt = post.engagementUpdatedAt.flatMap(captroTeaDate)
  }
  var valid: Bool { !invalidated && scope == api.presentationScope }
  func clear() {
    invalidated = true; interestWrite?.cancel(); interestWrite = nil
    interest = nil; confirmedInterest = nil; engagementCount = nil
    insights = nil; pending = nil; error = nil; insightsError = nil
  }
  func hydrate(_ post: CaptroTeaConversation, readStartedAt: Date) {
    hydrate(post.interest, readStartedAt: readStartedAt)
    guard readStartedAt >= mutationStarted else { return }
    acceptEngagement(post.engagementCount, at: post.engagementUpdatedAt)
  }
  func acceptEngagement(_ count: Int?, at timestamp: String?) {
    guard valid, let count, count >= 0 else { return }
    let date = timestamp.flatMap(captroTeaDate)
    if let engagementAt, date == nil || date! < engagementAt { return }
    engagementAt = date
    if engagementCount != count { engagementCount = count }
  }
  func hydrate(_ value: String?, readStartedAt: Date) {
    guard valid, interestWrite == nil, readStartedAt >= mutationStarted else { return }
    confirmedInterest = value
    if interest != value { interest = value }
  }
  @discardableResult
  func choose(_ value: String) -> Task<Void, Never>? {
    guard valid, ["interested", "pass"].contains(value) else { return nil }
    let desired = interest == value ? nil : value
    // Update the shared feed/detail selection in the same action as the tap.
    interest = desired; mutationStarted = Date()
    if error != nil { error = nil }
    pending = CaptroTeaInterestPayload(interest: desired)
    if let interestWrite { return interestWrite }
    let writer = Task { [weak self] in
      guard let self else { return }
      await drainInterestWrites()
    }
    interestWrite = writer
    return writer
  }
  private func drainInterestWrites() async {
    var shouldRefreshInsights = false
    defer {
      interestWrite = nil
      if valid, shouldRefreshInsights, insights != nil {
        Task { [weak self] in await self?.loadInsights(force: true) }
      }
    }
    // Serialize per Note and only retain the latest target, not a queue of taps.
    // Absolute PUTs remain safe to repeat after an uncertain acknowledgment.
    while valid, !Task.isCancelled, let payload = pending {
      pending = nil
      do {
        let response: CaptroTeaInterestPayload = try await api.put("/tea/conversations/" + id + "/interest", body: payload)
        guard valid, !Task.isCancelled else { return }
        confirmedInterest = response.interest; mutationStarted = Date()
        insightsAt = nil; shouldRefreshInsights = true
        acceptEngagement(response.engagementCount, at: response.engagementUpdatedAt)
        if let next = pending, next.interest == confirmedInterest { pending = nil }
        if pending == nil, interest != confirmedInterest { interest = confirmedInterest }
      } catch {
        guard valid, !Task.isCancelled else { return }
        mutationStarted = Date()
        // A failed earlier write must not erase newer input, even if its
        // target equals the last known server state: the failed write may
        // already have applied. Send the newer target explicitly.
        if pending == nil {
          if interest != confirmedInterest { interest = confirmedInterest }
          self.error = "Couldn’t save your choice. Try again."
        }
      }
    }
  }
  // Called only by the rendered detail's visibility task. SwiftUI cancels it on
  // navigation, covers, foreground loss or account invalidation. Cancellation
  // before five continuous seconds discards the lease, never accumulating time.
  func qualifyRead(isAuthor: Bool, authenticated: Bool,
    wait: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) async {
    guard valid, authenticated else { return }
    if isAuthor { await loadInsights(); return }
    guard !didQualify, !Task.isCancelled else { return }
    struct Receipt: Decodable {
      let qualified: Bool
      let token: String?
      let engagementCount: Int?
      let engagementUpdatedAt: String?
    }
    do {
      let lease: Receipt = try await api.post("/tea/conversations/" + id + "/read-start", body: [String: String]())
      guard valid, !Task.isCancelled else { return }
      acceptEngagement(lease.engagementCount, at: lease.engagementUpdatedAt)
      if lease.qualified { didQualify = true; return }
      guard let token = lease.token else { return }
      try await wait(5_000_000_000)
      try Task.checkCancellation()
      guard valid else { return }
      let receipt: Receipt = try await api.post("/tea/conversations/" + id + "/read-qualify", body: ["token":token])
      guard valid else { return }
      didQualify = receipt.qualified
      acceptEngagement(receipt.engagementCount, at: receipt.engagementUpdatedAt)
    } catch { /* No invented count. A subsequent visible visit can retry. */ }
  }
  func loadInsights(force: Bool = false) async {
    guard valid, !loadingInsights else { return }
    if !force, let insightsAt, Date().timeIntervalSince(insightsAt) < 60 { return }
    loadingInsights = true; insightsError = nil; defer { loadingInsights = false }
    do {
      let value: CaptroTeaInsights = try await api.getFresh("/tea/conversations/" + id + "/insights")
      guard valid else { return }; insights = value; insightsAt = Date()
    } catch {
      guard valid else { return }
      if case MIRAAPIError.server(let status, _, _) = error, [401,403,404].contains(status) { insights = nil }
      insightsError = "Couldn’t load private Insights."
    }
  }
}
