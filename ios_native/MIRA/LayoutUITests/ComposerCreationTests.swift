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
    let editor = app.textViews["composer.writing"]
    editor.tap()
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
    let cells = app.cells
    let clip = cells.matching(NSPredicate(format: "label CONTAINS[c] 'video'")).firstMatch
    let photo = cells.matching(NSPredicate(format: "label CONTAINS[c] 'photo' OR label CONTAINS[c] 'image'")).firstMatch
    let cell = video ? clip : photo
    XCTAssertTrue(cell.waitForExistence(timeout: 12), app.debugDescription)
    cell.tap()
    let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Add'")).firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
    confirm.tap()
    XCTAssertTrue(app.buttons["composer.edit"].wait(for: \.isEnabled, toEqual: true, timeout: 15))
  }

  func testGalleryAppendsMixedMediaAndEditorCommitsOnlyOnDone() {
    let app = launch(["--captro-composer-legacy-draft"])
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
    app.buttons["Cancel"].tap()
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
  }

  private func capture(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

