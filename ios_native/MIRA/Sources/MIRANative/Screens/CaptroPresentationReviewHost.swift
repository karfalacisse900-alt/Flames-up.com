#if DEBUG
import SwiftUI
import ImageIO

/// Native-screen review fixtures only. No production records or payments are
/// created. The simulator workflow supplies a photograph in Documents.
enum CaptroPresentationReviewFixture {
  static var kind: String {
    ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--review-kind=") }?
      .components(separatedBy: "=").last ?? "general"
  }
  static var mediaURL: String {
    if ProcessInfo.processInfo.arguments.contains("--captro-image-recovery-review") { return CaptroImageRecoveryFixtureProtocol.mediaURL }
    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("presentation-photo.jpg")
    if !FileManager.default.fileExists(atPath: url.path) {
      let sample = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 320)).jpegData(withCompressionQuality: 0.85) { ctx in
        UIColor.systemTeal.setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 320))
        UIColor.darkGray.setFill()
        ctx.fill(CGRect(x: 40, y: 80, width: 160, height: 160))
      }
      try? sample.write(to: url, options: .atomic)
    }
    return url.absoluteString
  }
  static let dimensions: [String: Int] = {
    if ProcessInfo.processInfo.arguments.contains("--captro-image-recovery-review") { return ["width": 16, "height": 20] }
    guard let url = URL(string: mediaURL),
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int else {
      preconditionFailure("Review photograph must be installed before launching")
    }
    let rotated = [5, 6, 7, 8].contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
    return ["width": rotated ? height : width, "height": rotated ? width : height]
  }()
  static var postRecord: [String: Any] {
    var value: [String: Any] = [
      "id": "review-post", "userId": "review-author", "userUsername": "captro_test",
      "postType": kind, "title": kind == "general" ? "" : "Neighborhood \(kind.capitalized)",
      "caption": "An afternoon around the neighborhood. Full captions remain readable here, with room for the details that matter.",
      "displayCity": "New York", "createdAt": "2026-10-12T14:00:00Z",
      "image": mediaURL, "images": [mediaURL], "feedMediaUrls": [mediaURL],
      "mediaDimensions": [dimensions],
      "likesCount": 12, "commentsCount": 0,
      "response": ["type": "yes_no", "options": ["Yes", "No"], "counts": ["Yes": 2], "totalCount": 2]
    ]
    if ProcessInfo.processInfo.arguments.contains("--review-server-fallback") {
      value["mediaFallbackUrls"] = [CaptroImageRecoveryFixtureProtocol.fallbackURL]
    }
    if ProcessInfo.processInfo.arguments.contains("--review-empty") {
      value["title"] = ""; value["caption"] = "  \n "
    }
    if ProcessInfo.processInfo.arguments.contains("--review-carousel") {
      let second = URL(string: mediaURL)!.deletingLastPathComponent().appendingPathComponent("presentation-photo-2.jpg").absoluteString
      value["images"] = [mediaURL, second]; value["feedMediaUrls"] = [mediaURL, second]
      value["mediaDimensions"] = [dimensions, dimensions]
    }
    if ProcessInfo.processInfo.arguments.contains("--review-video") {
      let video = URL(string: mediaURL)!.deletingLastPathComponent().appendingPathComponent("presentation-video.mp4").absoluteString
      value["image"] = video; value["images"] = [video]; value["feedMediaUrls"] = [video]
      value["mediaDimensions"] = [["width": 480, "height": 640]]
    }
    if let commerce = commerceRecord { value["detail"] = ["commerce": commerce] }
    return value
  }
  static var commerceRecord: [String: Any]? {
    let fulfillment = ["club": "membership", "group": "group_access", "meetup": "attendance",
      "event": "ticket", "party": "ticket", "ticket": "ticket", "booking": "reservation",
      "deal": "redemption", "local_offer": "redemption"]
    guard let delivery = fulfillment[kind] else { return nil }
    let paid = ProcessInfo.processInfo.arguments.contains("--review-paid")
    var value: [String: Any] = [
      "id": "review-commerce", "postId": "review-post",
      "contentType": kind == "local_offer" ? "offer" : kind,
      "fulfillmentType": delivery, "paymentModel": paid ? "paid" : "free",
      "commerceClass": "physical", "title": "Neighborhood \(kind.capitalized)",
      "description": "Test stamp terms. Access is granted only after server confirmation.",
      "locationName": "Manhattan", "joinedCount": 0, "refundPolicy": "",
      "approvalRequired": false, "passRequired": delivery == "ticket",
      "status": "active", "audience": "anyone",
      "prices": [["id": "review-price", "label": "Standard", "unitAmount": paid ? 1500 : 0,
        "currency": "USD", "billingPeriod": "one_time", "active": true]]
    ]
    if ProcessInfo.processInfo.arguments.contains("--review-unavailable") { value["status"] = "expired" }
    if ProcessInfo.processInfo.arguments.contains("--review-joined") {
      value["viewerStatus"] = "active"
      value["viewerDestinationId"] = "review-group"
    }
    return value
  }
  static var post: MIRAPost {
    try! JSONDecoder().decode(MIRAPost.self, from: JSONSerialization.data(withJSONObject: postRecord))
  }
  static var group: MIRAStoryGroup {
    let authorID = ProcessInfo.processInfo.arguments.contains("--review-own-story") ? "composer-ui-test" : "review-author"
    var story: [String: Any] = [
      "id": "review-story", "userId": authorID, "image": mediaURL,
      "createdAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600)),
      "expiresAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(3_600)),
      "locationName": "Manhattan",
      "content": "A quiet afternoon", "likesCount": 0, "likedByMe": false
    ]
    if kind != "general" {
      story["linkedItem"] = ["type": kind, "id": "review-attachment",
        "postId": "review-post", "title": "Neighborhood \(kind.capitalized)"]
    }
    var stories = [story]
    if ProcessInfo.processInfo.arguments.contains("--review-story-cuts") {
      var second = story
      second["id"] = "second-review-story"
      second["content"] = "Second frame"
      stories.append(second)
    }
    return try! JSONDecoder().decode(MIRAStoryGroup.self, from: JSONSerialization.data(withJSONObject: [
      "userId": authorID, "userFullName": "Test Creator", "userUsername": "captro_test", "statuses": stories
    ]))
  }
}

struct CaptroPresentationReviewHost: View {
  @State private var showsStory = false
  private let api = CaptroComposerTestAPI.make()
  private var reviewTextSize: DynamicTypeSize {
    ProcessInfo.processInfo.arguments.contains("--captro-quality-large-text") ? .accessibility2 : .large
  }
  var body: some View {
    NavigationStack {
      VStack(spacing: 24) {
        Text("Native UI review · test content").font(.headline)
        NavigationLink("Open Details") {
          PostDetailNativeView(post: CaptroPresentationReviewFixture.post, api: api)
            .environment(\.dynamicTypeSize, reviewTextSize)
        }
        Button("Open Story") { showsStory = true }
      }
      .fullScreenCover(isPresented: $showsStory) {
        StoryViewerNativeView(group: CaptroPresentationReviewFixture.group,
          allGroups: [CaptroPresentationReviewFixture.group], api: api,
          onClose: { showsStory = false }, onReportStory: { _ in })
          .environment(\.dynamicTypeSize, reviewTextSize)
      }
    }
  }
}
#endif
