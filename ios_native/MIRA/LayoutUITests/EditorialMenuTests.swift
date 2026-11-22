import XCTest

final class EditorialMenuTests: XCTestCase {
  func testHomeHeaderKeepsComposerAndStoryRail() {
    let app = XCUIApplication()
    app.launchArguments = ["--captro-design-quality-test", "--captro-tea-review"]
    app.launch()
    XCTAssertTrue(app.buttons["home.create.post"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.tabBars.buttons["Notes"].exists)
    XCTAssertFalse(app.buttons["home.feed.selector"].exists)
    XCTAssertTrue(app.scrollViews["home.story.rail"].exists)
    capture(app, "home-header-without-selector")
  }

  func testComposerMenusAreCompactAndChoicesCommitImmediately() {
    let app = XCUIApplication()
    app.launchArguments = ["--captro-design-quality-test", "--captro-quality-composer"]
    app.launch()
    XCTAssertTrue(app.buttons["composer.audience"].waitForExistence(timeout: 15))
    app.buttons["composer.audience"].tap()
    XCTAssertTrue(app.buttons["Only me"].waitForExistence(timeout: 5))
    capture(app, "editorial-create-audience")
    app.buttons["Only me"].tap()
    XCTAssertTrue(app.buttons["composer.audience"].label.contains("Only me"))
    XCTAssertTrue(app.buttons["composer.gallery"].exists)

  }

  private func capture(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
