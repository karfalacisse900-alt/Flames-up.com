import Foundation

/// A reading session ranks newly fetched candidates together and freezes their
/// relative order. Eligibility is checked by the caller on every presentation.
final class CaptroTeaDiscoveryRanking {
  struct Candidate {
    let id: String
    let created: Date
    let score: Double
    var creatorID: String? = nil
    var isActivity = false
  }

  /// For a small remaining pool, check whether each possible next row can lead
  /// to a completion with both hard gaps intact. This prevents spending the
  /// only Note that could separate two later clubs. Each state is solved once.
  private final class Tail {
    static let limit = 12
    let indexByID: [String: Int]
    let successors: [Int]
    var remaining: Int
    var memo: [Int: Bool] = [:]

    init(_ rows: [Candidate]) {
      indexByID = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
      remaining = (1 << rows.count) - 1
      successors = rows.map { row in
        rows.enumerated().reduce(0) { mask, other in
          let repeatsAuthor = row.creatorID != nil && row.creatorID == other.element.creatorID
          guard !repeatsAuthor, !row.isActivity || !other.element.isActivity else { return mask }
          return mask | (1 << other.offset)
        }
      }
    }

    func canPlace(_ row: Candidate) -> Bool {
      guard let index = indexByID[row.id] else { return true }
      return canFinish(after: index, unused: remaining & ~(1 << index))
    }

    func consume(_ row: Candidate) {
      if let index = indexByID[row.id] { remaining &= ~(1 << index) }
    }

    private func canFinish(after index: Int, unused: Int) -> Bool {
      if unused == 0 { return true }
      let key = unused * successors.count + index
      if let answer = memo[key] { return answer }
      var options = unused & successors[index]
      while options != 0 {
        let next = options.trailingZeroBitCount
        if canFinish(after: next, unused: unused & ~(1 << next)) {
          memo[key] = true
          return true
        }
        options &= options - 1
      }
      memo[key] = false
      return false
    }
  }

  // Both endpoints return twenty candidates per page. After checking two
  // buffered pages for another author, allow sparse feeds to advance.
  private let authorLookahead = 40
  private(set) var committed: [String] = []
  // The two source caches hydrate independently. Retain the saved ordering
  // until both have contributed, without rendering IDs absent from their rows.
  private var reopening: [String] = []
  func restore(_ ids: [String]) { reopening = ids }
  private(set) var referenceDate = Date()

  func reset() {
    reopening.removeAll(); committed.removeAll()
    referenceDate = Date()
  }

  func noteScore(created: Date, engaged: Int, replies: Int) -> Double {
    let days = max(0, referenceDate.timeIntervalSince(created)) / 86_400
    let recency = 4 / (1 + days / 3)
    let discussion = min(2.5, 0.55 * log1p(Double(max(0, engaged))) + 0.3 * log1p(Double(max(0, replies))))
    return recency + discussion / (1 + days / 14)
  }

  func listingScore(created: Date, open: Bool, starts: Date?) -> Double {
    let days = max(0, referenceDate.timeIntervalSince(created)) / 86_400
    let recency = 2 / (1 + days / 7)
    let untilStart = starts.map { $0.timeIntervalSince(referenceDate) / 86_400 }
    let upcoming = untilStart.map { $0 >= 0 && $0 < 7 ? 1 - $0 / 7 : 0 } ?? 0
    return recency + (open ? 2.35 + upcoming : 0)
  }

  func order(_ candidates: [Candidate], freeze: Bool, moreNotes: Bool = false, moreActivities: Bool = false, awaitingFirstPage: Bool = false) -> [String] {
    // Each render rechecks eligibility. Keep the relative positions of surviving
    // rows, then choose from every unseen row in both authorized source pages.
    var unseen: [String: Candidate] = [:]
    for row in candidates { unseen[row.id] = row }
    let previous = reopening.isEmpty ? committed : reopening
    var result = previous.compactMap { unseen.removeValue(forKey: $0) }
    var pending = unseen.values.sorted {
      if $0.score != $1.score { return $0.score > $1.score }
      if $0.created != $1.created { return $0.created > $1.created }
      return $0.id < $1.id
    }
    var notes = pending.filter { !$0.isActivity }.count
    var byAuthor = pending.reduce(into: [String: Int]()) { counts, row in
      if let id = row.creatorID { counts[id, default: 0] += 1 }
    }
    var notesByAuthor = pending.reduce(into: [String: Int]()) { counts, row in
      if !row.isActivity, let id = row.creatorID { counts[id, default: 0] += 1 }
    }
    var notesInARow = result.reversed().prefix(while: { !$0.isActivity }).count
    var tail: Tail?
    while !pending.isEmpty {
      if awaitingFirstPage && !result.isEmpty { break }
      let last = result.last
      let previousAuthor = result.count >= 2 ? result[result.count - 2].creatorID : nil
      let activities = pending.count - notes
      if notesInARow >= 3 && activities == 0 && moreActivities { break }
      // Reserve scarce written Notes as separators. With plenty to choose from,
      // relevance decides the gap until an activity has waited three Note rows.
      let preferActivity = activities > 0 && last?.isActivity != true &&
        (notesInARow >= 3 || activities > notes || (last != nil && activities == notes))
      // If one account owns more than half the remaining inventory, spending
      // another creator here can force an extra adjacent repeat at the end.
      let majority = byAuthor.first { $0.value > pending.count / 2 }?.key
      if tail == nil && pending.count <= Tail.limit { tail = Tail(pending) }
      var best = 0
      var priority: (Int, Int, Int, Int, Int, Int)?
      for (index, row) in pending.enumerated() {
        let sameAuthor = row.creatorID != nil && row.creatorID == last?.creatorID
        let consecutiveActivities = row.isActivity && last?.isActivity == true
        let recentlySeen = row.creatorID != nil && row.creatorID == previousAuthor
        // Look one move ahead: do not spend the only usable separator on a
        // different row if this would make the very next slot impossible.
        let same = row.creatorID.flatMap { byAuthor[$0] } ?? 1
        let sameNotes = row.creatorID.flatMap { notesByAuthor[$0] } ?? 0
        let hasSuccessor = row.isActivity ? notes > sameNotes : pending.count > same
        let stranded = pending.count > 1 && !hasSuccessor
        let delaysMajority = majority != nil && row.creatorID != majority
        let remainingActivities = activities - (row.isActivity ? 1 : 0)
        let remainingNotes = notes - (row.isActivity ? 0 : 1)
        let shortOfSeparators = remainingActivities > remainingNotes + (row.isActivity ? 0 : 1)
        let strandsTail = tail.map { !$0.canPlace(row) } ?? shortOfSeparators
        let futureCost = (strandsTail ? 2 : 0) + (stranded ? 1 : 0)
        let cost = (sameAuthor ? 1 : 0, consecutiveActivities ? 1 : 0, futureCost,
                    delaysMajority ? 1 : 0, recentlySeen ? 1 : 0, preferActivity && !row.isActivity ? 1 : 0)
        if priority.map({ cost < $0 }) ?? true { best = index; priority = cost }
        if cost == (0, 0, 0, 0, 0, 0) { break }
      }
      let next = pending[best]
      let repeatsAuthor = next.creatorID != nil && next.creatorID == last?.creatorID
      let repeatsActivity = next.isActivity && last?.isActivity == true
      let repeatsRecent = next.creatorID != nil && next.creatorID == previousAuthor
      // Leave the tail uncommitted while the next cursor can supply a better
      // separator. The list footer fetches that page when the reader reaches it.
      let canSupplyAlternative = moreNotes || (moreActivities && last?.isActivity != true)
      let needsAuthorLookahead = pending.count < authorLookahead &&
        ((repeatsAuthor && (moreNotes || moreActivities)) || (repeatsRecent && canSupplyAlternative))
      if (repeatsActivity && moreNotes) || needsAuthorLookahead { break }
      tail?.consume(next)
      pending.remove(at: best)
      result.append(next)
      if let id = next.creatorID {
        byAuthor[id, default: 0] -= 1
        if !next.isActivity { notesByAuthor[id, default: 0] -= 1 }
      }
      if next.isActivity { notesInARow = 0 } else { notes -= 1; notesInARow += 1 }
    }
    let ids = result.map(\.id)
    if freeze { committed = ids; if !awaitingFirstPage { reopening.removeAll() } }
    return ids
  }
}
