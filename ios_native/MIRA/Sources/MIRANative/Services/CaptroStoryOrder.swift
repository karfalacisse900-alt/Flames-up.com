import Foundation

/// The tray may contain several rows with the same owner. Preserve first-seen
/// owner order and each owner's Story order, including when opening midway.
struct CaptroStoryOrder {
  struct Entry {
    let owner: String
    let story: String
  }

  let owners: [String]
  let stories: [String: [String]]
  let orderedIDs: [String]

  init(_ entries: [Entry]) {
    var owners: [String] = []
    var stories: [String: [String]] = [:]
    var seen = Set<String>()
    for entry in entries where seen.insert(entry.story).inserted {
      if stories[entry.owner] == nil { owners.append(entry.owner) }
      stories[entry.owner, default: []].append(entry.story)
    }
    self.owners = owners
    self.stories = stories
    orderedIDs = owners.flatMap { stories[$0] ?? [] }
  }

  func adjacent(to id: String, forward: Bool) -> String? {
    guard let index = orderedIDs.firstIndex(of: id) else { return nil }
    let next = index + (forward ? 1 : -1)
    return orderedIDs.indices.contains(next) ? orderedIDs[next] : nil
  }

  static func fill(owner: Int, active: Int, story: Int, count: Int, progress: Double) -> Double {
    if owner != active { return owner < active ? 1 : 0 }
    return (Double(story) + min(1, max(0, progress))) / Double(max(1, count))
  }
}
