import CryptoKit
import Darwin
import Foundation
import ImageIO
import UIKit
import os
#if canImport(MetricKit)
import MetricKit
#endif

public enum MIRAApplePerformanceLogger {
  private static let subsystem = Bundle.main.bundleIdentifier ?? "com.captro.ios"
  private static let logger = Logger(subsystem: subsystem, category: "performance")
  private static let signpostLog = OSLog(subsystem: subsystem, category: "performance")

  public static func event(_ name: String, detail: String? = nil) {
    let cleanName = sanitized(name, max: 80)
    let cleanDetail = sanitized(detail ?? "", max: 160)
    if cleanDetail.isEmpty {
      logger.info("\(cleanName, privacy: .public)")
      os_signpost(.event, log: signpostLog, name: "Captro Event", "%{public}@", cleanName as NSString)
    } else {
      logger.info("\(cleanName, privacy: .public) \(cleanDetail, privacy: .public)")
      os_signpost(.event, log: signpostLog, name: "Captro Event", "%{public}@ %{public}@", cleanName as NSString, cleanDetail as NSString)
    }
  }

  public static func beginInterval(_ name: String, detail: String? = nil) -> MIRAApplePerformanceInterval {
    let cleanName = sanitized(name, max: 80)
    let cleanDetail = sanitized(detail ?? "", max: 160)
    let id = OSSignpostID(log: signpostLog)
    os_signpost(.begin, log: signpostLog, name: "Captro Interval", signpostID: id, "%{public}@ %{public}@", cleanName as NSString, cleanDetail as NSString)
    logger.debug("begin \(cleanName, privacy: .public) \(cleanDetail, privacy: .public)")
    return MIRAApplePerformanceInterval(id: id, name: cleanName)
  }

  fileprivate static func endInterval(_ interval: MIRAApplePerformanceInterval, status: String?) {
    let cleanStatus = sanitized(status ?? "", max: 80)
    os_signpost(.end, log: signpostLog, name: "Captro Interval", signpostID: interval.id, "%{public}@ %{public}@", interval.name as NSString, cleanStatus as NSString)
    logger.debug("end \(interval.name, privacy: .public) \(cleanStatus, privacy: .public)")
  }

  private static func sanitized(_ value: String, max: Int) -> String {
    let lowered = value.lowercased()
    guard !lowered.contains("token"),
          !lowered.contains("password"),
          !lowered.contains("secret"),
          !lowered.contains("authorization"),
          !lowered.contains("message"),
          !lowered.contains("caption")
    else { return "redacted" }
    return String(value.replacingOccurrences(of: "\n", with: " ").prefix(max))
  }
}

public struct MIRAApplePerformanceInterval {
  fileprivate let id: OSSignpostID
  fileprivate let name: String

  public func end(status: String? = nil) {
    MIRAApplePerformanceLogger.endInterval(self, status: status)
  }
}

/// Local, bounded Apple diagnostics. No account identifiers or custom signpost
/// payloads are retained, and nothing is uploaded automatically. The container
/// can be retrieved with Xcode for an explicitly authorized device investigation.
final class MIRAPerformanceDiagnosticArchive: @unchecked Sendable {
  static let shared = MIRAPerformanceDiagnosticArchive()
  private let queue = DispatchQueue(label: "com.captro.diagnostic-archive", qos: .utility)
  private let directory: URL?
  private let maxFiles: Int
  private let maxBytes: Int
  private let maxAge: TimeInterval

  init(directory: URL? = nil, maxFiles: Int = 24, maxBytes: Int = 8 * 1024 * 1024, maxAge: TimeInterval = 14 * 86_400) {
    self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
      .first?.appendingPathComponent("CaptroDiagnostics", isDirectory: true)
    self.maxFiles = maxFiles
    self.maxBytes = maxBytes
    self.maxAge = maxAge
  }

  func enqueue(_ data: Data, kind: String) {
    queue.async { self.store(data, kind: kind) }
  }

  // Called only on the archive's serial utility queue (or synchronously in tests).
  func store(_ data: Data, kind: String, now: Date = Date()) {
    guard let directory, let clean = Self.sanitizedPayload(data), clean.count <= min(maxBytes, 4 * 1024 * 1024) else {
      MIRAApplePerformanceLogger.event("metrickit_archive_rejected")
      return
    }
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
      var protectedDirectory = directory
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try protectedDirectory.setResourceValues(values)
      let digest = SHA256.hash(data: clean).map { String(format: "%02x", $0) }.joined()
      let prefix = kind == "diagnostics" ? "diagnostics" : "metrics"
      let target = directory.appendingPathComponent("\(prefix)-\(digest).json")
      if !FileManager.default.fileExists(atPath: target.path) {
        try clean.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      }
      let files = try FileManager.default.contentsOfDirectory(at: directory,
        includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles])
        .filter { $0.pathExtension == "json" }
        .map { url -> (url: URL, date: Date, bytes: Int) in
          let info = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
          return (url, info.contentModificationDate ?? .distantPast, info.fileSize ?? 0)
        }.sorted { $0.date > $1.date }
      var retainedBytes = 0
      var retainedCount = 0
      for file in files {
        if now.timeIntervalSince(file.date) > maxAge || retainedCount >= maxFiles || retainedBytes + file.bytes > maxBytes {
          try FileManager.default.removeItem(at: file.url)
        } else {
          retainedCount += 1
          retainedBytes += file.bytes
        }
      }
      MIRAApplePerformanceLogger.event("metrickit_archive_saved", detail: "kind=\(prefix) files=\(retainedCount)")
    } catch {
      // File errors may contain a user/device path. Report only the category.
      MIRAApplePerformanceLogger.event("metrickit_archive_write_failed")
    }
  }

  static func sanitizedPayload(_ data: Data) -> Data? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    let allowedRoots: Set<String> = ["version", "timeStampBegin", "timeStampEnd", "metaData", "appVersion",
      "includesMultipleApplicationVersions", "cpuExceptionDiagnostics", "hangDiagnostics", "crashDiagnostics",
      "diskWriteExceptionDiagnostics", "appLaunchDiagnostics", "cpuMetrics", "memoryMetrics", "diskIOMetrics",
      "applicationLaunchMetrics", "applicationResponsivenessMetrics", "applicationExitMetrics",
      "applicationTimeMetrics", "animationMetrics", "displayMetrics", "networkTransferMetrics"]
    let omittedKeys: Set<String> = ["signpostmetrics", "applicationspecificinformation", "exceptionreason",
      "terminationreason", "virtualmemoryregioninfo", "userinfo", "userdata", "logs", "log", "customdata"]
    func clean(_ value: Any) -> Any {
      if let fields = value as? [String: Any] {
        return fields.reduce(into: [String: Any]()) { result, field in
          let key = field.key.lowercased()
          guard !omittedKeys.contains(key), !["token", "password", "secret", "authorization", "cookie", "email",
            "userid", "caption", "message", "url", "path"].contains(where: { key.contains($0) }) else { return }
          result[field.key] = clean(field.value)
        }
      }
      if let array = value as? [Any] { return array.map(clean) }
      if let string = value as? String,
         ["https://", "http://", "file://", "/Users/", "/private/"].contains(where: { string.contains($0) }) {
        return "redacted"
      }
      return value
    }
    let retained = root.filter { allowedRoots.contains($0.key) }
    guard !retained.isEmpty else { return nil }
    return try? JSONSerialization.data(withJSONObject: clean(retained), options: [.sortedKeys])
  }
}

#if canImport(MetricKit)
public final class MIRAMetricKitSubscriber: NSObject, MXMetricManagerSubscriber {
  public static let shared = MIRAMetricKitSubscriber()
  private var isStarted = false

  private override init() {}

  public func start() {
    guard !isStarted else { return }
    isStarted = true
    MXMetricManager.shared.add(self)
    MIRAApplePerformanceLogger.event("metrickit_started")
  }

  public func didReceive(_ payloads: [MXMetricPayload]) {
    MIRAApplePerformanceLogger.event("metrickit_metrics_received", detail: "count=\(payloads.count)")
    for payload in payloads {
      MIRAPerformanceDiagnosticArchive.shared.enqueue(payload.jsonRepresentation(), kind: "metrics")
    }
  }

  public func didReceive(_ payloads: [MXDiagnosticPayload]) {
    MIRAApplePerformanceLogger.event("metrickit_diagnostics_received", detail: "count=\(payloads.count)")
    for payload in payloads {
      MIRAPerformanceDiagnosticArchive.shared.enqueue(payload.jsonRepresentation(), kind: "diagnostics")
      let count = payload.crashDiagnostics?.count ?? 0
      guard count > 0 else { continue }
      // Only the count leaves the device. Stack traces and diagnostic JSON stay
      // in the existing local archive. MetricKit delivery is delayed, not live.
      let end = payload.timeStampEnd.timeIntervalSince1970
      Task { @MainActor in
        let key = "captro.crash-summary.last-period.v1"
        guard end > UserDefaults.standard.double(forKey: key) else { return }
        UserDefaults.standard.set(end, forKey: key)
        await MIRAObservability.record("app_crash_summary", category: "stability", status: "error",
          metadata: ["count": String(count)], api: MIRAAPIClient(), anonymous: true)
      }
    }
  }
}
#endif

public enum MIRAAppleRuntimeDiagnostics {
  public static func start() {
    MIRAApplePerformanceLogger.event("runtime_diagnostics_start")
    #if canImport(MetricKit)
    MIRAMetricKitSubscriber.shared.start()
    #endif
  }
}

public enum MIRAPerformanceTimeline {
  private final class Storage: @unchecked Sendable {
    let lock = NSLock()
    var emittedOnce = Set<String>()
  }

  private static let start = DispatchTime.now()
  private static let storage = Storage()

  public static func mark(_ name: String, detail: String? = nil) {
    MIRAApplePerformanceLogger.event(name, detail: detail)
    #if DEBUG
    let now = DispatchTime.now().uptimeNanoseconds
    let startedAt = start.uptimeNanoseconds
    let elapsedNanoseconds = now >= startedAt ? now - startedAt : 0
    let elapsed = Double(elapsedNanoseconds) / 1_000_000
    let detailText = detail.map { " \($0)" } ?? ""
    print("[Captro perf] mark \(name) \(Int(elapsed))ms\(detailText)")
    #endif
  }

  public static func markOnce(_ name: String, detail: String? = nil) {
    storage.lock.lock()
    let shouldEmit = storage.emittedOnce.insert(name).inserted
    storage.lock.unlock()
    if shouldEmit {
      mark(name, detail: detail)
    }
  }
}

public enum MIRAMemoryMetrics {
  public static func log(_ label: String) {
    #if DEBUG
    guard let value = residentMemoryMB() else { return }
    print("[Captro perf] memory \(label) \(Int(value))MB")
    #endif
  }

  private static func residentMemoryMB() -> Double? {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.stride / MemoryLayout<natural_t>.stride)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return nil }
    return Double(info.resident_size) / 1_048_576
  }
}

public actor MIRAPerformanceMonitor {
  public static let shared = MIRAPerformanceMonitor()

  private var activeNetworkRequests = 0
  private var activeImageDownloads = 0
  private var activeVideoPlayers = 0

  public func begin(category: String, label: String) -> Int {
    switch category {
    case "network": activeNetworkRequests += 1
    case "image": activeImageDownloads += 1
    case "video": activeVideoPlayers += 1
    default: break
    }
    let count = activeCount(for: category)
    #if DEBUG
    print("[Captro perf] begin \(category) active=\(count) \(label)")
    #endif
    return count
  }

  public func finish(category: String, label: String, elapsedMilliseconds: Double, status: String?, bytes: Int) {
    switch category {
    case "network": activeNetworkRequests = max(0, activeNetworkRequests - 1)
    case "image": activeImageDownloads = max(0, activeImageDownloads - 1)
    case "video": activeVideoPlayers = max(0, activeVideoPlayers - 1)
    default: break
    }
    #if DEBUG
    let statusText = status.map { " status=\($0)" } ?? ""
    let bytesText = bytes > 0 ? " bytes=\(bytes)" : ""
      print("[Captro perf] end \(category) active=\(activeCount(for: category)) \(Int(elapsedMilliseconds))ms\(statusText)\(bytesText) \(label)")
    #endif
  }

  private func activeCount(for category: String) -> Int {
    switch category {
    case "network": return activeNetworkRequests
    case "image": return activeImageDownloads
    case "video": return activeVideoPlayers
    default: return 0
    }
  }
}

public struct MIRAPerformanceMetric {
  private let category: String
  private let label: String
  private let start: DispatchTime

  private init(category: String, label: String) {
    self.category = category
    self.label = label
    self.start = .now()
  }

  public static func begin(category: String, label: String) async -> MIRAPerformanceMetric {
    let metric = MIRAPerformanceMetric(category: category, label: label)
    _ = await MIRAPerformanceMonitor.shared.begin(category: category, label: label)
    return metric
  }

  public func finish(status: String? = nil, bytes: Int = 0) async {
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    await MIRAPerformanceMonitor.shared.finish(
      category: category,
      label: label,
      elapsedMilliseconds: elapsed,
      status: status,
      bytes: bytes
    )
    MIRAApplePerformanceLogger.event("\(category)_complete", detail: "status=\(status ?? "unknown") bytes=\(bytes)")
  }
}

public final class MIRAMainThreadStallMonitor {
  public static let shared = MIRAMainThreadStallMonitor()

  private var isRunning = false
  private let interval: TimeInterval = 0.35

  private init() {}

  public func start() {
    #if DEBUG
    guard !isRunning else { return }
    isRunning = true
    scheduleTick(expected: Date().addingTimeInterval(interval))
    #endif
  }

  private func scheduleTick(expected: Date) {
    #if DEBUG
    DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [weak self] in
      guard let self, self.isRunning else { return }
      let drift = Date().timeIntervalSince(expected)
      if drift > 0.10 {
        print("[Captro perf] main-thread stall \(Int(drift * 1000))ms")
      }
      self.scheduleTick(expected: Date().addingTimeInterval(self.interval))
    }
    #endif
  }
}

public enum MIRALocalJSONCache {
  private static let feedIOLock = NSLock()
  private static let homeSnapshotKeys = ["native.main.feed.v7.cache_first", "native.main.feed.v7", "native.main.public.feed.v1", "native.discover.stories.v6.cache_first"]
  private static var feedGeneration = UUID()
  private static let accountScopeKey = "native.cache.account_scope.v1"

  // Set synchronously before publishing a new auth state. The scope is part of
  // every filename, so a previous account's disk snapshots cannot hydrate a
  // newly signed-in account while asynchronous cleanup is still running.
  public static func setAccountScope(userId: String?) {
    let clean = userId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let next = clean.isEmpty ? "guest" : "user:\(clean)"
    feedIOLock.lock()
    defer { feedIOLock.unlock() }
    let previous = accountScope
    guard previous != next else { return }
    feedGeneration = UUID()
    UserDefaults.standard.set(next, forKey: accountScopeKey)
    // Retire only feed snapshots. The previous account's drafts have their own lifecycle.
    if let folder = timelineDirectory(scope: previous) { try? FileManager.default.removeItem(at: folder) }
    for key in homeSnapshotKeys {
      if let file = cacheFileURL(for: key, scope: previous) { try? FileManager.default.removeItem(at: file) }
    }
  }

  private static var accountScope: String {
    UserDefaults.standard.string(forKey: accountScopeKey) ?? "guest"
  }

  public static var currentScopeIdentifier: String {
    SHA256.hash(data: Data(accountScope.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  // Small composer snapshots must finish writing before iOS suspends the app.
  // Pin the account and serialize writes so an older edit cannot win a race.
  public static func draft<T: Codable>(_ type: T.Type, key: String, scope: String) -> T? {
    feedIOLock.withLock {
      guard scope == currentScopeIdentifier, let file = cacheFileURL(for: key, scope: accountScope),
            let data = try? Data(contentsOf: file) else { return nil }
      return try? JSONDecoder().decode(type, from: data)
    }
  }
  public static func writeDraft<T: Codable>(_ value: T?, key: String, scope: String) {
    feedIOLock.withLock {
      guard scope == currentScopeIdentifier, let file = cacheFileURL(for: key, scope: accountScope) else { return }
      guard let value else { try? FileManager.default.removeItem(at: file); return }
      guard let data = try? JSONEncoder().encode(value) else { return }
      try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
  }

  public static func load<T: Decodable>(_ type: T.Type, key: String, maxAge: TimeInterval = 60 * 60 * 24,
    expectedScopeIdentifier: String? = nil) async -> T? {
    let scope = accountScope
    if let expectedScopeIdentifier {
      let identifier = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
      guard identifier == expectedScopeIdentifier else { return nil }
    }
    return await Task.detached(priority: .utility) {
      guard let fileURL = cacheFileURL(for: key, scope: scope) else { return nil }
      guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
            let modified = attributes[.modificationDate] as? Date
      else { return nil }
      guard Date().timeIntervalSince(modified) <= maxAge else { return nil }
      guard let data = try? Data(contentsOf: fileURL) else { return nil }
      return try? JSONDecoder().decode(T.self, from: data)
    }.value
  }

  public static func save<T: Encodable>(_ value: T, key: String) async {
    let scope = accountScope
    await save(value, key: key, scope: scope)
  }

  public static func save<T: Encodable>(_ value: T, key: String, expectedScopeIdentifier: String) async {
    let scope = accountScope
    let identifier = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    guard identifier == expectedScopeIdentifier else { return }
    await save(value, key: key, scope: scope)
  }

  /// Pin a known owner's namespace before asynchronous persistence. Auth
  /// results must never inherit a different account's current cache scope.
  public static func save<T: Encodable>(_ value: T, key: String, accountUserID: String) async {
    await save(value, key: key, scope: "user:\(accountUserID)")
  }

  private static func save<T: Encodable>(_ value: T, key: String, scope: String) async {
    let isFeed = key.hasPrefix("timeline.") || homeSnapshotKeys.contains(key)
    let generation = feedIOLock.withLock { feedGeneration }
    await Task.detached(priority: .utility) {
      guard let data = try? JSONEncoder().encode(value) else { return }
      if isFeed {
        feedIOLock.withLock {
          guard generation == feedGeneration, scope == accountScope,
                let file = cacheFileURL(for: key, scope: scope) else { return }
          try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
      } else if let file = cacheFileURL(for: key, scope: scope) {
        try? data.write(to: file, options: [.atomic])
      }
    }.value
  }

  public static func remove(key: String, expectedScopeIdentifier: String? = nil) async {
    let scope = accountScope
    if let expectedScopeIdentifier {
      let identifier = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
      guard identifier == expectedScopeIdentifier else { return }
    }
    await Task.detached(priority: .utility) {
      guard let fileURL = cacheFileURL(for: key, scope: scope) else { return }
      try? FileManager.default.removeItem(at: fileURL)
    }.value
  }

  public static func removeAll() async {
    await Task.detached(priority: .utility) {
      guard let directory = cacheDirectory() else { return }
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }.value
  }

  public static func trim(maxAge: TimeInterval = 60 * 60 * 24 * 7) async {
    await Task.detached(priority: .utility) {
      guard let directory = cacheDirectory(),
            let files = try? FileManager.default.contentsOfDirectory(
              at: directory,
              includingPropertiesForKeys: [.contentModificationDateKey],
              options: [.skipsHiddenFiles]
            )
      else { return }
      let cutoff = Date().addingTimeInterval(-maxAge)
      for file in files {
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if modified < cutoff {
          try? FileManager.default.removeItem(at: file)
        }
      }
    }.value
  }

  static func discardTeaFeedSnapshots() {
    feedIOLock.withLock {
      feedGeneration = UUID()
      if let folder = timelineDirectory(scope: accountScope) { try? FileManager.default.removeItem(at: folder) }
    }
  }

  private static func timelineDirectory(scope: String) -> URL? {
    let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    return cacheDirectory()?.appendingPathComponent("timeline-" + digest, isDirectory: true)
  }

  private static func cacheFileURL(for key: String, scope: String) -> URL? {
    guard var directory = cacheDirectory() else { return nil }
    if key.hasPrefix("timeline.") {
      guard scope == accountScope, let folder = timelineDirectory(scope: scope) else { return nil }
      directory = folder
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let digest = SHA256.hash(data: Data("\(scope):\(key)".utf8)).map { String(format: "%02x", $0) }.joined()
    return directory.appendingPathComponent("\(digest).json")
  }

  private static func cacheDirectory() -> URL? {
    guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
    let directory = caches.appendingPathComponent("MIRAJSONCache", isDirectory: true)
    if !FileManager.default.fileExists(atPath: directory.path) {
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    return directory
  }
}

public enum MIRAImageDiskCache {
  public static func image(
    for url: URL,
    maxPixelSize: CGFloat = MIRAMediaSizing.feedTargetHeight,
    scope: String = MIRALocalJSONCache.currentScopeIdentifier
  ) async -> UIImage? {
    await Task.detached(priority: .utility) {
      guard let fileURL = cacheFileURL(for: url.absoluteString, scope: scope),
            let data = try? Data(contentsOf: fileURL)
      else { return nil }
      return decodedImage(from: data, maxPixelSize: maxPixelSize)
    }.value
  }

  public static func store(
    data: Data,
    for url: URL,
    scope: String = MIRALocalJSONCache.currentScopeIdentifier
  ) async {
    await Task.detached(priority: .utility) {
      guard let fileURL = cacheFileURL(for: url.absoluteString, scope: scope) else { return }
      try? data.write(to: fileURL, options: [.atomic])
    }.value
  }

  @discardableResult
  public static func clear() async -> Bool {
    await Task.detached(priority: .utility) {
      guard let directory = cacheDirectory(),
            let files = try? FileManager.default.contentsOfDirectory(
              at: directory,
              includingPropertiesForKeys: nil,
              options: [.skipsHiddenFiles]
            )
      else { return false }
      var didClearAll = true
      for file in files {
        do { try FileManager.default.removeItem(at: file) }
        catch { didClearAll = false }
      }
      return didClearAll
    }.value
  }

  public static func trim(maxAge: TimeInterval = 60 * 60 * 24 * 14, maxBytes: Int = 700 * 1024 * 1024) async {
    await Task.detached(priority: .utility) {
      guard let directory = cacheDirectory(),
            let files = try? FileManager.default.contentsOfDirectory(
              at: directory,
              includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
              options: [.skipsHiddenFiles]
            )
      else { return }
      let cutoff = Date().addingTimeInterval(-maxAge)
      var totalBytes = 0
      let entries = files.map { file -> (url: URL, modified: Date, size: Int) in
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return (file, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
      }.sorted { $0.modified < $1.modified }

      for entry in entries {
        totalBytes += entry.size
        if entry.modified < cutoff {
          try? FileManager.default.removeItem(at: entry.url)
        }
      }

      if totalBytes > maxBytes {
        var bytesToRemove = totalBytes - maxBytes
        for entry in entries where bytesToRemove > 0 {
          try? FileManager.default.removeItem(at: entry.url)
          bytesToRemove -= entry.size
        }
      }
    }.value
  }

  public static func decode(_ data: Data, maxPixelSize: CGFloat = MIRAMediaSizing.feedTargetHeight) async -> UIImage? {
    await Task.detached(priority: .userInitiated) {
      decodedImage(from: data, maxPixelSize: maxPixelSize)
    }.value
  }

  private static func decodedImage(from data: Data, maxPixelSize: CGFloat) -> UIImage? {
#if CAPTRO_PERFORMANCE_REVIEW
    let work = CaptroScrollWorkMetrics.begin()
    defer { CaptroScrollWorkMetrics.end("imageDecode", start: work) }
#endif
    let options = [
      kCGImageSourceShouldCache: false
    ] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
      return UIImage(data: data)
    }
    let thumbnailOptions = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ] as CFDictionary
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else {
      return UIImage(data: data)
    }
    return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
  }

  private static func cacheFileURL(for key: String, scope: String) -> URL? {
    guard let directory = cacheDirectory() else { return nil }
    let digest = SHA256.hash(data: Data("\(scope):\(key)".utf8)).map { String(format: "%02x", $0) }.joined()
    return directory.appendingPathComponent("\(digest).img")
  }

  private static func cacheDirectory() -> URL? {
    guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
    let directory = caches.appendingPathComponent("MIRAImageCache", isDirectory: true)
    if !FileManager.default.fileExists(atPath: directory.path) {
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    return directory
  }
}
