import XCTest

final class TeaTests: XCTestCase {
  private func launch(_ extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["--captro-design-quality-test", "--captro-tea-review"] + extra
    app.launch()
    let tea = app.tabBars.buttons["Notes"]
    XCTAssertTrue(tea.waitForExistence(timeout: 20), app.debugDescription)
    XCTAssertTrue(app.buttons["home.create.post"].exists)
    XCTAssertFalse(app.buttons["home.inbox"].exists)
    XCTAssertFalse(app.tabBars.buttons["Tea"].exists)
    tea.tap()
    selectListings(app)
    return app
  }

  private func selectListings(_ app: XCUIApplication) {
    XCTAssertTrue(app.buttons["tea.compose"].waitForExistence(timeout: 8), app.debugDescription)
    app.buttons["tea.filter.clubs"].tap()

  }

  private func row(_ number: Int, source: String = "activity", in app: XCUIApplication) -> XCUIElement {
    let id = "00000000-0000-4000-8000-" + String(format: "%012d", number)
    return app.buttons["tea.row.\(source):\(id)"]
  }

  func testClubCreationUsesExistingFormAndPreservesPaidChoice() {
    assertActivityForm("Club", field: "Club name")
  }

  func testMeetupIsTheOnlyScheduledCreationChoice() {
    let app = launch()
    app.buttons["tea.createActivity"].tap()
    XCTAssertTrue(app.buttons["Host a Meetup"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Event"].exists)
  }

  func testMeetupCreationUsesExistingForm() {
    assertActivityForm("Meetup", field: "Meetup name")
  }

  func testOpenCallReplacesDealInNotes() {
    let app = launch()
    XCTAssertTrue(app.buttons["tea.filter.open_call"].exists)
    XCTAssertFalse(app.buttons["tea.filter.deal"].exists)
    app.buttons["tea.createActivity"].tap()
    XCTAssertTrue(app.buttons["Create an Open Call"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["Post a Deal"].exists)
    app.buttons["Create an Open Call"].tap()
    XCTAssertTrue(app.textFields["Title"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.textFields["Role"].exists)
    XCTAssertFalse(app.buttons["composer.audience"].exists)
  }

  private func assertActivityForm(_ name: String, field: String) {
    // Each independent journey has its own XCTest lifetime. Four cold launches
    // in one test can exhaust the runner's timeout while all forms work.
    let app = launch()
    let create = app.buttons["tea.createActivity"]
    XCTAssertTrue(create.waitForExistence(timeout: 8)); create.tap()
    let choice = app.buttons[name == "Club" ? "Create a Club" : "Host a Meetup"]
    XCTAssertTrue(choice.waitForExistence(timeout: 8)); choice.tap()
    guard app.textFields[field].waitForExistence(timeout: 20) else {
      XCTFail("Existing \(name) form did not open: " + app.debugDescription); return
    }
    XCTAssertFalse(app.buttons["Photos & videos"].exists, "No regular post prerequisite")
    XCTAssertTrue(app.staticTexts["activity.public"].exists)
    XCTAssertFalse(app.buttons["composer.audience"].exists)
    let titles = ["Club": "The City Walkers", "Deal": "$4 Iced Matcha", "Meetup": "Saturday Sketch Walk"]
    let descriptions = ["Club": "A club for people who like exploring NYC.", "Deal": "Pick up at the counter. One per person.", "Meetup": "Bring a sketchbook. All levels welcome."]
    app.textFields[field].tap()
    app.textFields[field].typeText(titles[name]!)
    let description = app.descendants(matching: .any).matching(identifier: "activity.description").firstMatch
    description.tap()
    description.typeText(descriptions[name]!)
    if name == "Meetup" {
      let spot = app.buttons["activity.meetingSpot"]
      if !spot.isHittable { app.swipeUp() }
      XCTAssertFalse(app.buttons["composer.create"].isEnabled)
      XCTAssertFalse(app.textFields["Street number and street"].exists)
      spot.tap()
      let query = app.textFields["composer.location.search"]
      XCTAssertTrue(query.waitForExistence(timeout: 5))
      query.typeText("3525")
      let addresses = app.buttons.matching(identifier: "composer.location.suggestion")
      XCTAssertTrue(addresses.firstMatch.waitForExistence(timeout: 15))
      query.typeText(" Grac")
      let narrowed = addresses.matching(NSPredicate(format: "label CONTAINS '3525' AND label CONTAINS[cd] 'Grac'")).firstMatch
      XCTAssertTrue(narrowed.waitForExistence(timeout: 15))
      XCTAssertTrue(narrowed.isHittable)
      app.buttons["Clear search"].tap()
      query.typeText("New York Public Libr")
      let libraryName = addresses.matching(NSPredicate(format: "label CONTAINS[cd] 'Public Libr'")).firstMatch
      XCTAssertTrue(libraryName.waitForExistence(timeout: 15))
      XCTAssertFalse(narrowed.exists)
      app.navigationBars["Meeting spot"].buttons["Cancel"].tap()
      XCTAssertFalse(app.buttons["composer.create"].isEnabled)
      XCTAssertEqual(app.textFields[field].value as? String, titles[name])
      spot.tap()
      XCTAssertTrue(query.waitForExistence(timeout: 5))
      query.typeText("476 Fifth Avenue, New York, NY")
      let library = app.buttons.matching(NSPredicate(format: "label CONTAINS '476' AND label CONTAINS 'New York'")).firstMatch
      guard library.waitForExistence(timeout: 15) else { XCTFail("Maps did not return the library address."); return }
      library.tap()
      XCTAssertTrue(query.waitForNonExistence(timeout: 5))
      XCTAssertTrue(spot.label.contains("476"))
      XCTAssertEqual(app.textFields[field].value as? String, titles[name])
    }
    attach("tea-create-" + name.lowercased(), from: app)
    if name == "Club" {
      app.buttons["activity.access"].tap()
      app.buttons["Paid"].tap()
      XCTAssertTrue(app.textFields["Price"].exists)
      app.buttons["Free"].tap()
    }
    let publish = app.buttons["composer.create"]
    XCTAssertTrue(publish.wait(for: \.isEnabled, toEqual: true, timeout: 15))
    publish.tap()
    XCTAssertTrue(publish.waitForNonExistence(timeout: 32), app.debugDescription)
    XCTAssertTrue(app.staticTexts[titles[name]!].firstMatch.waitForExistence(timeout: 12))

  }

  func testFreeClubPublicationReturnsToTeaAndNotHome() {
    let app = launch()
    app.buttons["tea.createActivity"].tap()
    XCTAssertTrue(app.buttons["Create a Club"].waitForExistence(timeout: 8)); app.buttons["Create a Club"].tap()
    let name = app.textFields["Club name"]
    XCTAssertTrue(name.wait(for: \.isHittable, toEqual: true, timeout: 20)); name.tap()
    if let value = name.value as? String, value != name.placeholderValue, !value.isEmpty {
      name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
    }
    name.typeText("Isolated new club")
    app.buttons["activity.access"].tap()
    app.buttons["Free"].tap()
    let publish = app.buttons["composer.create"]
    XCTAssertTrue(publish.wait(for: \.isEnabled, toEqual: true, timeout: 25)); publish.tap()
    // The title also exists in the composer. Wait for confirmed publication
    // to dismiss it before inspecting the destination, not just that title.
    let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: publish)
    // The API allows a 25-second request, including the screening verdict.
    guard XCTWaiter.wait(for: [dismissed], timeout: 35) == .completed else {
      XCTFail("Confirmed publication did not leave the composer: " + app.debugDescription); return
    }
    XCTAssertTrue(app.staticTexts["Isolated new club"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
    attach("tea-created-listing-details", from: app)
    // Existing Details back returns to Tea; the refreshed list owns this item.
    let back = app.navigationBars.buttons.element(boundBy: 0)
    XCTAssertTrue(back.exists); back.tap()
    XCTAssertTrue(app.buttons["tea.createActivity"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["Isolated new club"].firstMatch.waitForExistence(timeout: 8))
    app.tabBars.buttons["Home"].tap()
    XCTAssertTrue(app.tabBars.buttons["Notes"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.staticTexts["Isolated new club"].exists)
    XCTAssertFalse(app.staticTexts["New post"].exists)
  }

  func testRestrictedAccountCannotOpenActivityForm() {
    let app = launch(["--tea-create-denied"])
    app.buttons["tea.createActivity"].tap()
    XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.textFields["Club name"].exists)
    app.buttons["Cancel"].tap()
    XCTAssertTrue(app.buttons["tea.createActivity"].isHittable)
  }

  func testProfileCityDoesNotHideClubsAndNotesUsesBottomTab() {
    let app = launch()
    XCTAssertTrue(row(1, in: app).waitForExistence(timeout: 10),
      "The signed-in fixture has a city; eligible clubs without a matching city must still appear")
    XCTAssertTrue(app.buttons["tea.filter.all"].exists)
    XCTAssertTrue(app.buttons["tea.filter.clubs"].exists)
    XCTAssertFalse(app.buttons["tea.filter.meet"].exists)
    XCTAssertFalse(app.buttons["home.menu.tea"].exists)
    attach("tea-clubs-with-profile-city", from: app)
    app.tabBars.buttons["Home"].tap()
    XCTAssertTrue(app.buttons["home.create.post"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["home.tea"].exists)
    XCTAssertTrue(app.tabBars.buttons["Notes"].exists)
    attach("home-with-notes-bottom-tab", from: app)
  }

  func testFiltersKeepDistinctResultsWithoutFollowing() {
    let app = launch()
    app.buttons["tea.filter.clubs"].tap()
    XCTAssertTrue(row(1, in: app).waitForExistence(timeout: 8))
    XCTAssertTrue(row(1, in: app).staticTexts["CLUB"].exists)
    XCTAssertFalse(row(3, in: app).exists)
    XCTAssertTrue(app.buttons["tea.filter.clubs"].isSelected)
    for retired in ["meet", "events", "following", "nearby"] {
      XCTAssertFalse(app.buttons["tea.filter." + retired].exists)
    }
    app.buttons["tea.filter.meetup"].tap()
    XCTAssertTrue(row(2, in: app).waitForExistence(timeout: 8))
    app.buttons["tea.filter.clubs"].tap()
    XCTAssertTrue(row(1, in: app).waitForExistence(timeout: 8))
    app.buttons["tea.filter.all"].tap()
    XCTAssertTrue(app.buttons["tea.conversation.00000000-0000-4000-8000-000000000101"].waitForExistence(timeout: 8))
    XCTAssertFalse(row(1, in: app).isHittable)
    attach("tea-reference-list", from: app)
  }

  func testContextLabelsUseActualTypeAndExplicitCityResults() {
    let app = launch(["--tea-nearby-fixture"])
    XCTAssertTrue(row(1, in: app).waitForExistence(timeout: 8))
    XCTAssertTrue(row(1, in: app).staticTexts["CLUB"].exists)
    app.buttons["tea.filter.meetup"].tap()
    XCTAssertTrue(row(2, in: app).waitForExistence(timeout: 8))
    XCTAssertTrue(row(2, in: app).staticTexts["MEETUP"].exists)
    XCTAssertFalse(row(5, in: app).exists)
    attach("tea-real-activity-context", from: app)
    XCTAssertFalse(app.buttons["tea.filter.nearby"].exists)
    app.buttons["tea.filter.all"].tap()
    let post = app.buttons["tea.conversation.00000000-0000-4000-8000-000000000101"]
    XCTAssertTrue(post.waitForExistence(timeout: 8))
    XCTAssertFalse(post.staticTexts["Nearby"].exists, "An ordinary conversation has no asserted city association")
    XCTAssertFalse(post.staticTexts["Event"].exists)
  }

  private func tapRow(_ number: Int, source: String = "activity", in app: XCUIApplication) {
    let target = row(number, source: source, in: app)
    XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription)
    if target.exists { target.tap() }
  }

  private func back(_ app: XCUIApplication) {
    let nav = app.navigationBars.firstMatch
    nav.buttons.firstMatch.tap()
  }

  func testHomeTeaButtonOpensIndividualEventAndExistingCheckout() {
    let app = launch()
    XCTAssertTrue(row(1, in: app).waitForExistence(timeout: 10))
    attach("tea-list", from: app)
    tapRow(3, in: app)
    XCTAssertTrue(app.staticTexts["Rooftop Session"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["$20 Entry"].exists)
    XCTAssertFalse(app.staticTexts["Comments"].exists)
    let buy = app.buttons["tea.primary-action"]
    XCTAssertTrue(buy.exists)
    XCTAssertEqual(buy.label, "Buy Ticket")
    attach("tea-event-detail", from: app)
    buy.tap()
    XCTAssertTrue(app.navigationBars["Payment"].waitForExistence(timeout: 12))
    XCTAssertTrue(app.staticTexts["Test payment"].exists)
    app.buttons["Close"].tap()
    back(app)
    XCTAssertTrue(row(3, in: app).waitForExistence(timeout: 8))
    app.tabBars.buttons["Home"].tap()
    XCTAssertTrue(app.buttons["home.create.post"].waitForExistence(timeout: 8))
  }

  func testJoinUsesCommerceAndDiscoveryOmitsBusinessDirectory() {
    let app = launch()
    tapRow(1, in: app)
    let join = app.buttons["tea.primary-action"]
    XCTAssertTrue(join.waitForExistence(timeout: 8))
    XCTAssertEqual(join.label, "Join")
    XCTAssertTrue(app.descendants(matching: .any)["tea.linked.activity:00000000-0000-4000-8000-000000000003"].exists)
    join.tap()
    XCTAssertTrue(app.buttons["tea.primary-action"].matchingLabel("MEMBERSHIP ACTIVE", in: 10))
    back(app)
    XCTAssertFalse(row(4, source: "business", in: app).exists,
      "Shopping directories are omitted; storefront ordering remains covered by BusinessOrderingTests")
  }

  func testRetryPaginationAndReturnToSameScrollPosition() {
    let app = launch(["--tea-initial-error"])
    let retry = app.buttons["Retry"]
    XCTAssertTrue(retry.waitForExistence(timeout: 10))
    retry.tap()
    XCTAssertTrue(row(1, in: app).waitForExistence(timeout: 10))
    let target = row(23, in: app)
    for _ in 0..<12 where !target.isHittable { app.swipeUp() }
    XCTAssertTrue(target.isHittable, app.debugDescription)
    guard target.isHittable else { return }
    let original = target.frame.midY
    target.tap()
    XCTAssertTrue(app.staticTexts["Neighborhood event 23"].waitForExistence(timeout: 8))
    back(app)
    XCTAssertTrue(target.waitForExistence(timeout: 8))
    XCTAssertEqual(target.frame.midY, original, accuracy: 16)
  }

  private func attach(_ name: String, from app: XCUIApplication) {
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testFailedVerificationOnReopenKeepsFactsAndDisablesActions() {
    let app = launch(["--tea-request-counts", "--tea-slow", "--tea-refresh-failure"])
    tapRow(3, in: app)
    XCTAssertTrue(app.buttons["tea.primary-action"].waitForExistence(timeout: 10))
    back(app); tapRow(3, in: app)
    XCTAssertTrue(app.staticTexts["Rooftop Session"].waitForExistence(timeout: 3))
    XCTAssertFalse(app.staticTexts["Loading details"].exists)
    let retry = app.buttons["tea.detail.retry"]
    XCTAssertTrue(retry.waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["$20 Entry"].exists)
    XCTAssertFalse(app.buttons["tea.primary-action"].exists)
    attach("tea-offline-retains-details", from: app)
    retry.tap()
    XCTAssertTrue(app.buttons["tea.primary-action"].waitForExistence(timeout: 10))
    XCTAssertFalse(retry.exists)
    XCUIDevice.shared.press(.home); app.activate()
    XCTAssertTrue(app.staticTexts["Rooftop Session"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.buttons["tea.primary-action"].waitForExistence(timeout: 10))
  }

  func testFirstLoadRetryAndSwitchingItemsNeverShowsWrongDetails() {
    let app = launch(["--tea-request-counts", "--tea-detail-retry", "--tea-slow"])
    tapRow(3, in: app)
    XCTAssertTrue(app.buttons["tea.detail.retry"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["tea.primary-action"].exists)
    app.buttons["tea.detail.retry"].tap()
    XCTAssertTrue(app.buttons["tea.primary-action"].waitForExistence(timeout: 10))
    back(app); tapRow(2, in: app); back(app); tapRow(3, in: app)
    XCTAssertTrue(app.staticTexts["$20 Entry"].waitForExistence(timeout: 3))
    XCTAssertFalse(app.staticTexts["Photo Walk"].exists)
    XCTAssertTrue(app.buttons["tea.primary-action"].waitForExistence(timeout: 8))
    back(app); app.tabBars.buttons["Home"].tap()
    app.tabBars.buttons["Notes"].tap()
    selectListings(app)
    tapRow(3, in: app)
    XCTAssertTrue(app.buttons["tea.primary-action"].waitForExistence(timeout: 3))
    XCTAssertFalse(app.staticTexts["Loading details"].exists)
    XCTAssertTrue(app.staticTexts["Rooftop Session"].exists)
  }
}

private extension XCUIElement {
  func matchingLabel(_ value: String, in seconds: TimeInterval) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", value), object: self)
    return XCTWaiter.wait(for: [expectation], timeout: seconds) == .completed
  }
}
