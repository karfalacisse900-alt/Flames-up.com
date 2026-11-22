import Foundation

/// A reading session ranks newly fetched candidates together and freezes their
/// relative order. Eligibility is checked by the caller on every presentation.
final class CaptroTeaDiscoveryRanking {
  struct Candidate {
    let id: String
    let created: Date
    let score: Double
  }

  private var positions: [String: Int] = [:]
  private var nextPosition = 0
  private(set) var referenceDate = Date()

  func reset() {
    positions.removeAll()
    nextPosition = 0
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

  func order(_ candidates: [Candidate], freeze: Bool) -> [String] {
    let ordered = candidates.sorted {
      let left = positions[$0.id], right = positions[$1.id]
      if left != right { return (left ?? Int.max) < (right ?? Int.max) }
      if $0.score != $1.score { return $0.score > $1.score }
      if $0.created != $1.created { return $0.created > $1.created }
      return $0.id < $1.id
    }
    if freeze {
      for item in ordered where positions[item.id] == nil {
        positions[item.id] = nextPosition
        nextPosition += 1
      }
    }
    return ordered.map(\.id)
  }
}
