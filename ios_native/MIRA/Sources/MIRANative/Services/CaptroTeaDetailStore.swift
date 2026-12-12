import Foundation
import Combine

@MainActor final class CaptroInterestReceipts: ObservableObject {
  @Published private(set) var sent: Set<CaptroTeaDestination> = []
  // A lost acknowledgement must not produce a new send key if the sheet is
  // dismissed and reopened. These private drafts live only in this account scope.
  private var attempts: [CaptroTeaDestination: CaptroListingInterest] = [:]

  func remember(_ draft: CaptroListingInterest, for destination: CaptroTeaDestination) {
    attempts[destination] = draft
  }

  func restoring(_ draft: CaptroListingInterest, for destination: CaptroTeaDestination) -> CaptroListingInterest {
    guard let prior = attempts[destination] else { return draft }
    var current = draft
    current.restore(prior.pending, from: prior.scope)
    return current
  }

  func confirm(_ destination: CaptroTeaDestination) {
    attempts[destination] = nil
    sent.insert(destination)
  }
}

/// A bounded presentation cache on the existing API client, never an authority
/// for access, payment, capacity or price. No private snapshots persist to disk.
@MainActor
final class CaptroTeaDetailStore {
  struct Snapshot {
    let detail: CaptroTeaDetails
    let receivedAt: Date
    var invalidated = false
  }
  private struct Flight {
    let id: UUID
    let task: Task<CaptroTeaDetails, Error>
  }
  private let scope: () -> String
  private let fetch: (String) async throws -> CaptroTeaDetails
  private let now: () -> Date
  private var activeScope: String?
  private var snapshots: [String: Snapshot] = [:]
  private var flights: [String: Flight] = [:]
  private var latest: [String: UUID] = [:]
  private var unavailable: [String: Date] = [:]
  private var viewports: [String: CaptroFeedViewport] = [:]
  let listViewport = CaptroFeedViewport()
  struct Listing { let entries: [CaptroTeaEntry]; let cursor: String?; let receivedAt: Date }
  private var listing: Listing?
  private let freshness: TimeInterval = 60
  private let retention: TimeInterval = 600

  init(scope: @escaping () -> String, now: @escaping () -> Date = Date.init,
       fetch: @escaping (String) async throws -> CaptroTeaDetails) {
    self.scope = scope; self.now = now; self.fetch = fetch
  }

  private var receipts = CaptroInterestReceipts()
  var interestReceipts: CaptroInterestReceipts {
    synchronizeScope()
    return receipts
  }

  func wasUnavailable(_ entry: CaptroTeaEntry) -> Bool {
    synchronizeScope()
    guard let key = entry.destination.detailPath else { return true }
    return unavailable[key] != nil
  }

  func snapshot(for entry: CaptroTeaEntry) -> CaptroTeaDetails? {
    synchronizeScope()
    guard let key = entry.destination.detailPath, let value = snapshots[key],
          now().timeIntervalSince(value.receivedAt) < retention else { return nil }
    return value.detail
  }

  func cachedListing() -> Listing? {
    synchronizeScope()
    guard let listing, now().timeIntervalSince(listing.receivedAt) < retention else { return nil }
    return listing
  }
  func saveListing(_ entries: [CaptroTeaEntry], cursor: String?) {
    synchronizeScope(); listing = Listing(entries: entries, cursor: cursor, receivedAt: now())
  }
  func viewport(for entry: CaptroTeaEntry) -> CaptroFeedViewport {
    synchronizeScope()
    let key = entry.destination.detailPath ?? entry.id
    if let viewport = viewports[key] { return viewport }
    let viewport = CaptroFeedViewport(); viewport.select(key); viewport.updateOrder([entry.id])
    viewports[key] = viewport
    if viewports.count > 24, let old = viewports.keys.first(where: { $0 != key }) { viewports[old] = nil }
    return viewport
  }

  func load(_ entry: CaptroTeaEntry, force: Bool = false) async throws -> CaptroTeaDetails {
    synchronizeScope()
    guard let key = entry.destination.detailPath else { throw MIRAAPIError.badStatus(404) }
    if !force, let value = snapshots[key], !value.invalidated,
       now().timeIntervalSince(value.receivedAt) < freshness { return value.detail }
    let owner = activeScope
    let flight: Flight
    if let existing = flights[key] { flight = existing }
    else {
      let task = Task { try await fetch(key) }
      flight = Flight(id: UUID(), task: task)
      flights[key] = flight
      latest[key] = flight.id
    }
    do {
      let detail = try await flight.task.value
      guard scope() == owner, latest[key] == flight.id else { throw CancellationError() }
      guard detail.item.destination == entry.destination,
            detail.business != nil || (detail.post != nil && detail.commerce != nil) else {
        snapshots[key] = nil
        throw MIRAAPIError.decodingFailed
      }
      unavailable[key] = nil
      snapshots[key] = Snapshot(detail: detail, receivedAt: now())
      // Completion remains available to all subscribers until their resumes finish.
      // A new request uses the fresh snapshot; subsequent force reads get new work.
      flights[key] = nil
      if snapshots.count > 24, let oldest = snapshots.min(by: { $0.value.receivedAt < $1.value.receivedAt })?.key {
        snapshots[oldest] = nil
        latest[oldest] = nil
      }
      return detail
    } catch {
      if scope() == owner, latest[key] == flight.id {
        let status: Int?
        switch error {
        case MIRAAPIError.server(let code, _, _): status = code
        case MIRAAPIError.badStatus(let code): status = code
        default: status = nil
        }
        if let status, [401, 403, 404, 410].contains(status) {
          snapshots[key] = nil
          unavailable[key] = now()
          if unavailable.count > 64, let oldest = unavailable.min(by: { $0.value < $1.value })?.key {
            unavailable[oldest] = nil
          }
        }
        if flights[key]?.id == flight.id { flights[key] = nil }
        latest[key] = nil
      }
      throw error
    }
  }

  /// Any attempted mutation can have committed despite a lost response.
  /// Keep display data, but require a fresh read on the next visit.
  func invalidate(discard: Bool = false) {
    synchronizeScope()
    listing = nil
    if discard { snapshots.removeAll(); viewports.removeAll(); receipts = CaptroInterestReceipts() }
    for key in snapshots.keys { snapshots[key]?.invalidated = true }
    for value in flights.values { value.task.cancel() }
    flights.removeAll()
    latest.removeAll()
  }

  func updateCommerce(postID: String, commerce: CaptroCommerceDetails) {
    synchronizeScope()
    for (key, value) in snapshots where value.detail.post?.id == postID {
      let old = value.detail
      let updated = CaptroTeaDetails(item: old.item, post: old.post, commerce: commerce,
                                     business: old.business, linkedEvents: old.linkedEvents)
      // Update the viewer's action result immediately, but still refresh the
      // entity's visibility and other facts on its next visit.
      snapshots[key] = Snapshot(detail: updated, receivedAt: value.receivedAt, invalidated: true)
    }
  }

  private func synchronizeScope() {
    let current = scope()
    guard current != activeScope else { return }
    for value in flights.values { value.task.cancel() }
    flights.removeAll(); latest.removeAll(); snapshots.removeAll(); unavailable.removeAll(); viewports.removeAll(); listing = nil
    listViewport.select("tea-list:" + current); listViewport.updateOrder([]); listViewport.setActive(false)
    receipts = CaptroInterestReceipts()
    activeScope = current
  }
}
