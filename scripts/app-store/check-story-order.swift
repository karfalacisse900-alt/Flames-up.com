import Foundation

@main struct CheckStoryOrder {
  static func main() {
    let queue = CaptroStoryOrder([
      .init(owner: "maya", story: "m1"), .init(owner: "club", story: "c1"),
      .init(owner: "maya", story: "m2"), .init(owner: "club", story: "c1"),
      .init(owner: "third", story: "t1"),
    ])
    precondition(queue.owners == ["maya", "club", "third"])
    let sequence = ["m1", "m2", "c1", "t1"]
    precondition(queue.orderedIDs == sequence)
    for (i, id) in sequence.enumerated() {
      precondition(queue.adjacent(to: id, forward: true) == (i == 3 ? nil : sequence[i+1]))
      precondition(queue.adjacent(to: id, forward: false) == (i == 0 ? nil : sequence[i-1]))
    }
    precondition(CaptroStoryOrder.fill(owner: 0, active: 0, story: 1, count: 2, progress: 0.5) == 0.75)
    precondition(CaptroStoryOrder.fill(owner: 0, active: 1, story: 0, count: 1, progress: 0.1) == 1)
    precondition(CaptroStoryOrder.fill(owner: 2, active: 1, story: 0, count: 1, progress: 0.1) == 0)
    print("PASS three-owner Story queue, both boundaries, reverse traversal, deduplication and account progress")
  }
}
