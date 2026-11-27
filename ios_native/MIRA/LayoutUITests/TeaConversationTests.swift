import XCTest
import UIKit

final class TeaConversationTests: XCTestCase {
  @MainActor func testPublicAllFeedScrollingCapture() throws {
    continueAfterFailure = false
    guard let url = Bundle(for: Self.self).url(forResource: "discovery-public", withExtension: "json") else {
      throw XCTSkip("Run the public feed capture to supply the anonymous API responses.")
    }
    let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let notes = try XCTUnwrap(data["notes"] as? [[String: Any]])
    let listings = try XCTUnwrap(data["listings"] as? [[String: Any]])
    let identifiers = try notes.map { "tea.conversation." + (try XCTUnwrap($0["id"] as? String)) }
      + listings.map { "tea.listing." + (try XCTUnwrap($0["id"] as? String)) }
    XCTAssertGreaterThan(identifiers.count, 4)
    let app = XCUIApplication()
    app.launchArguments = ["--captro-design-quality-test", "--captro-tea-review"]
    for (key, rows) in [("CAPTRO_PUBLIC_NOTES_SAMPLE", notes), ("CAPTRO_STAGING_LISTINGS", listings)] {
      app.launchEnvironment[key] = try JSONSerialization.data(withJSONObject: rows).base64EncodedString()
    }
    app.launch()
    let tab = app.tabBars.buttons["Notes"]
    XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 20))
    tab.tap()
    let list = app.collectionViews["tea.conversations.list"]
    XCTAssertTrue(list.waitForExistence(timeout: 15))
    let rows = list.buttons.matching(NSPredicate(format: "identifier IN %@", identifiers))
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 15))
    var seen = Set<String>()
    var ordered: [String] = []
    for page in 0..<10 {
      let visible = rows.allElementsBoundByIndex.filter(\.isHittable).sorted { $0.frame.midY < $1.frame.midY }
      for row in visible where seen.insert(row.identifier).inserted { ordered.append(row.identifier) }
      if page == 0 { shot("all-diversity-top", app) }
      if seen.count == identifiers.count { break }
      let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.77))
      let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36))
      start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
    }
    XCTAssertEqual(seen, Set(identifiers))
    shot("all-diversity-scrolled", app)
    let order = XCTAttachment(string: ordered.joined(separator: "\n"))
    order.name = "Visible rows in scroll order"; order.lifetime = .keepAlways; add(order)
  }

  @MainActor func testRankedAllWithSecondViewerStagingResponses() throws {
    guard let url = Bundle(for: Self.self).url(forResource: "ranked-staging", withExtension: "json") else {
      throw XCTSkip("Requires the two-account staging publication artifact.")
    }
    let capture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let app = XCUIApplication()
    app.launchArguments = ["--captro-design-quality-test", "--captro-tea-review"]
    for (key, variable) in [("notes", "CAPTRO_PUBLIC_NOTES_SAMPLE"), ("listings", "CAPTRO_STAGING_LISTINGS")] {
      let rows = try XCTUnwrap(capture[key] as? [[String: Any]])
      XCTAssertEqual(rows.count, key == "notes" ? 2 : 4)
      app.launchEnvironment[variable] = try JSONSerialization.data(withJSONObject: rows).base64EncodedString()
    }
    app.launch()
    let tab = app.tabBars.buttons["Notes"]
    XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 20))
    tab.tap()
    let list = app.collectionViews["tea.conversations.list"]
    let top = list.staticTexts["Weekend plans"]
    let club = list.staticTexts["Neighborhood photo club"]
    XCTAssertTrue(top.waitForExistence(timeout: 15))
    XCTAssertTrue(club.waitForExistence(timeout: 10))
    XCTAssertLessThan(top.frame.minY, club.frame.minY)
    shot("ranked-all-second-viewer", app)
    var seen = Set<String>()
    let titles = ["Weekend plans", "Local studios", "Neighborhood photo club", "Saturday bakery deal", "Open studio evening", "Sunday photo walk"]
    for _ in 0..<5 {
      for title in titles where list.staticTexts[title].exists && list.staticTexts[title].isHittable {
        XCTAssertEqual(list.staticTexts.matching(identifier: title).count, 1)
        seen.insert(title)
      }
      if seen.count == titles.count { break }
      if list.exists { list.swipeUp() } else { app.swipeUp() }
    }
    XCTAssertEqual(seen, Set(titles))
  }

  @MainActor func testMixedPublicNotesAndTestActivities() async throws {
    continueAfterFailure = false
    let url = URL(string: "https://flames-up-api.karfalacisse900.workers.dev/api/tea/conversations")!
    let (data, response) = try await URLSession.shared.data(from: url)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    let page = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
    let notes = Array(try XCTUnwrap(page["items"] as? [[String:Any]]).prefix(3))
    let first = try XCTUnwrap(notes.first?["title"] as? String)
    let app = XCUIApplication()
    app.launchEnvironment["CAPTRO_PUBLIC_NOTES_SAMPLE"] = try JSONSerialization.data(withJSONObject: notes).base64EncodedString()
    app.launchArguments = ["--captro-design-quality-test", "--captro-tea-review"]
    app.launch()
    let tab = app.tabBars.buttons["Notes"]
    XCTAssertTrue(tab.waitForExistence(timeout: 20))
    XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 15))
    tab.tap()
    XCTAssertTrue(app.buttons["tea.compose"].waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertTrue(app.staticTexts[first].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["Night Garden"].waitForExistence(timeout: 10))
    shot("mixed-all-public-note-and-fixture-activities", app)
    app.buttons["tea.compose"].tap()
    XCTAssertTrue(app.buttons["Write a Note"].waitForExistence(timeout: 10))
    shot("mixed-all-post-choices", app)
  }

  func testNotesRowReferenceCapture() throws {
    let app = XCUIApplication()
    app.launchArguments = ["--captro-design-quality-test", "--captro-tea-review", "--tea-density-fixture", "--captro-image-recovery-review"]
    app.launch()
    XCTAssertTrue(app.tabBars.buttons["Notes"].waitForExistence(timeout: 20)); app.tabBars.buttons["Notes"].tap()
    XCTAssertTrue(row(101, app).waitForExistence(timeout: 10))
    // Wait for the same real image-loader decode in both renders, not arbitrary UI delays.
    let loaded = NSPredicate { _, _ in
      let cg = app.screenshot().image.cgImage!
      let scale = CGFloat(cg.width) / app.frame.width, first = self.row(101, app).frame
      let crop = cg.cropping(to: CGRect(x: (first.minX + 23) * scale, y: (first.minY + 35) * scale, width: 1, height: 1))!
      var p = [UInt8](repeating: 0, count: 4)
      let c = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      c.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      return p[0] < 200 && p[1] < 170 && p[2] < 170
    }
    expectation(for: loaded, evaluatedWith: app); waitForExpectations(timeout: 10)
    shot("notes-default-open-app", app)
    let metrics = (101...105).map { n -> [String: Any] in
      let r = row(n, app).frame
      let preview = app.staticTexts["tea.preview.00000000-0000-4000-8000-" + String(format:"%012d",n)].frame
      return ["row":n,"x":r.minX,"y":r.minY,"width":r.width,"height":r.height,"previewHeight":preview.height,"previewX":preview.minX]
    }
    let a = XCTAttachment(data: try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted]), uniformTypeIdentifier: "public.json")
    a.name = "notes-row-measurements"; a.lifetime = .keepAlways; add(a)
    row(101, app).tap(); XCTAssertTrue(app.buttons["tea.conversation.follow"].waitForExistence(timeout: 8)); back(app)
    XCTAssertTrue(row(101, app).waitForExistence(timeout: 8))
    app.buttons["tea.compose"].tap(); XCTAssertTrue(input("tea.compose.title", app).waitForExistence(timeout: 8)); app.buttons["Cancel"].tap()
  }

  func testNotesRowAccessibilityCapture() {
    let app = launch(["--tea-density-fixture", "--captro-image-recovery-review", "--captro-quality-large-text"])
    let preview = app.staticTexts["tea.preview.00000000-0000-4000-8000-000000000101"]
    XCTAssertGreaterThan(preview.frame.height, 40)
    XCTAssertLessThanOrEqual(preview.frame.maxX, app.frame.width - 10)
    XCTAssertTrue(app.staticTexts["Nightlife NYC"].exists)
    shot("notes-accessibility-open-app", app)
  }

  private func launch(_ extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["--captro-design-quality-test", "--captro-tea-review", "--tea-request-counts"] + extra
    app.launch()
    XCTAssertTrue(app.tabBars.buttons["Notes"].waitForExistence(timeout: 20))
    XCTAssertFalse(app.buttons["home.inbox"].exists)
    app.tabBars.buttons["Notes"].tap()
    XCTAssertTrue(row(101, app).waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["tea.compose"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["tea.menu"].exists)
    return app
  }
  private func row(_ n: Int, _ app: XCUIApplication) -> XCUIElement {
    app.buttons["tea.conversation.00000000-0000-4000-8000-" + String(format: "%012d", n)]
  }
  private func shot(_ name: String, _ app: XCUIApplication) {
    let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
  }
  private func back(_ app: XCUIApplication) { app.buttons["tea.detail.back"].tap() }
  private func input(_ id: String, _ app: XCUIApplication) -> XCUIElement {
    // A SwiftUI multiline TextField is exposed as UITextView on some iOS versions.
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: id).firstMatch.waitForExistence(timeout: 8))
    return app.textFields[id].exists ? app.textFields[id] : app.textViews[id]
  }

  func testAvatarPixelsPreviewWidthAndAutomaticAccessReload() {
    let app = launch(["--tea-avatar-fixture", "--captro-image-recovery-review", "--review-server-fallback", "--tea-slow"])
    let first = row(101, app)
    let preview = app.staticTexts["tea.preview.00000000-0000-4000-8000-000000000101"]
    XCTAssertTrue(preview.waitForExistence(timeout: 8))
    XCTAssertGreaterThan(preview.frame.width, app.frame.width * 0.65, "Reply count must not constrain the preview column")
    XCTAssertLessThanOrEqual(preview.frame.height, 48)
    XCTAssertFalse(app.staticTexts["Conversations"].exists)
    let heading = app.images["tea.heading"]
    XCTAssertTrue(heading.exists, "Tea uses the bundled Captro symbol and outlined wordmark")
    XCTAssertEqual(heading.frame.width, 86, accuracy: 1)
    XCTAssertEqual(heading.frame.height, 23, accuracy: 1)
    XCTAssertFalse(app.staticTexts["Tea"].exists)
    // Check the actual row separator pixels, not just the presence of a view.
    let screenshot = app.screenshot().image.cgImage!
    let scale = CGFloat(screenshot.width) / app.frame.width
    // AX rounds the button bounds independently of the half-point overlay.
    // Inspect its narrow boundary band, not one potentially adjacent white pixel.
    let bandHeight = Int(4 * scale)
    let strip = screenshot.cropping(to: CGRect(x: first.frame.midX * scale,
      y: (first.frame.maxY - 2) * scale, width: 1, height: CGFloat(bandHeight)))!
    var separator = [UInt8](repeating: 0, count: 4 * bandHeight)
    let separatorContext = CGContext(data: &separator, width: 1, height: bandHeight, bitsPerComponent: 8, bytesPerRow: 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    separatorContext.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: CGFloat(bandHeight)))
    // Half-point lines are antialiased differently on the two display scales.
    // Accept the visible gray raster while rejecting an absent (white) divider.
    var hasDivider = false
    for i in stride(from: 0, to: separator.count, by: 4) {
      let red = Int(separator[i])
      let green = Int(separator[i + 1])
      let blue = Int(separator[i + 2])
      if red >= 195 && red <= 242 && red == green && green == blue { hasDivider = true; break }
    }
    XCTAssertTrue(hasDivider, "Tea rows need a visible fine divider; got \(separator)")
    let rendered = NSPredicate { _, _ in
      let image = app.screenshot().image
      guard let cg = image.cgImage else { return false }
      let scale = CGFloat(cg.width) / app.frame.width
      let point = CGPoint(x: (first.frame.minX + 24) * scale, y: (first.frame.minY + 40) * scale)
      guard let sample = cg.cropping(to: CGRect(x: point.x, y: point.y, width: 2, height: 2)) else { return false }
      var rgba = [UInt8](repeating: 0, count: 4)
      let context = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      return rgba[0] > 220 && rgba[1] < 30 && rgba[2] < 30
    }
    expectation(for: rendered, evaluatedWith: app)
    waitForExpectations(timeout: 10)
    shot("tea-avatar-pixels-and-compact-density", app)
    XCTAssertTrue((app.staticTexts["tea.test.requests"].value as? String ?? "").contains("0=1"))
    app.buttons["tea.test.invalidate"].tap()
    let reloaded = NSPredicate { _, _ in (app.staticTexts["tea.test.requests"].value as? String ?? "").contains("0=2") }
    expectation(for: reloaded, evaluatedWith: app); waitForExpectations(timeout: 10)
    XCTAssertTrue(first.waitForExistence(timeout: 10), "Access invalidation must start a new authorized load")
    XCTAssertFalse(app.staticTexts["Refresh to see available conversations."].exists)
    XCTAssertFalse(app.staticTexts["Loading Tea"].exists)
    first.tap()
    XCTAssertTrue(app.buttons["tea.conversation.follow"].waitForExistence(timeout: 8))
    back(app)
    XCTAssertTrue(first.waitForExistence(timeout: 8))
  }

  func testQuietLinksFollowReplyAndFreshReturn() {
    let app = launch()
    shot("conversations-list",app)
    row(101, app).tap()
    let follow = app.buttons["tea.conversation.follow"]
    XCTAssertTrue(follow.waitForExistence(timeout: 8))
    XCTAssertFalse(app.navigationBars["Conversation"].exists)
    XCTAssertFalse(app.buttons["tea.conversation.edit"].exists)
    for host in ["youtube.com","tiktok.com","example.com"] {
      let link = app.buttons["tea.link." + host]; XCTAssertTrue(link.isHittable); XCTAssertGreaterThanOrEqual(link.frame.height + 0.000001,44)
    }
    XCTAssertFalse(app.staticTexts["Links"].exists)
    XCTAssertFalse(app.staticTexts["Author update"].exists)
    shot("conversation-three-inline-links",app)
    follow.tap(); XCTAssertTrue(app.buttons["Unfollow discussion"].waitForExistence(timeout: 8))
    // Check the fresh cache immediately. Keyboard automation may legitimately
    // take longer than the production 30-second freshness window on CI.
    back(app); row(101,app).tap()
    XCTAssertTrue(app.buttons["Unfollow discussion"].waitForExistence(timeout: 8))
    XCTAssertTrue((app.staticTexts["tea.test.requests"].value as? String ?? "").contains("101=1"))
    let replyInput = input("tea.reply.input", app)
    XCTAssertTrue(replyInput.exists); replyInput.tap(); replyInput.typeText("The second opening feels stronger.")
    app.buttons["tea.reply.send"].tap()
    XCTAssertTrue(app.staticTexts["The second opening feels stronger."].waitForExistence(timeout: 8))
    back(app); row(101,app).tap()
    XCTAssertTrue(app.staticTexts["The second opening feels stronger."].waitForExistence(timeout: 8))
    back(app); row(102,app).tap()
    XCTAssertTrue(app.buttons["tea.conversation.follow"].waitForExistence(timeout: 8))
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tea.link.")).count, 0)
    shot("conversation-zero-links",app)
  }

  func testComposeEditCancelAndAuthorOnlyLinks() {
    let app=launch()
    let postButton = app.buttons["tea.compose"]
    // Native toolbar accessibility bounds can be smaller than their hit area.
    // Exercise both edges of the required 44 pt target with real coordinates.
    postButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .withOffset(CGVector(dx: 0, dy: -21.5)).tap()
    XCTAssertTrue(input("tea.compose.title", app).waitForExistence(timeout: 8))
    app.buttons["Cancel"].tap()
    XCTAssertTrue(postButton.waitForExistence(timeout: 8))
    postButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .withOffset(CGVector(dx: 0, dy: 21.5)).tap()
    let title=input("tea.compose.title",app)
    XCTAssertTrue(title.waitForExistence(timeout: 8)); title.tap(); title.typeText("A new Tea discussion")
    let body=input("tea.compose.body",app)
    body.tap(); body.typeText("A question for the community.")
    app.buttons["Add link"].tap()
    let link=input("tea.compose.link.0",app)
    link.tap(); link.typeText("https://example.com/project")
    app.buttons["tea.compose.save"].tap()
    XCTAssertTrue(app.buttons["tea.conversation.edit"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["tea.link.example.com"].exists)
    app.buttons["tea.conversation.edit"].tap()
    XCTAssertTrue(app.buttons["Remove link 1"].waitForExistence(timeout: 5))
    app.buttons["Remove link 1"].tap(); app.buttons["Cancel"].tap()
    XCTAssertTrue(app.buttons["tea.link.example.com"].exists)
    app.buttons["tea.conversation.edit"].tap(); app.buttons["Remove link 1"].tap(); app.buttons["tea.compose.save"].tap()
    XCTAssertTrue(app.buttons["tea.conversation.edit"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["tea.link.example.com"].exists)
    shot("conversation-author-links-removed",app)
  }

  func testBrowserReturnPreservesDiscussionAndGeometry() {
    // Initialize the simulator's browser separately from the measured link tap.
    // A cold Safari process can otherwise spend the test interval starting up.
    let safari=XCUIApplication(bundleIdentifier:"com.apple.mobilesafari")
    safari.launch()
    XCTAssertTrue(safari.wait(for:.runningForeground,timeout:10))
    let app=launch()
    row(103,app).tap()
    let link=app.buttons["tea.link.example.com"]
    XCTAssertTrue(link.waitForExistence(timeout: 8)); let original=link.frame.minY
    XCTAssertNotEqual(safari.state, .runningForeground)
    XCTAssertTrue(link.isHittable)
    link.tap()
    // Verify the browser actually received the URL. On iOS 26 the launch
    // instance can report a stale process state after an external activation.
    // Query Safari's native address field directly. Traversing every descendant
    // crosses into its transient WebContent process and can fail even while the
    // native URL bar is visible and correct (kAXErrorServerNotFound on iOS 26).
    let address = safari.textFields["TabBarItemTitle"]
    XCTAssertTrue(address.waitForExistence(timeout:10))
    XCTAssertTrue((address.value as? String ?? "").contains("example.com"))
    app.activate()
    XCTAssertTrue(link.waitForExistence(timeout: 8)); XCTAssertEqual(link.frame.minY,original,accuracy:2)
    XCTAssertTrue((app.staticTexts["tea.test.requests"].value as? String ?? "").contains("103=1"))
    shot("conversation-browser-return",app)
  }

  func testLargeTextWrapsLinksWithoutHidingReply() {
    let app=launch(["--captro-quality-large-text"])
    row(101,app).tap()
    XCTAssertTrue(app.buttons["tea.conversation.follow"].waitForExistence(timeout: 8))
    let heading = app.descendants(matching: .any).matching(identifier: "tea.heading").firstMatch
    XCTAssertTrue(heading.exists)
    XCTAssertLessThanOrEqual(heading.frame.height, 44, "Brand heading must stay inside the navigation bar at accessibility sizes")
    XCTAssertGreaterThan(app.staticTexts["Which music video intro works better?"].frame.height, 44,
      "The fixture must apply accessibility text size, not merely set a launch flag")
    for host in ["youtube.com","tiktok.com","example.com"] {
      let link=app.buttons["tea.link."+host]
      for _ in 0..<4 where !link.isHittable { app.swipeUp() }
      // CGRect subtraction can represent 44 as 43.99999999999994.
      XCTAssertTrue(link.isHittable); XCTAssertGreaterThanOrEqual(link.frame.height + 0.000001,44)
      XCTAssertLessThanOrEqual(link.frame.maxX,app.frame.maxX)
    }
    XCTAssertTrue(input("tea.reply.input",app).isHittable)
    shot("conversation-large-text",app)
  }

  func testExpandedReplySurvivesReturningFromTheSameNote() {
    let app = launch(["--tea-sentence-fixture"])
    row(101, app).tap()
    let sentence = app.textViews["tea.sentence.1:23:63"]
    XCTAssertTrue(sentence.waitForExistence(timeout: 8))
    sentence.tap()
    let reply = app.staticTexts["Where did you end up shooting?"]
    XCTAssertTrue(reply.waitForExistence(timeout: 8))
    back(app)
    row(101, app).tap()
    XCTAssertTrue(reply.waitForExistence(timeout: 4))
  }

  func testSentenceRepliesCollapsedExpandedAndClearKeepsDraft() {
    let app=launch(["--tea-sentence-fixture"])
    row(101,app).tap()
    let thread=app.textViews["tea.sentence.1:23:63"]
    XCTAssertTrue(thread.waitForExistence(timeout:8))
    XCTAssertFalse(app.staticTexts["Where did you end up shooting?"].exists)
    shot("sentence-replies-collapsed",app)
    thread.tap()
    XCTAssertTrue(app.staticTexts["Where did you end up shooting?"].waitForExistence(timeout:8))
    shot("sentence-replies-expanded",app)
    thread.tap()
    let sentence=app.textViews["tea.sentence.1:23:63"]
    sentence.press(forDuration:1)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "Reply to this part").firstMatch.waitForExistence(timeout:5))
    app.descendants(matching: .any).matching(identifier: "Reply to this part").firstMatch.tap()
    XCTAssertTrue(app.staticTexts["tea.reply.target"].exists)
    let field=input("tea.reply.input",app); field.tap(); field.typeText("A great location.")
    shot("sentence-reply-composer",app)
    XCTAssertTrue(app.buttons["tea.reply.clear-target"].isHittable)
    app.buttons["tea.reply.clear-target"].tap()
    XCTAssertEqual(field.value as? String,"A great location.")
    XCTAssertFalse(app.staticTexts["tea.reply.target"].exists)
    app.buttons["tea.reply.send"].tap()
    for _ in 0..<4 where !app.staticTexts["A great location."].isHittable { app.swipeUp() }
    XCTAssertTrue(app.staticTexts["A great location."].exists)
  }

  func testTargetedSendAndProfileFollowRemainSeparateFromDiscussionFollow() {
    let app=launch(["--tea-sentence-fixture"])
    row(101,app).tap()
    XCTAssertFalse(app.buttons["tea.author.follow"].exists)
    XCTAssertTrue(app.buttons["Follow discussion"].exists)
    app.buttons["tea.author.profile"].tap()
    XCTAssertTrue(app.buttons["profile.follow"].waitForExistence(timeout:8))
    app.navigationBars.firstMatch.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["tea.detail.back"].waitForExistence(timeout:5))
    app.buttons["tea.author.avatar"].tap()
    XCTAssertTrue(app.buttons["profile.follow"].waitForExistence(timeout:8))
    app.navigationBars.firstMatch.buttons.firstMatch.tap()
    XCTAssertFalse(app.buttons["tea.author.follow"].exists,"Account follow remains on the existing profile")
    let first=app.textViews["tea.sentence.1:0:22"]
    first.press(forDuration:1); app.descendants(matching: .any).matching(identifier: "Reply to this part").firstMatch.tap()
    let field=input("tea.reply.input",app); field.tap(); field.typeText("Which phone did you use?")
    app.buttons["tea.reply.send"].tap()
    XCTAssertTrue(app.textViews["tea.sentence.1:0:22"].waitForExistence(timeout:8))
    XCTAssertTrue(app.staticTexts["Which phone did you use?"].waitForExistence(timeout:8))
    XCTAssertFalse(app.staticTexts["tea.reply.target"].exists)
    shot("multiple-sentence-threads",app)
  }

  func testEditedCaptionKeepsOriginalQuoteAndLargeTextComposer() {
    let app=launch(["--tea-sentence-fixture","--tea-sentence-owner","--captro-quality-large-text"])
    row(101,app).tap()
    XCTAssertTrue(app.buttons["tea.conversation.edit"].waitForExistence(timeout:8))
    XCTAssertFalse(app.buttons["tea.author.follow"].exists)
    app.buttons["tea.conversation.edit"].tap()
    let body=input("tea.compose.body",app)
    body.tap(); body.typeText(" A different ending.")
    app.buttons["tea.compose.save"].tap()
    let earlier=app.staticTexts["Earlier text"]
    for _ in 0..<5 where !earlier.isHittable { app.swipeUp() }
    XCTAssertTrue(earlier.exists)
    XCTAssertFalse(app.buttons["tea.thread.2:23:63"].exists,"Old replies must never move to the new caption revision")
    let original=app.buttons["tea.thread.1:23:63"]
    for _ in 0..<4 where !original.isHittable { app.swipeUp() }
    XCTAssertTrue(original.isHittable); original.tap()
    XCTAssertTrue(app.staticTexts["Where did you end up shooting?"].waitForExistence(timeout:8))
    XCTAssertTrue(input("tea.reply.input",app).isHittable)
    shot("sentence-edited-caption-large-text",app)
  }
}
