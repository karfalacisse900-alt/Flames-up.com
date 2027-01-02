import XCTest
@testable import MIRANative

final class CaptroMediaGeometryTests: XCTestCase {
  private func framedPost(_ ratio: Double, title: String = "Opening", reversed: Bool = false) throws -> MIRAPost {
    let urls = reversed ? ["b", "a"] : ["a", "b"]
    let dimensions = urls.map { name in
      ["width": 1080, "height": 1920, "framing": ["version": 1,
        "source_aspect_ratio": 0.5625, "display_aspect_ratio": ratio,
        "crop_x": 0.5, "crop_y": name == "a" ? 0.2 : 0.8]] as [String: Any]
    }
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(MIRAPost.self, from: JSONSerialization.data(withJSONObject:
      ["id": "cached-framing", "title": title,
       "images": urls.map { "https://example.com/\($0).jpg?token=\(title)" }, "media_dimensions": dimensions]))
  }

  @MainActor
  func testDelayedDetailsRefreshPreservesOpeningGeometryButUpdatesContent() async throws {
    let opening = try framedPost(0.75)
    let fresh = try framedPost(16.0 / 9, title: "Refreshed")
    let model = PostDetailModel(post: opening, api: MIRAAPIClient())
    let started = expectation(description: "Details refresh started")
    var pending: CheckedContinuation<MIRAPost, Error>?
    model.testPostLoader = {
      try await withCheckedThrowingContinuation { pending = $0; started.fulfill() }
    }
    let refresh = Task { await model.refreshPost() }
    await fulfillment(of: [started], timeout: 3)
    let before = model.mediaSnapshot.geometry(post: model.post, index: 0)
    pending?.resume(returning: fresh)
    await refresh.value
    XCTAssertEqual(model.post.title, "Refreshed")
    XCTAssertEqual(model.mediaSnapshot.geometry(post: model.post, index: 0), before)
    XCTAssertEqual(before, opening.mediaGeometry(at: 0))
    // Deliberate edits are different from a background refresh.
    model.applyPostRecord(fresh)
    XCTAssertEqual(model.mediaSnapshot.geometry(post: model.post, index: 0).displayAspectRatio, 16.0 / 9)
  }

  func testSnapshotUsesMediaIdentityAcrossURLRefreshAndReordering() throws {
    let opening = try framedPost(0.75)
    let fresh = try framedPost(1, title: "NewToken", reversed: true)
    let snapshot = CaptroPostMediaSnapshot(post: opening)
    XCTAssertEqual(snapshot.geometry(post: fresh, index: 1), opening.mediaGeometry(at: 0))
    XCTAssertEqual(snapshot.geometry(post: fresh, index: 0), opening.mediaGeometry(at: 1))
  }

  func testOrientationSurvivesAPIDecodingAndDiskRoundTrip() throws {
    let data = Data("""
      {"width":1080,"height":1920,"source_orientation":6,"source_pixel_width":1920,"source_pixel_height":1080,"rotation_degrees":90}
      """.utf8)
    for strategy: JSONDecoder.KeyDecodingStrategy in [.useDefaultKeys, .convertFromSnakeCase] {
      let decoder = JSONDecoder(); decoder.keyDecodingStrategy = strategy
      let dimension = try decoder.decode(MIRAMediaDimension.self, from: data)
      let cached = try JSONDecoder().decode(MIRAMediaDimension.self, from: JSONEncoder().encode(dimension))
      XCTAssertEqual(cached.sourceOrientation, 6)
      XCTAssertEqual(cached.sourcePixelWidth, 1920)
      XCTAssertEqual(cached.sourcePixelHeight, 1080)
      XCTAssertEqual(cached.rotationDegrees, 90)
    }
  }

  func testLegacyNYPLFormatWinsOverUnrotatedSourceDimensions() throws {
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    let post = try decoder.decode(MIRAPost.self, from: Data("""
    {"id":"legacy-nypl","images":["https://example.com/library.jpg"],"media_dimensions":[
      {"width":4032,"height":3024,"original_width":4032,"original_height":3024,
       "display_aspect_ratio":0.75,"feed_aspect_ratio":0.75,"format":"3:4"}]}
    """.utf8))
    let geometry = post.mediaGeometry(at: 0)
    XCTAssertEqual(geometry.displayAspectRatio, 0.75)
    XCTAssertFalse(geometry.usesSourceCoordinates, "Do not double-crop an EXIF-oriented legacy image using untrusted source dimensions")
    let size = geometry.size(width: 390)
    XCTAssertEqual(geometry.sourceRect(in: size), CGRect(origin: .zero, size: size))
    XCTAssertEqual(size.height, 520)
  }
  func testSupportedFormatsAndTallUploadDefault() {
    for ratio in CaptroPostMediaGeometry.ratios {
      XCTAssertEqual(CaptroPostMediaGeometry.selectedRatio(for: ratio), ratio, accuracy: 0.00001)
    }
    XCTAssertEqual(CaptroPostMediaGeometry.selectedRatio(for: 9/16), 0.8)
    XCTAssertEqual(CaptroPostMediaGeometry.selectedRatio(for: .nan), 0.8)
  }
  func testSharedCropCompositionAtDifferentDisplayWidths() {
    for ratio in CaptroPostMediaGeometry.ratios {
      let geometry = CaptroPostMediaGeometry(sourceAspectRatio: 9/16, displayAspectRatio: ratio, cropY: 0.82)
      let reference = geometry.sourceRect(in: geometry.size(width: 390))
      for width: CGFloat in [160, 320, 430, 768] {
        let size = geometry.size(width: width)
        let rect = geometry.sourceRect(in: size)
        XCTAssertEqual(size.width / size.height, ratio, accuracy: 0.00001)
        XCTAssertEqual(rect.minY / width, reference.minY / 390, accuracy: 0.00001)
        XCTAssertEqual(rect.height / width, reference.height / 390, accuracy: 0.00001)
        XCTAssertGreaterThanOrEqual(rect.height + 0.001, size.height)
        XCTAssertGreaterThanOrEqual(rect.width + 0.001, size.width)
      }
    }
  }
  func testPersistedCropRoundTripAndStableMixedCarousel() throws {
    let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
    let post = try decoder.decode(MIRAPost.self, from: Data("""
    {"id":"geometry", "images":["https://example.com/a.jpg","https://example.com/b.mp4"],
    "media_dimensions":[
      {"width":1080,"height":1920,"framing":{"version":1,"source_aspect_ratio":0.5625,"display_aspect_ratio":0.8,"crop_x":0.5,"crop_y":0.9}},
      {"width":1920,"height":1080,"framing":{"version":1,"source_aspect_ratio":1.7777777777777777,"display_aspect_ratio":0.8,"crop_x":0.2,"crop_y":0.5}}
    ]}
    """.utf8))
    let saved = try JSONDecoder().decode(MIRAPost.self, from: JSONEncoder().encode(post))
    for index in 0...1 {
      XCTAssertEqual(post.mediaGeometry(at: index), saved.mediaGeometry(at: index))
      XCTAssertEqual(saved.mediaGeometry(at: index).displayAspectRatio, 0.8)
      XCTAssertEqual(saved.mediaGeometry(at: index).size(width: 390).height, 487.5)
    }
    XCTAssertEqual(saved.mediaGeometry(at: 0).cropY, 0.9)
    XCTAssertEqual(saved.mediaGeometry(at: 1).cropX, 0.2)
  }
  func testEveryMixedSlideFillsTheSameHomeAndDetailsFrame() throws {
    let post = try JSONDecoder().decode(MIRAPost.self, from: Data("""
      {"id":"mixed-crops","images":["https://example.com/a.jpg","https://example.com/b.mp4","https://example.com/c.jpg"],
       "mediaDimensions":[{"width":1080,"height":1350},{"width":1920,"height":1080},{"width":1080,"height":1080}]}
      """.utf8))
    let snapshot = CaptroPostMediaSnapshot(post: post)
    for index in 0..<3 {
      let home = post.mediaGeometry(at: index)
      let details = snapshot.geometry(post: post, index: index)
      XCTAssertEqual(home, details)
      for width: CGFloat in [320, 375, 430] {
        let bounds = CGRect(origin: .zero, size: home.size(width: width))
        let source = home.sourceRect(in: bounds.size)
        XCTAssertEqual(home.size(width: width), details.size(width: width))
        XCTAssertEqual(source.intersection(bounds), bounds,
          "Every slide covers the post frame; no new fit/contain bands inside a fixed crop")
      }
    }
  }
  func testMissingMetadataIsDeterministicNotDownloadDriven() throws {
    let post = try JSONDecoder().decode(MIRAPost.self, from: Data("{\"id\":\"legacy\",\"images\":[\"https://example.com/a.jpg\"]}".utf8))
    XCTAssertEqual(post.mediaGeometry(at: 0).displayAspectRatio, 0.8)
    XCTAssertEqual(post.feedFrameHeightToWidthRatio, 1.25)
  }

  func testHomeMapsLegacyOriginalPhotoToCompactAlbumWithoutChangingStoredCrop() throws {
    let post = try JSONDecoder().decode(MIRAPost.self, from: Data("""
      {"id":"old","images":["https://example.com/photo.jpg","https://example.com/clip.mp4"],"mediaDimensions":[
        {"width":1080,"height":1920,"framing":{"version":2,"sourceAspectRatio":0.5625,"displayAspectRatio":0.5625,"cropX":0.5,"cropY":0.98}},
        {"width":1920,"height":1080,"framing":{"version":1,"sourceAspectRatio":1.7777778,"displayAspectRatio":1,"cropX":0.03,"cropY":0.5}}]}
      """.utf8))
    for index in 0..<2 {
      let frame = post.homeMediaGeometry(at: index)
      XCTAssertEqual(frame.displayAspectRatio, 0.8)
      XCTAssertEqual(frame.size(width: 400).height, 500)
    }
    let photo = post.homeMediaGeometry(at: 0)
    let photoViewport = photo.viewport(in: photo.size(width: 400), isVideo: false)
    XCTAssertEqual(photo.version, 2)
    XCTAssertEqual(photoViewport.width, 281.25, accuracy: 0.01)
    XCTAssertEqual(photoViewport.height, 500)
    XCTAssertEqual(photo.sourceRect(in: photoViewport), CGRect(origin: .zero, size: photoViewport))
    let video = post.homeMediaGeometry(at: 1)
    let videoSize = video.size(width: 400)
    XCTAssertEqual(video.viewport(in: videoSize, isVideo: true), videoSize)
    XCTAssertTrue(video.sourceRect(in: videoSize).contains(CGRect(origin: .zero, size: videoSize)))
    XCTAssertEqual(post.homeMediaGeometry(at: 0).cropY, 0.98)
    XCTAssertEqual(post.homeMediaGeometry(at: 1).cropX, 0.03)
    XCTAssertEqual(post.mediaGeometry(at: 0).displayAspectRatio, 0.5625)
  }
  func testWholePhotoFitsSupportedAlbumFrameAcrossSourceRatios() {
    for sourceRatio in [16.0 / 9, 9.0 / 16, 1, 0.75, 0.8] {
      let photo = CaptroPostMediaGeometry.photo(sourceAspectRatio: sourceRatio).homeFrame(albumRatio: 0.8)
      XCTAssertEqual(photo.version, 2)
      for width: CGFloat in [320, 390, 430] {
        let rendered = photo.renderedSize(width: width, isVideo: false)
        XCTAssertEqual(rendered.width, width)
        XCTAssertEqual(Double(rendered.height), Double(width) / sourceRatio, accuracy: 0.001)
        XCTAssertEqual(photo.viewport(in: rendered, isVideo: false), rendered)
        let frame = photo.size(width: width)
        let visible = photo.viewport(in: frame, isVideo: false)
        XCTAssertLessThanOrEqual(visible.width, frame.width + 0.001)
        XCTAssertLessThanOrEqual(visible.height, frame.height + 0.001)
        XCTAssertEqual(Double(visible.width / visible.height), sourceRatio, accuracy: 0.00001)
        XCTAssertEqual(photo.sourceRect(in: visible), CGRect(origin: .zero, size: visible))
      }
    }
    var intentionalCrop = CaptroPostMediaGeometry.photo(sourceAspectRatio: 16.0 / 9)
    intentionalCrop.version = 1
    let frame = intentionalCrop.homeFrame(albumRatio: 0.8).size(width: 390)
    XCTAssertEqual(intentionalCrop.homeFrame(albumRatio: 0.8).renderedSize(width: 390, isVideo: false), frame)
    XCTAssertEqual(intentionalCrop.viewport(in: frame, isVideo: false), frame)
    XCTAssertGreaterThan(intentionalCrop.sourceRect(in: frame).width, frame.width)
  }
  func testMixedCarouselPrecomputesEachPhotoHeightFromItsOwnMetadata() throws {
    let post = try JSONDecoder().decode(MIRAPost.self, from: Data("""
      {"id":"mixed-full-photos","images":["https://example.com/tall.jpg","https://example.com/wide.jpg","https://example.com/video.mp4"],
       "mediaTypes":["image","image","video"],"mediaDimensions":[
         {"width":1080,"height":1920,"framing":{"version":2,"sourceAspectRatio":0.5625,"displayAspectRatio":0.5625,"cropX":0.5,"cropY":0.5}},
         {"width":1920,"height":1080,"framing":{"version":2,"sourceAspectRatio":1.7777777777777777,"displayAspectRatio":1.7777777777777777,"cropX":0.5,"cropY":0.5}},
         {"width":1920,"height":1080,"framing":{"version":1,"sourceAspectRatio":1.7777777777777777,"displayAspectRatio":0.8,"cropX":0.5,"cropY":0.5}}]}
      """.utf8))
    let width: CGFloat = 390
    XCTAssertEqual(post.homeMediaSize(at: 0, width: width).height, 693.333, accuracy: 0.01)
    XCTAssertEqual(post.homeMediaSize(at: 1, width: width).height, 219.375, accuracy: 0.01)
    XCTAssertEqual(post.homeMediaSize(at: 2, width: width).height, 487.5, accuracy: 0.01)
    let snapshot = CaptroPostMediaSnapshot(post: post)
    for index in 0..<3 {
      let detail = snapshot.geometry(post: post, index: index)
        .renderedSize(width: width, isVideo: index == 2)
      XCTAssertEqual(detail, post.homeMediaSize(at: index, width: width))
    }
  }

  func testSingleMediaIdentityMatchesExistingCanonicalIDs() throws {
    let post = try framedPost(0.8)
    for index in post.feedMediaURLs.indices {
      XCTAssertEqual(post.mediaIdentity(at: index), post.feedMediaIdentities[index])
    }
    XCTAssertNil(post.mediaIdentity(at: -1))
    XCTAssertNil(post.mediaIdentity(at: 2))
    let refreshed = try framedPost(0.8, title: "DifferentSignedToken")
    XCTAssertEqual(post.mediaIdentity(at: 0), refreshed.mediaIdentity(at: 0))
  }

  func testWritingLookupIgnoresAbsentBlankAndUnsupportedOverlays() throws {
    var post = try framedPost(0.8)
    let geometry = post.mediaGeometry(at: 0)
    XCTAssertNil(post.mediaWriting(at: 0))
    post.editorOverlays = []
    XCTAssertNil(post.mediaWriting(at: 0))
    var writing = CaptroMediaWriting.cover(); writing.text = " \n "
    post.editorOverlays = [.init(type: "media_writing", mediaIndex: 0, writing: writing)]
    XCTAssertNil(post.mediaWriting(at: 0))
    writing.text = "FUTURE"; writing.schemaVersion = 999
    post.editorOverlays = [.init(type: "media_writing", mediaIndex: 0, writing: writing)]
    XCTAssertNil(post.mediaWriting(at: 0))
    writing.schemaVersion = 2
    post.editorOverlays = [.init(type: "unrelated_effect", mediaIndex: 0, writing: writing)]
    XCTAssertNil(post.mediaWriting(at: 0))
    XCTAssertEqual(post.mediaGeometry(at: 0), geometry)
  }

  func testWritingBindingPreservesMediaOwnershipAfterReorder() throws {
    var post = try framedPost(0.8)
    var writing = CaptroMediaWriting.cover(); writing.text = "FIRST PHOTO"
    post.editorOverlays = [.init(type: "media_writing", mediaIndex: 0, writing: writing)]
    XCTAssertEqual(post.mediaWriting(at: 0), writing)
    XCTAssertNil(post.mediaWriting(at: 1))
    let bound = post.bindingWritingIdentities()
    XCTAssertEqual(bound.editorOverlays?.first?.mediaId, post.mediaIdentity(at: 0))
    XCTAssertEqual(bound.bindingWritingIdentities().editorOverlays, bound.editorOverlays)
    var reordered = try framedPost(0.8, title: "NewToken", reversed: true)
    reordered.editorOverlays = bound.editorOverlays
    XCTAssertNil(reordered.mediaWriting(at: 0), "A stale positional index must not override stable media ownership")
    XCTAssertEqual(reordered.mediaWriting(at: 1), writing)
  }

  func testOptimizedWritingLookupMatchesPreviousSelectionRules() throws {
    var post = try framedPost(0.8)
    var first = CaptroMediaWriting.cover(); first.text = "FIRST"
    var second = first; second.text = "SECOND"
    var bound = CaptroMediaWritingEnvelope(type: "media_writing", mediaIndex: 0, writing: second)
    bound.mediaId = post.mediaIdentity(at: 1)
    let legacy = CaptroMediaWritingEnvelope(type: "media_writing", mediaIndex: 0, writing: first)
    var invalid = first; invalid.schemaVersion = 999
    post.editorOverlays = [.init(type: "media_writing", mediaIndex: 0, writing: invalid), bound, legacy]
    for index in -1...3 {
      // Reference the pre-optimization selection rules, including first-match
      // precedence and legacy index fallback. Only redundant hashing changes.
      let ids = post.feedMediaIdentities
      let identity = ids.indices.contains(index) ? ids[index] : nil
      let expected = post.editorOverlays?.first {
        $0.type == "media_writing" && [1, 2].contains($0.writing?.schemaVersion ?? 0) &&
        ($0.mediaId.map { $0 == identity } ?? ($0.mediaIndex == index)) &&
        $0.writing?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
      }?.writing
      XCTAssertEqual(post.mediaWriting(at: index), expected)
    }
  }
}
