import SwiftUI

/// Shared by Home, Details and crop preview. One crop transform is applied to
/// the source, its placeholder, video layer, and optional source-relative ink.
struct CaptroPostMediaView: View {
  let url: String
  let geometry: CaptroPostMediaGeometry
  let size: CGSize
  var isVideo = false
  var placeholderURL: String? = nil
  var shouldPlay = false
  var muted = true
  var writing: CaptroMediaWriting? = nil
  var caption: String? = nil
  var maxPixelSize: CGFloat = MIRAMediaSizing.feedTargetHeight
  var imageDelivery: CaptroImageDelivery? = nil
  var preparedPreview: UIImage? = nil
  var onDecodedPreview: ((UIImage) -> Void)? = nil
  var onMediaFailure: (() -> Void)?
  var onVideoEnded: (() -> Void)?

  var body: some View {
    let viewport = geometry.viewport(in: size, isVideo: isVideo)
    let source = geometry.sourceRect(in: viewport)
    ZStack(alignment: .topLeading) {
      RemoteMediaView(url: isVideo ? url : (imageDelivery?.display ?? url), isVideo: isVideo,
        placeholderURL: isVideo ? placeholderURL : (imageDelivery?.preview ?? placeholderURL),
        fallbackURL: isVideo ? nil : imageDelivery?.source,
        additionalFallbackURLs: isVideo ? [] : [imageDelivery?.fallback].compactMap { $0 },
        contentMode: geometry.version == 2 && !isVideo ? .fit : .fill,
        shouldPlay: shouldPlay, videoMuted: muted,
        maxPixelSize: maxPixelSize,
        placeholderColor: MIRATheme.Color.mediaPlaceholder, plainBackground: true,
        prefersPreviewForDataSaver: imageDelivery?.preview != nil,
        preparedPreview: preparedPreview, onDecodedPreview: onDecodedPreview,
        imageStatusRect: CGRect(x: -source.minX, y: -source.minY, width: viewport.width, height: viewport.height),
        onMediaFailure: onMediaFailure, onVideoEnded: onVideoEnded)
        .frame(width: source.width, height: source.height)
        .offset(x: source.minX, y: source.minY)
      if let writing, !writing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        CaptroMediaWritingLayer(writing: geometry.applying(to: writing), container: viewport, fill: true, caption: caption)
      }
    }
    .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
    .clipped()
    .frame(width: size.width, height: size.height)
    .background(MIRATheme.Color.mediaPlaceholder)
  }
}
