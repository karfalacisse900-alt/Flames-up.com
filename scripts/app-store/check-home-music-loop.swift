import AVFoundation
import Foundation

// Runs on the release Mac using the same AVPlayer loop implementation as Home.
@main struct CheckHomeMusicLoop {
  enum Failure: Error { case duration, start, rewoundOutsideSegment, timeout, audiblePreroll, firstFrame, videoTrack, sourceMuted, clock }

  @MainActor static func main() async throws {
    if CommandLine.arguments.count == 2 {
      let video = URL(fileURLWithPath: CommandLine.arguments[1])
      guard let image = await CaptroCarouselFirstFrame.decode(video, maximumSize: CGSize(width: 80, height: 80)),
            image.width > 0, image.height > 0, max(image.width, image.height) == 80 else { throw Failure.firstFrame }
      try await checkVideoSoundtrack(video)
      print("PASS decoded \(image.width)x\(image.height) first frame from posterless video")
    }
    for (seconds, offset) in [(40, 5), (3, 0)] {
      let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
      defer { try? FileManager.default.removeItem(at: file) }
      try writeAudio(file, seconds: seconds)
      let player = AVPlayer(url: file)
      let loop = CaptroMusicLoop()
      defer { loop.stop(); player.pause() }
      // Exercise Home's prepared-player handoff on a real AVFoundation player.
      try await loop.prepare(player, start: offset, duration: 30, bufferSilently: true)
      guard player.isMuted, player.rate == 0 else { throw Failure.audiblePreroll }
      print("PASS silent preroll at selected offset \(offset)s")
      let end = Double(min(seconds, offset + 30))
      guard abs(player.currentTime().seconds - Double(offset)) < 0.1 else { throw Failure.start }
      guard abs((player.currentItem?.forwardPlaybackEndTime.seconds ?? 0) - end) < 0.01 else { throw Failure.duration }
      player.play()
      var previous = player.currentTime().seconds
      var rewound = false
      let clock = ContinuousClock()
      let deadline = clock.now.advanced(by: .seconds(55))
      while clock.now < deadline {
        try await Task.sleep(for: .milliseconds(40))
        let time = player.currentTime().seconds
        if time < Double(offset) - 0.05 { throw Failure.rewoundOutsideSegment }
        if previous >= end - 0.25, time < Double(offset) + 0.5 { rewound = true; break }
        previous = time
      }
      guard rewound else { throw Failure.timeout }
      print("PASS AVPlayer played \(offset) to \(Int(end)) and returned to \(offset)")
      // Simulate leaving the post. A pending loop callback from before the
      // handoff must never restart a player parked for the return scroll.
      let originalItem = player.currentItem
      NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: originalItem)
      player.isMuted = true
      player.pause()
      loop.stop()
      try await loop.rewind(player, loops: true)
      try await Task.sleep(for: .milliseconds(100))
      guard player.currentItem === originalItem, player.isMuted, player.rate == 0,
            abs(player.currentTime().seconds - Double(offset)) < 0.1,
            abs((originalItem?.forwardPlaybackEndTime.seconds ?? 0) - end) < 0.01 else { throw Failure.start }
      print("PASS returning player retained its item, stayed silent and reset to \(offset)s")
    }
  }

  private static func writeAudio(_ file: URL, seconds: Int) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    let output = try AVAudioFile(forWriting: file, settings: format.settings)
    let sample = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000)!
    sample.frameLength = 16000
    for i in 0..<16000 { sample.floatChannelData![0][i] = Float(sin(Double(i) * 0.1)) * 0.01 }
    for _ in 0..<seconds { try output.write(from: sample) }
  }

  @MainActor private static func composition(_ file: URL) async throws -> AVMutableComposition {
    let asset = AVURLAsset(url: file)
    guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.videoTrack }
    let range = try await source.load(.timeRange)
    let result = AVMutableComposition()
    guard range.duration > .zero, let track = result.addMutableTrack(withMediaType: .video,
      preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Failure.videoTrack }
    var cursor = CMTime.zero
    let length = CMTime(value: 180, timescale: 1)
    while cursor < length {
      let chunk = CMTimeMinimum(range.duration, length - cursor)
      try track.insertTimeRange(CMTimeRange(start: range.start, duration: chunk), of: source, at: cursor)
      cursor = cursor + chunk
    }
    return result
  }

  @MainActor private static func eventually(_ label: String, _ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(10))
    while clock.now < deadline {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(30))
    }
    print("FAIL " + label)
    throw Failure.clock
  }

  @MainActor private static func checkVideoSoundtrack(_ file: URL) async throws {
    let song = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: song) }
    try writeAudio(song, seconds: 230)
    for (videoLength, start, length, end) in [(180, 45, 180, 225), (80, 45, 180, 225), (80, 226, 80, 230)] {
      let movie = try await composition(file)
      if videoLength < 180 {
        movie.removeTimeRange(CMTimeRange(start: CMTime(value: Int64(videoLength), timescale: 1),
          duration: CMTime(value: Int64(180 - videoLength), timescale: 1)))
      }
      let video = AVPlayer(playerItem: AVPlayerItem(asset: movie))
      video.isMuted = true
      video.actionAtItemEnd = .pause
      let audio = AVPlayer(url: song)
      let range = CaptroMusicLoop()
      let sync = CaptroVideoSoundSync()
      defer { sync.stop(); range.stop(); video.pause(); audio.pause() }
      try await range.prepare(audio, start: start, duration: length, loops: false)
      guard abs((audio.currentItem?.forwardPlaybackEndTime.seconds ?? 0) - Double(end)) < 0.01 else { throw Failure.duration }
      sync.bind(video: video, sound: audio, start: range.startSeconds)
      video.play()
      try await eventually("both players started") { video.currentTime().seconds > 0.3 && audio.rate > 0 }
      video.pause()
      try await eventually("pausing the video paused the song") { audio.rate == 0 }
      let probe = length == 80 ? 2 : 66
      _ = await video.seek(to: CMTime(value: Int64(probe), timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero)
      try await eventually("seek while paused") { abs(audio.currentTime().seconds - Double(start + probe)) < 0.21 && audio.rate == 0 }
      video.play()
      try await eventually("resume on video clock") {
        audio.rate > 0 && abs(audio.currentTime().seconds - (Double(start) + video.currentTime().seconds)) < 0.35
      }
      let boundary = min(videoLength, end - start)
      let nearEnd = CMTime(seconds: Double(boundary) - 1.25, preferredTimescale: 600)
      _ = await video.seek(to: nearEnd, toleranceBefore: .zero, toleranceAfter: .zero)
      try await eventually("seek during playback") {
        abs(audio.currentTime().seconds - (Double(start) + video.currentTime().seconds)) < 0.4
      }
      try await eventually("stop at video or selected soundtrack end") {
        video.currentTime().seconds >= Double(boundary) - 0.05 && audio.rate == 0
      }
      try await Task.sleep(for: .milliseconds(350))
      guard audio.rate == 0, audio.currentTime().seconds >= Double(start + boundary) - 0.4 else { throw Failure.clock }
      guard video.isMuted else { throw Failure.sourceMuted }
      print("PASS video \(videoLength)s, song from \(start)s, paused/seek/resumed, ended once at \(start + boundary)s")
    }
  }
}
