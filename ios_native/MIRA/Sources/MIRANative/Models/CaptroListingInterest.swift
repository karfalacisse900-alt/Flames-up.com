import Foundation

/// The server resolves the recipient from the listing. Never encode an account,
/// audience, join, claim or checkout action in this request.
struct CaptroListingInterest {
  struct Request: Encodable, Equatable {
    let source, id, message, clientRequestId: String
  }

  struct Confirmation: Decodable {
    let sent: Bool
    let messageId, receiverId: String
  }

  let source, id, suggestion: String
  let scope: String
  let deadline: Date?
  private(set) var pending: Request?

  init?(source: String, id: String, kind: String, scope: String, deadline: Date?) {
    guard source == "post" || source == "activity", !id.isEmpty else { return nil }
    switch kind {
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

  /// Called only from Send. Keep the same key when retrying an unconfirmed delivery.
  mutating func request(_ message: String, scope current: String, at now: Date) -> Request? {
    guard canSend(message, scope: current, at: now) else { return nil }
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    if pending?.message != text {
      pending = Request(source: source, id: id, message: text, clientRequestId: UUID().uuidString.lowercased())
    }
    return pending
  }
}
