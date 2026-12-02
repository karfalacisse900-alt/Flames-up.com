import XCTest
import UIKit
@testable import MIRANative

@MainActor final class CaptroAvatarAndHomeTests: XCTestCase {
  func testAllSuppliedAvatarsRenderAndOriginalRestores() throws {
    XCTAssertEqual(CaptroAvatarArtwork.names.count, 20)
    for name in CaptroAvatarArtwork.names {
      let choice = CaptroAvatarChoice(name: name)
      let original = try XCTUnwrap(CaptroAvatarArtwork.image(choice))
      XCTAssertEqual(original.size, CGSize(width: 512, height: 512))
      let colored = try XCTUnwrap(CaptroAvatarArtwork.image(CaptroAvatarChoice(name: name, background: 2)))
      XCTAssertEqual(colored.size, original.size)
      XCTAssertNotEqual(colored.pngData(), original.pngData())
      XCTAssertEqual(CaptroAvatarArtwork.image(choice)?.pngData(), original.pngData())
    }
  }

  func testHomeDetailsNeverRequestComments() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [HomeCommentsForbiddenProtocol.self]
    HomeCommentsForbiddenProtocol.requests = 0
    let api = MIRAAPIClient(baseURL: URL(string: "https://localhost:9443")!, sessionProvider: StaticSessionProvider(token: "fixture"), session: URLSession(configuration: config))
    let post = try JSONDecoder().decode(MIRAPost.self, from: Data(#"{"id":"home-post","post_type":"general","visibility":"public"}"#.utf8))
    let model = PostDetailModel(post: post, api: api, commentsEnabled: false)
    await model.loadComments()
    XCTAssertFalse(model.commentsEnabled)
    XCTAssertTrue(model.comments.isEmpty)
    XCTAssertFalse(model.isLoadingComments)
    XCTAssertEqual(HomeCommentsForbiddenProtocol.requests, 0)
    XCTAssertTrue(PostDetailModel(post: post, api: api).commentsEnabled)
  }
}

private final class HomeCommentsForbiddenProtocol: URLProtocol {
  static var requests = 0
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    Self.requests += 1
    client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
  }
  override func stopLoading() {}
}
