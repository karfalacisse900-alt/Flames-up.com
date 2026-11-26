import AVFoundation
import CoreImage

enum CaptroCarouselFirstFrame {
  private static let context = CIContext()
  static func decode(_ url: URL, maximumSize: CGSize) async -> CGImage? {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = maximumSize
    let image: CGImage? = await withTaskCancellationHandler {
      guard let frame = try? await generator.image(at: .zero), !Task.isCancelled else { return nil }
      return frame.image
    } onCancel: { generator.cancelAllCGImageGeneration() }
    if let image { return image }
    guard !Task.isCancelled, !url.isFileURL else { return nil }
    // Some HLS playlists lack the I-frame track required by AVAssetImageGenerator.
    // Ask a paused, muted decoder for its first displayable frame instead.
    let item = AVPlayerItem(url: url)
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    item.add(output)
    let player = AVPlayer(playerItem: item)
    player.isMuted = true
    defer { player.replaceCurrentItem(with: nil) }
    let positioned = await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    guard positioned, player.status == .readyToPlay, !Task.isCancelled else { return nil }
    let ready = await withTaskCancellationHandler {
      await player.preroll(atRate: 1)
    } onCancel: { player.cancelPendingPrerolls() }
    guard ready, !Task.isCancelled,
          let buffer = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil)
    else { return nil }
    let asset = item.asset
    guard let track = try? await asset.loadTracks(withMediaType: .video).first,
          let transform = try? await track.load(.preferredTransform) else { return nil }
    let oriented = CIImage(cvPixelBuffer: buffer).transformed(by: transform)
    let scale = min(1, min(maximumSize.width / max(1, oriented.extent.width),
                           maximumSize.height / max(1, oriented.extent.height)))
    let frame = oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    return context.createCGImage(frame, from: frame.extent)
  }
}
