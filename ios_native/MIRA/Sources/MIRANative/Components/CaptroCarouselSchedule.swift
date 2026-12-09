import Foundation

enum CaptroCarouselDragAxis {
  case horizontal, vertical

  init?(start: CGPoint, current: CGPoint, threshold: CGFloat) {
    let dx = abs(current.x - start.x)
    let dy = abs(current.y - start.y)
    guard max(dx, dy) >= threshold else { return nil }
    self = dy >= dx ? .vertical : .horizontal
  }
}

/// Decides only when a focused Home carousel may move. Mute and soundtrack
/// readiness are deliberately absent. The host owns decoded previews and time.
struct CaptroCarouselSchedule {
  let index: Int
  let count: Int
  let active: Bool
  let interacting: Bool
  let video: Bool
  let paused: Bool

  var enabled: Bool { active && index >= 0 && index + 1 < count }

  func startsPhotoClock(rendered: Bool) -> Bool {
    enabled && !interacting && !video && rendered
  }

  func nextCandidate(skipping failed: Set<Int>) -> Int? {
    guard enabled else { return nil }
    return ((index + 1)..<count).first { !failed.contains($0) }
  }

  func destination(due: Bool, candidate: Int?, hasPreview: Bool) -> Int? {
    guard enabled, !interacting, !(video && paused), due, hasPreview,
          let candidate, candidate > index, candidate < count else { return nil }
    return candidate
  }

  static func isVideo(declared: String?, urlIsVideo: Bool) -> Bool {
    let type = declared?.lowercased() ?? ""
    if type == "video" || type.hasPrefix("video/") { return true }
    if type == "photo" || type == "image" || type.hasPrefix("image/") { return false }
    return urlIsVideo
  }
}
