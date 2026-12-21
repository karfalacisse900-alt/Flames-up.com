import Foundation

/// The server resolves the recipient from the listing. Never encode an account,
/// audience, join, claim or checkout action in this request.
struct CaptroListingInterest {
  struct Request: Encodable, Equatable {
    let source, id, message, clientRequestId: String
    var openCall: Bool?
    var workSampleId: String?
  }

  struct Confirmation: Decodable {
    let sent: Bool
    let messageId, receiverId: String

    func verifies(creator: String?) -> Bool {
      sent && !messageId.isEmpty && !receiverId.isEmpty && (creator == nil || creator == receiverId)
    }
  }

  let source, id, suggestion: String
  let isCall: Bool
  let scope: String
  let deadline: Date?
  private(set) var pending: Request?

  init?(source: String, id: String, kind: String, scope: String, deadline: Date?) {
    guard source == "post" || source == "activity", !id.isEmpty else { return nil }
    isCall = kind == "open_call"
    switch kind {
    case "open_call": suggestion = ""
    case "club": suggestion = "I’m interested in joining this club."
    case "offer", "deal": suggestion = "I’m interested in this deal. Is it still available?"
    case "event", "meetup": suggestion = "I’m interested in coming to this meetup."
    default: return nil
    }
    self.source = source
    self.id = id
    self.scope = scope
    self.deadline = deadline
  }

  func canSend(_ message: String, scope current: String, at now: Date) -> Bool {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    return scope == current && (deadline ?? .distantFuture) > now &&
      !trimmed.isEmpty && trimmed.count <= 500 && trimmed.utf16.count <= 1800
  }

  mutating func restore(_ previous: Request?, from previousScope: String) {
    guard previousScope == scope, let previous, previous.id == id, previous.source == source else { return }
    pending = previous
  }

  /// Called only from Send. Keep the same key when retrying an unconfirmed delivery.
  mutating func request(_ message: String, scope current: String, at now: Date, workSampleId: String? = nil) -> Request? {
    guard canSend(message, scope: current, at: now) else { return nil }
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    let sample = isCall ? workSampleId : nil
    if pending?.message != text || pending?.workSampleId != sample {
      pending = Request(source: source, id: id, message: text, clientRequestId: UUID().uuidString.lowercased(),
                        openCall: isCall ? true : nil, workSampleId: sample)
    }
    return pending
  }
}

/// Only structured context from a direct message becomes a post link. Never infer
/// an attachment from ordinary message text or send credentials to its URL.
public struct CaptroInterestContext: Codable, Hashable {
  let postId, title, url, message: String
  var sampleId: String?
  var workSample: CaptroInterestContext? {
    guard let sampleId else { return nil }
    let context = CaptroInterestContext(postId: sampleId, title: "Work sample", url: "https://captro.app/post/" + sampleId, message: message)
    return context.isValid ? context : nil
  }

  var isValid: Bool {
    postId.range(of: #"^[a-zA-Z0-9_-]{1,120}$"#, options: .regularExpression) != nil &&
      url == "https://captro.app/post/" + postId &&
      !title.isEmpty && !message.isEmpty
  }
}
