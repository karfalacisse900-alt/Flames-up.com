import XCTest
final class ProfessionalAccountTests: XCTestCase {
  private func launch(_ flags: [String] = []) -> XCUIApplication {
    let app = XCUIApplication(); app.launchArguments = ["--captro-professional-review"] + flags; app.launch(); return app
  }
  private func capture(_ app: XCUIApplication, _ name: String) { let image = XCTAttachment(screenshot: app.screenshot()); image.name=name; image.lifetime = .keepAlways; add(image) }
  func testSettingsKeepsBadgeAndRetiresApplicationEntry() {
    let app = launch()
    XCTAssertTrue(app.buttons["verification.settings"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["professional.settings"].exists)
    XCTAssertFalse(app.buttons["professional.apply.creator"].exists)
    capture(app, "professional-settings")
  }
  func testPublicProfilesKeepRegularControlsAndSeparateSupport() {
    for kind in ["regular","creator","business"] {
      let app=launch(["--professional-profile","--professional-"+kind]); XCTAssertTrue(app.buttons["profile.follow"].waitForExistence(timeout: 10))
      XCTAssertTrue(app.buttons["profile.tab.moments"].exists)
      if kind=="creator" { XCTAssertTrue(app.buttons["creator.support"].waitForExistence(timeout: 10)) }
      else { XCTAssertFalse(app.buttons["creator.support"].exists) }
      capture(app,"professional-profile-"+kind);app.terminate()
    }
  }
}
