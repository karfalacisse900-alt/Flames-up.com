import AVFoundation
import Foundation

// Runs on the release Mac using the same AVPlayer loop implementation as Home.
@main struct CheckHomeMusicLoop {
  enum Failure: Error { case duration, start, rewoundOutsideSegment, timeout, audiblePreroll, firstFrame }

  @MainActor static func main() async throws {
    if CommandLine.arguments.count == 2 {
      let video = URL(fileURLWithPath: CommandLine.arguments[1])
      guard let image = await CaptroCarouselFirstFrame.decode(video, maximumSize: CGSize(width: 80, height: 80)),
            image.width > 0, image.height > 0, max(image.width, image.height) == 80 else { throw Failure.firstFrame }
      print("PASS decoded \(image.width)x\(image.height) first frame from posterless video")
    }
    for (seconds, offset) in [(40, 5), (3, 0)] {
      let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
      defer { try? FileManager.default.removeItem(at: file) }
      let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      do {
        let output = try AVAudioFile(forWriting: file, settings: format.settings)
        let sample = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000)!
        sample.frameLength = 16000
        for i in 0..<16000 { sample.floatChannelData![0][i] = Float(sin(Double(i) * 0.1)) * 0.01 }
        for _ in 0..<seconds { try output.write(from: sample) }
      }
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
    }
  }
}
