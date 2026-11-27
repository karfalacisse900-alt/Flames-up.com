import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

/// The picture is the playback clock. Its original audio is excluded even if the native controls unmute it.
struct CaptroVideoClipPreview: View {
  let media: MIRAPickedMedia
  @Environment(\.captroVideoSoundOutput) private var sound
  @Environment(\.scenePhase) private var phase
  @State private var player: AVPlayer?
  @State private var localFile: URL?
  @State private var failed = false
  @State private var attempt = 0

  var body: some View {
    Group {
      if let player {
        VideoPlayer(player: player)
          .onChange(of: sound, initial: true) { old, new in
            old?.music.detachVideo(player, source: media.localID.uuidString)
            new?.music.attachVideo(player, source: media.localID.uuidString)
          }
          .onDisappear { sound?.music.detachVideo(player, source: media.localID.uuidString) }
      }
      else if failed { Button("Video preview unavailable. Retry") { attempt += 1 } }
      else { ProgressView("Preparing preview…") }
    }
    .frame(maxWidth: .infinity).frame(height: 210)
    .task(id: attempt) { await prepare() }
    .onChange(of: phase) { _, value in if value != .active { player?.pause() } }
    .onDisappear { clear() }
  }

  @MainActor private func clear() {
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    if let localFile { try? FileManager.default.removeItem(at: localFile) }
    localFile = nil
  }

  @MainActor private func prepare() async {
    clear()
    failed = false
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathExtension(URL(fileURLWithPath: media.fileName).pathExtension)
    var keepFile = false
    defer { if !keepFile { try? FileManager.default.removeItem(at: file) } }
    do {
      let bytes = media.data
      try await Task.detached(priority: .userInitiated) { try bytes.write(to: file, options: .atomic) }.value
      try Task.checkCancellation()
      let source = AVURLAsset(url: file)
      let composition = try await Self.picture(from: source)
      try Task.checkCancellation()
      let result = AVPlayer(playerItem: AVPlayerItem(asset: composition))
      result.actionAtItemEnd = .pause
      player = result
      keepFile = true
      localFile = file
      if phase == .active { result.play() }
    } catch {
      if !Task.isCancelled { failed = true }
    }
  }

  static func picture(from source: AVAsset) async throws -> AVMutableComposition {
    guard let videoTrack = try await source.loadTracks(withMediaType: .video).first else { throw MIRAAPIError.emptyResponse }
    let composition = AVMutableComposition()
    guard let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw MIRAAPIError.emptyResponse }
    let videoRange = try await videoTrack.load(.timeRange)
    try picture.insertTimeRange(videoRange, of: videoTrack, at: .zero)
    picture.preferredTransform = try await videoTrack.load(.preferredTransform)
    return composition
  }
}

/// Draw peak amplitudes from the actual playable asset. Some streams disallow PCM reads.
enum CaptroSongWaveform {
  static func peaks(url: URL, duration: Int, count: Int = 72) async -> [Float] {
    guard duration > 0, count > 0, !Task.isCancelled else { return [] }
    if url.isFileURL { return await readPeaks(url: url, duration: duration, count: count) }
    guard url.scheme == "https", url.pathExtension.lowercased() != "m3u8" else { return [] }
    // AVAssetReader cannot decode every progressive HTTP stream directly.
    // Materialize only this editor selection, with bounded transfer and no persistent cache.
    do {
      var request = URLRequest(url: url)
      request.timeoutInterval = 35
      let (download, response) = try await URLSession.shared.download(for: request, delegate: WaveformTransferLimit())
      defer { try? FileManager.default.removeItem(at: download) }
      guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            !(http.mimeType ?? "").lowercased().contains("mpegurl"),
            let size = try download.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size > 0, size <= WaveformTransferLimit.bytes, !Task.isCancelled else { return [] }
      let ext = response.mimeType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension } ?? "mp3"
      let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
      try FileManager.default.moveItem(at: download, to: file)
      defer { try? FileManager.default.removeItem(at: file) }
      return await readPeaks(url: file, duration: duration, count: count)
    } catch { return [] }
  }

  private final class WaveformTransferLimit: NSObject, URLSessionDownloadDelegate {
    static let bytes = 32 * 1024 * 1024
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
      if max(totalBytesWritten, totalBytesExpectedToWrite) > Int64(Self.bytes) { downloadTask.cancel() }
    }
  }

  private static func readPeaks(url: URL, duration: Int, count: Int) async -> [Float] {
    let task = Task.detached(priority: .utility) { () -> [Float] in
      do {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
          AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        output.alwaysCopiesSampleData = false
        guard reader.startReading() else { return [] }
        defer { reader.cancelReading() }
        var values = [Float](repeating: 0, count: count)
        while !Task.isCancelled, let buffer = output.copyNextSampleBuffer() {
          guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
          let seconds = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
          guard seconds.isFinite else { continue }
          let byteCount = CMBlockBufferGetDataLength(block)
          guard byteCount > 0, byteCount.isMultiple(of: MemoryLayout<Float>.size) else { continue }
          var samples = [Float](repeating: 0, count: byteCount / MemoryLayout<Float>.size)
          let copied = samples.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: bytes.baseAddress!)
          }
          guard copied == noErr else { continue }
          let span = CMSampleBufferGetDuration(buffer).seconds
          for (index, sample) in samples.enumerated() where sample.isFinite {
            let time = seconds + (span.isFinite ? span * Double(index) / Double(samples.count) : 0)
            let bin = min(count - 1, max(0, Int(time * Double(count) / Double(duration))))
            values[bin] = max(values[bin], abs(sample))
          }
        }
        guard !Task.isCancelled, reader.status == .completed else { return [] }
        let maximum = values.max() ?? 0
        return maximum > 0 ? values.map { $0 / maximum } : values
      } catch { return [] }
    }
    return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
  }
}
