import SwiftUI
import UIKit

/// Only opaque navigation references persist. Never a browser bearer, amount,
/// account credential, or cached assertion that payment succeeded.
struct CaptroSupportOrigin: Codable, Equatable {
  let handoffID: String
  let buyerID: String
  let creatorID: String
  let postID: String?
  let createdAt: Date
}

@MainActor final class CaptroSupportReturnStore: ObservableObject {
  @Published var pendingPurchaseID: String?
  private let defaults: UserDefaults
  private let clock: () -> Date
  private let key = "captro.support.origin.v1"
  init(defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init) {
    self.defaults = defaults; self.clock = clock
  }
  private var recent: [CaptroSupportOrigin] {
    guard let data = defaults.data(forKey: key),
      let values = try? JSONDecoder().decode([CaptroSupportOrigin].self, from: data) else { return [] }
    return values.filter { clock().timeIntervalSince($0.createdAt) >= 0 && clock().timeIntervalSince($0.createdAt) < 7 * 86400 }
  }
  func remember(handoffID: String, buyerID: String, creatorID: String, postID: String?) {
    guard UUID(uuidString: handoffID) != nil, !buyerID.isEmpty, !creatorID.isEmpty else { return }
    var values = recent.filter { $0.handoffID != handoffID }
    values.insert(CaptroSupportOrigin(handoffID: handoffID, buyerID: buyerID, creatorID: creatorID, postID: postID, createdAt: clock()), at: 0)
    if let data = try? JSONEncoder().encode(Array(values.prefix(8))) { defaults.set(data, forKey: key) }
  }
  func origin(handoffID: String?, buyerID: String) -> CaptroSupportOrigin? {
    recent.first { $0.handoffID == handoffID && $0.buyerID == buyerID }
  }
  func forget(accountID: String) {
    if let data = try? JSONEncoder().encode(recent.filter { $0.buyerID != accountID }) { defaults.set(data, forKey: key) }
    pendingPurchaseID = nil
  }
}
