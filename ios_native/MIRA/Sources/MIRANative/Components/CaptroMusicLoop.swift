import AVFoundation

/// A single player's media clock owns the segment across all slides of a post.
@MainActor
final class CaptroMusicLoop {
  private(set) var startSeconds: Double = 0
  private weak var item: AVPlayerItem?
  private var endObserver: NSObjectProtocol?
  private var generation = 0

  func prepare(_ player: AVPlayer, start: Int, duration: Int, loops: Bool = true, bufferSilently: Bool = false,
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
    let offset = Double(max(0, start))
    guard offset < seconds else { throw PlaybackError.unplayable }
    startSeconds = offset
    let end = min(seconds, offset + Double(loops ? min(30, max(1, duration)) : max(1, duration)))
    item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600)
    player.actionAtItemEnd = .pause
    let seekStart = ProcessInfo.processInfo.systemUptime
    try await rewind(player, loops: loops)
    measured?("seek", seekStart)
    if bufferSilently {
      // A completed seek can precede the player status notification. Keep this
      // positioned player instead of discarding it and resolving the track again.
      let deadline = ProcessInfo.processInfo.systemUptime + 5
      while player.status == .unknown && ProcessInfo.processInfo.systemUptime < deadline {
        try await Task.sleep(for: .milliseconds(25))
      }
      try Task.checkCancellation()
      guard player.status != .failed else { throw PlaybackError.unplayable }
      guard player.status == .readyToPlay else { return }
      let bufferStart = ProcessInfo.processInfo.systemUptime
      let buffered = await withTaskCancellationHandler {
        await player.preroll(atRate: 1)
      } onCancel: {
        Task { @MainActor in player.cancelPendingPrerolls() }
      }
      measured?("preroll", bufferStart)
      guard !Task.isCancelled, self.item === item else { throw CancellationError() }
      guard player.status != .failed else { throw PlaybackError.unplayable }
      if !buffered { measured?("preroll_deferred", bufferStart) }
    }
  }

  // The item already has its validated trim and end boundary. Rewind the
  // existing player for a return visit without resolving or reloading the asset.
  func rewind(_ player: AVPlayer, loops: Bool) async throws {
    stop()
    guard let item = player.currentItem, item.status != .failed else { throw PlaybackError.unplayable }
    self.item = item
    let revision = generation
    let first = CMTime(seconds: startSeconds, preferredTimescale: 600)
    let ready = await player.seek(to: first, toleranceBefore: .zero, toleranceAfter: .zero)
    guard ready, !Task.isCancelled, generation == revision else { throw CancellationError() }
    if loops {
      endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
        object: item, queue: .main) { [weak self, weak player] _ in
        Task { @MainActor in
          guard let self, let player, self.generation == revision else { return }
          let ready = await player.seek(to: first, toleranceBefore: .zero, toleranceAfter: .zero)
          if ready, self.generation == revision { player.play() }
        }
      }
    }
  }

  func stop() {
    generation += 1
    item = nil
    if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
  }

  private enum PlaybackError: Error { case unplayable }
}

/// Maps a video's media time to a finite soundtrack range. Both players may stall
/// independently, so a wall-clock timer cannot determine the soundtrack position.
@MainActor
final class CaptroVideoSoundSync {
  private weak var video: AVPlayer?
  private weak var sound: AVPlayer?
  private var offset = 0.0
  private var observer: NSKeyValueObservation?
  private var periodic: Any?
  private var jumped: NSObjectProtocol?
  private var generation = 0
  private var seekRevision = 0
  private var seeking = false
  private var lastCorrection = -Double.infinity

  func bind(video: AVPlayer, sound: AVPlayer, start: Double) {
    guard self.video !== video || self.sound !== sound || offset != start else { return }
    stop()
    self.video = video
    self.sound = sound
    offset = start
    let revision = generation
    observer = video.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
      Task { @MainActor in
        guard self?.generation == revision else { return }
        self?.synchronize()
      }
    }
    periodic = video.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) { [weak self] _ in
      Task { @MainActor in
        guard self?.generation == revision else { return }
        self?.synchronize()
      }
    }
    jumped = NotificationCenter.default.addObserver(forName: .AVPlayerItemTimeJumped,
        object: video.currentItem, queue: .main) { [weak self] _ in
      Task { @MainActor in
        guard self?.generation == revision else { return }
        self?.seekRevision += 1
        self?.lastCorrection = -Double.infinity
        self?.synchronize()
      }
    }
    synchronize()
  }

  private func synchronize() {
    guard let sound else { return }
    guard let video, let item = video.currentItem,
          let limit = sound.currentItem?.forwardPlaybackEndTime.seconds else { sound.pause(); return }
    let time = video.currentTime().seconds
    guard time.isFinite, limit.isFinite else { sound.pause(); return }
    let target = offset + max(0, time)
    let duration = item.duration.seconds
    guard target < limit, !(duration.isFinite && time >= duration) else { sound.pause(); return }
    let playing = video.timeControlStatus == .playing && video.rate > 0
    if !playing { sound.pause() }
    guard !seeking else { return }
    let drift = abs(target - sound.currentTime().seconds)
    // An expensive network seek may finish a little behind the moving clock.
    // Let the player run after that seek; immediately seeking again can starve audio.
    let mayCorrect = !playing || ProcessInfo.processInfo.systemUptime - lastCorrection > 2
    if drift > 0.18 && mayCorrect {
      seeking = true
      sound.pause()
      let revision = generation
      let seek = seekRevision
      sound.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                 toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
        Task { @MainActor in
          guard let self, self.generation == revision else { return }
          self.seeking = false
          self.lastCorrection = seek == self.seekRevision ? ProcessInfo.processInfo.systemUptime : -Double.infinity
          if finished { self.synchronize() }
        }
      }
    } else if playing && sound.rate != video.rate {
      sound.playImmediately(atRate: video.rate)
    }
  }

  func stop() {
    generation += 1
    observer?.invalidate()
    observer = nil
    if let periodic { video?.removeTimeObserver(periodic) }
    if let jumped { NotificationCenter.default.removeObserver(jumped) }
    periodic = nil
    jumped = nil
    sound?.pause()
    video = nil
    sound = nil
    seeking = false
    lastCorrection = -Double.infinity
  }
}
