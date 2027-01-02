import AVFoundation
import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers

public enum MIRAPickedMediaKind: String, Hashable {
  case image
  case video
}

private enum CaptroImagePreparationError: LocalizedError {
  case sourceTooLarge
  var errorDescription: String? {
    "This photo is too large to upload without changing its dimensions. Choose a smaller original."
  }
}

public struct MIRAPickedMedia: Hashable {
  public let localID: UUID
  public var sourceDimension: MIRAMediaDimension?
  public var postFraming: CaptroPostMediaGeometry?
  public let data: Data
  public let kind: MIRAPickedMediaKind
  public let fileName: String
  public let mimeType: String
  public let editorMetadata: MIRANativeEditedMediaMetadata?
  public var mediaWriting: CaptroMediaWriting?

  public init(
    data: Data,
    kind: MIRAPickedMediaKind,
    fileName: String,
    mimeType: String,
    editorMetadata: MIRANativeEditedMediaMetadata? = nil,
    mediaWriting: CaptroMediaWriting? = nil,
    sourceDimension: MIRAMediaDimension? = nil,
    postFraming: CaptroPostMediaGeometry? = nil,
    localID: UUID = UUID()
  ) {
    self.data = data
    self.kind = kind
    self.fileName = fileName
    self.mimeType = mimeType
    self.editorMetadata = editorMetadata
    self.mediaWriting = mediaWriting
    self.sourceDimension = sourceDimension; self.postFraming = postFraming; self.localID = localID
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.localID == rhs.localID && lhs.mediaWriting == rhs.mediaWriting && lhs.postFraming == rhs.postFraming && lhs.sourceDimension == rhs.sourceDimension
  }
  public func hash(into hasher: inout Hasher) {
    // Never hash multi-megabyte image/video data on SwiftUI's rendering path.
    hasher.combine(localID); hasher.combine(mediaWriting); hasher.combine(postFraming); hasher.combine(sourceDimension)
  }

  public func preparedForPost() async -> Self {
    var item = self
    let dimension = await mediaDimension()
    item.sourceDimension = dimension
    if item.postFraming == nil {
      let ratio = dimension.originalAspectRatio ?? dimension.ratio ?? 0.8
      item.postFraming = kind == .image ? .photo(sourceAspectRatio: ratio) : .init(sourceAspectRatio: ratio)
    }
    return item
  }

  public func mediaDimension() async -> MIRAMediaDimension {
    if let sourceDimension, kind != .video || sourceDimension.durationSeconds != nil { return sourceDimension }
    let size: CGSize?
    let sourceOrientation: Int?
    let sourcePixelSize: CGSize?
    let rotationDegrees: Double?
    var durationSeconds: Double?
    switch kind {
    case .image:
      let geometry = await Task.detached(priority: .utility) { () -> (CGSize?, Int?, CGSize?) in
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
           let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
          let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
          let swapped = (5...8).contains(orientation)
          return (CGSize(width: swapped ? height.doubleValue : width.doubleValue,
            height: swapped ? width.doubleValue : height.doubleValue), orientation,
            CGSize(width: width.doubleValue, height: height.doubleValue))
        }
        guard let image = UIImage(data: data) else { return (nil, nil, nil) }
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        return (pixels, nil, pixels)
      }.value
      size = geometry.0
      sourceOrientation = geometry.1
      sourcePixelSize = geometry.2
      rotationDegrees = nil
    case .video:
      let geometry = await videoNaturalSize()
      size = geometry.0
      sourceOrientation = nil
      sourcePixelSize = geometry.2
      rotationDegrees = geometry.1
      durationSeconds = geometry.3
    }

    guard let size, size.width > 0, size.height > 0 else {
      return MIRAMediaDimension(width: nil, height: nil, ratio: nil, format: nil, type: kind.rawValue)
    }

    let width = Double(size.width)
    let height = Double(size.height)
    let maxSide = Double(MIRAMediaSizing.feedTargetHeight)
    let scale = min(1, maxSide / max(width, height))
    let feedWidth = max(1, (width * scale).rounded())
    let feedHeight = max(1, (height * scale).rounded())
    return MIRAMediaDimension(
      width: width,
      height: height,
      ratio: width / height,
      format: nil,
      type: kind.rawValue,
      originalWidth: width,
      originalHeight: height,
      originalAspectRatio: width / height,
      feedWidth: feedWidth,
      feedHeight: feedHeight,
      feedAspectRatio: width / height,
      displayAspectRatio: width / height,
      cropMode: "preserve_aspect",
      mediaType: kind.rawValue,
      sourceOrientation: sourceOrientation,
      sourcePixelWidth: sourcePixelSize.map { Double($0.width) },
      sourcePixelHeight: sourcePixelSize.map { Double($0.height) },
      rotationDegrees: rotationDegrees,
      durationSeconds: durationSeconds
    )
  }

  public func postMediaDimension() async -> MIRAMediaDimension {
    var dimension = await mediaDimension()
    dimension.framing = postFraming
    return dimension
  }

  private func videoNaturalSize() async -> (CGSize?, Double?, CGSize?, Double?) {
    let ext = URL(fileURLWithPath: fileName).pathExtension.isEmpty ? "mov" : URL(fileURLWithPath: fileName).pathExtension
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
    do {
      try await Task.detached(priority: .utility) { try data.write(to: url, options: .atomic) }.value
      defer { try? FileManager.default.removeItem(at: url) }
      let asset = AVURLAsset(url: url)
      let tracks = try await asset.loadTracks(withMediaType: .video)
      guard let track = tracks.first else { return (nil, nil, nil, nil) }
      let naturalSize = try await track.load(.naturalSize)
      let transform = try await track.load(.preferredTransform)
      let seconds = try await asset.load(.duration).seconds
      let transformed = naturalSize.applying(transform)
      let rotation = (atan2(Double(transform.b), Double(transform.a)) * 180 / Double.pi + 360)
        .truncatingRemainder(dividingBy: 360)
      return (CGSize(width: abs(transformed.width), height: abs(transformed.height)), rotation, naturalSize,
        seconds.isFinite && seconds > 0 ? seconds : nil)
    } catch {
      try? FileManager.default.removeItem(at: url)
      return (nil, nil, nil, nil)
    }
  }

}

public enum MIRAMediaUploadTarget: Hashable {
  case general
  case feedPost
  case story

  var videoUploadContext: String? {
    switch self {
    case .general: return nil
    case .feedPost: return "home_post"
    case .story: return "story"
    }
  }
}

public struct MIRAMediaUploadResult: Hashable {
  public let url: String
  public let mediaAssetId: String?
  public let uploadedWidth: Double?
  public let uploadedHeight: Double?
}

public final class MIRAMediaUploadService {
  private let api: MIRAAPIClient
  private let target: MIRAMediaUploadTarget
  private var approvedUploads: [MIRAPickedMedia: MIRAMediaUploadResult] = [:]
  private var pendingUploads: [MIRAPickedMedia: MIRAMediaUploadCompleteBody] = [:]
  private var pendingTusIntents: [MIRAPickedMedia: MIRAMediaUploadResponse] = [:]

  public init(api: MIRAAPIClient, target: MIRAMediaUploadTarget = .general) {
    self.api = api
    self.target = target
  }

  public func upload(
    _ media: MIRAPickedMedia,
    onUploadProgress: (@Sendable (Double) -> Void)? = nil,
    onProcessing: (@Sendable () -> Void)? = nil
  ) async throws -> String {
    let result = try await uploadResult(media, onUploadProgress: onUploadProgress, onProcessing: onProcessing)
    return result.url
  }

  public func uploadResult(
    _ media: MIRAPickedMedia,
    onUploadProgress: (@Sendable (Double) -> Void)? = nil,
    onProcessing: (@Sendable () -> Void)? = nil
  ) async throws -> MIRAMediaUploadResult {
    try Task.checkCancellation()
    if let approved = approvedUploads[media] { return approved }
    if let pending = pendingUploads[media] {
      onProcessing?()
      return try await finishPendingUpload(media, completion: pending)
    }
    switch media.kind {
    case .image:
      return try await uploadImageResult(media, onUploadProgress: onUploadProgress, onProcessing: onProcessing)
    case .video:
      return try await uploadVideoResult(media, onUploadProgress: onUploadProgress, onProcessing: onProcessing)
    }
  }

  public func uploadFile(data: Data, fileName: String, mimeType: String) async throws -> String {
    try await performUpload(kind: "file", bytes: data.count) {
      let response: MIRAMediaUploadResponse = try await api.uploadMultipart(
        "/upload/file",
        fileName: fileName,
        mimeType: mimeType,
        data: data
      )
      guard let url = response.url, !url.isEmpty else { throw MIRAAPIError.emptyResponse }
      return url
    }
  }

  struct PreparedImageUpload {
    let data: Data
    let mimeType: String
    let fileName: String
  }

  private struct MIRAMediaUploadIntentBody: Encodable {
    let mediaType: String
    let filename: String
    let mimeType: String
    let fileSize: Int
    let width: Double?
    let height: Double?
    let durationSeconds: Double?
    let resumable: Bool?
    let uploadContext: String?
  }

  private struct MIRAMediaUploadCompleteBody: Encodable {
    let mediaId: String
    let fileSize: Int
    let width: Double?
    let height: Double?
  }

  private struct MIRAMediaStatusResponse: Decodable, Hashable {
    let mediaId: String?
    let uploadStatus: String?
    let moderationStatus: String?
    let publicUrl: String?
    let rejectionCode: String?
    let rejectionMessage: String?
  }

  private func uploadImageResult(
    _ media: MIRAPickedMedia,
    onUploadProgress: (@Sendable (Double) -> Void)?,
    onProcessing: (@Sendable () -> Void)?
  ) async throws -> MIRAMediaUploadResult {
    let prepared = try await prepareImageUpload(media)
    return try await uploadModeratedMedia(
      media: media,
      uploadData: prepared.data,
      fileName: prepared.fileName,
      mimeType: prepared.mimeType,
      mediaType: "image",
      onUploadProgress: onUploadProgress,
      onProcessing: onProcessing
    )
  }

  private func uploadVideoResult(
    _ media: MIRAPickedMedia,
    onUploadProgress: (@Sendable (Double) -> Void)?,
    onProcessing: (@Sendable () -> Void)?
  ) async throws -> MIRAMediaUploadResult {
    let maximum = target == .feedPost ? CaptroPostVideoLimits.homeMaxDurationSeconds : CaptroPostVideoLimits.maxDurationSeconds
    let duration = try await media.validatedVideoDuration(maximum: maximum)
    return try await uploadModeratedMedia(
      media: media,
      uploadData: media.data,
      fileName: media.fileName,
      mimeType: media.mimeType,
      mediaType: "video",
      durationSeconds: duration,
      onUploadProgress: onUploadProgress,
      onProcessing: onProcessing
    )
  }

  private func uploadModeratedMedia(
    media: MIRAPickedMedia,
    uploadData: Data,
    fileName: String,
    mimeType: String,
    mediaType: String,
    durationSeconds: Double? = nil,
    onUploadProgress: (@Sendable (Double) -> Void)?,
    onProcessing: (@Sendable () -> Void)?
  ) async throws -> MIRAMediaUploadResult {
    let dimensions: MIRAMediaDimension
    if target == .feedPost {
      dimensions = await media.postMediaDimension()
    } else {
      dimensions = await media.mediaDimension()
    }
    let uploadedImageSize = mediaType == "image" ? await imagePixelSize(uploadData) : nil
    let actualWidth = uploadedImageSize.map { Double($0.width) } ?? dimensions.width
    let actualHeight = uploadedImageSize.map { Double($0.height) } ?? dimensions.height
    return try await performUpload(kind: mediaType, bytes: uploadData.count) {
      if let pending = pendingUploads[media] {
        return try await finishPendingUpload(media, completion: pending)
      }
      let intent: MIRAMediaUploadResponse
      if let pending = pendingTusIntents[media] {
        intent = pending
      } else {
        intent = try await api.post(
          "/media/upload-intent",
          body: MIRAMediaUploadIntentBody(
            mediaType: mediaType,
            filename: fileName,
            mimeType: mimeType,
            fileSize: uploadData.count,
            width: actualWidth,
            height: actualHeight,
            durationSeconds: durationSeconds,
            resumable: mediaType == "video" ? true : nil,
            uploadContext: mediaType == "video" ? target.videoUploadContext : (target == .feedPost ? "home_post" : nil)
          )
        )
        if intent.uploadMethod == "cloudflare_stream_tus" {
          pendingTusIntents[media] = intent
        }
      }
      guard
        let mediaId = intent.mediaId,
        !mediaId.isEmpty,
        let uploadURL = intent.uploadUrl.flatMap(URL.init(string:))
      else {
        throw MIRAAPIError.emptyResponse
      }

      if intent.uploadMethod == "cloudflare_stream_tus" {
        do {
          try await api.uploadTusVideo(to: uploadURL, data: uploadData, onProgress: onUploadProgress)
        } catch {
          if case MIRAAPIError.badStatus(let status) = error, status == 404 || status == 410 {
            pendingTusIntents[media] = nil // Expired one-time URL; request a fresh intent on retry.
          }
          throw error
        }
      } else {
        let _: EmptyResponse = try await api.uploadMultipart(
          to: uploadURL,
          fieldName: "file",
          fileName: fileName,
          mimeType: mimeType,
          data: uploadData,
          onProgress: onUploadProgress
        )
      }

      onProcessing?()

      let completion = MIRAMediaUploadCompleteBody(
        mediaId: mediaId,
        fileSize: uploadData.count,
        width: actualWidth,
        height: actualHeight
      )
      pendingUploads[media] = completion
      pendingTusIntents[media] = nil
      return try await finishPendingUpload(media, completion: completion)
    }
  }

  private func finishPendingUpload(_ media: MIRAPickedMedia, completion: MIRAMediaUploadCompleteBody) async throws -> MIRAMediaUploadResult {
    let complete: MIRAMediaStatusResponse = try await api.post("/media/complete", body: completion)
    let approved = try await waitForModeratedMediaApproval(mediaId: completion.mediaId, initial: complete, completion: completion, isVideo: media.kind == .video)
    let result = MIRAMediaUploadResult(url: approved, mediaAssetId: completion.mediaId,
      uploadedWidth: completion.width, uploadedHeight: completion.height)
    approvedUploads[media] = result
    pendingUploads[media] = nil
    return result
  }

  private func waitForModeratedMediaApproval(mediaId: String, initial: MIRAMediaStatusResponse, completion: MIRAMediaUploadCompleteBody, isVideo: Bool) async throws -> String {
    var status = initial
    let attempts = isVideo ? 150 : 18
    for attempt in 0..<attempts {
      try Task.checkCancellation()
      let moderation = (status.moderationStatus ?? "").lowercased()
      if moderation == "approved", let publicURL = status.publicUrl, !publicURL.isEmpty {
        return publicURL
      }
      if moderation == "rejected" {
        throw MIRAAPIError.server(
          status: 409,
          code: "MEDIA_REJECTED",
          detail: status.rejectionMessage ?? "This upload can't be posted because it may break Captro's safety rules."
        )
      }
      if moderation == "review_required" {
        throw MIRAAPIError.server(
          status: 409,
          code: "MEDIA_REVIEW_REQUIRED",
          detail: "This upload needs a quick safety review before it can be posted."
        )
      }
      if moderation == "failed" {
        throw MIRAAPIError.server(
          status: 409,
          code: "MEDIA_MODERATION_FAILED",
          detail: status.rejectionMessage ?? "This upload could not be checked. Please try again."
        )
      }
      guard attempt < attempts - 1 else { break }
      try await Task.sleep(nanoseconds: isVideo ? 2_000_000_000 : 700_000_000)
      if status.uploadStatus == "processing" {
        status = try await api.post("/media/complete", body: completion)
      } else {
        status = try await api.get("/media/\(mediaId)/status")
      }
    }
    throw MIRAAPIError.server(
      status: 409,
      code: "MEDIA_PENDING_MODERATION",
      detail: "Checking your upload before posting..."
    )
  }

  private func performUpload<T>(kind: String, bytes: Int, operation: () async throws -> T) async throws -> T {
    let started = Date()
    var lastError: Error?
    for attempt in 1...2 {
      try Task.checkCancellation()
      do {
        let result = try await operation()
        await recordUploadEvent(kind: kind, status: "success", bytes: bytes, started: started, attempt: attempt)
        return result
      } catch {
        lastError = error
        guard attempt == 1, shouldRetryUpload(error) else {
          await recordUploadEvent(kind: kind, status: "error", bytes: bytes, started: started, attempt: attempt)
          throw error
        }
        try await Task.sleep(nanoseconds: 450_000_000)
      }
    }
    throw lastError ?? MIRAAPIError.emptyResponse
  }

  private func shouldRetryUpload(_ error: Error) -> Bool {
    if error is CancellationError || (error as? URLError)?.code == .cancelled { return false }
    if case MIRAAPIError.badStatus(let status) = error {
      return status == 408 || status == 425 || status == 429 || (500...599).contains(status)
    }
    if case MIRAAPIError.server(let status, _, _) = error {
      return status == 408 || status == 425 || status == 429 || (500...599).contains(status)
    }
    return true
  }

  private func recordUploadEvent(kind: String, status: String, bytes: Int, started: Date, attempt: Int) async {
    await MIRAObservability.record(
      "media_upload",
      category: "media",
      status: status,
      durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000),
      metadata: [
        "kind": kind,
        "bytes": String(bytes),
        "attempt": String(attempt),
      ],
      api: api
    )
  }

  /// Posts and Stories use the same original-preserving preparation. Presentation
  /// geometry never changes the uploaded photograph or its declared MIME type.
  func prepareImageUpload(_ media: MIRAPickedMedia) async throws -> PreparedImageUpload {
    try Task.checkCancellation()
    if let detectedMimeType = Self.detectedImageMimeType(media.data), media.data.count <= 10_000_000 {
      return PreparedImageUpload(
        data: media.data,
        mimeType: detectedMimeType,
        fileName: normalizedImageName(media.fileName, mimeType: detectedMimeType)
      )
    }

    guard let prepared = await prepareFeedImage(media.data), prepared.count <= 10_000_000 else {
      try Task.checkCancellation()
      throw CaptroImagePreparationError.sourceTooLarge
    }
    try Task.checkCancellation()
    return PreparedImageUpload(
      data: prepared,
      mimeType: "image/jpeg",
      fileName: normalizedImageName(media.fileName, mimeType: "image/jpeg")
    )
  }

  private func imagePixelSize(_ data: Data) async -> CGSize? {
    await Task.detached(priority: .utility) {
      guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
            let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
      let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
      let swapsAxes = (5...8).contains(orientation)
      return CGSize(width: swapsAxes ? height.doubleValue : width.doubleValue,
                    height: swapsAxes ? width.doubleValue : height.doubleValue)
    }.value
  }

  func prepareFeedImage(_ data: Data) async -> Data? {
    guard !Task.isCancelled else { return nil }
    if Self.detectedImageMimeType(data) != nil && data.count <= 10_000_000 { return data }
    let preparation = Task.detached(priority: .utility) { () -> Data? in
      guard !Task.isCancelled else { return nil }
      guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(source) > 0 else { return nil }
      // Cloudflare Images accepts at most 10 MB. Keep the selected composition
      // intact. ImageIO inherits source orientation and color metadata without
      // retaining a second full-resolution UIKit rendering buffer or downscaling.
      var renderedData: Data?
      for quality in [0.94, 0.88, 0.82, 0.76, 0.68] {
        guard !Task.isCancelled else { return nil }
        let candidate: Data? = autoreleasepool {
          let output = NSMutableData()
          guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
          CGImageDestinationAddImageFromSource(destination, source, 0,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
          guard CGImageDestinationFinalize(destination) else { return nil }
          return output as Data
        }
        if let candidate,
           candidate.count <= 9_500_000 {
          renderedData = candidate
          break
        }
      }
      if renderedData == nil,
         let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
         let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
         let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
        let longest = max(width.intValue, height.intValue)
        for maxSide in [4096, 3072, 2048] where maxSide < longest {
          guard !Task.isCancelled else { return nil }
          let candidate: Data? = autoreleasepool {
            let thumbnailOptions: [CFString: Any] = [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: maxSide,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else { return nil }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image,
              [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
          }
          if let candidate, candidate.count <= 9_500_000 {
            renderedData = candidate
            break
          }
        }
      }
      #if DEBUG
      if let renderedData {
        print("CaptroCameraQuality image_preparation original_bytes=\(data.count) upload_bytes=\(renderedData.count) mode=preserve_aspect")
      }
      #endif
      return renderedData
    }
    return await withTaskCancellationHandler {
      await preparation.value
    } onCancel: {
      preparation.cancel()
    }
  }

  static func detectedImageMimeType(_ data: Data) -> String? {
    if data.starts(with: [0xff, 0xd8, 0xff]) {
      return "image/jpeg"
    }
    if data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) {
      return "image/png"
    }
    if data.count >= 12 {
      let header = Array(data.prefix(12))
      let isRIFF = header[0] == 0x52 && header[1] == 0x49 && header[2] == 0x46 && header[3] == 0x46
      let isWEBP = header[8] == 0x57 && header[9] == 0x45 && header[10] == 0x42 && header[11] == 0x50
      if isRIFF && isWEBP {
        return "image/webp"
      }
      let isISOBaseMedia = header[4] == 0x66 && header[5] == 0x74 && header[6] == 0x79 && header[7] == 0x70
      if isISOBaseMedia {
        let brand = String(bytes: header[8...11], encoding: .ascii)?.lowercased() ?? ""
        if ["heic", "heix", "hevc", "hevx"].contains(brand) { return "image/heic" }
        if ["mif1", "msf1"].contains(brand) { return "image/heif" }
      }
    }
    return nil
  }

  private func normalizedImageName(_ fileName: String, mimeType: String) -> String {
    let base = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
    let ext: String
    switch mimeType.lowercased() {
    case "image/png":
      ext = "png"
    case "image/webp":
      ext = "webp"
    case "image/heic":
      ext = "heic"
    case "image/heif":
      ext = "heif"
    default:
      ext = "jpg"
    }
    return "\(base).\(ext)"
  }
}

public func pickedMediaKind(from contentTypes: [UTType], fallbackData: Data) -> (MIRAPickedMediaKind, String, String) {
  if contentTypes.contains(where: { $0.conforms(to: .movie) || $0.conforms(to: .video) }) {
    return (.video, "\(UUID().uuidString).mov", "video/quicktime")
  }
  if let type = contentTypes.first(where: { $0.conforms(to: .image) }) {
    return (.image, "\(UUID().uuidString).\(type.preferredFilenameExtension ?? "jpg")", type.preferredMIMEType ?? "image/jpeg")
  }
  if let mimeType = MIRAMediaUploadService.detectedImageMimeType(fallbackData) {
    let type = UTType(mimeType: mimeType)
    return (.image, "\(UUID().uuidString).\(type?.preferredFilenameExtension ?? "jpg")", mimeType)
  }
  if fallbackData.count >= 12 {
    let header = Array(fallbackData.prefix(12))
    let hasISOBaseMediaSignature = header[4] == 0x66 && header[5] == 0x74 && header[6] == 0x79 && header[7] == 0x70
    let hasQuickTimeSignature = header[4] == 0x6d && header[5] == 0x6f && header[6] == 0x6f && header[7] == 0x76
    if hasISOBaseMediaSignature || hasQuickTimeSignature {
      return (.video, "\(UUID().uuidString).mp4", "video/mp4")
    }
  }
  if fallbackData.starts(with: [0x00, 0x00, 0x00]) {
    return (.video, "\(UUID().uuidString).mp4", "video/mp4")
  }
  return (.image, "\(UUID().uuidString).jpg", "image/jpeg")
}
