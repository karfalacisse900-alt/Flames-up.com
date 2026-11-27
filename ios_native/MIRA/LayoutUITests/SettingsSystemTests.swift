import XCTest

/// UI-only checks never submit credentials, change real privacy state, or pay.
final class SettingsSystemTests: XCTestCase {
  private func launch(_ flags: [String] = []) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--captro-design-quality-test"] + flags
    app.launch()
    return app
  }
  private func capture(_ app: XCUIApplication, _ name: String) {
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = name; shot.lifetime = .keepAlways; add(shot)
  }
  private func tapRow(_ title: String, app: XCUIApplication) {
    let row = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title + ",")).firstMatch
    for _ in 0..<7 where !row.isHittable { app.swipeUp() }
    XCTAssertTrue(row.isHittable, "Missing row: \(title)")
    row.tap()
  }
  func testNativeHierarchyAndDedicatedSecurityEditors() {
    let app = launch(["--captro-quality-settings"])
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.tabBars.buttons["Me"].isHittable)
    XCTAssertTrue(app.buttons["verification.settings"].exists)
    XCTAssertFalse(app.buttons["professional.settings"].exists)
    capture(app, "settings-main-light")
    tapRow("Help & safety", app: app)
    tapRow("Account", app: app)
    tapRow("Sign-in & security", app: app)
    XCTAssertTrue(app.navigationBars["Security"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textFields.count, 0, "Security must be a menu, not a giant form")
    capture(app, "settings-security-menu")
    tapRow("Email", app: app)
    let email = app.textFields["settings.email.input"]
    XCTAssertTrue(email.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Save email"].isEnabled)
    email.tap(); email.typeText("invalid")
    XCTAssertFalse(app.buttons["Save email"].isEnabled)
    capture(app, "settings-email-keyboard")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Security"].waitForExistence(timeout: 5))
    tapRow("Password", app: app)
    XCTAssertEqual(app.secureTextFields.count, 2)
    XCTAssertFalse(app.buttons["Update password"].isEnabled)
    capture(app, "settings-password")
    app.navigationBars.buttons.firstMatch.tap()
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.tabBars.buttons["Me"].isHittable)
  }
  func testStorageConfirmationAndAppearanceAreSeparate() {
    let app = launch(["--captro-quality-settings"])
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    tapRow("Appearance", app: app)
    XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Clear media cache"].exists)
    capture(app, "settings-appearance")
    app.navigationBars.buttons.firstMatch.tap()
    tapRow("Data & storage", app: app)
    let dataSaver = app.switches["Data Saver"].firstMatch
    XCTAssertTrue(dataSaver.waitForExistence(timeout: 5))
    let initial = dataSaver.value as? String
    dataSaver.tap()
    app.navigationBars.buttons.firstMatch.tap()
    tapRow("Data & storage", app: app)
    XCTAssertNotEqual(dataSaver.value as? String, initial)
    dataSaver.tap()
    XCTAssertEqual(dataSaver.value as? String, initial)
    tapRow("Clear media cache", app: app)
    XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
    capture(app, "settings-cache-confirmation")
    app.buttons["Cancel"].tap()
    XCTAssertTrue(app.navigationBars["Data & storage"].exists)
  }
  func testDarkLargeTextAndLegalDocuments() {
    let app = launch(["--captro-quality-settings", "--captro-quality-dark", "--captro-quality-large-text"])
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    capture(app, "settings-dark-accessibility")
    tapRow("About & policies", app: app)
    tapRow("Privacy Policy", app: app)
    XCTAssertTrue(app.navigationBars["Privacy"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Updated September 12, 2026"].exists)
    XCTAssertTrue(app.staticTexts["Age and Children"].exists)
    XCTAssertTrue(app.tabBars.buttons["Me"].isHittable)
    capture(app, "privacy-document-dark-accessibility")
    app.swipeUp(); capture(app, "privacy-document-scrolled")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.navigationBars["About & policies"].waitForExistence(timeout: 5))
  }

  func testSafetyToolsAndGuidelinesNavigation() {
    let app = launch(["--captro-quality-settings"])
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    tapRow("Help & safety", app: app)
    tapRow("Safety & reporting", app: app)
    XCTAssertTrue(app.navigationBars["Safety"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Blocked accounts'")).firstMatch.exists)
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Contact Support'")).firstMatch.exists)
    capture(app, "safety-tools")
    tapRow("Community Guidelines", app: app)
    XCTAssertTrue(app.navigationBars["Guidelines"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Updated September 12, 2026"].exists)
    XCTAssertTrue(app.tabBars.buttons["Me"].isHittable)
    capture(app, "community-guidelines")
  }
  func testAboutAndPoliciesAndIndependentDocuments() {
    let app = launch(["--captro-quality-settings"])
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    tapRow("About & policies", app: app)
    XCTAssertTrue(app.navigationBars["About & policies"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.tabBars.buttons["Me"].isHittable)
    capture(app, "settings-about-policies-light")
    for (label, title) in [("About Captro", "About Captro"), ("Terms of Service", "Terms"),
                           ("Privacy Policy", "Privacy"), ("Community Guidelines", "Guidelines")] {
      tapRow(label, app: app)
      XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
      app.navigationBars.buttons.firstMatch.tap()
    }
  }

  func testVerificationSubmitsOnIsolatedTransport() {
    let app = launch(["--captro-quality-settings"])
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    tapRow("Verification badge", app: app)
    let name = app.textFields["verification.name"]
    XCTAssertTrue(name.waitForExistence(timeout: 8))
    name.tap()
    name.typeText("Test Creator")
    let reason = app.descendants(matching: .any).matching(identifier: "verification.reason").firstMatch
    reason.tap()
    reason.typeText("This account publishes my original work.")
    tapRow("Submit application", app: app)
    XCTAssertTrue(app.staticTexts["Under review"].waitForExistence(timeout: 8))
  }

  func testDeletionConfirmationFitsAboveTabBar() {
    let app = launch(["--captro-quality-settings", "--captro-quality-large-text"])
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    let row = app.buttons["Delete account"]
    for _ in 0..<8 where !row.isHittable || row.frame.maxY > app.tabBars.firstMatch.frame.minY {
      app.swipeUp()
    }
    XCTAssertTrue(row.isHittable)
    XCTAssertLessThanOrEqual(row.frame.maxY, app.tabBars.firstMatch.frame.minY)
    capture(app, "settings-large-text-account-controls")
    row.tap()
    XCTAssertTrue(app.navigationBars["Delete account"].waitForExistence(timeout: 5))
  }

  func testWelcomeLoginSignupAndBack() {
    let app = launch(["--captro-quality-auth"])
    XCTAssertTrue(app.buttons["welcome.guest"].waitForExistence(timeout: 10))
    capture(app, "welcome-native")
    app.buttons["welcome.google"].press(forDuration: 1)
    app.buttons["Use email instead"].tap()
    XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 5))
    capture(app, "login-native")
    tapRow("New here? Create an account", app: app)
    XCTAssertTrue(app.textFields["Username"].waitForExistence(timeout: 5))
    capture(app, "signup-native")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["welcome.guest"].waitForExistence(timeout: 5))
  }

  func testBuyerMethodsRemainSeparateAndLogoutCanCancel() {
    let app = launch(["--captro-quality-settings"])
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    tapRow("Purchases & receipts", app: app)
    tapRow("Payments & payouts", app: app)
    XCTAssertTrue(app.navigationBars["Payments & payouts"].waitForExistence(timeout: 5))
    tapRow("Payment methods", app: app)
    XCTAssertTrue(app.navigationBars["Payment methods"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Add payment method"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Continue setup"].exists)
    capture(app, "buyer-payment-methods")
    app.navigationBars.buttons.firstMatch.tap()
    app.navigationBars.buttons.firstMatch.tap()
    app.navigationBars.buttons.firstMatch.tap()
    tapRow("Log out", app: app)
    XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
    capture(app, "logout-confirmation")
    app.buttons["Cancel"].tap()
    XCTAssertTrue(app.navigationBars["Settings"].exists)
  }
}
