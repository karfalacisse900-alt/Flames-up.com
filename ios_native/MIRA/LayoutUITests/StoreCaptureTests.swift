import XCTest

final class StoreCaptureTests: XCTestCase {
  func testListingImages() throws {
    let app = XCUIApplication()
    app.launch()
    let guest = app.buttons["welcome.guest"]
    XCTAssertTrue(guest.waitForExistence(timeout: 20))
    guest.tap()
    let first = app.descendants(matching: .any).matching(identifier: "home.post.page.239fc311-20e6-4100-9000-000000000010").firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 25))
    func capture(_ name: String) {
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    app.tabBars.buttons["Notes"].tap()
    let row = app.buttons["tea.conversation.239fc311-20e6-4100-9000-000000000020"]
    XCTAssertTrue(row.waitForExistence(timeout: 25))
    XCTAssertFalse(app.buttons["Activities by city"].exists)
    capture("04-notes-feed")

    app.tabBars.buttons["Home"].tap()
    app.buttons["home.create.post"].tap()
    let editor = app.textViews["composer.writing"]
    XCTAssertTrue(editor.waitForExistence(timeout: 12))
    editor.tap()
    if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
    editor.typeText("Trying out the colors for my next print.")
    app.buttons["composer.gallery"].tap()
    let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'")).firstMatch
    XCTAssertTrue(photo.waitForExistence(timeout: 15))
    let origin = app.frame.origin
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: photo.frame.midX - origin.x, dy: photo.frame.midY - origin.y)).tap()
    let add = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Add' OR label == 'Done'")).firstMatch
    XCTAssertTrue(add.wait(for: \.isEnabled, toEqual: true, timeout: 8))
    add.tap()
    XCTAssertTrue(app.buttons["composer.edit"].wait(for: \.isEnabled, toEqual: true, timeout: 20))
    XCTAssertTrue(app.buttons["composer.create"].isEnabled)
    capture("02-create-post")
  }
}
