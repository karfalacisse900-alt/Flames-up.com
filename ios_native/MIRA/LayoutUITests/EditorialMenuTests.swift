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
    let intent = app.buttons["composer.intent"]
    XCTAssertTrue(intent.waitForExistence(timeout: 15))
    intent.tap()
    XCTAssertTrue(app.buttons["Want to"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Cover"].exists)
    capture(app, "editorial-create-intent")
    app.buttons["Looking for"].tap()
    XCTAssertTrue(intent.label.contains("is looking for"))
    app.buttons["composer.audience"].tap()
    XCTAssertTrue(app.buttons["Only me"].waitForExistence(timeout: 5))
    capture(app, "editorial-create-audience")
    app.buttons["Only me"].tap()
    XCTAssertTrue(app.buttons["composer.audience"].label.contains("Only me"))
    app.buttons["composer.add"].tap()
    XCTAssertTrue(app.buttons["Photos & videos"].waitForExistence(timeout: 5))
    capture(app, "editorial-create-add")
  }

  private func capture(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
