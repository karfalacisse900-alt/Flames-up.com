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
    let second = app.descendants(matching: .any).matching(identifier: "home.post.page.239fc311-20e6-4100-9000-000000000011").firstMatch
    func capture(_ name: String) {
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    capture("01-share-photos-and-videos")
    app.tabBars.buttons["Notes"].tap()
    let row = app.buttons["tea.conversation.239fc311-20e6-4100-9000-000000000020"]
    XCTAssertTrue(row.waitForExistence(timeout: 20))
    XCTAssertFalse(app.buttons["Activities by city"].exists)
    row.tap()
    let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "extra pencils")).firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 15))
    capture("03-see-whos-interested")
    app.buttons["tea.detail.back"].tap()
    app.tabBars.buttons["Home"].tap()
    for _ in 0..<4 {
      if second.exists, second.frame.minY < app.frame.height * 0.21 { break }
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.77))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.33))
      start.press(forDuration: 0.06, thenDragTo: end)
    }
    XCTAssertTrue(second.exists)
    capture("02-feed-alternate")
    let stamp = second.buttons["captro.editorialCard"].firstMatch
    if stamp.isHittable {
      stamp.tap()
      let detail = app.descendants(matching: .any).matching(identifier: "post.detail.media").firstMatch
      XCTAssertTrue(detail.waitForExistence(timeout: 10))
    }
    capture("02-show-what-you-make")
  }
}
