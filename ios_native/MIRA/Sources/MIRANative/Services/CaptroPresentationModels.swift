import Foundation

@MainActor final class PostThreadPresentation {
  var draft = ""
  var parentID: String?
  let viewport = CaptroFeedViewport()

  init(postID: String) {
    viewport.select(postID)
    viewport.updateOrder([postID])
  }

  func clear() {
    draft = ""
    parentID = nil
    viewport.setActive(false)
  }
}

/// Short-lived presentation reuse on the existing API client. It is never an
/// authorization cache. Scope changes synchronously clear retained models and
/// their drafts; every server result still passes the model's scope check.
@MainActor final class CaptroPresentationModels {
  private unowned let api: MIRAAPIClient
  private var scope = ""
  private var postStates: [String: PostThreadPresentation] = [:]
  private var postOrder: [String] = []
  func postState(_ id: String) -> PostThreadPresentation {
    synchronize()
    postOrder.removeAll { $0 == id }
    postOrder.append(id)
    if let saved = postStates[id] { return saved }
    let state = PostThreadPresentation(postID: id)
    postStates[id] = state
    while postOrder.count > 48 { postStates.removeValue(forKey: postOrder.removeFirst()) }
    return state
  }

  private var publicThreads: [String: (rows: [MIRAComment], saved: Date)] = [:]
  private var threadOrder: [String] = []

  func cachedPublicThread(_ id: String) -> [MIRAComment]? {
    synchronize()
    guard let thread = publicThreads[id], Date().timeIntervalSince(thread.saved) < 300 else { return nil }
    return thread.rows
  }

  func setPublicThread(_ rows: [MIRAComment]?, for id: String) {
    synchronize()
    threadOrder.removeAll { $0 == id }
    publicThreads[id] = rows.map { (rows: $0, saved: Date()) }
    if rows != nil { threadOrder.append(id) }
    while threadOrder.count > 24 { publicThreads.removeValue(forKey: threadOrder.removeFirst()) }
  }

  private var rooms: [ConversationNativeKind: ConversationNativeModel] = [:]
  private var roomOrder: [ConversationNativeKind] = []
  private var retainedDrafts: [ConversationNativeKind: String] = [:]
  private var draftOrder: [ConversationNativeKind] = []
  private var profiles: [String: UserProfileNativeModel] = [:]
  private var profileOrder: [String] = []
  init(api: MIRAAPIClient) { self.api = api }
  private func synchronize() {
    guard scope != api.presentationScope else { return }
    invalidate(); scope = api.presentationScope
  }
  func room(_ kind: ConversationNativeKind, userID: String) -> ConversationNativeModel {
    synchronize()
    roomOrder.removeAll { $0 == kind }; roomOrder.append(kind)
    if let model = rooms[kind], model.currentUserId == userID { return model }
    let model = ConversationNativeModel(kind: kind, api: api, currentUserId: userID)
    model.draft = retainedDrafts.removeValue(forKey: kind) ?? ""
    draftOrder.removeAll { $0 == kind }
    rooms[kind] = model
    // Bound heavy message models separately from small, account-private drafts.
    // Sending models stay alive for acknowledgment even when removed from reuse.
    while rooms.count > 12, let old = roomOrder.first(where: { $0 != kind }) {
      if let evicted = rooms.removeValue(forKey: old), !evicted.draft.isEmpty {
        retainedDrafts[old] = evicted.draft; draftOrder.append(old)
      }
      roomOrder.removeAll { $0 == old }
    }
    while draftOrder.count > 64 { retainedDrafts.removeValue(forKey: draftOrder.removeFirst()) }
    return model
  }
  func profile(_ id: String) -> UserProfileNativeModel {
    synchronize()
    profileOrder.removeAll { $0 == id }; profileOrder.append(id)
    if let model = profiles[id] { return model }
    let model = UserProfileNativeModel(userId: id, api: api)
    profiles[id] = model
    while profileOrder.count > 12 { profiles.removeValue(forKey: profileOrder.removeFirst())?.clearPresentation() }
    return model
  }
  func invalidate() {
    postStates.values.forEach { $0.clear() }; postStates.removeAll(); postOrder.removeAll()
    publicThreads.removeAll(); threadOrder.removeAll()
    rooms.values.forEach { $0.clearPresentation() }
    profiles.values.forEach { $0.clearPresentation() }
    rooms = [:]; roomOrder = []; profiles = [:]; profileOrder = []
    retainedDrafts = [:]; draftOrder = []
  }
  func invalidateProfileFreshness() {
    synchronize()
    profiles.values.forEach { $0.invalidateFreshness() }
  }
}
