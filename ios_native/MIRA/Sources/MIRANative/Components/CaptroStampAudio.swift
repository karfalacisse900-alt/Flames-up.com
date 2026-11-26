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
  let stream: String?
  let start: Int
  let duration: Int?

  init?(_ post: MIRAPost) {
    guard post.hasAudio, let id = post.audioTrackId else { return nil }
    self.id = id
    // Resolve on playback so a saved or expired CDN URL cannot bypass track removal.
    stream = nil
    start = post.audioStartTime ?? 0
    duration = post.audioDuration
  }

  init(_ track: MIRAAudiusTrack) {
    id = track.resolvedTrackId
    stream = track.streamUrl
    start = 0
    duration = min(max(track.duration ?? 15, 5), 30)
  }
}

extension View {
  func captroSoundtrack(track: CaptroPostSoundtrack?, api: MIRAAPIClient, active: Bool) -> some View {
    modifier(CaptroSoundtrackModifier(track: track, api: api, active: active))
  }
}

private struct CaptroSoundtrackModifier: ViewModifier {
  let track: CaptroPostSoundtrack?
  let api: MIRAAPIClient
  let active: Bool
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
      .onReceive(NotificationCenter.default.publisher(for: .miraPlaybackShouldPause)) { _ in music.stop() }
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

@MainActor final class CaptroStampMusicPlayback: ObservableObject {
  @Published var playing = false
  @Published var loading = false
  @Published var error: String?
  private var player: AVPlayer?
  private var observation: NSKeyValueObservation?
  private var statusObservation: NSKeyValueObservation?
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
      var stream = track.stream
      if stream?.isEmpty != false, let trackID = track.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
        let track: MIRAAudiusTrack = try await api.get("/music/audius/stream/\(trackID)")
        stream = track.streamUrl
      }
      guard current == generation, !Task.isCancelled else { return }
      guard let stream, let url = URL(string: stream), url.scheme == "https" else { throw MIRAAPIError.emptyResponse }
      MIRAPlaybackCoordinator.silenceVideoForSoundtrack()
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
      try AVAudioSession.sharedInstance().setActive(true)
      let next = AVPlayer(url: url)
      player = next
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
          self?.playing = state == .playing
          self?.loading = state == .waitingToPlayAtSpecifiedRate
        }
      }
      if track.start > 0 {
        await next.seek(to: CMTime(seconds: Double(track.start), preferredTimescale: 600))
        guard current == generation, !Task.isCancelled else { return }
      }
      if let duration = track.duration, duration > 0 {
        next.currentItem?.forwardPlaybackEndTime = CMTime(seconds: Double(track.start + duration), preferredTimescale: 600)
      }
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
    observation?.invalidate(); observation = nil
    statusObservation?.invalidate(); statusObservation = nil
    player?.pause(); player = nil; playing = false; loading = false
  }
}
