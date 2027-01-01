import AVFoundation
import SwiftUI
import UIKit

/// Real attachments, inside the Stamp surface; never inside its navigation Button.
struct CaptroStampAudio: View {
  let post: MIRAPost
  let api: MIRAAPIClient
  var isActive = true
  var mediaMuted: Binding<Bool>?
  private var playing: Bool { mediaMuted.map { !$0.wrappedValue && isActive } ?? music.playing }
  @StateObject private var music = CaptroStampMusicPlayback()
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if post.hasAudio {
        HStack(spacing: 8) {
          Button {
            if let mediaMuted { mediaMuted.wrappedValue.toggle() }
            else { Task { await music.toggle(post: post, api: api) } }
          } label: {
            Group {
              if music.loading { ProgressView() }
              else { Image(systemName: playing ? "pause.fill" : "play.fill") }
            }.frame(width: 44, height: 44)
          }.disabled(music.loading)
            .accessibilityLabel(playing ? "Pause attached music" : "Play attached music")
          VStack(alignment: .leading, spacing: 2) {
            Text(post.audioDisplayTitle ?? "Music").font(.subheadline).lineLimit(2)
            Text(post.audioDisplayArtist ?? "Audius").font(.caption).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
        }.accessibilityIdentifier("stamp.music")
        if let error = music.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
      }
    }
    .buttonStyle(.plain).foregroundStyle(MIRATheme.Color.textPrimary)
    .onDisappear { stopOwnedPlayback() }
    .onChange(of: isActive) { _, active in if !active { stopOwnedPlayback() } }
    .onReceive(NotificationCenter.default.publisher(for: .miraPlaybackShouldPause)) { note in
      if (note.object as? String) != "stamp_music_started:\(post.id)" { music.stop() }
    }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in music.stop() }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in music.stop() }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
      if let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
         AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable { music.stop() }
    }
  }
  private func stopOwnedPlayback() {
    music.stop()
  }
}

struct CaptroPostSoundtrack: Hashable {
  let id: String
  let postID: String?
  let stream: String?
  let start: Int
  let duration: Int?
  let loops: Bool

  init?(_ post: MIRAPost) {
    guard post.hasAudio, let id = post.audioTrackId else { return nil }
    self.id = id
    postID = post.id
    // Resolve on playback so a saved or expired CDN URL cannot bypass track removal.
    stream = nil
    start = post.audioStartTime ?? 0
    loops = !post.containsVideoMedia
    duration = post.audioDuration
  }

  init?(story: MIRAStatusPreview) {
    guard story.hasAudio, let id = story.audioTrackId,
          id.range(of: "^[A-Za-z0-9_-]{1,80}$", options: .regularExpression) != nil else { return nil }
    self.id = id
    postID = nil
    stream = nil // Resolve by ID so a revoked track cannot play from a saved URL.
    start = max(0, story.audioStartTime ?? 0)
    duration = min(60, max(1, story.audioDuration ?? story.durationSeconds ?? MIRAStatusPreview.photoSeconds))
    loops = false
  }

  init(_ track: MIRAAudiusTrack, loops: Bool = true) {
    self.loops = loops
    postID = nil
    id = track.resolvedTrackId
    stream = track.streamUrl
    start = max(0, track.clipStart ?? 0)
    let length = max(1, track.clipDuration ?? track.duration ?? 30)
    duration = loops ? min(30, length) : length
  }
}

struct CaptroVideoSoundOutput: Equatable {
  let source: String
  let music: CaptroStampMusicPlayback

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.source == rhs.source && lhs.music === rhs.music
  }
}

private struct CaptroVideoSoundOutputKey: EnvironmentKey {
  static let defaultValue: CaptroVideoSoundOutput? = nil
}

extension EnvironmentValues {
  var captroVideoSoundOutput: CaptroVideoSoundOutput? {
    get { self[CaptroVideoSoundOutputKey.self] }
    set { self[CaptroVideoSoundOutputKey.self] = newValue }
  }
}

extension View {
  func captroSoundtrack(track: CaptroPostSoundtrack?, api: MIRAAPIClient, active: Bool, isPostDetail: Bool = false, videoSource: String? = nil) -> some View {
    modifier(CaptroSoundtrackModifier(track: track, api: api, active: active, isPostDetail: isPostDetail, videoSource: videoSource))
  }
}

private struct CaptroSoundtrackModifier: ViewModifier {
  let track: CaptroPostSoundtrack?
  let api: MIRAAPIClient
  let active: Bool
  let isPostDetail: Bool
  let videoSource: String?
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var music = CaptroStampMusicPlayback()
  @State private var retry = 0
  func body(content: Content) -> some View {
    let requested = active && scenePhase == .active ? track : nil
    let source = track == nil ? nil : videoSource
    content
      .environment(\.captroVideoSoundOutput, source.map { CaptroVideoSoundOutput(source: $0, music: music) })
      .onChange(of: source, initial: true) { _, new in music.selectVideo(new) }
      .overlay(alignment: .bottomTrailing) {
        if requested != nil, music.error != nil {
          Button("Retry music") { retry += 1 }
            .font(.caption).padding(6).background(.regularMaterial, in: Capsule()).padding(4)
        }
      }
      .task(id: PlaybackRequest(track: requested, retry: retry)) {
        music.stop()
        music.selectVideo(source)
        if let requested, !Task.isCancelled {
          await music.start(requested, api: api, fromHome: !isPostDetail && requested.postID != nil,
            visibleSince: isPostDetail ? nil : CaptroNextSound.visibleSince(requested.postID))
        }
      }
      .onDisappear { music.stop() }
      .onReceive(NotificationCenter.default.publisher(for: .miraPlaybackShouldPause)) { note in
        // Home can finish disappearing after the pushed detail has started.
        if isPostDetail, let reason = note.object as? String,
           ["home_feed_disappeared", "home_feed_overlay", "full_media_viewer_open"].contains(reason) { return }
        music.stop()
      }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in music.stop() }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
        if let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
           AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable { music.stop() }
      }
  }
  private struct PlaybackRequest: Equatable {
    let track: CaptroPostSoundtrack?
    let retry: Int
  }
}

/// A single silent player can be handed directly to the incoming feed row.
@MainActor
final class CaptroPreparedAudio {
  let created = ProcessInfo.processInfo.systemUptime
  let player: AVPlayer
  let loop = CaptroMusicLoop()
  private var buffering: Task<Void, Never>?

  init(url: URL) {
    player = AVPlayer(url: url)
    player.isMuted = true
  }

  static func make(_ track: CaptroPostSoundtrack, api: MIRAAPIClient, buffer: Bool) async throws -> CaptroPreparedAudio {
    let resolutionStart = ProcessInfo.processInfo.systemUptime
    var stream = track.stream
    if stream?.isEmpty != false, let id = track.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
      let resolved: MIRAAudiusTrack = try await api.getFresh("/music/audius/stream/\(id)")
      stream = resolved.streamUrl
    }
    try Task.checkCancellation()
    guard let stream, let url = URL(string: stream), url.scheme == "https" else { throw MIRAAPIError.emptyResponse }
    logStage("url", since: resolutionStart)
    let audio = CaptroPreparedAudio(url: url)
    do {
      try await audio.loop.prepare(audio.player, start: track.start, duration: track.duration ?? 30, loops: track.loops,
        bufferSilently: false, measured: logStage)
      try Task.checkCancellation()
      if buffer { audio.prepareBuffer() }
      return audio
    } catch {
      audio.stop()
      throw error
    }
  }

  // Seeking completes ownership preparation. Preroll is optional background work:
  // an incoming post must not wait for it before it can use this same player.
  private func prepareBuffer() {
    buffering = Task { [weak self] in
      guard let self else { return }
      let started = ProcessInfo.processInfo.systemUptime
      let deadline = started + 5
      while player.status == .unknown && ProcessInfo.processInfo.systemUptime < deadline {
        do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
      }
      guard !Task.isCancelled, player.status == .readyToPlay else { return }
      Self.logStage("readiness", since: started)
      let start = ProcessInfo.processInfo.systemUptime
      _ = await withTaskCancellationHandler {
        await player.preroll(atRate: 1)
      } onCancel: {
        Task { @MainActor [weak self] in self?.player.cancelPendingPrerolls() }
      }
      if !Task.isCancelled { Self.logStage("preroll", since: start) }
    }
  }

  func takeForPlayback() {
    buffering?.cancel(); buffering = nil
    player.cancelPendingPrerolls()
  }

  func prepareForReturn(_ track: CaptroPostSoundtrack) async throws {
    try Task.checkCancellation()
    try await loop.rewind(player, loops: track.loops)
    try Task.checkCancellation()
    prepareBuffer()
  }

  static func logStage(_ name: String, since start: TimeInterval) {
    let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
    MIRAApplePerformanceLogger.event("music_start_stage", detail: "\(name) \(ms)ms")
  }

  func stop() {
    player.isMuted = true
    player.pause()
    takeForPlayback()
    loop.stop()
  }
}

@MainActor
enum CaptroNextSound {
  struct Slot {
    let started: TimeInterval
    var wasPlayed = false
    let task: Task<CaptroPreparedAudio, Error>
    let generation = UUID()
  }
  private static var slots: [CaptroPostSoundtrack: Slot] = [:]
  // Keep at most two heard players beside the focused row and its warm neighbors.
  private static var recentlyHeard: [CaptroPostSoundtrack] = []
  private static var scope: String?
  private static var session = UUID()
  private static var focusedID: String?
  private static var focusTime: TimeInterval?

  static func noteFocus(_ id: String?) {
    guard focusedID != id else { return }
    focusedID = id
    focusTime = id == nil ? nil : ProcessInfo.processInfo.systemUptime
  }

  fileprivate static func visibleSince(_ id: String?) -> TimeInterval? {
    guard id != nil, id == focusedID else { return nil }
    return focusTime
  }

  private static func discard(_ key: CaptroPostSoundtrack) {
    guard let slot = slots.removeValue(forKey: key) else { return }
    recentlyHeard.removeAll { $0 == key }
    slot.task.cancel()
    Task { (try? await slot.task.value)?.stop() }
  }
  static func clear() {
    for key in Array(slots.keys) { discard(key) }
    scope = nil
    session = UUID()
    noteFocus(nil)
  }

  static func playbackSession(api: MIRAAPIClient) -> UUID? {
    guard MIRAMediaNetworkPolicy.shared.current.permitsPrefetch else { return nil }
    if scope != api.presentationScope { clear(); scope = api.presentationScope }
    return session
  }

  private static func store(_ slot: Slot, for track: CaptroPostSoundtrack) {
    slots[track] = slot
    Task {
      if case .failure = await slot.task.result, slots[track]?.generation == slot.generation {
        discard(track)
      }
    }
  }

  static func prepare(_ posts: [MIRAPost], keeping focused: MIRAPost?, api: MIRAAPIClient) {
    guard playbackSession(api: api) != nil else { return }
    let wanted = posts.compactMap { CaptroPostSoundtrack($0) }
    let retained = Set(wanted + [focused.flatMap { CaptroPostSoundtrack($0) }].compactMap { $0 })
    for (key, slot) in slots where ProcessInfo.processInfo.systemUptime - slot.started >= 120
      || (!retained.contains(key) && !recentlyHeard.contains(key)) { discard(key) }
    for track in wanted where slots[track] == nil && !CaptroStampMusicPlayback.owns(track) {
      store(Slot(started: ProcessInfo.processInfo.systemUptime,
        task: Task { try await CaptroPreparedAudio.make(track, api: api, buffer: true) }), for: track)
    }
  }

  static func park(_ audio: CaptroPreparedAudio, track: CaptroPostSoundtrack, session token: UUID) {
    audio.stop()
    guard token == session, MIRAMediaNetworkPolicy.shared.current.permitsPrefetch,
          audio.player.currentItem?.status == .readyToPlay,
          ProcessInfo.processInfo.systemUptime - audio.created < 120 else { return }
    discard(track)
    recentlyHeard.append(track)
    if recentlyHeard.count > 2 { discard(recentlyHeard[0]) }
    store(Slot(started: audio.created, wasPlayed: true, task: Task {
      do {
        try await audio.prepareForReturn(track)
        return audio
      } catch {
        audio.stop()
        throw error
      }
    }), for: track)
  }

  // Keep a pending seek in the cache until the still-active caller claims
  // the player. A canceled row must not stop a newer row's player.
  static func candidate(_ track: CaptroPostSoundtrack, api: MIRAAPIClient) -> Slot? {
    guard scope == api.presentationScope, let slot = slots[track] else { return nil }
    guard ProcessInfo.processInfo.systemUptime - slot.started < 120 else { discard(track); return nil }
    return slot
  }

  static func claim(_ slot: Slot, for track: CaptroPostSoundtrack) -> Bool {
    guard slots[track]?.generation == slot.generation else { return false }
    slots.removeValue(forKey: track)
    recentlyHeard.removeAll { $0 == track }
    return true
  }
}

@MainActor final class CaptroStampMusicPlayback: ObservableObject {
  @Published var playing = false
  @Published var loading = false
  @Published var error: String?
  private var player: AVPlayer?
  private var observation: NSKeyValueObservation?
  private var statusObservation: NSKeyValueObservation?
  private var audio: CaptroPreparedAudio?
  private var returnSession: UUID?
  private let sync = CaptroVideoSoundSync()
  private var selectedVideo: String?
  private weak var videoPlayer: AVPlayer?
  private var attachedVideo: String?
  private var firstPlayback = false
  private var generation = 0
  private static weak var activeOwner: CaptroStampMusicPlayback?
  private var ownedTrack: CaptroPostSoundtrack?
  static func owns(_ track: CaptroPostSoundtrack) -> Bool { activeOwner?.ownedTrack == track }

  static func stopActive() { activeOwner?.stop() }

  func selectVideo(_ source: String?) {
    guard source != selectedVideo else { return }
    selectedVideo = source
    sync.stop()
    guard let player else { return }
    if source != nil { followVideo() }
    else if player.currentTime() < (player.currentItem?.forwardPlaybackEndTime ?? .zero) { player.play() }
  }

  func attachVideo(_ video: AVPlayer, source: String) {
    attachedVideo = source
    videoPlayer = video
    if source == selectedVideo { followVideo() }
  }

  func detachVideo(_ video: AVPlayer, source: String) {
    guard attachedVideo == source, videoPlayer === video else { return }
    attachedVideo = nil
    videoPlayer = nil
    if source == selectedVideo { sync.stop(); player?.pause() }
  }

  private func followVideo() {
    guard let audio else { return }
    guard let videoPlayer, selectedVideo == attachedVideo else { audio.player.pause(); return }
    sync.bind(video: videoPlayer, sound: audio.player, start: audio.loop.startSeconds)
  }

  func toggle(post: MIRAPost, api: MIRAAPIClient) async {
    if let player {
      if playing { player.pause(); playing = false }
      else { MIRAPlaybackCoordinator.pauseAll(reason: "stamp_music_started:\(post.id)"); player.play() }
      return
    }
    guard let track = CaptroPostSoundtrack(post) else { return }
    MIRAPlaybackCoordinator.pauseAll(reason: "stamp_music_started:\(post.id)")
    await start(track, api: api)
  }

  func start(_ track: CaptroPostSoundtrack, api: MIRAAPIClient, fromHome: Bool = false, visibleSince: TimeInterval? = nil) async {
    Self.stopActive()
    Self.activeOwner = self
    ownedTrack = track
    returnSession = fromHome ? CaptroNextSound.playbackSession(api: api) : nil
    loading = true; error = nil
    let current = generation
    do {
      let focus = ProcessInfo.processInfo.systemUptime
      var prepared: CaptroPreparedAudio?
      var revisiting = false
      while let warm = CaptroNextSound.candidate(track, api: api) {
        let result = try? await warm.task.value
        guard current == generation, !Task.isCancelled else { return }
        if CaptroNextSound.claim(warm, for: track) {
          prepared = result
          revisiting = warm.wasPlayed
          break
        }
      }
      if prepared?.player.currentItem?.status == .failed {
        prepared?.stop()
        prepared = nil
      }
      let reused = prepared != nil
      if prepared == nil { prepared = try await CaptroPreparedAudio.make(track, api: api, buffer: false) }
      guard let prepared else { throw MIRAAPIError.emptyResponse }
      guard current == generation, !Task.isCancelled else { prepared.stop(); return }
      audio = prepared
      prepared.takeForPlayback()
      MIRAPlaybackCoordinator.silenceVideoForSoundtrack()
      let sessionStart = ProcessInfo.processInfo.systemUptime
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
      try AVAudioSession.sharedInstance().setActive(true)
      CaptroPreparedAudio.logStage("session", since: sessionStart)
      let next = prepared.player
      player = next
      let source: String
      if !reused { source = "cold" }
      else if revisiting { source = "return" }
      else { source = next.currentItem?.isPlaybackLikelyToKeepUp == true ? "prepared" : "positioned" }
      firstPlayback = true
      statusObservation = next.currentItem?.observe(\.status, options: [.new]) { [weak self] item, _ in
        guard item.status == .failed else { return }
        Task { @MainActor in
          guard self?.generation == current else { return }
          self?.stop(); self?.error = "Music couldn’t play. Try again."
        }
      }
      observation = next.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
        let state = player.timeControlStatus
        Task { @MainActor in
          guard self?.generation == current else { return }
          if state == .playing, self?.firstPlayback == true {
            self?.firstPlayback = false
            let ms = Int((ProcessInfo.processInfo.systemUptime - focus) * 1000)
            MIRAApplePerformanceLogger.event("music_request_to_playing", detail: "\(source) \(ms)ms")
            if let visibleSince {
              let elapsed = Int((ProcessInfo.processInfo.systemUptime - visibleSince) * 1000)
              MIRAApplePerformanceLogger.event("music_focus_to_playing", detail: "\(source) \(elapsed)ms")
            }
          }
          self?.playing = state == .playing
          self?.loading = state == .waitingToPlayAtSpecifiedRate
        }
      }
      next.isMuted = false
      if selectedVideo != nil { followVideo() }
      else if reused { next.playImmediately(atRate: 1) } else { next.play() }
      loading = false
    } catch {
      guard current == generation else { return }
      stop(keepForReturn: false); self.error = "Music couldn’t play. Try again."
    }
  }
  func stop(keepForReturn: Bool = true) {
    if Self.activeOwner === self { Self.activeOwner = nil }
    error = nil
    generation += 1
    sync.stop()
    observation?.invalidate(); observation = nil
    statusObservation?.invalidate(); statusObservation = nil
    if keepForReturn, let audio, let track = ownedTrack, let returnSession {
      CaptroNextSound.park(audio, track: track, session: returnSession)
    } else { audio?.stop() }
    audio = nil; ownedTrack = nil; returnSession = nil
    player = nil; playing = false; loading = false
  }
}

struct CaptroSoundLabel: View {
  let title: String
  let size: CGFloat
  let width: CGFloat
  let open: () -> Void
  var body: some View {
    Button(action: open) {
      HStack(spacing: 5) {
        Image(systemName: "opticaldisc").frame(width: 1.25 * size)
        Text(title).lineLimit(1).truncationMode(.tail)
      }
      .font(.system(size: size, weight: .medium))
      .frame(width: width, alignment: .leading)
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Sound, \(title)")
    .accessibilityIdentifier("home.post.stamp.sound")
    .padding(.vertical, -10)
  }
}

struct CaptroSoundSheet: View {
  let post: MIRAPost
  let api: MIRAAPIClient
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var preview = CaptroStampMusicPlayback()
  @State private var favoriteTracks: [MIRAAudiusTrack] = []
  @State private var isFavorite = false
  @State private var isUpdatingFavorite = false
  @State private var favoriteError: String?
  @State private var favoriteRevision = 0

  private var trackId: String { post.audioTrackId ?? "" }

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack {
        Text("Sound").font(.headline)
        Spacer()
        Button { preview.stop(); dismiss() } label: {
          Image(systemName: "xmark").frame(width: 44, height: 44)
        }.accessibilityLabel("Close sound")
      }
      HStack(spacing: 12) {
        CaptroTrackArtwork(url: post.audioArtworkUrl, size: 58)
        VStack(alignment: .leading, spacing: 4) {
          Text(post.audioDisplayTitle ?? "Music").font(.headline)
          if let artist = post.audioDisplayArtist { Text(artist).foregroundStyle(.secondary) }
        }
        Spacer(minLength: 8)
        Button {
          Task { await toggleFavorite() }
        } label: {
          Image(systemName: isFavorite ? "heart.fill" : "heart")
            .font(.system(size: 21))
            .foregroundStyle(isFavorite ? MIRATheme.Color.textPrimary : MIRATheme.Color.textSecondary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .disabled(trackId.isEmpty || isUpdatingFavorite)
        .accessibilityLabel(isFavorite ? "Remove song from favorites" : "Add song to favorites")
        .accessibilityIdentifier("home.sound.favorite")
      }
      Button {
        if preview.playing || preview.loading { preview.stop() }
        else if let track = CaptroPostSoundtrack(post) { Task { await preview.start(track, api: api) } }
      } label: {
        Label(preview.playing || preview.loading ? "Stop clip" : "Play clip",
          systemImage: preview.playing || preview.loading ? "stop.fill" : "play.fill")
          .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
          .background(MIRATheme.Color.surfaceSoft, in: Capsule())
      }
      let start = max(0, post.audioStartTime ?? 0)
      let track = CaptroPostSoundtrack(post)
      let length = max(1, track?.duration ?? 30)
      Text("\(Self.time(start)) – \(Self.time(start + (track?.loops == false ? length : min(30, length))))")
        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary).frame(maxWidth: .infinity)
      if let error = preview.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
      if let favoriteError { Text(favoriteError).font(.footnote).foregroundStyle(.secondary) }
    }
    .buttonStyle(.plain).padding(.horizontal, 20).padding(.vertical, 12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .presentationBackground(.white).presentationDetents([.height(270), .medium, .large])
    .presentationDragIndicator(.visible)
    .onDisappear { preview.stop() }
    .task(id: trackId) { await loadFavorite() }
    .onChange(of: scenePhase) { _, phase in if phase != .active { preview.stop() } }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in preview.stop() }
  }

  private static func time(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

  @MainActor
  private func loadFavorite() async {
    guard !trackId.isEmpty else { return }
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    let revision = favoriteRevision
    if let cached = MIRALocalJSONCache.draft([MIRAAudiusTrack].self,
      key: "music.favorites.v1", scope: scope) {
      favoriteTracks = cached
      isFavorite = cached.contains { $0.resolvedTrackId == trackId }
    }
    do {
      let response: MIRAAudiusTrackResponse = try await api.getFresh("/music/audius/favorites")
      guard scope == MIRALocalJSONCache.currentScopeIdentifier, revision == favoriteRevision else { return }
      favoriteTracks = response.tracks
      isFavorite = response.tracks.contains { $0.resolvedTrackId == trackId }
      MIRALocalJSONCache.writeDraft(response.tracks, key: "music.favorites.v1", scope: scope)
    } catch {
      // Cached favorites remain visible when the library is temporarily unavailable.
    }
  }

  @MainActor
  private func toggleFavorite() async {
    guard !trackId.isEmpty, !isUpdatingFavorite else { return }
    let scope = MIRALocalJSONCache.currentScopeIdentifier
    let wasFavorite = isFavorite
    favoriteRevision += 1
    isUpdatingFavorite = true
    isFavorite.toggle()
    favoriteError = nil
    defer { isUpdatingFavorite = false }
    do {
      if wasFavorite {
        let encoded = trackId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trackId
        let _: EmptyResponse = try await api.delete("/music/audius/favorites/\(encoded)")
        guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
        favoriteTracks.removeAll { $0.resolvedTrackId == trackId }
      } else {
        let result: MIRAAudiusFavoriteSaveResponse = try await api.post(
          "/music/audius/favorites", body: MIRAAudiusFavoriteBody(post: post))
        guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
        if let saved = result.track {
          favoriteTracks.removeAll { $0.resolvedTrackId == trackId }
          favoriteTracks.insert(saved, at: 0)
        }
      }
      MIRALocalJSONCache.writeDraft(favoriteTracks, key: "music.favorites.v1", scope: scope)
      CaptroHaptics.light()
    } catch {
      guard scope == MIRALocalJSONCache.currentScopeIdentifier else { return }
      isFavorite = wasFavorite
      favoriteError = wasFavorite ? "Couldn't remove this favorite. Try again." : "Couldn't save this favorite. Try again."
    }
  }
}

struct CaptroTrackArtwork: View {
  let url: String?
  let size: CGFloat
  var body: some View {
    Group {
      if let url, !url.isEmpty { RemoteMediaView(url: url, isVideo: false, contentMode: .fill) }
      else { MIRATheme.Color.surfaceSoft.overlay { Image(systemName: "music.note").foregroundStyle(.secondary) } }
    }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 7))
  }
}
