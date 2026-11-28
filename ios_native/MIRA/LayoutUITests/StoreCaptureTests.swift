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
      self.add(attachment)
    }
    capture("legacy-portrait-home")
    app.scrollViews["home.post.stream"].swipeUp()
    capture("saved-edge-video-home")
    app.scrollViews["home.post.stream"].swipeDown()
    app.buttons["home.create.post"].tap()
    let editor = app.textViews["composer.writing"]
    XCTAssertTrue(editor.waitForExistence(timeout: 12))
    capture("composer-initial")
    editor.tap()
    if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
    editor.typeText("Trying out the colors for my next print.")
    capture("composer-caption")
    func pick(_ prefix: String) {
    app.buttons["composer.gallery"].tap()
    let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    XCTAssertTrue(photo.waitForExistence(timeout: 15))
    let origin = app.frame.origin
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: photo.frame.midX - origin.x, dy: photo.frame.midY - origin.y)).tap()
    // Photos can open its one-up review screen before returning the selected asset.
    let reviewDone = app.buttons["PUOneUpBarButtonItemIdentifierAssetExplorerReviewScreenDone"]
    let gridAdd = app.buttons.matching(NSPredicate(format: "label == 'Add' OR label BEGINSWITH 'Add ('")).firstMatch
    let editorReady = app.buttons["composer.edit"]
    for _ in 0..<4 {
      if editorReady.isEnabled && editorReady.isHittable { break }
      if reviewDone.waitForExistence(timeout: 2), reviewDone.isHittable {
        reviewDone.tap()
      } else if gridAdd.waitForExistence(timeout: 2), gridAdd.isHittable && gridAdd.isEnabled {
        gridAdd.tap()
      } else if app.buttons["Done"].isHittable {
        app.buttons["Done"].tap()
      }
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
    }
    XCTAssertTrue(editorReady.wait(for: \.isEnabled, toEqual: true, timeout: 20), app.debugDescription)
    }
    pick("Photo,")
    capture("02-create-post")
    app.buttons["Cancel"].tap()
    let discard = app.buttons["Discard post"]
    if discard.waitForExistence(timeout: 3) { discard.tap() }
    XCTAssertTrue(app.buttons["home.create.post"].waitForExistence(timeout: 8))
    app.buttons["home.create.post"].tap()
    pick("Video,")
    capture("portrait-video-composer-centered")
    app.buttons["composer.edit"].tap()
    let canvas = app.descendants(matching: .any)["post.crop.preview"].firstMatch
    XCTAssertTrue(canvas.waitForExistence(timeout: 15))
    canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.8)).press(forDuration: 0.1,
      thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.13)))
    capture("portrait-video-edge-edit")
    app.buttons["post.crop.done"].tap()
    capture("portrait-video-edge-composer")
  }
}
