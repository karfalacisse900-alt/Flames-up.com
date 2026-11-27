import XCTest
import AVFoundation
import UIKit
import UniformTypeIdentifiers
import ImageIO
@testable import MIRANative

final class CaptroPostMediaTests: XCTestCase {
  func testMixedCarouselKeepsFirstItemFeedFrameAndIndependentWriting() throws {
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    var post = try decoder.decode(MIRAPost.self, from: Data("""
      {
      "id":"mixed", "images":["https://example.com/portrait.jpg","https://example.com/landscape.mp4"],
      "media_dimensions":[{"width":1080,"height":1350},{"width":1920,"height":1080}]
      }
      """.utf8))
    XCTAssertEqual(post.feedFrameHeightToWidthRatio, 1.25, accuracy: 0.001)
    XCTAssertEqual(post.mediaHeightToWidthRatios[1], 0.5625, accuracy: 0.001)
    var first = CaptroMediaWriting(); first.text = "Only the first image"
    var blank = CaptroMediaWriting(); blank.text = "  \n "
    post.editorOverlays = [
      CaptroMediaWritingEnvelope(type: "media_writing", mediaIndex: 0, writing: first),
      CaptroMediaWritingEnvelope(type: "media_writing", mediaIndex: 1, writing: blank),
    ]
    XCTAssertEqual(post.mediaWriting(at: 0)?.text, "Only the first image")
    XCTAssertNil(post.mediaWriting(at: 1), "Whitespace must not draw an empty label")
  }

  func testFutureOverlayDoesNotBreakPostDecoding() throws {
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    let post = try decoder.decode(MIRAPost.self, from: Data("""
      {"id":"future","editor_overlays":[{"type":"media_writing","media_index":0,"writing":{"schema_version":99}}]}
      """.utf8))
    XCTAssertNil(post.mediaWriting(at: 0))
  }
  func testRotatedPhotoMetadataUsesDisplayedOrientationWithoutReencoding() async throws {
    let format = UIGraphicsImageRendererFormat(); format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20), format: format).image { context in
      UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
    }
    let bytes = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), [kCGImagePropertyOrientation: 6] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    let media = MIRAPickedMedia(data: bytes as Data, kind: .image, fileName: "rotated.jpg", mimeType: "image/jpeg")
    let dimension = await media.mediaDimension()
    XCTAssertEqual(dimension.originalWidth, 20)
    XCTAssertEqual(dimension.originalHeight, 40)
    XCTAssertEqual(dimension.sourceOrientation, 6)
    XCTAssertEqual(dimension.sourcePixelWidth, 40)
    XCTAssertEqual(dimension.sourcePixelHeight, 20)
    XCTAssertEqual(media.data, bytes as Data)
  }
  func testMediaWritingRoundTripPreservesOriginalBytesAndMetadata() throws {
    var writing = CaptroMediaWriting()
    writing.text = "FRIDAY NIGHT\nNYC"
    writing.sourceAspectRatio = 0.75
    let bytes = Data([1, 2, 3])
    var media = MIRAPickedMedia(data: bytes, kind: .image, fileName: "original.jpg", mimeType: "image/jpeg")
    media.mediaWriting = writing
    XCTAssertEqual(media.data, bytes)
    let saved = try JSONEncoder().encode(writing)
    XCTAssertEqual(try JSONDecoder().decode(CaptroMediaWriting.self, from: saved), writing)
    media.mediaWriting = nil
    XCTAssertEqual(media.data, bytes)
  }
  func testDraggingWritingToCornersIncludesBackingAndSurvivesEncoding() throws {
    for ratio: CGFloat in [9/16, 1, 16/9] {
      let size = CGSize(width: 360, height: 360 / ratio)
      var writing = CaptroMediaWriting.cover()
      writing.text = "NYC"
      writing.readability = true
      writing.sourceAspectRatio = ratio
      for sign: CGFloat in [-1, 1] {
        let moved = writing.moved(from: CGPoint(x: writing.x, y: writing.y),
          by: CGSize(width: sign * 1000, height: sign * 1000), in: size)
        let saved = try JSONDecoder().decode(CaptroMediaWriting.self, from: JSONEncoder().encode(moved))
        let box = saved.textRect(in: size, fill: true).insetBy(dx: -saved.backingInset, dy: -saved.backingInset)
        XCTAssertEqual(sign < 0 ? box.minX : box.maxX, sign < 0 ? 0 : size.width, accuracy: 0.01)
        XCTAssertEqual(sign < 0 ? box.minY : box.maxY, sign < 0 ? 0 : size.height, accuracy: 0.01)
      }
    }
  }

  func testMediaWritingCropAndFitUseSameSourceCoordinateTransform() {
    var writing = CaptroMediaWriting()
    writing.sourceAspectRatio = 0.5
    writing.text = "NYC"
    for width: CGFloat in [320, 390, 440] {
      let canvas = CGSize(width: width, height: width * 1.25)
      let crop = writing.sourceRect(in: canvas, fill: true)
      XCTAssertEqual(crop.width, width, accuracy: 0.01)
      XCTAssertEqual(crop.height, width * 2, accuracy: 0.01)
      let text = writing.textRect(in: canvas, fill: true)
      XCTAssertEqual(text.midY, crop.minY + crop.height * writing.y, accuracy: 0.01)
      let fit = writing.sourceRect(in: canvas, fill: false)
      XCTAssertEqual(fit.height, canvas.height, accuracy: 0.01)
      XCTAssertLessThan(fit.width, canvas.width)
    }
  }
  func testMediaWritingValidatesMeasuredLinesWithoutRewriting() {
    var writing = CaptroMediaWriting()
    writing.text = "FRIDAY NIGHT\nNYC"
    XCTAssertNil(writing.validationMessage)
    writing.text = String(repeating: "WORDS ", count: 13)
    writing.size = "large"
    XCTAssertNotNil(writing.validationMessage)
    XCTAssertEqual(writing.text.count, 78)
    writing.text = String(repeating: "a", count: 81)
    XCTAssertNotNil(writing.validationMessage)
  }
  func testHomePreservesSourceRatioAndOnlyFitsExtremeHeight() throws {
    for width: CGFloat in [320, 390, 440] {
      for format in MIRASupportedPostAspectRatio.allCases {
        let json: [String: Any] = ["format": format.rawValue,
          "original_width": 100, "original_height": 100]
        let dimensions = try JSONDecoder().decode(MIRAMediaDimension.self,
          from: JSONSerialization.data(withJSONObject: json))
        let ratio = try XCTUnwrap(dimensions.heightToWidthRatio)
        XCTAssertEqual(ratio, 1, accuracy: 0.001)
        for screenHeight: CGFloat in [568, 852, 956] {
          XCTAssertEqual(MIRAMediaSizing.mainFeedHeight(for: [], aspectRatios: [ratio],
            width: width, screenHeight: screenHeight), width, accuracy: 0.001)
        }
      }
    }
    XCTAssertEqual(MIRAMediaSizing.mainFeedHeight(for: [], aspectRatios: [16.0 / 9],
      width: 390, screenHeight: 852), 390 * 1.25, accuracy: 0.001)
  }


  func testSupportedRatiosIncludeWideLandscapeAndPreserveLegacyFormats() {
    XCTAssertEqual(MIRASupportedPostAspectRatio.allCases.map(\.rawValue), ["16:9", "4:3", "0.65:1", "4:5", "3:4", "1:1"])
    for ratio in MIRASupportedPostAspectRatio.allCases {
      XCTAssertEqual(MIRASupportedPostAspectRatio.nearest(width: ratio.feedWidth, height: ratio.feedHeight), ratio)
    }
  }

  func testHEICIsNotMistakenForVideoBecauseOfItsContainerHeader() {
    let heicHeader = Data([0, 0, 0, 24, 102, 116, 121, 112, 104, 101, 105, 99])
    XCTAssertEqual(pickedMediaKind(from: [.heic], fallbackData: heicHeader).0, .image)
    XCTAssertEqual(pickedMediaKind(from: [.movie], fallbackData: Data()).0, .video)
  }

  func testVideoReferencesDoNotIncludePosterImagesOrOrdinaryImageNames() {
    XCTAssertTrue("cfstream:abc123xyz".isVideoURL)
    XCTAssertTrue("https://videodelivery.net/abc123xyz/manifest/video.m3u8".isVideoURL)
    XCTAssertTrue("https://example.com/upload.MOV?token=test".isVideoURL)
    XCTAssertFalse("https://videodelivery.net/abc123xyz/thumbnails/thumbnail.jpg".isVideoURL)
    XCTAssertFalse("https://example.com/stream-in-the-woods.jpg".isVideoURL)
  }

  func testVideoSoundtrackUsesEditedVideoAndPlayableSourceDuration() throws {
    var song = try JSONDecoder().decode(MIRAAudiusTrack.self, from: Data(#"{"id":"song","duration":360}"#.utf8))
    song.playableSeconds = 300
    song.clipStart = 45
    song.fillsVideo = true
    let full = song.adjustedForPost(videoSeconds: 180)
    XCTAssertEqual(full.clipStart, 45)
    XCTAssertEqual(full.clipDuration, 180)
    let trimmed = full.adjustedForPost(videoSeconds: 80)
    XCTAssertEqual(trimmed.clipStart, 45)
    XCTAssertEqual(trimmed.clipDuration, 80)
    var shorter = full
    shorter.clipDuration = 19
    shorter.fillsVideo = false
    XCTAssertEqual(shorter.adjustedForPost(videoSeconds: 80).clipDuration, 19)
    XCTAssertEqual(shorter.adjustedForPost(videoSeconds: 7).clipDuration, 7)
    song.playableSeconds = 16
    let previewOnly = song.adjustedForPost(videoSeconds: 180)
    XCTAssertEqual(previewOnly.clipDuration, 16)
    XCTAssertEqual(previewOnly.clipStart, 0)
    XCTAssertEqual(full.adjustedForPost(videoSeconds: nil).clipDuration, 30)
    XCTAssertEqual(full.adjustedForPost(videoSeconds: nil).clipStart, 45)
    var oldDraft = shorter
    oldDraft.playableSeconds = nil
    let restored = oldDraft.adjustedForPost(videoSeconds: 180)
    XCTAssertEqual(restored.clipStart, 45)
    XCTAssertEqual(restored.clipDuration, 19)
    let data = try JSONEncoder().encode(shorter)
    XCTAssertEqual(try JSONDecoder().decode(MIRAAudiusTrack.self, from: data), shorter)
  }

  @MainActor
  func testClipEditorUsesActualMovieAndExportedTrimDurations() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let movieURL = directory.appendingPathComponent("picture.mov")
    try await repeatEncodedMovie(to: movieURL, seconds: 180)

    let input = MIRAPickedMedia(data: try Data(contentsOf: movieURL), kind: .video, fileName: "picture.mov",
      mimeType: "video/quicktime")
    let prepared = await input.preparedForPost()
    let measured = try XCTUnwrap(prepared.sourceDimension?.durationSeconds)
    XCTAssertEqual(measured, 180, accuracy: 0.04)
    var song = try JSONDecoder().decode(MIRAAudiusTrack.self, from: Data(#"{"id":"local-audio"}"#.utf8))
    let audioURL = directory.appendingPathComponent("song.caf")
    try writeTestSound(to: audioURL, seconds: 230)
    let audioAsset = AVURLAsset(url: audioURL)
    let sourceSeconds = try await audioAsset.load(.duration).seconds
    song.playableSeconds = Int(sourceSeconds)
    song.clipStart = 45
    let full = song.adjustedForPost(videoSeconds: Int(measured))
    XCTAssertEqual(full.clipStart, 45)
    XCTAssertEqual(full.clipDuration, 180)

    let exported = try await MIRANativeMediaEditorExporter.exportVideo(media: prepared,
      recipe: MIRANativeEditRecipe(mediaType: .video, trimStartSeconds: 10, trimEndSeconds: 90))
    let finalMedia = await exported.preparedForPost()
    let finalDuration = try XCTUnwrap(finalMedia.sourceDimension?.durationSeconds)
    XCTAssertEqual(finalDuration, 80, accuracy: 0.04)
    let trimmed = full.adjustedForPost(videoSeconds: Int(finalDuration))
    XCTAssertEqual(trimmed.clipStart, 45)
    XCTAssertEqual(trimmed.clipDuration, 80)
    song.clipStart = 226
    let remaining = song.adjustedForPost(videoSeconds: Int(finalDuration))
    XCTAssertEqual(remaining.clipStart, 226)
    XCTAssertEqual(remaining.clipDuration, 4)

    let outputURL = directory.appendingPathComponent("edited.mp4")
    try finalMedia.data.write(to: outputURL)
    // A clip with audible source material must still produce a picture-only preview.
    let editedAsset = AVURLAsset(url: outputURL)
    let withSourceAudio = AVMutableComposition()
    let editedVideoTracks = try await editedAsset.loadTracks(withMediaType: .video)
    let sourceAudioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
    let range = CMTimeRange(start: .zero, duration: CMTime(seconds: finalDuration, preferredTimescale: 600))
    for source in [try XCTUnwrap(editedVideoTracks.first), try XCTUnwrap(sourceAudioTracks.first)] {
      let target = try XCTUnwrap(withSourceAudio.addMutableTrack(withMediaType: source.mediaType,
        preferredTrackID: kCMPersistentTrackID_Invalid))
      try target.insertTimeRange(range, of: source, at: .zero)
    }
    let preview = try await CaptroVideoClipPreview.picture(from: withSourceAudio)
    let pictureDuration = try await preview.load(.duration).seconds
    let videoTracks = try await preview.loadTracks(withMediaType: .video)
    let audioTracks = try await preview.loadTracks(withMediaType: .audio)
    XCTAssertEqual(pictureDuration, finalDuration, accuracy: 0.04)
    XCTAssertEqual(videoTracks.count, 1)
    XCTAssertTrue(audioTracks.isEmpty)
  }

  private func repeatEncodedMovie(to url: URL, seconds: Int) async throws {
    // Reuse Captro's actual H.264 picker fixture. Test setup needs no camera or simulator encoder.
    let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("ValidationMedia/composer-clip.mp4")
    let fixture = Bundle(for: CaptroPostMediaTests.self).url(forResource: "composer-clip", withExtension: "mp4") ?? checkout
    let asset = AVURLAsset(url: fixture)
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let source = try XCTUnwrap(tracks.first)
    let range = try await source.load(.timeRange)
    XCTAssertGreaterThan(range.duration, .zero)
    guard range.duration > .zero else { throw MIRAAPIError.emptyResponse }
    let movie = AVMutableComposition()
    let picture = try XCTUnwrap(movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
    picture.preferredTransform = try await source.load(.preferredTransform)
    let end = CMTime(value: Int64(seconds), timescale: 1)
    var cursor = CMTime.zero
    while cursor < end {
      let span = CMTimeMinimum(range.duration, end - cursor)
      try picture.insertTimeRange(CMTimeRange(start: range.start, duration: span), of: source, at: cursor)
      cursor = cursor + span
    }
    let export = try XCTUnwrap(AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough))
    export.outputURL = url
    export.outputFileType = .mov
    await withCheckedContinuation { continuation in
      export.exportAsynchronously { continuation.resume() }
    }
    guard export.status == .completed else { throw export.error ?? MIRAAPIError.emptyResponse }
  }

  func testWaveformReflectsThePlayableAudio() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
    defer { try? FileManager.default.removeItem(at: url) }
    try writeTestSound(to: url, seconds: 4)
    let peaks = await CaptroSongWaveform.peaks(url: url, duration: 4, count: 4)
    XCTAssertEqual(peaks.count, 4)
    XCTAssertGreaterThan(peaks.first ?? 0, 0.9)
    XCTAssertLessThan(peaks.last ?? 1, 0.01)
  }

  private func writeTestSound(to url: URL, seconds: Int) throws {
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000))
    buffer.frameLength = buffer.frameCapacity
    let channel = try XCTUnwrap(buffer.floatChannelData?[0])
    for i in 0..<8_000 { channel[i] = Float(sin(Double(i) * .pi / 20.0)) * 0.8 }
    for second in 0..<seconds {
      if second == seconds / 2 { channel.update(repeating: 0, count: 8_000) }
      try file.write(from: buffer)
    }
  }

  func testThreeMinuteAllowanceIsScopedToHome() throws {
    let home = CaptroPostVideoLimits.homeMaxDurationSeconds
    XCTAssertNoThrow(try CaptroPostVideoLimits.validate(byteCount: 1000, duration: 180, maximum: home))
    XCTAssertThrowsError(try CaptroPostVideoLimits.validate(byteCount: 1000, duration: 180.1, maximum: home))
    XCTAssertThrowsError(try CaptroPostVideoLimits.validate(byteCount: 1000, duration: 180))
    XCTAssertThrowsError(try CaptroPostVideoLimits.validate(byteCount: 200_000_001, duration: 120, maximum: home))
  }

  func testVideoLimitsRejectInvalidFilesBeforeNetworkUpload() {
    XCTAssertNoThrow(try CaptroPostVideoLimits.validate(byteCount: 1_000, duration: 60))
    XCTAssertThrowsError(try CaptroPostVideoLimits.validate(byteCount: 200_000_001, duration: 10))
    for duration in [0, -1, 61, Double.nan, Double.infinity] {
      XCTAssertThrowsError(try CaptroPostVideoLimits.validate(byteCount: 1_000, duration: duration))
    }
  }

  func testFeedUploadKeepsPhotographAspectRatioWithoutCenterCrop() async throws {
    let size = CGSize(width: 2400, height: 1200)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let renderer = UIGraphicsImageRenderer(size: size, format: format)
    let image = renderer.image { _ in
      UIColor.red.setFill()
      UIRectFill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
      UIColor.blue.setFill()
      UIRectFill(CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height))
    }
    let source = try XCTUnwrap(image.jpegData(compressionQuality: 0.95))
    let uploader = MIRAMediaUploadService(api: MIRAAPIClient(), target: .feedPost)
    let preparedData = await uploader.prepareFeedImage(source)
    let prepared = try XCTUnwrap(preparedData)
    let output = try XCTUnwrap(UIImage(data: prepared))
    XCTAssertEqual(output.size.width, 2400, accuracy: 1)
    XCTAssertEqual(output.size.height, 1200, accuracy: 1)
    XCTAssertLessThan(prepared.count, 10_000_000)
  }

  func testPublishedImageMetadataRequestsAspectPreservation() async throws {
    let size = CGSize(width: 1920, height: 1080)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
      UIColor.white.setFill()
      UIRectFill(CGRect(origin: .zero, size: size))
    }
    let media = MIRAPickedMedia(
      data: try XCTUnwrap(image.jpegData(compressionQuality: 0.8)),
      kind: .image,
      fileName: "landscape.jpg",
      mimeType: "image/jpeg"
    )
    let dimension = await media.postMediaDimension()
    XCTAssertEqual(dimension.cropMode, "preserve_aspect")
    XCTAssertNil(dimension.format, "Source geometry is stored without forcing a preset crop format")
    XCTAssertEqual(dimension.originalAspectRatio ?? 0, 16.0 / 9, accuracy: 0.001)
  }

  func testTusVideoUploadSendsAlignedChunksAndChecksProviderOffset() async throws {
    TusUploadURLProtocol.reset()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [TusUploadURLProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let api = MIRAAPIClient(directUploadSession: session)
    let bytes = Data(repeating: 0x41, count: 5 * 1024 * 1024 + 16)
    let uploadURL = try XCTUnwrap(URL(string: "https://upload.videodelivery.net/test-tus"))

    try await api.uploadTusVideo(to: uploadURL, data: bytes)

    XCTAssertEqual(TusUploadURLProtocol.patchOffsets, [0, 5 * 1024 * 1024])
    XCTAssertEqual(TusUploadURLProtocol.headRequests, 1)
  }
}

private final class TusUploadURLProtocol: URLProtocol {
  private static let lock = NSLock()
  private static var offsets: [Int] = []
  private static var heads = 0

  static var patchOffsets: [Int] { lock.lock(); defer { lock.unlock() }; return offsets }
  static var headRequests: Int { lock.lock(); defer { lock.unlock() }; return heads }
  static func reset() { lock.lock(); defer { lock.unlock() }; offsets = []; heads = 0 }

  override class func canInit(with request: URLRequest) -> Bool {
    request.url?.host == "upload.videodelivery.net"
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let headers: [String: String]
    if request.httpMethod == "HEAD" {
      Self.lock.lock()
      Self.heads += 1
      Self.lock.unlock()
      headers = ["Upload-Offset": "0", "Upload-Length": "5242896"]
    } else {
      let offset = Int(request.value(forHTTPHeaderField: "Upload-Offset") ?? "") ?? -1
      Self.lock.lock()
      Self.offsets.append(offset)
      Self.lock.unlock()
      let next = offset == 0 ? 5 * 1024 * 1024 : 5 * 1024 * 1024 + 16
      headers = ["Upload-Offset": String(next)]
    }
    let response = HTTPURLResponse(
      url: request.url!, statusCode: request.httpMethod == "HEAD" ? 200 : 204,
      httpVersion: "HTTP/1.1", headerFields: headers
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
