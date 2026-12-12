import XCTest

final class StampRefinementTests: XCTestCase {
  private let ids = ["13dbab96-958b-4408-8d57-c4b92f4090b1", "9c35e9fe-3537-45b9-844d-9399abe47445",
    "7ff613af-f80a-474a-85cc-b159bbcf6a79", "4037e860-4c23-48de-8328-de2219eb54d2",
    "ecbb00c1-f3f3-4d51-9fd8-dca889f9352a"]

  func testBeforePublicStampExamples() { publicExamples(baseline: true) }
  func testPublicStampExamples() { publicExamples(baseline: false) }

  private func publicExamples(baseline: Bool) {
    let app = launch(["--captro-public-feed-test", "--captro-public-posts=\(ids.joined(separator: ","))"])
    let stream = app.scrollViews["home.post.stream"]
    XCTAssertTrue(stream.waitForExistence(timeout: 30))
    for (index, id) in ids.enumerated() {
      let page = app.otherElements["home.post.page.\(id)"]
      reveal(page, stream: stream, app: app)
      XCTAssertTrue(page.exists)
      if !baseline {
        let stamp = page.otherElements["home.post.stamp"].firstMatch
        let media = page.descendants(matching: .any).matching(identifier: "home.post.media").firstMatch
        XCTAssertTrue(stamp.exists)
        XCTAssertLessThanOrEqual(stamp.frame.width / media.frame.width, stamp.frame.minY >= media.frame.maxY ? 0.91 : 0.71)
        XCTAssertEqual(stamp.frame.minX, min(22, media.frame.width * 0.054), accuracy: 1)
        if stamp.frame.minY < media.frame.maxY {
          XCTAssertGreaterThan(media.frame.maxX - stamp.frame.maxX, media.frame.width * 0.20)
        }
        XCTAssertFalse(page.buttons["home.post.stamp.expand"].exists)
        XCTAssertFalse(page.staticTexts["New York, United States"].exists)
        XCTAssertLessThanOrEqual(stamp.frame.height, 72, "Home summaries have a compact measured budget")
      }
      capture(app, "\(baseline ? "before" : "after")-stamp-\(index)")
      if !baseline && index == 2 {
        let media = page.descendants(matching: .any).matching(identifier: "home.post.media").firstMatch
        let height = page.frame.height
        media.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.12))
          .press(forDuration: 0.05, thenDragTo: media.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.12)))
        XCTAssertTrue(page.staticTexts["Photo 2 of 10"].waitForExistence(timeout: 5))
        XCTAssertEqual(page.frame.height, height, accuracy: 1)
        capture(app, "after-compact-carousel")
      }
    }
  }

  func testLegacyCaptionIsBoundedWithoutMoreAndVideoControlsRemainUsable() {
    let app = launch(["--captro-visual-size=threefour", "--captro-visual-long-text", "--captro-visual-pager", "--captro-visual-video"])
    let stream = app.scrollViews["home.post.stream"]
    XCTAssertTrue(stream.waitForExistence(timeout: 60))
    let page = app.otherElements["home.post.page.full-bleed-threefour-0"]
    let media = page.descendants(matching: .any).matching(identifier: "home.post.media").firstMatch
    let stamp = page.otherElements["home.post.stamp"].firstMatch
    XCTAssertTrue(stamp.waitForExistence(timeout: 10))
    let beforeMedia = media.frame
    let beforeHeight = page.frame.height
    XCTAssertLessThanOrEqual(stamp.frame.height, 72)
    XCTAssertFalse(page.buttons["home.post.stamp.expand"].exists)
    XCTAssertFalse(page.buttons["home.post.stamp.collapse"].exists)
    for label in ["More", "Read more", "See more", "Moment", "Place"] {
      XCTAssertFalse(page.staticTexts[label].exists)
    }
    capture(app, "legacy-caption-bounded-no-more")
    XCTAssertEqual(media.frame.height, beforeMedia.height, accuracy: 1)
    XCTAssertEqual(media.frame.minY, beforeMedia.minY, accuracy: 2)
    XCTAssertEqual(page.frame.height, beforeMedia.height, accuracy: 1)
    XCTAssertLessThan(stamp.frame.maxY, media.frame.maxY)
    let pause = page.buttons["Pause video"].firstMatch
    XCTAssertTrue(pause.isHittable, "Stamp must not cover playback controls")
    pause.tap()
    XCTAssertTrue(page.buttons["Play video"].firstMatch.waitForExistence(timeout: 3))
    let next = app.otherElements["home.post.page.full-bleed-threefour-1"]
    if next.exists { XCTAssertGreaterThanOrEqual(next.frame.minY, stamp.frame.maxY + 11) }
    stream.swipeUp(velocity: .slow)
    stream.swipeDown(velocity: .slow)
    reveal(page, stream: stream, app: app)
    XCTAssertEqual(page.frame.height, beforeHeight, accuracy: 2)
    // The compact post label still opens Details.
    reveal(page, stream: stream, app: app)
    page.buttons["captro.editorialCard"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5))
  }

  func testContentBudgetsAndUsefulMetadata() {
    let app = launch(["--captro-visual-size=fourfive", "--captro-stamp-budget-test"])
    let stream = app.scrollViews["home.post.stream"]
    XCTAssertTrue(stream.waitForExistence(timeout: 30))
    var shortHeight: CGFloat = 0
    for index in 0..<10 {
      let page = app.otherElements["home.post.page.stamp-budget-\(index)"]
      reveal(page, stream: stream, app: app)
      let stamp = page.otherElements["home.post.stamp"].firstMatch
      let media = page.descendants(matching: .any).matching(identifier: "home.post.media").firstMatch
      XCTAssertTrue(stamp.exists)
      XCTAssertLessThanOrEqual(stamp.frame.width / media.frame.width, 0.71)
      XCTAssertLessThanOrEqual(stamp.frame.height, 72)
      let open = stamp.buttons["captro.editorialCard"].firstMatch
      XCTAssertTrue(open.label.contains("@test_creator"))
      XCTAssertFalse(page.staticTexts["New York, United States"].exists)
      XCTAssertFalse(page.buttons["home.post.stamp.expand"].exists)
      if index == 0 { shortHeight = stamp.frame.height }
      if index == 2 { XCTAssertEqual(stamp.frame.height, shortHeight, accuracy: 1) }
      if index == 5 { XCTAssertFalse(open.label.contains("721 SAVES")) }
      if index == 6 { XCTAssertFalse(open.label.contains("0 MEMBERS")) }
      if index == 9 { XCTAssertTrue(open.label.contains("Only a caption and its creator.")) }
      capture(app, "stamp-budget-\(index)")
    }
  }

  func testLargeTextStampAndShortCaption() {
    let app = launch(["--captro-visual-size=fourfive", "--captro-quality-large-text", "--captro-quality-dark"])
    let media = app.descendants(matching: .any).matching(identifier: "home.post.media").firstMatch
    XCTAssertTrue(media.waitForExistence(timeout: 15))
    let stamp = app.otherElements["home.post.stamp"].firstMatch
    XCTAssertLessThanOrEqual(stamp.frame.width / media.frame.width, 0.91)
    XCTAssertGreaterThanOrEqual(stamp.frame.minY, media.frame.maxY)
    XCTAssertGreaterThanOrEqual(stamp.frame.minX, 16)
    XCTAssertLessThanOrEqual(stamp.frame.maxX, media.frame.maxX - 15)
    capture(app, "stamp-accessibility-dark")
  }

  private func launch(_ args: [String]) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["--captro-home-feed-visual-test"] + args
    app.launch(); return app
  }
  private func reveal(_ page: XCUIElement, stream: XCUIElement, app: XCUIApplication) {
    for _ in 0..<12 {
      let target = stream.frame.minY + 8
      if page.exists && page.frame.minY >= target - 12 && page.frame.minY < target + 30 { return }
      let delta = page.exists ? min(300, max(-300, page.frame.minY - target)) : 280
      if abs(delta) < 2 { return }
      let origin = app.coordinate(withNormalizedOffset: .zero)
      let start = stream.frame.minY + min(400, stream.frame.height * 0.65)
      origin.withOffset(CGVector(dx: app.frame.midX, dy: start))
        .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: app.frame.midX, dy: start - delta)),
          withVelocity: .slow, thenHoldForDuration: 0.3)
      if page.exists && page.frame.minY >= stream.frame.minY && page.frame.maxY < app.tabBars.firstMatch.frame.minY { return }
    }
  }
  private func capture(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
  }
}
