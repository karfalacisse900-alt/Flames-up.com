import XCTest

final class PostPresentationReviewTests: XCTestCase {
  private func launch(_ arguments: [String]) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["--captro-design-quality-test"] + arguments
    app.launch()
    return app
  }
  private func capture(_ app: XCUIApplication, _ name: String) {
    // Screenshot-only settling time for native sheet/navigation transitions.
    // No application delay or scrolling/playback behavior is changed.
    Thread.sleep(forTimeInterval: 1)
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name + "-native-fixture"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
  func testComposerRequiresMediaAndHasNoResponses() {
    let app = launch(["--captro-quality-composer", "--captro-composer-authorized"])
    XCTAssertTrue(app.buttons["composer.gallery"].waitForExistence(timeout: 20))
    XCTAssertTrue(app.textViews["composer.writing"].exists)
    XCTAssertFalse(app.buttons["composer.create"].isEnabled)
    XCTAssertFalse(app.buttons["composer.edit"].isEnabled)
    XCTAssertFalse(app.buttons["Record voice attachment"].exists)
    capture(app, "composer-media-first-no-voice")
    XCTAssertTrue(app.buttons["composer.camera"].exists)
    XCTAssertFalse(app.buttons["Responses"].exists)
    XCTAssertFalse(app.buttons["Yes / No"].exists)
    capture(app, "attachments-no-poll-or-voice")
  }
  func testOrdinaryDetailsHasCaptionAndNoPollOrTransaction() {
    let app = launch(["--captro-presentation-review"])
    XCTAssertTrue(app.buttons["Open Details"].waitForExistence(timeout: 20))
    app.buttons["Open Details"].tap()
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "post.detail.media").firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["post.detail.options"].exists)
    XCTAssertFalse(app.buttons["Yes"].exists)
    XCTAssertFalse(app.buttons["No"].exists)
    XCTAssertFalse(app.staticTexts["ORDER SUMMARY"].exists)
    capture(app, "ordinary-photo-details")
    app.swipeUp()
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'An afternoon'")).firstMatch.exists)
    XCTAssertFalse(app.buttons["Like post"].exists)
    XCTAssertFalse(app.buttons["Record voice reply"].exists)
    capture(app, "ordinary-caption-comments")
  }
  func testStoryViewerStates() {
    for state in ["regular", "linked", "own"] {
      var flags = ["--captro-presentation-review", "--review-kind=" + (state == "linked" ? "club" : "general")]
      if state == "own" { flags.append("--review-own-story") }
      let app = launch(flags)
      app.buttons["Open Story"].tap()
      let footer = app.buttons[state == "own" ? "Viewers" : "Like story"]
      XCTAssertTrue(footer.waitForExistence(timeout: 15))
      XCTAssertTrue(app.buttons["Close story"].isHittable)
      XCTAssertTrue(app.buttons["Story options"].isHittable)
      XCTAssertEqual(app.buttons["story.openStamp"].exists, state == "linked")
      XCTAssertEqual(app.buttons["Like story"].exists, state != "own")
      XCTAssertTrue(app.staticTexts["story.caption"].exists)
      capture(app, "story-" + state)
      if state == "linked" {
        app.buttons["story.openStamp"].tap()
        XCTAssertTrue(app.buttons["story.closeStamp"].waitForExistence(timeout: 10))
      app.buttons["story.closeStamp"].tap()
      XCTAssertTrue(app.buttons["story.openStamp"].waitForExistence(timeout: 5))
      } else if state == "own" {
        app.buttons["Story options"].tap()
        XCTAssertTrue(app.buttons["Delete story"].waitForExistence(timeout: 5))
      } else {
        XCTAssertFalse(app.buttons["Reply privately"].exists)
      }
      app.terminate()
    }
  }
  func testStoryLinkDestinationsAcrossActivityTypes() {
    for kind in ["deal", "local_offer", "event", "meetup", "group", "ticket", "booking", "party", "place", "guide", "travel", "receipt", "invoice"] {
      let app = launch(["--captro-presentation-review", "--review-kind=" + kind])
      app.buttons["Open Story"].tap()
      let link = app.buttons["story.openStamp"]
      XCTAssertTrue(link.waitForExistence(timeout: 10))
      XCTAssertTrue(app.buttons["Like story"].isHittable)
      link.tap()
      XCTAssertTrue(app.buttons["story.closeStamp"].waitForExistence(timeout: 10))
      app.buttons["story.closeStamp"].tap()
      XCTAssertTrue(app.buttons["story.openStamp"].waitForExistence(timeout: 5))
      app.terminate()
    }
  }
  func testClubAndEventDetailsKeepAuthorizedAction() {
    for kind in ["club", "event", "meetup", "deal"] {
      let app = launch(["--captro-presentation-review", "--review-kind=" + kind])
      app.buttons["Open Details"].tap()
      XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "post.detail.media").firstMatch.waitForExistence(timeout: 15))
      app.swipeUp()
      capture(app, "details-" + kind)
      XCTAssertFalse(app.buttons["Yes"].exists)
      XCTAssertTrue(app.staticTexts["Neighborhood " + kind.capitalized].exists)
      app.terminate()
    }
  }
  func testLargeTextStoryAndDetails() {
    let app = launch(["--captro-presentation-review", "--review-kind=club", "--captro-quality-large-text"])
    app.buttons["Open Story"].tap()
    XCTAssertTrue(app.buttons["story.openStamp"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["story.openStamp"].isHittable)
    XCTAssertGreaterThanOrEqual(app.buttons["Close story"].frame.height, 44)
    XCTAssertGreaterThanOrEqual(app.buttons["story.openStamp"].frame.height, 44)
    XCTAssertTrue(app.buttons["Like story"].isHittable)
    capture(app, "story-club-large-text")
    app.buttons["Close story"].tap()
    app.buttons["Open Details"].tap()
    XCTAssertTrue(app.buttons["post.detail.options"].waitForExistence(timeout: 15))
    app.swipeUp()
    capture(app, "details-club-large-text")
  }

  func testAccessStatePresentationDoesNotOfferAnotherJoinAfterMembership() {
    for (flag, label) in [("--review-paid", "JOIN CLUB"), ("--review-unavailable", "EXPIRED"), ("--review-joined", "OPEN CLUB")] {
      let app = launch(["--captro-presentation-review", "--review-kind=club", flag])
      XCTAssertTrue(app.buttons["Open Details"].waitForExistence(timeout: 15))
      app.buttons["Open Details"].tap()
      XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "post.detail.media").firstMatch.waitForExistence(timeout: 15))
      app.swipeUp()
      let action = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
      XCTAssertTrue(action.waitForExistence(timeout: 5))
      if flag == "--review-unavailable" { XCTAssertFalse(action.isEnabled) }
      if flag == "--review-joined" {
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'JOIN CLUB'")).firstMatch.exists)
      }
      capture(app, "club-" + String(flag.dropFirst(9)))
      app.terminate()
    }
  }
}
