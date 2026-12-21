#if DEBUG
import Foundation
import SwiftUI

struct CaptroTeaReviewHost: View {
  @StateObject private var context = TeaReviewContext()

  var body: some View {
    MIRANativeRootView(reviewSession: context.session, api: context.api)
      .environment(\.captroStartupReducedMotion, true)
      .dynamicTypeSize(ProcessInfo.processInfo.arguments.contains("--captro-quality-large-text") ? .accessibility2 : .large)
  }
}

/// Keep the transport and account namespace stable through scene updates,
/// just as the production App owns its API client across foreground resumes.
@MainActor
private final class TeaReviewContext: ObservableObject {
  let session: MIRAAuthSession
  let api: MIRAAPIClient

  init() {
    // This host mounts the real root, which reads the persisted appearance.
    // Keep it consistent with the fixture's requested mode, including covers.
    UserDefaults.standard.set(
      ProcessInfo.processInfo.arguments.contains("--captro-quality-dark")
        ? MIRAAppearance.dark.rawValue : MIRAAppearance.light.rawValue,
      forKey: MIRAAppearanceResolver.preferenceKey)
    let storage = TeaReviewStorage()
    let defaults = UserDefaults(suiteName: "captro.tea.review")!
    defaults.removePersistentDomain(forName: "captro.tea.review")
    let auth = MIRAAuthSession(keychain: storage, defaults: defaults)
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [TeaReviewProtocol.self]
    MIRALocalJSONCache.setAccountScope(userId: UUID().uuidString)
    session = auth
    api = MIRAAPIClient(baseURL: URL(string: "https://localhost/api")!, sessionProvider: auth,
                       session: URLSession(configuration: config))
  }

}

private final class TeaReviewStorage: MIRAAuthSessionStorage, @unchecked Sendable {
  func accessToken() async -> String? { "tea-fixture-token" }
  func refreshToken() async -> String? { "tea-fixture-refresh" }
  func saveSession(accessToken: String, refreshToken: String?) {}
  func clearSession() {}
}

private final class TeaReviewProtocol: URLProtocol {
  private static let lock = NSLock()
  private static var purchases: Set<Int> = []
  private static var deliveredError = false
  private static var detailRequests: [Int: Int] = [:]
  private static var conversations: [String: [String: Any]] = [:]
  private static var discussionReplies: [String: [[String: Any]]] = [:]
  private static var followsAuthor = false
  private static var densityInstalled = false
  private static var inlineInstalled = false
  private static var noteOpens: Set<String> = []
  private static var readLeases: [String:(String,Date)] = [:]
  private static var createdActivities: [[String: Any]] = []
  private var delivery: DispatchWorkItem?

  override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "localhost" }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  private func id(_ number: Int) -> String {
    "00000000-0000-4000-8000-" + String(format: "%012d", number)
  }

  private func entry(_ number: Int) -> [String: Any] {
    if let post = Self.lock.withLock({ Self.createdActivities.first { $0["id"] as? String == id(number) } }) {
      let kind = post["postType"] as? String ?? "club"
      return ["id": "post:" + id(number), "name": post["title"] as? String ?? "",
        "kind": kind == "deal" ? "offer" : kind, "color": "sage", "icon": "people",
        "timestamp": ISO8601DateFormatter().string(from: Date()), "status": "active",
        "destination": ["source": "post", "id": id(number)], "post": post]
    }
    let fixtures = [
      ("Night Garden", "club", "sage", "people"),
      ("Photo Walk", "meetup", "navy", "people"),
      ("Rooftop Session", "event", "lilac", "calendar"),
      ("Sample Bakery", "business", "sand", "storefront"),
      ("Weekend Pastry Offer", "offer", "sky", "ticket"),
      ("Studio Reservation", "reservation", "lilac", "calendar"),
    ]
    let selected = fixtures.indices.contains(number - 1) ? fixtures[number - 1] : ("Neighborhood event \(number)", "event", "lilac", "calendar")
    let source = selected.1 == "business" ? "business" : "activity"
    let timestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(number * 180)))
    return ["id": "\(source):\(id(number))", "name": selected.0, "kind": selected.1,
      "color": selected.2, "icon": selected.3, "timestamp": timestamp, "status": "active",
      "destination": ["id": id(number), "source": source]]
  }

  private func commerce(_ number: Int) -> [String: Any] {
    let item = entry(number)
    let isPaid = number == 3
    let kind = item["kind"] as? String ?? "event"
    let fulfillment: String
    switch kind {
    case "club": fulfillment = "membership"
    case "meetup": fulfillment = "attendance"
    case "offer": fulfillment = "redemption"
    case "reservation": fulfillment = "reservation"
    default: fulfillment = "ticket"
    }
    let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(86_400))
    let active = Self.lock.withLock { Self.purchases.contains(number) }
    var result: [String: Any] = [
      "id": id(number), "contentType": number == 5 ? "deal" : kind, "fulfillmentType": fulfillment,
      "paymentModel": isPaid ? "paid" : "free", "commerceClass": "physical",
      "title": item["name"] ?? "", "description": "An independent neighborhood activity.",
      "city": "New York", "joinedCount": 8, "remaining": 12, "status": "active",
      "refundPolicy": "", "approvalRequired": false, "passRequired": isPaid, "audience": "anyone",
      "prices": [["id": "price-\(number)", "label": "General", "unitAmount": isPaid ? 2000 : 0,
                  "currency": "USD", "billingPeriod": "one_time", "active": true]],
    ]
    if [2, 3].contains(number) { result["startsAt"] = date }
    if number == 5 { result["expiresAt"] = date }
    if active { result["viewerStatus"] = "active" }
    return result
  }

  override func startLoading() {
    guard let url = request.url else { return }
    let path = String(url.path.dropFirst(4))
    if path == "/tea/discovery" {
      discussion(path)
      return
    }
    if let result = CaptroPolishReviewSnapshot.response(path, request: request) {
      reply(result.0, result.1); return
    }
    var status = 200
    var payload: Any = [String: Any]()
    if path.hasPrefix("/tea/clubs/") {
      let body = readBody().flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String:Any] ?? [:]
      let result = CaptroTeaClubReviewFixture.shared.response(path, request: request, body: body)
      reply(result.0, result.1); return
    }
    if let raw = ProcessInfo.processInfo.environment["CAPTRO_PUBLIC_NOTES_SAMPLE"],
       let data = Data(base64Encoded: raw),
       let notes = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
      if path == "/tea/conversations" { reply(200, ["items":notes]); return }
      if path == "/tea", let raw = ProcessInfo.processInfo.environment["CAPTRO_STAGING_LISTINGS"],
         let data = Data(base64Encoded: raw), let listings = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
        reply(200, ["items": listings]); return
      }
      if path == "/tea", let stamp = notes.first?["createdAt"] as? String, let date = captroTeaDate(stamp) {
        let listings = [1,2,3,5].map { index -> [String:Any] in
          var row = entry(index)
          row["timestamp"] = ISO8601DateFormatter().string(from: date.addingTimeInterval(-Double(index == 1 ? 14 : 21 + index) * 86_400))
          row["creatorName"] = "Captro QA"
          row["summary"] = "An isolated test activity."
          return row
        }
        reply(200, ["items":listings]); return
      }
    }
    if path.hasPrefix("/tea/conversations") { discussion(path); return }
    if path == "/users/artist/posts" { reply(200, []); return }
    if path == "/posts/creation-capabilities" {
      if ProcessInfo.processInfo.arguments.contains("--tea-create-denied") {
        reply(403, ["detail": "Posting is restricted for this isolated account."]); return
      }
      reply(200, ["structured_types": ["club", "open_call", "meetup", "deal"], "media_writing_version": 2]); return
    }
    if path == "/posts", request.httpMethod == "POST" {
      let body = readBody().flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
      guard let type = body["post_type"] as? String, ["club", "event", "meetup", "deal"].contains(type),
            let title = body["title"] as? String, !title.isEmpty, body["commerce"] != nil else {
        reply(400, ["detail": "Fixture requires the existing activity payload."]); return
      }
      let postID = id(1000 + Self.lock.withLock { Self.createdActivities.count })
      let post: [String: Any] = ["id": postID, "title": title, "postType": type,
        "userId": "tea-viewer", "visibility": body["visibility"] ?? "public",
        "content": body["content"] ?? "", "images": body["images"] ?? []]
      Self.lock.withLock { Self.createdActivities.append(post) }
      reply(200, post); return
    }
    if path.hasPrefix("/posts/"), let post = Self.lock.withLock({ Self.createdActivities.first { $0["id"] as? String == url.lastPathComponent } }) {
      reply(200, post); return
    }
    if path == "/users/artist/showcase" { reply(200, ["clubs":[],"plans":[]]); return }

    if path == "/users/artist/follow" {
      let body = readBody().flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
      Self.lock.withLock { Self.followsAuthor = body["following"] as? Bool ?? false }
      reply(200, ["following": Self.lock.withLock { Self.followsAuthor }, "followersCount": 1]); return
    }
    if path == "/users/artist" {
      reply(200,["id":"artist","username":"alex","fullName":"Alex","isFollowing":Self.lock.withLock { Self.followsAuthor }]); return
    }
    if path == "/auth/me" {
      payload = ["id": "tea-viewer", "username": "tea_fixture", "city": "New York", "status": "active"]
    } else if path == "/tea" {
      let shouldFail = ProcessInfo.processInfo.arguments.contains("--tea-initial-error")
        && Self.lock.withLock {
          if Self.deliveredError { return false }
          Self.deliveredError = true
          return true
        }
      if shouldFail {
        status = 503
      } else if ProcessInfo.processInfo.arguments.contains("--tea-nearby-fixture"),
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "city" && $0.value == "new york" }) == true {
        payload = ["items": [entry(3)]]
      } else if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "city" }) == true {
        // Reproduce live eligible clubs with no matching canonical city. A
        // profile location must not secretly become a discovery filter.
        payload = ["items": [] as [String]]
      } else if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "cursor" }) == true {
        payload = ["items": (21...26).map(entry)]
      } else {
        let newEntries: [[String: Any]] = Self.lock.withLock {
          Self.createdActivities.filter { $0["visibility"] as? String == "public" }.map { post in
            let postID = post["id"] as! String
            return ["id": "post:" + postID, "kind": post["postType"] as! String, "name": post["title"] as! String,
              "status": "active", "color": "sage", "timestamp": "2026-11-17T00:00:00Z",
              "destination": ["source": "post", "id": postID], "post": post]
          }
        }
        payload = ["items": newEntries + (1...20).map(entry), "nextCursor": "tea-fixture-second-page"]
      }
    } else if path.hasPrefix("/tea/"), let number = Int(url.lastPathComponent.suffix(12)) {
      let count = Self.lock.withLock {
        Self.detailRequests[number, default: 0] += 1
        return Self.detailRequests[number]!
      }
      DispatchQueue.main.async { TeaReviewMetrics.shared.counts[number] = count }
      let flags = ProcessInfo.processInfo.arguments
      if number == 3 && ((flags.contains("--tea-detail-retry") && count == 1)
                         || (flags.contains("--tea-refresh-failure") && count == 2)) {
        reply(503, ["detail": "Isolated network failure"]); return
      }
      if number == 4 {
        payload = ["item": entry(number), "business": [
          "id": id(number), "name": "Sample Bakery", "category": "coffee_bakery", "pickupAddress": "Sample pickup",
          "latitude": 40.72, "longitude": -74.0, "hours": "8 am–4 pm", "paused": false, "published": true, "photos": [],
        ]]
      } else {
        payload = ["item": entry(number), "post": ["id": "tea-post-\(number)", "userId": "tea-fixture-owner"],
                   "commerce": commerce(number), "linkedEvents": number == 1 ? [entry(3)] : []]
      }
    } else if path.hasPrefix("/commerce/posts/"), let number = Int(url.lastPathComponent.split(separator: "-").last ?? "") {
      payload = ["commerce": commerce(number)]
    } else if path == "/payments/create" {
      guard let body = readBody(),
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
            let post = json["post_id"] as? String, let number = Int(post.split(separator: "-").last ?? ""),
            json["purchasable_id"] as? String == id(number), json["price_id"] as? String == "price-\(number)",
            json["idempotency_key"] as? String != nil else {
        reply(400, ["detail": "The fixture received an incorrect commerce request."])
        return
      }
      let paid = number == 3
      let record = commerce(number)
      var response: [String: Any] = ["purchase": [
        "id": "purchase-\(number)", "postId": post, "purchasableId": id(number), "contentType": record["contentType"] ?? "",
        "fulfillmentType": record["fulfillmentType"] ?? "", "itemTitle": record["title"] ?? "",
        "priceLabel": paid ? "$20" : "Free", "quantity": 1, "unitAmount": paid ? 2000 : 0,
        "totalAmount": paid ? 2000 : 0, "currency": "USD", "status": paid ? "payment_pending" : "confirmed",
      ]]
      if paid {
        response["paymentSheet"] = [
          "purchaseId": "purchase-\(number)", "mode": "test", "publishableKey": "pk_test_tea_fixture",
          "paymentIntentClientSecret": "pi_fixture_secret_fixture", "merchantDisplayName": "Captro",
          "returnURL": "captro://stripe-redirect", "merchantCountryCode": "US",
        ]
      } else {
        _ = Self.lock.withLock { Self.purchases.insert(number) }
      }
      payload = response
    } else if path.hasPrefix("/feed") || path.contains("posts") || path.contains("statuses") || path.hasSuffix("/menu") {
      payload = [] as [String]
    }
    if path.hasPrefix("/tea/"), ProcessInfo.processInfo.arguments.contains("--tea-slow") {
      let work = DispatchWorkItem { [weak self] in self?.reply(status, payload) }
      delivery = work
      DispatchQueue.global().asyncAfter(deadline: .now() + 1, execute: work)
    } else { reply(status, payload) }
  }

  private func discussion(_ path: String) {
    let method = request.httpMethod ?? "GET"
    let body = readBody().flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
    let result: (Int, Any) = Self.lock.withLock {
      if Self.conversations.isEmpty {
        for n in 101...104 {
          let links: [String] = n == 101 ? ["https://www.youtube.com/watch?v=fixture", "https://www.tiktok.com/@fixture", "https://example.com/intro?tracking=hidden"] : n == 103 ? ["https://example.com/one"] : []
          Self.conversations[id(n)] = ["id": id(n), "title": n == 101 ? "Which music video intro works better?" : n == 102 ? "Where do you find creative inspiration?" : n == 103 ? "A useful website" : "My next project",
            "body": "I’m trying two openings for a new music video. What holds your attention, and why?", "links": links,
            "createdAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-1800)), "version": 1,
            "author": ["id": n == 104 ? "tea-viewer" : "artist", "name": n == 104 ? "Tea Fixture" : "Alex", "username": n == 104 ? "tea_fixture" : "alex"],
            "isAuthor": n == 104, "following": false]
        }
      }
      if ProcessInfo.processInfo.arguments.contains("--tea-avatar-fixture") {
        for n in 101...104 {
          var author = Self.conversations[id(n)]?["author"] as? [String: Any] ?? [:]
          author["photoURL"] = CaptroImageRecoveryFixtureProtocol.fallbackURL
          Self.conversations[id(n)]?["author"] = author
          Self.conversations[id(n)]?["replyCount"] = n == 101 ? 28 : 3
        }
        Self.conversations[id(101)]?["title"] = "Nightlife NYC"
        Self.conversations[id(101)]?["body"] = "Where’s everyone going tonight? Looking for a good vibe, music, and a chill crowd."
      }
      if ProcessInfo.processInfo.arguments.contains("--tea-sentence-fixture"), Self.discussionReplies[id(101)] == nil {
        let caption = "I shot it on my phone. The hardest part was finding a location."
        Self.conversations[id(101)]?["title"] = "My first music video"
        Self.conversations[id(101)]?["body"] = caption
        Self.conversations[id(101)]?["links"] = []
        Self.conversations[id(101)]?["author"] = ["id":"artist","name":"Maya Chen","username":"mayafilms"]
        if ProcessInfo.processInfo.arguments.contains("--tea-sentence-owner") {
          Self.conversations[id(101)]?["isAuthor"] = true
          Self.conversations[id(101)]?["author"] = ["id":"tea-viewer","name":"Maya Chen","username":"mayafilms"]
        }
        let quote = "The hardest part was finding a location."
        let target: [String:Any] = ["id":"1:23:63","version":1,"start":23,"end":63,"quote":quote]
        let now = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-30))
        Self.discussionReplies[id(101)] = [
          ["id":"r1","body":"Where did you end up shooting?","author":["id":"jordan","name":"Jordan","username":"jordan"],"createdAt":now,"target":target],
          ["id":"r2","body":"On my friend’s rooftop.","author":["id":"artist","name":"Maya","username":"mayafilms"],"createdAt":now,"target":target],
          ["id":"r3","body":"Did you need a permit?","author":["id":"nia","name":"Nia","username":"nia"],"createdAt":now,"target":target],
          ["id":"r4","body":"This turned out great.","author":["id":"jules","name":"Jules","username":"jules"],"createdAt":now],
          ["id":"r5","body":"Love the light.","author":["id":"jules","name":"Jules","username":"jules"],"createdAt":now]
        ]
      }
      if ProcessInfo.processInfo.arguments.contains("--tea-notes-fixture") {
        for n in 101...104 { Self.conversations[id(n)]?["links"] = []; Self.conversations[id(n)]?["replyCount"] = 0 }
        Self.conversations[id(101)]?["title"] = "Open casting for a Brooklyn studio project"
        Self.conversations[id(101)]?["body"] = "Tell us about your availability for our next creative shoot."
        Self.conversations[id(101)]?["borough"] = "Brooklyn"
        Self.conversations[id(101)]?["primaryAction"] = ["kind":"application","label":"Apply","heightRequested":true,"accepting":true,"state":"active"]
        Self.conversations[id(102)]?["title"] = "Our Queens opening weekend"
        Self.conversations[id(102)]?["body"] = "Explore the opening offer at our neighborhood restaurant."
        Self.conversations[id(102)]?["borough"] = "Queens"
        Self.conversations[id(102)]?["primaryAction"] = ["kind":"listing","label":"View deal","listingId":id(5),"state":"active"]
        Self.conversations[id(103)]?["title"] = "Help test our next idea"
        Self.conversations[id(103)]?["primaryAction"] = ["kind":"external","label":"Join the test","url":"https://example.com/signup","state":"active"]
      }
      if ProcessInfo.processInfo.arguments.contains("--tea-density-fixture"), !Self.densityInstalled {
        Self.densityInstalled = true
        let examples = [
          ("Nightlife NYC", "Where's everyone going tonight? Looking for a good vibe, music, and a chill crowd.", "Jalen Moore", "Brooklyn"),
          ("Photo Walk Sunday", "Anyone down for a photo walk this Sunday? Thinking 10 AM at Riverside Park.", "Mia Carter", "Manhattan"),
          ("Best late coffee in Queens?", "Looking for a solid coffee spot in Queens that's open late and good for working.", "Tia Lane", "Queens"),
          ("Mirage Nightclub", "What kind of nights should we host next? More house, hip-hop, or open format?", "@mirage", ""),
          ("Street Vendor Finds", "What's the best street food you've had around the city lately? Drop your spots.", "City Creators Club", "")
        ]
        for (index, e) in examples.enumerated() {
          Self.conversations[id(101 + index)] = ["id":id(101 + index),"title":e.0,"body":e.1,"links":[],"createdAt":ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double((index + 2) * 3600))),"version":1,"isAuthor":false,"following":false,"borough":e.3,"replyCount":[28,17,34,22,19][index],"author":["id":"artist", "name":e.2,"username":"fixture", "photoURL":"https://image-fixture.invalid/notes-\(index).jpg"]]
          if e.3.isEmpty { Self.conversations[id(101 + index)]?.removeValue(forKey: "borough") }
        }
      }
      if ProcessInfo.processInfo.arguments.contains("--tea-inline-fixture"), !Self.inlineInstalled {
        Self.inlineInstalled = true
        let long = ProcessInfo.processInfo.arguments.contains("--tea-inline-long")
        let caption = long ? (1...100).map { "Sentence \($0) has a quoted part." }.joined(separator: "\n") :
          "Where’s everyone going tonight? Looking for a good vibe, music, and a chill crowd."
        let author: [String:Any] = ["id":"artist","name":"karfala cisse","username":"karfala92","photoURL":"https://image-fixture.invalid/notes-0.jpg"]
        Self.conversations[id(101)]?["body"] = caption
        Self.conversations[id(101)]?["author"] = author
        Self.conversations[id(101)]?.removeValue(forKey: "borough")
        Self.noteOpens.insert(id(101))
        Self.conversations[id(101)]?["interest"] = "pass"
        let quotes = long ? (1...100).map { "Sentence \($0) has a quoted part." } : ["a good vibe, music, and a chill crowd.","chill crowd."]
        Self.discussionReplies[id(101)] = quotes.enumerated().map { index, quote in
          let range = caption.range(of: quote)!
          let start = caption[..<range.lowerBound].unicodeScalars.count, end = start + quote.unicodeScalars.count
          return ["id":id(700 + index),"body":long ? "Reply \(index + 1)" : (index == 0 ? "That is a lie there is no single clubber in there" : "Don’t ever"),
            "author":author,"createdAt":"2026-11-18T12:00:00Z",
            "target":["id":"1:\(start):\(end)","version":1,"start":start,"end":end,"quote":quote]]
        }
      }
      if ProcessInfo.processInfo.arguments.contains("--tea-interest-owner") {
        Self.conversations[id(101)]?["isAuthor"] = true
        Self.conversations[id(101)]?["author"] = ["id":"tea-viewer","name":"Tea Fixture","username":"tea_fixture","photoURL":CaptroImageRecoveryFixtureProtocol.fallbackURL]
      }
      if ProcessInfo.processInfo.arguments.contains("--tea-pages-fixture"), Self.conversations[id(150)] == nil {
        for number in 106...150 {
          var post = Self.conversations[id(105)]!
          post["id"] = id(number); post["title"] = "Neighborhood Note \(number)"
          Self.conversations[id(number)] = post
        }
      }
      // Isolated native UI fixtures only; production counts always come from SQL.
      func engagement(_ key: String) -> [String:Any] {
        let post = Self.conversations[key] ?? [:]
        let owns = post["isAuthor"] as? Bool == true
        let replied = (Self.discussionReplies[key] ?? []).contains { ($0["author"] as? [String:Any])?["id"] as? String == "tea-viewer" }
        let qualifies = !owns && (Self.noteOpens.contains(key) || post["interest"] as? String == "interested" || replied)
        let seeded = ProcessInfo.processInfo.arguments.contains("--tea-engagement-fixture") && key == id(101) ? 11 : 0
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        return ["engagementCount":seeded + (qualifies ? 1 : 0),"engagementUpdatedAt":formatter.string(from:Date())]
      }
      for key in Array(Self.conversations.keys) {
        let fields = engagement(key)
        Self.conversations[key]?.merge(fields) { _,new in new }
      }
      if path == "/tea/discovery" {
        Task { @MainActor in TeaReviewMetrics.shared.counts[0, default: 0] += 1 }
        if ProcessInfo.processInfo.arguments.contains("--tea-initial-error"), !Self.deliveredError {
          Self.deliveredError = true
          return (503, ["detail":"Fixture offline"])
        }
        let written = Self.conversations.values.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
        return (200, written)
      }
      if path == "/tea/conversations/capabilities" { return (200,["canCreateForms":true]) }
      if path == "/tea/conversations" {
        Task { @MainActor in TeaReviewMetrics.shared.counts[0, default: 0] += 1 }
        if method == "POST", let key = body["request_id"] as? String {
          var post = Self.conversations[id(104)]!
          post["id"] = key; post["title"] = body["title"]; post["body"] = body["body"]; post["links"] = body["links"]
          post["borough"] = body["borough"]; post["primaryAction"] = body["primary_action"]
          Self.conversations[key] = post; return (200, post)
        }
        let sorted = Self.conversations.values.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
        if ProcessInfo.processInfo.arguments.contains("--tea-pages-fixture") {
          let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
          let offset = Int(query?.first { $0.name == "cursor" }?.value ?? "0") ?? 0
          return (200,["items": Array(sorted.dropFirst(offset).prefix(20)),"nextCursor":offset + 20 < sorted.count ? String(offset + 20) as Any : NSNull()])
        }
        return (200, ["items": sorted])
      }
      let parts = path.split(separator: "/")
      guard parts.count >= 3, var post = Self.conversations[String(parts[2])] else { return (404, ["detail":"Unavailable"]) }
      let key = String(parts[2])
      if parts.last == "interest" {
        post["interest"] = body["interest"] ?? NSNull(); Self.conversations[key] = post
        return (200,["interest":post["interest"]!].merging(engagement(key)) { _,new in new })
      }
      if parts.last == "open" { return (200,["confirmed":true]) }
      if parts.last == "read-start" {
        if Self.noteOpens.contains(key) { return (200,(["qualified":true] as [String:Any]).merging(engagement(key)) { _,new in new }) }
        let token=UUID().uuidString; Self.readLeases[key]=(token,Date())
        return (200,(["qualified":false,"token":token] as [String:Any]).merging(engagement(key)) { _,new in new })
      }
      if parts.last == "read-qualify" {
        guard let lease=Self.readLeases[key], body["token"] as? String == lease.0, Date().timeIntervalSince(lease.1)>=5 else { return (400,["detail":"Read not qualified"]) }
        if post["isAuthor"] as? Bool != true { Self.noteOpens.insert(key) }
        return (200,(["qualified":true] as [String:Any]).merging(engagement(key)) { _,new in new })
      }
      if parts.last == "insights" {
        guard post["isAuthor"] as? Bool == true else { return (403,["detail":"Private Insights"]) }
        return (200,["qualifiedReads":0,"activePlus":0,"uniqueRepliers":0])
      }
      if parts.last == "action" {
        let item: [String:Any] = ["id":"activity:" + id(5),"kind":"offer","name":"Weekend Pastry Offer","status":"active","color":"sky","timestamp":ISO8601DateFormatter().string(from:Date()),"destination":["source":"activity","id":id(5)]]
        return (200,["note":post,"listing":item])
      }
      if parts.last == "applications" {
        if method == "POST" {
          post["applicationSubmitted"] = true; Self.conversations[key] = post
          return (200,["id":body["request_id"] ?? "receipt","confirmed":true,"submittedAt":ISO8601DateFormatter().string(from:Date())])
        }
        return (200,["items":[]])
      }
      if parts.last == "replies" {
        if method == "POST", let replyID = body["request_id"] as? String {
          var reply: [String: Any] = ["id":replyID,"body":body["body"] ?? "", "createdAt":ISO8601DateFormatter().string(from: Date()),
            "author":["id":"tea-viewer","name":"Tea Fixture","username":"tea_fixture"]]
          reply["target"] = body["target"]
          if !(Self.discussionReplies[key] ?? []).contains(where: { $0["id"] as? String == replyID }) { Self.discussionReplies[key, default: []].append(reply) }
          return (200, reply.merging(engagement(key)) { _,new in new })
        }
        let target = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "target" }?.value
        let replies = (Self.discussionReplies[key] ?? []).filter {
          if target == "general" { return $0["target"] == nil }
          if let target, target.hasPrefix("sentence:") {
            let parts = target.split(separator: ":").dropFirst().compactMap { Int($0) }
            guard parts.count == 3, let anchor = $0["target"] as? [String:Any] else { return false }
            return anchor["version"] as? Int == parts[0] && (anchor["start"] as? Int ?? -1) >= parts[1] && (anchor["end"] as? Int ?? Int.max) <= parts[2]
          }
          if let target { return ($0["target"] as? [String:Any])?["id"] as? String == target }
          return true
        }
        if target?.hasPrefix("sentence:") == true {
          let offset = Int(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value ?? "0") ?? 0
          var result: [String:Any] = ["items":Array(replies.dropFirst(offset).prefix(5))]
          if offset + 5 < replies.count { result["nextCursor"] = String(offset + 5) }
          return (200,result)
        }
        return (200,["items":replies])
      }
      if parts.last == "follow" { post["following"] = body["following"] }
      else if method == "PUT" {
        guard post["isAuthor"] as? Bool == true else { return (403,["detail":"Not your post"]) }
        post["title"] = body["title"]; post["body"] = body["body"]; post["links"] = body["links"]
          post["borough"] = body["borough"]; post["primaryAction"] = body["primary_action"]
        post["version"] = (post["version"] as? Int ?? 1) + 1
      } else {
        let n = Int(key.suffix(12)) ?? 0
        Self.detailRequests[n, default: 0] += 1
        let counts = Self.detailRequests
        DispatchQueue.main.async { TeaReviewMetrics.shared.counts = counts }
        if ProcessInfo.processInfo.arguments.contains("--discussion-refresh-error"), Self.detailRequests[n] == 2 { return (503,["detail":"Fixture offline"]) }
      }
      Self.conversations[key] = post
      let caption = post["body"] as? String ?? ""
      let version = post["version"] as? Int ?? 1
      var sentences: [[String: Any]] = []
      caption.enumerateSubstrings(in: caption.startIndex..<caption.endIndex, options: .bySentences) { _, range, _, _ in
        let quote = String(caption[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        let start = caption[..<range.lowerBound].unicodeScalars.count
        let end = start + quote.unicodeScalars.count
        sentences.append(["id":"\(version):\(start):\(end)","version":version,"start":start,"end":end,"quote":quote])
      }
      post["sentences"] = sentences
      let replies = Self.discussionReplies[key] ?? []
      post["replyCount"] = replies.count
      let groups = Dictionary(grouping: replies.filter { $0["target"] is [String: Any] }) { ($0["target"] as? [String:Any])?["id"] as? String ?? "" }
      post["replyTargets"] = groups.keys.sorted().compactMap { groups[$0] }.map { ["target": $0[0]["target"]!, "count":$0.count] }
      return (200,post)
    }
    if path == "/tea/discovery", let notes = result.1 as? [[String:Any]] {
      discoveryFixture(body, notes: notes)
    } else { reply(result.0, result.1) }
  }

  private func discoveryFixture(_ body: [String:Any], notes: [[String:Any]]) {
    func sample(_ key: String) -> [[String:Any]]? {
      guard let raw = ProcessInfo.processInfo.environment[key], let bytes = Data(base64Encoded: raw) else { return nil }
      return try? JSONSerialization.jsonObject(with: bytes) as? [[String:Any]]
    }
    let kind = body["kind"] as? String ?? "all"
    let offset = Int(body["cursor"] as? String ?? "0") ?? 0
    let snapshot = CaptroPolishReviewSnapshot.enabled
    let written = snapshot ? CaptroPolishReviewSnapshot.notes : sample("CAPTRO_PUBLIC_NOTES_SAMPLE") ?? notes
    var rows: [[String:Any]] = []
    if kind == "all" && body["area"] == nil {
      rows = written.map { ["note":$0, "cityFallback":false] }
    }
    if !snapshot && !ProcessInfo.processInfo.arguments.contains("--tea-pages-fixture") {
      let count = Self.lock.withLock { Self.createdActivities.count }
      let listings = sample("CAPTRO_STAGING_LISTINGS") ?? ((1000..<(1000 + count)).map(entry) + [1,2,3].map(entry))
      for var listing in listings {
        if listing["kind"] as? String == "event" { listing["kind"] = "meetup" }
        guard let type = listing["kind"] as? String, ["club","meetup","open_call"].contains(type),
              kind == "all" || kind == type else { continue }
        if type == "meetup", listing["endsAt"] == nil {
          listing["startsAt"] = Date().addingTimeInterval(3600).ISO8601Format()
          listing["endsAt"] = Date().addingTimeInterval(7200).ISO8601Format()
          listing["address"] = "200 Eastern Parkway, Brooklyn, NY"
        }
        rows.append(["listing":listing,"cityFallback":false])
      }
    }
    let page = Array(rows.dropFirst(offset).prefix(20))
    reply(200,["items":page, "nextCursor":offset+20 < rows.count ? String(offset+20) as Any : NSNull()])
  }

  private func readBody() -> Data? {
    if let data = request.httpBody, !data.isEmpty { return data }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    let capacity = 4096
    var bytes = [UInt8](repeating: 0, count: capacity)
    var data = Data()
    while true {
      let count = stream.read(&bytes, maxLength: capacity)
      if count < 0 { return nil }
      if count == 0 { return data }
      data.append(contentsOf: bytes.prefix(count))
    }
  }

  private func reply(_ status: Int, _ payload: Any) {
    guard let url = request.url, let body = try? JSONSerialization.data(withJSONObject: payload),
          let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                         headerFields: ["Content-Type": "application/json"]) else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() { delivery?.cancel() }
}

@MainActor
final class TeaReviewMetrics: ObservableObject {
  static let shared = TeaReviewMetrics()
  @Published var counts: [Int: Int] = [:]
}

struct TeaReviewRequestCounter: View {
  @ObservedObject private var metrics = TeaReviewMetrics.shared
  var body: some View {
    if ProcessInfo.processInfo.arguments.contains("--tea-request-counts") {
      Text("Isolated request counts")
        .font(.caption2).foregroundStyle(.secondary)
        .accessibilityIdentifier("tea.test.requests")
        .accessibilityValue(metrics.counts.keys.sorted().map { "\($0)=\(metrics.counts[$0]!)" }.joined(separator: ";"))
    }
  }
}
#endif
