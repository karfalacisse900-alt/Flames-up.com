import AVFoundation

/// A single player's media clock owns the segment across all slides of a post.
@MainActor
final class CaptroMusicLoop {
  private weak var item: AVPlayerItem?
  private var endObserver: NSObjectProtocol?

  func prepare(_ player: AVPlayer, start: Int, duration: Int, bufferSilently: Bool = false,
               measured: ((String, TimeInterval) -> Void)? = nil) async throws {
    stop()
    guard let item = player.currentItem else { throw PlaybackError.unplayable }
    self.item = item
    if bufferSilently { player.isMuted = true }
    let loadingStart = ProcessInfo.processInfo.systemUptime
    let seconds = try await item.asset.load(.duration).seconds
    measured?("duration", loadingStart)
    guard !Task.isCancelled, self.item === item else { throw CancellationError() }
    guard seconds.isFinite, seconds > 0 else { throw PlaybackError.unplayable }
    let offset = min(Double(max(0, start)), max(0, seconds - 1))
    let first = CMTime(seconds: offset, preferredTimescale: 600)
    let end = min(seconds, offset + Double(min(30, max(1, duration))))
    item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600)
    player.actionAtItemEnd = .pause
    endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
      object: item, queue: .main) { [weak self, weak player, weak item] _ in
      Task { @MainActor in
        guard let self, let player, let item, self.item === item else { return }
        let ready = await player.seek(to: first, toleranceBefore: .zero, toleranceAfter: .zero)
        if ready, self.item === item { player.play() }
      }
    }
    let seekStart = ProcessInfo.processInfo.systemUptime
    let ready = await player.seek(to: first, toleranceBefore: .zero, toleranceAfter: .zero)
    measured?("seek", seekStart)
    guard ready, !Task.isCancelled, self.item === item else { throw CancellationError() }
    if bufferSilently {
      guard player.status == .readyToPlay else { throw PlaybackError.unplayable }
      let bufferStart = ProcessInfo.processInfo.systemUptime
      let buffered = await withTaskCancellationHandler {
        await player.preroll(atRate: 1)
      } onCancel: {
        Task { @MainActor in player.cancelPendingPrerolls() }
      }
      measured?("preroll", bufferStart)
      guard buffered, !Task.isCancelled, self.item === item else { throw CancellationError() }
    }
  }

  func stop() {
    item = nil
    if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
  }

  private enum PlaybackError: Error { case unplayable }
}
