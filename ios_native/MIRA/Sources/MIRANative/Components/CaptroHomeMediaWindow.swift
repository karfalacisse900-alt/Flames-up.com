/// Nearby visible Home rows, ordered for forward travel and quick reversals.
struct CaptroHomeMediaWindow {
  private var previousIndex: Int?
  private var step = 1

  mutating func focus(_ index: Int) {
    if let previousIndex, previousIndex != index {
      step = index > previousIndex ? 1 : -1
    }
    previousIndex = index
  }

  func imageIndices(around index: Int, count: Int, lightweight: Bool) -> [Int] {
    let offsets = lightweight ? [0, 1, -1] : [0, 1, 2, -1, 3, 4, -2]
    return offsets.map { index + step * $0 }.filter { (0..<count).contains($0) }
  }

  func indices(around index: Int, count: Int) -> [Int] {
    guard (0..<count).contains(index) else { return [] }
    return [index, index + step, index - step, index + 2 * step, index - 2 * step]
      .filter { (0..<count).contains($0) }
  }
}
