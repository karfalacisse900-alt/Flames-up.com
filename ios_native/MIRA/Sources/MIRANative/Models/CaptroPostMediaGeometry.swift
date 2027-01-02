import SwiftUI

/// The single post framing contract. Source dimensions are display-oriented
/// (EXIF/track transform already applied); originals are never rewritten.
public struct CaptroPostMediaGeometry: Codable, Hashable, Sendable {
  public var version = 1
  public var sourceAspectRatio: Double
  public var displayAspectRatio: Double
  public var cropX: Double = 0.5
  public var cropY: Double = 0.5
  public var mediaId: String? = nil
  // Compatibility-only rendering state, not persisted crop metadata. Legacy
  // EXIF dimensions may be unrotated: let the image/player fill once itself.
  public var usesSourceCoordinates = true
  private enum CodingKeys: String, CodingKey {
    case version, sourceAspectRatio, displayAspectRatio, cropX, cropY, mediaId
  }

  public static let ratios: [Double] = [0.8, 1, 0.75, 16.0 / 9]
  public static func selectedRatio(for source: Double) -> Double {
    guard source.isFinite, source > 0 else { return 0.8 }
    // Allow for one-pixel rounding in oriented camera dimensions.
    if let match = ratios.first(where: { abs($0 - source) / $0 <= 0.002 }) { return match }
    return source > 1 ? 16.0 / 9 : 0.8
  }
  public init(sourceAspectRatio: Double, displayAspectRatio: Double? = nil, cropX: Double = 0.5, cropY: Double = 0.5) {
    self.sourceAspectRatio = sourceAspectRatio.isFinite && sourceAspectRatio > 0 ? sourceAspectRatio : 0.8
    self.displayAspectRatio = Self.selectedRatio(for: displayAspectRatio ?? self.sourceAspectRatio)
    self.cropX = cropX.isFinite ? min(1, max(0, cropX)) : 0.5
    self.cropY = cropY.isFinite ? min(1, max(0, cropY)) : 0.5
  }
  public static func photo(sourceAspectRatio: Double) -> Self {
    var result = Self(sourceAspectRatio: sourceAspectRatio)
    result.version = 2
    result.displayAspectRatio = result.sourceAspectRatio
    return result
  }

  func homeFrame(albumRatio: Double? = nil) -> Self {
    var frame = self
    // Version 2 means the creator kept the whole photo. Changing the outer
    // carousel format must not turn that choice into a destructive crop.
    frame.displayAspectRatio = Self.selectedRatio(for: albumRatio ?? displayAspectRatio)
    return frame
  }

  var feedPixelTarget: CGFloat {
    if displayAspectRatio == 1 { return 1080 }
    if displayAspectRatio == 0.75 { return 1440 }
    return displayAspectRatio > 1 ? 1920 : 1350
  }

  public func viewport(in size: CGSize, isVideo: Bool) -> CGSize {
    guard version == 2, !isVideo else { return size }
    let width = min(size.width, size.height * sourceAspectRatio)
    return CGSize(width: width, height: width / sourceAspectRatio)
  }

  public var isValid: Bool {
    (version == 1 || version == 2) && sourceAspectRatio.isFinite && sourceAspectRatio > 0
      && (Self.ratios.contains { abs($0 - displayAspectRatio) < 0.00001 } || (version == 2 && displayAspectRatio == sourceAspectRatio))
      && cropX.isFinite && cropY.isFinite && (0...1).contains(cropX) && (0...1).contains(cropY)
  }
  public func size(width: CGFloat) -> CGSize { CGSize(width: width, height: width / displayAspectRatio) }
  /// Full-photo framing uses source pixels for the outer view itself. A crop
  /// or a video retains its selected post format.
  public func renderedSize(width: CGFloat, isVideo: Bool) -> CGSize {
    let ratio = version == 2 && !isVideo ? sourceAspectRatio : displayAspectRatio
    return CGSize(width: width, height: width / ratio)
  }
  public func sourceRect(in container: CGSize) -> CGRect {
    if version == 2 { return CGRect(origin: .zero, size: container) }
    if !usesSourceCoordinates { return CGRect(origin: .zero, size: container) }
    let width = max(container.width, container.height * sourceAspectRatio)
    let height = width / sourceAspectRatio
    return CGRect(x: (container.width - width) * cropX, y: (container.height - height) * cropY, width: width, height: height)
  }
  public func applying(to writing: CaptroMediaWriting) -> CaptroMediaWriting {
    var writing = writing
    writing.sourceAspectRatio = sourceAspectRatio
    writing.homeAspectRatio = displayAspectRatio
    writing.cropX = cropX; writing.cropY = cropY
    return writing
  }
}

extension MIRAPost {
  func homeMediaSize(at index: Int, width: CGFloat) -> CGSize {
    homeMediaGeometry(at: index).renderedSize(width: width, isVideo: homeSlideIsVideo(at: index))
  }

  func homeMediaGeometry(at index: Int) -> CaptroPostMediaGeometry {
    let cover = mediaGeometry(at: 0)
    return (index == 0 ? cover : mediaGeometry(at: index)).homeFrame(albumRatio: cover.displayAspectRatio)
  }

  /// All carousel slides share the selected post format; each retains its own
  /// source geometry and focal position. Details uses this same contract.
  public func mediaGeometry(at index: Int) -> CaptroPostMediaGeometry {
    let dimensions = mediaDimensions?.values ?? []
    let dimension = dimensions.indices.contains(index) ? dimensions[index] : nil
    let first = dimensions.first?.framing
    let writing = mediaWriting(at: index)
    let coverWriting = index == 0 ? writing : mediaWriting(at: 0)
    let source = dimension?.heightToWidthRatio.map { Double(1 / $0) }
      ?? writing.map { Double($0.sourceAspectRatio) } ?? 0.8
    let legacyFirst = dimensions.first?.heightToWidthRatio.map { Double(1 / $0) }
      ?? coverWriting.map { Double($0.sourceAspectRatio) } ?? 0.8
    let legacyFormat = MIRASupportedPostAspectRatio.from(format: dimensions.first?.format).map { Double(1 / $0.heightToWidthRatio) }
    let persistedDisplay = [dimensions.first?.displayAspectRatio, dimensions.first?.feedAspectRatio, legacyFormat]
      .compactMap { $0 }.first { candidate in CaptroPostMediaGeometry.ratios.contains { abs($0 - candidate) < 0.00001 } }
    let display = first?.isValid == true ? first!.displayAspectRatio
      : CaptroPostMediaGeometry.selectedRatio(for: coverWriting?.homeAspectRatio.map { Double($0) } ?? persistedDisplay ?? legacyFirst)
    var result = CaptroPostMediaGeometry(sourceAspectRatio: source, displayAspectRatio: display,
      cropX: Double(writing?.cropX ?? 0.5), cropY: Double(writing?.cropY ?? 0.5))
    result.usesSourceCoordinates = writing != nil
    if let saved = dimension?.framing, saved.isValid,
       saved.mediaId == nil || (mediaURLs.indices.contains(index) && saved.mediaId == Self.mediaIdentity(mediaURLs[index])) {
      result = saved
      if saved.version == 1 { result.displayAspectRatio = display }
    }
    if dimension?.framing == nil, writing == nil, let dimension,
       dimension.originalWidth != nil || dimension.width != nil || dimension.originalAspectRatio != nil,
       (dimension.mediaType ?? dimension.type ?? "").lowercased() == "image" {
      return .photo(sourceAspectRatio: source)
    }
    return result
  }
}

/// A reading-session snapshot, not upload metadata. Opening Details must not
/// replace Home's composition when cache and a delayed API response disagree.
/// URLs may rotate their signatures; ownership is always the stable media ID.
struct CaptroPostMediaSnapshot {
  private let frames: [String: CaptroPostMediaGeometry]
  private let displayRatio: Double

  init(post: MIRAPost) {
    let urls = post.mediaURLs.isEmpty ? post.feedMediaURLs : post.mediaURLs
    displayRatio = post.mediaGeometry(at: 0).displayAspectRatio
    frames = Dictionary(urls.enumerated().map {
      (MIRAPost.mediaIdentity($0.element), post.mediaGeometry(at: $0.offset))
    }, uniquingKeysWith: { first, _ in first })
  }

  func geometry(post: MIRAPost, index: Int) -> CaptroPostMediaGeometry {
    let urls = post.mediaURLs.isEmpty ? post.feedMediaURLs : post.mediaURLs
    if urls.indices.contains(index), let saved = frames[MIRAPost.mediaIdentity(urls[index])] { return saved }
    var geometry = post.mediaGeometry(at: index)
    if !frames.isEmpty && geometry.version == 1 { geometry.displayAspectRatio = displayRatio }
    return geometry
  }
}
