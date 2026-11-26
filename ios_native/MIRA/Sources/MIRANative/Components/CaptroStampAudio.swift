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

struct CaptroPostSoundtrack: Equatable {
  let id: String
  let postID: String?
  let stream: String?
  let start: Int
  let duration: Int?

  init?(_ post: MIRAPost) {
    guard post.hasAudio, let id = post.audioTrackId else { return nil }
    self.id = id
    postID = post.id
    // Resolve on playback so a saved or expired CDN URL cannot bypass track removal.
    stream = nil
    start = post.audioStartTime ?? 0
    duration = post.audioDuration
  }

  init(_ track: MIRAAudiusTrack) {
    postID = nil
    id = track.resolvedTrackId
    stream = track.streamUrl
    start = max(0, track.clipStart ?? 0)
    duration = min(max(track.clipDuration ?? track.duration ?? 30, 1), 30)
  }
}

extension View {
  func captroSoundtrack(track: CaptroPostSoundtrack?, api: MIRAAPIClient, active: Bool, isPostDetail: Bool = false) -> some View {
    modifier(CaptroSoundtrackModifier(track: track, api: api, active: active, isPostDetail: isPostDetail))
  }
}

private struct CaptroSoundtrackModifier: ViewModifier {
  let track: CaptroPostSoundtrack?
  let api: MIRAAPIClient
  let active: Bool
  let isPostDetail: Bool
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var music = CaptroStampMusicPlayback()
  @State private var retry = 0
  func body(content: Content) -> some View {
    let requested = active && scenePhase == .active ? track : nil
    content
      .overlay(alignment: .bottomTrailing) {
        if requested != nil, music.error != nil {
          Button("Retry music") { retry += 1 }
            .font(.caption).padding(6).background(.regularMaterial, in: Capsule()).padding(4)
        }
      }
      .task(id: PlaybackRequest(track: requested, retry: retry)) {
        music.stop()
        if let requested, !Task.isCancelled { await music.start(requested, api: api) }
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
private final class CaptroPreparedAudio {
  let player: AVPlayer
  let loop = CaptroMusicLoop()

  init(url: URL) {
    player = AVPlayer(url: url)
    player.isMuted = true
  }

  static func make(_ track: CaptroPostSoundtrack, api: MIRAAPIClient, buffer: Bool) async throws -> CaptroPreparedAudio {
    var stream = track.stream
    if stream?.isEmpty != false, let id = track.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
      let resolved: MIRAAudiusTrack = try await api.get("/music/audius/stream/\(id)")
      stream = resolved.streamUrl
    }
    try Task.checkCancellation()
    guard let stream, let url = URL(string: stream), url.scheme == "https" else { throw MIRAAPIError.emptyResponse }
    let audio = CaptroPreparedAudio(url: url)
    do {
      try await audio.loop.prepare(audio.player, start: track.start, duration: track.duration ?? 30,
        bufferSilently: buffer)
      try Task.checkCancellation()
      return audio
    } catch {
      audio.stop()
      throw error
    }
  }

  func stop() {
    loop.stop()
    player.pause()
    player.cancelPendingPrerolls()
  }
}

@MainActor
enum CaptroNextSound {
  private static var selection: CaptroPostSoundtrack?
  private static var scope: String?
  private static var preparation: Task<CaptroPreparedAudio, Error>?

  static func clear() {
    let old = preparation
    preparation = nil
    selection = nil
    scope = nil
    old?.cancel()
    if let old { Task { (try? await old.value)?.stop() } }
  }

  static func prepare(_ post: MIRAPost?, api: MIRAAPIClient) {
    let next = post.flatMap { CaptroPostSoundtrack($0) }
    guard selection != next || scope != api.presentationScope else { return }
    clear()
    guard let next else { return }
    selection = next
    scope = api.presentationScope
    preparation = Task { try await CaptroPreparedAudio.make(next, api: api, buffer: true) }
  }

  fileprivate static func take(_ track: CaptroPostSoundtrack, api: MIRAAPIClient) -> Task<CaptroPreparedAudio, Error>? {
    guard track == selection, scope == api.presentationScope else { return nil }
    defer { preparation = nil; selection = nil; scope = nil }
    return preparation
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
  private var pending: Task<CaptroPreparedAudio, Error>?
  private var firstPlayback = false
  private var generation = 0
  private static weak var activeOwner: CaptroStampMusicPlayback?

  static func stopActive() { activeOwner?.stop() }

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

  func start(_ track: CaptroPostSoundtrack, api: MIRAAPIClient) async {
    Self.stopActive()
    Self.activeOwner = self
    loading = true; error = nil
    let current = generation
    do {
      let focus = ProcessInfo.processInfo.systemUptime
      let warm = CaptroNextSound.take(track, api: api)
      pending = warm
      var prepared: CaptroPreparedAudio?
      if let warm { prepared = try? await warm.value }
      guard current == generation, !Task.isCancelled else { prepared?.stop(); return }
      pending = nil
      let reused = prepared != nil
      if prepared == nil { prepared = try await CaptroPreparedAudio.make(track, api: api, buffer: false) }
      guard let prepared else { throw MIRAAPIError.emptyResponse }
      guard current == generation, !Task.isCancelled else { prepared.stop(); return }
      audio = prepared
      MIRAPlaybackCoordinator.silenceVideoForSoundtrack()
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
      try AVAudioSession.sharedInstance().setActive(true)
      let next = prepared.player
      player = next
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
            MIRAApplePerformanceLogger.event("music_focus_to_playing", detail: "\(reused ? "prepared" : "cold") \(ms)ms")
          }
          self?.playing = state == .playing
          self?.loading = state == .waitingToPlayAtSpecifiedRate
        }
      }
      next.isMuted = false
      next.play(); loading = false
    } catch {
      guard current == generation else { return }
      stop(); self.error = "Music couldn’t play. Try again."
    }
  }
  func stop() {
    if Self.activeOwner === self { Self.activeOwner = nil }
    error = nil
    generation += 1
    pending?.cancel(); pending = nil
    audio?.stop(); audio = nil
    observation?.invalidate(); observation = nil
    statusObservation?.invalidate(); statusObservation = nil
    player?.pause(); player = nil; playing = false; loading = false
  }
}

struct CaptroSoundLabel: View {
  let title: String
  let open: () -> Void
  var body: some View {
    Button(action: open) {
      Label(title, systemImage: "opticaldisc")
        .font(.caption.weight(.medium)).lineLimit(1)
        .frame(minHeight: 38).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel("Sound, \(title)")
  }
}

struct CaptroSoundSheet: View {
  let post: MIRAPost
  let api: MIRAAPIClient
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var preview = CaptroStampMusicPlayback()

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
      Text("\(Self.time(start)) – \(Self.time(start + max(1, min(30, post.audioDuration ?? 30))))")
        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary).frame(maxWidth: .infinity)
      if let error = preview.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
    }
    .buttonStyle(.plain).padding(.horizontal, 20).padding(.vertical, 12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .presentationBackground(.white).presentationDetents([.height(270), .medium, .large])
    .presentationDragIndicator(.visible)
    .onDisappear { preview.stop() }
    .onChange(of: scenePhase) { _, phase in if phase != .active { preview.stop() } }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in preview.stop() }
  }

  private static func time(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }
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
