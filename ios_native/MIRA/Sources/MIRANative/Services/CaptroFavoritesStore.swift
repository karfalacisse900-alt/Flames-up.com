import Foundation
import SwiftUI

struct CaptroFavoriteState: Codable, Equatable {
  var postId: String
  var saved: Bool
  var revision: Int
  var collectionIds: [String]
}
struct CaptroFavoriteCollection: Decodable, Identifiable {
  let id: String
  let name: String
  let count: Int
  var previews: [MIRAPost]?
}
struct CaptroFavoriteEntry: Decodable, Identifiable {
  let id: String
  let post: MIRAPost?
}
struct CaptroFavoritePage: Decodable {
  let collections: [CaptroFavoriteCollection]
  let entries: [CaptroFavoriteEntry]
  let hasMore: Bool
  let nextOffset: Int
}
private struct FavoriteResponse: Decodable {
  let state: CaptroFavoriteState?
  let collections: [CaptroFavoriteCollection]
}
private struct FavoriteWrite: Encodable {
  let saved: Bool
  let collectionIds: [String]
  let expectedRevision: Int
  let requestId: String
}

/// One account-scoped owner, shared by Home, Details and Me. No media or scroll state.
@MainActor final class CaptroFavoritesStore: ObservableObject {
  @Published private(set) var states: [String: CaptroFavoriteState] = [:]
  @Published private(set) var collections: [CaptroFavoriteCollection] = []
  @Published private(set) var busy: Set<String> = []
  @Published private(set) var accountID = ""
  @Published private(set) var notice: String?
  @Published private(set) var noticeAction: String?
  @Published private(set) var changeVersion = 0
  private unowned let api: MIRAAPIClient
  private var epoch = UUID()
  private var toggleTargets: [String: Bool] = [:]
  private var postVersions: [String: Int] = [:]
  private var reads: [String: UUID] = [:]
  private var collectionVersion = 0
  private var noticeTask: Task<Void, Never>?
  private var action: (() async -> Void)?
  init(api: MIRAAPIClient) { self.api = api }

  func configure(accountID: String) {
    guard self.accountID != accountID else { return }
    epoch = UUID(); self.accountID = accountID
    toggleTargets = [:]
    states = [:]; collections = []; busy = []; postVersions = [:]; reads = [:]; collectionVersion += 1; dismissNotice()
    changeVersion += 1
  }
  func isSaved(_ post: MIRAPost) -> Bool { states[post.id]?.saved ?? post.viewerSaved }
  func requireAccount() -> Bool {
    guard !accountID.isEmpty else { show("Sign in to use Favorites."); return false }
    return true
  }
  private func path(_ id: String) -> String {
    "/favorites/posts/" + (id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? id)
  }
  func loadState(postID: String) async throws -> CaptroFavoriteState {
    let generation = epoch
    let version = postVersions[postID, default: 0]
    let read = UUID(); reads[postID] = read
    guard requireAccount() else { throw CancellationError() }
    let response: FavoriteResponse = try await api.get(path(postID))
    guard generation == epoch, reads[postID] == read, version == postVersions[postID, default: 0],
          let state = response.state, state.postId == postID else { throw CancellationError() }
    if !busy.contains(postID) { states[postID] = state }
    return state
  }
  func page(collectionID: String? = nil, offset: Int = 0) async throws -> CaptroFavoritePage {
    let generation = epoch
    let version = collectionVersion
    guard requireAccount() else { throw CancellationError() }
    var query = "/favorites?offset=\(offset)"
    if let collectionID { query += "&collection_id=\(collectionID)" }
    let page: CaptroFavoritePage = try await api.get(query)
    guard generation == epoch, version == collectionVersion else { throw CancellationError() }
    collections = page.collections
    return page
  }
  func canToggle(postID: String) -> Bool {
    !busy.contains(postID) || toggleTargets[postID] != nil
  }

  func toggle(_ post: MIRAPost) async {
    let postID = post.id
    guard requireAccount(), canToggle(postID: postID) else { return }
    let shown = states[postID] ?? CaptroFavoriteState(postId: postID, saved: post.viewerSaved, revision: 0, collectionIds: [])
    let alreadySyncing = toggleTargets[postID] != nil
    let desired = !(toggleTargets[postID] ?? shown.saved)
    toggleTargets[postID] = desired
    if !alreadySyncing { busy.insert(postID); dismissNotice() }
    states[postID] = CaptroFavoriteState(postId: postID, saved: desired, revision: shown.revision, collectionIds: shown.collectionIds)
    CaptroHaptics.light()
    guard !alreadySyncing else { return }
    await drainToggles(postID: postID, fallback: shown)
  }

  private func drainToggles(postID: String, fallback: CaptroFavoriteState) async {
    let generation = epoch
    postVersions[postID, default: 0] += 1
    var confirmed = fallback
    var original: CaptroFavoriteState?
    var pendingWrite: FavoriteWrite?
    var performedWrite = false
    do {
      // Obtain the revision and memberships once. A picker read must not
      // cancel this owned read, and responses must not replace newer tap intent.
      let initial: FavoriteResponse = try await api.get(path(postID))
      guard generation == epoch else { return }
      guard let baseline = initial.state, baseline.postId == postID else { throw MIRAAPIError.badStatus(502) }
      original = baseline
      confirmed = baseline

      while let desired = toggleTargets[postID], desired != confirmed.saved {
        let ids = desired ? baseline.collectionIds : []
        let write = FavoriteWrite(saved: desired, collectionIds: ids, expectedRevision: confirmed.revision, requestId: UUID().uuidString)
        pendingWrite = write
        collectionVersion += 1
        let collectionsAtStart = collectionVersion
        let result: FavoriteResponse = try await api.put(path(postID), body: write)
        guard generation == epoch else { return }
        guard let state = result.state, state.postId == postID, state.saved == desired else { throw MIRAAPIError.badStatus(502) }
        confirmed = state
        performedWrite = true
        if collectionsAtStart == collectionVersion { collections = result.collections }
      }

      finishToggles(postID: postID, confirmed: confirmed)
      if performedWrite || fallback.saved != confirmed.saved {
        changeVersion += 1
        MIRAPostEngagementSync.publish(.init(postId: postID, saved: confirmed.saved))
      }
      if performedWrite, !confirmed.saved, baseline.saved {
        let restoredIDs = baseline.collectionIds
        let version = postVersions[postID, default: 0]
        let previous = confirmed
        show("Removed from Favorites", actionTitle: "Undo") { [weak self] in
          guard let self, self.epoch == generation, self.postVersions[postID, default: 0] == version else { return }
          _ = await self.write(previous: previous, saved: true, ids: restoredIDs, requestID: UUID().uuidString)
        }
      } else if performedWrite, confirmed.saved, !baseline.saved {
        show("Saved to Favorites")
      }
    } catch {
      guard generation == epoch else { return }
      let latestTarget = toggleTargets[postID] ?? confirmed.saved
      finishToggles(postID: postID, confirmed: confirmed)
      if performedWrite || original.map({ $0.saved != fallback.saved }) == true {
        changeVersion += 1
        MIRAPostEngagementSync.publish(.init(postId: postID, saved: confirmed.saved))
      }
      let version = postVersions[postID, default: 0]
      if let apiError = error as? MIRAAPIError, case .server(status: 409, code: _, detail: _) = apiError {
        show("Favorites changed elsewhere. Reload before choosing again.", actionTitle: "Reload") { [weak self] in
          guard let self, self.epoch == generation, self.postVersions[postID, default: 0] == version else { return }
          do {
            let fresh = try await self.loadState(postID: postID)
            MIRAPostEngagementSync.publish(.init(postId: postID, saved: fresh.saved))
            self.changeVersion += 1
          } catch is CancellationError {} catch { self.show("Couldn’t reload Favorites. Please try again.") }
        }
      } else if let pendingWrite, latestTarget == pendingWrite.saved {
        // An ambiguous network failure can mean the write landed; replay its
        // exact idempotency key, still subject to the original revision check.
        let previous = confirmed
        show("Couldn’t update Favorites. Try again.", actionTitle: "Retry") { [weak self] in
          guard let self, self.epoch == generation, self.postVersions[postID, default: 0] == version else { return }
          _ = await self.write(previous: previous, saved: pendingWrite.saved, ids: pendingWrite.collectionIds, requestID: pendingWrite.requestId)
        }
      } else {
        // The latest intent differs from the failed write, or the read failed.
        // Reconcile with a fresh read instead of replaying a superseded tap.
        let previous = confirmed
        show("Couldn’t update Favorites. Try again.", actionTitle: "Retry") { [weak self] in
          guard let self, self.epoch == generation, self.postVersions[postID, default: 0] == version,
                !self.busy.contains(postID) else { return }
          self.toggleTargets[postID] = latestTarget
          self.busy.insert(postID)
          var optimistic = previous
          optimistic.saved = latestTarget
          self.states[postID] = optimistic
          await self.drainToggles(postID: postID, fallback: previous)
        }
      }
    }
  }

  private func finishToggles(postID: String, confirmed: CaptroFavoriteState) {
    // Also invalidate reads that started while the optimistic queue was active.
    postVersions[postID, default: 0] += 1
    states[postID] = confirmed
    toggleTargets[postID] = nil
    busy.remove(postID)
  }

  func organize(previous: CaptroFavoriteState, collectionIDs: Set<String>) async -> Bool {
    guard collectionIDs.count <= 20 else { show("Choose up to 20 collections."); return false }
    return await write(previous: previous, saved: true, ids: Array(collectionIDs).sorted(), requestID: UUID().uuidString)
  }
  func remove(state: CaptroFavoriteState) async {
    _ = await write(previous: state, saved: false, ids: [], requestID: UUID().uuidString)
  }
  private func write(previous: CaptroFavoriteState, saved: Bool, ids: [String], requestID: String) async -> Bool {
    guard requireAccount(), !busy.contains(previous.postId) else { return false }
    let generation = epoch, postID = previous.postId
    postVersions[postID, default: 0] += 1
    collectionVersion += 1
    let collectionsAtStart = collectionVersion
    busy.insert(postID)
    states[postID] = CaptroFavoriteState(postId: postID, saved: saved, revision: previous.revision, collectionIds: ids)
    do {
      let result: FavoriteResponse = try await api.put(path(postID), body: FavoriteWrite(saved: saved,
        collectionIds: ids, expectedRevision: previous.revision, requestId: requestID))
      guard generation == epoch else { return false }
      guard let confirmed = result.state, confirmed.postId == postID else { throw MIRAAPIError.badStatus(502) }
      states[postID] = confirmed
      if collectionsAtStart == collectionVersion { collections = result.collections }
      busy.remove(postID); changeVersion += 1
      // Private save-only notification; never write a like/count from this response.
      MIRAPostEngagementSync.publish(.init(postId: postID, saved: confirmed.saved))
      if !saved && previous.saved {
        show("Removed from Favorites", actionTitle: "Undo") { [weak self] in
          _ = await self?.write(previous: confirmed, saved: true, ids: previous.collectionIds, requestID: UUID().uuidString)
        }
      } else { show("Saved to Favorites") }
      return true
    } catch {
      guard generation == epoch else { return false }
      states[postID] = previous; busy.remove(postID)
      if let apiError = error as? MIRAAPIError, case .server(status: 409, code: _, detail: _) = apiError {
        show("Favorites changed elsewhere. Reload before choosing again.", actionTitle: "Reload") { [weak self] in
          guard let self else { return }
          do {
            let fresh = try await self.loadState(postID: postID)
            MIRAPostEngagementSync.publish(.init(postId: postID, saved: fresh.saved))
            self.changeVersion += 1
          } catch { self.show("Couldn’t reload Favorites. Please try again.") }
        }
        return false
      }
      // Reuse the operation ID on retry: a lost response must not duplicate a write.
      show("Couldn’t update Favorites. Try again.", actionTitle: "Retry") { [weak self] in
        guard let self else { return }
        _ = await self.write(previous: previous, saved: saved, ids: ids, requestID: requestID)
      }
      return false
    }
  }
  func manageCollection(id: String? = nil, name: String? = nil) async throws {
    struct Name: Encodable { let name: String }
    let generation = epoch
    guard requireAccount() else { throw CancellationError() }
    collectionVersion += 1
    let version = collectionVersion
    let result: FavoriteResponse
    if let id, let name { result = try await api.put("/favorites/collections/\(id)", body: Name(name: name)) }
    else if let id { result = try await api.delete("/favorites/collections/\(id)") }
    else { result = try await api.post("/favorites/collections", body: Name(name: name ?? "")) }
    guard generation == epoch else { throw CancellationError() }
    if version == collectionVersion { collections = result.collections }
    if name == nil { states = states.filter { busy.contains($0.key) } } // idle memberships require fresh revisions
    changeVersion += 1
  }
  func runNoticeAction() async { let selected = action; dismissNotice(); await selected?() }
  func dismissNotice() { noticeTask?.cancel(); notice = nil; noticeAction = nil; action = nil }
  private func show(_ message: String, actionTitle: String? = nil, action: (() async -> Void)? = nil) {
    noticeTask?.cancel(); notice = message; noticeAction = actionTitle; self.action = action
    if actionTitle != "Retry" {
      noticeTask = Task { [weak self] in
        try? await Task.sleep(for: .seconds(actionTitle == nil ? 3 : 8))
        guard !Task.isCancelled else { return }; self?.dismissNotice()
      }
    }
  }
}
