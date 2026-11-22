import XCTest

final class ComposerCreationTests: XCTestCase {
  private func launch(_ extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["--captro-design-quality-test", "--captro-quality-composer"] + extra
    app.launch()
    XCTAssertTrue(app.buttons["composer.gallery"].waitForExistence(timeout: 15))
    return app
  }

  func testCaptionAndToolbarWithAndWithoutKeyboard() {
    let app = launch()
    XCTAssertFalse(app.buttons["composer.create"].isEnabled)
    XCTAssertFalse(app.buttons["composer.edit"].isEnabled)
    capture(app, "home-empty-composer")
    let editor = app.textViews["composer.writing"]
    editor.tap()
    if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
    editor.typeText("A quiet afternoon.")
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    capture(app, "home-empty-keyboard-open")
    app.buttons["composer.audience"].tap()
    app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Only me")).firstMatch.tap()
    XCTAssertFalse(app.keyboards.firstMatch.exists)
    XCTAssertTrue(app.buttons["composer.audience"].label.contains("Only me"))
    XCTAssertFalse(app.buttons["composer.create"].isEnabled)
    XCTAssertEqual(editor.value as? String, "A quiet afternoon.")
    capture(app, "home-empty-keyboard-closed")
  }

  func testLegacyCaptionAndMediaRequirement() {
    let app = launch(["--captro-composer-legacy-draft"])
    XCTAssertEqual(app.textViews["composer.writing"].value as? String, "Keep my saved caption.")
    XCTAssertFalse(app.buttons["composer.create"].isEnabled)
  }

  private func pick(_ video: Bool, in app: XCUIApplication) {
    app.buttons["composer.gallery"].tap()
    let photos = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo,'"))
    let clips = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Video,'"))
    let assets = video ? clips : photos
    XCTAssertTrue(assets.firstMatch.waitForExistence(timeout: 12), app.debugDescription)
    // Prefer a simulator sample photo to the transparent lockup imported by CI.
    let asset = assets.element(boundBy: !video && photos.count > 1 ? 1 : 0)
    // PhotosUI exposes grid thumbnails as images. AX reports no hit point
    // for those images, even when they are visible in the remote picker.
    let frame = asset.frame
    XCTAssertTrue(app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)))
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
    let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Add' OR label == 'Done'")).firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
    confirm.tap()
    XCTAssertTrue(app.buttons["composer.edit"].wait(for: \.isEnabled, toEqual: true, timeout: 15))
  }

  func testGalleryAppendsMixedMediaAndEditorCommitsOnlyOnDone() {
    let app = launch(["--captro-composer-legacy-draft", "--captro-composer-test-location"])
    app.buttons["composer.audience"].tap()
    app.buttons["Only me"].tap()
    pick(false, in: app)
    XCTAssertTrue(app.buttons["composer.create"].isEnabled)
    capture(app, "home-attached-photo")
    pick(true, in: app)
    XCTAssertTrue(app.staticTexts["2 / 2"].waitForExistence(timeout: 12))
    capture(app, "home-mixed-media")
    app.buttons["composer.edit"].tap()
    XCTAssertTrue(app.buttons["Trim"].waitForExistence(timeout: 12))
    capture(app, "home-edit-video")
    app.buttons["Move earlier"].tap()
    app.buttons["Remove item"].tap()
    app.navigationBars["Edit media"].buttons["Cancel"].tap()
    XCTAssertTrue(app.staticTexts["2 / 2"].waitForExistence(timeout: 8))
    app.buttons["composer.edit"].tap()
    app.buttons["Move earlier"].tap()
    app.buttons["Item 2, photo"].tap()
    app.buttons["Crop"].tap()
    app.buttons["1:1"].tap()
    capture(app, "home-edit-photo")
    app.buttons["Item 1, video"].tap()
    app.buttons["Remove item"].tap()
    app.buttons["post.crop.done"].tap()
    XCTAssertTrue(app.buttons["composer.edit"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.staticTexts["2 / 2"].exists)
    XCTAssertEqual(app.textViews["composer.writing"].value as? String, "Keep my saved caption.")
    XCTAssertTrue(app.buttons["composer.create"].isEnabled)
    XCTAssertTrue(app.buttons["composer.audience"].label.contains("Only me"))
    XCTAssertEqual(app.buttons["composer.location"].value as? String, "Bryant Park")
    XCUIDevice.shared.press(.home)
    app.activate()
    XCTAssertTrue(app.buttons["composer.edit"].waitForExistence(timeout: 8))
    app.terminate()
    let restored = launch(["--captro-composer-resume"])
    XCTAssertTrue(restored.buttons["composer.edit"].wait(for: \.isEnabled, toEqual: true, timeout: 12))
    XCTAssertEqual(restored.textViews["composer.writing"].value as? String, "Keep my saved caption.")
    XCTAssertTrue(restored.buttons["composer.audience"].label.contains("Only me"))
    XCTAssertEqual(restored.buttons["composer.location"].value as? String, "Bryant Park")
  }

  private func capture(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

