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

  func indices(around index: Int, count: Int) -> [Int] {
    guard (0..<count).contains(index) else { return [] }
    return [index, index + step, index - step, index + 2 * step, index - 2 * step]
      .filter { (0..<count).contains($0) }
  }
}
