import Foundation

struct CaptroMeetSnapshot: Decodable {
  struct Photo: Decodable, Identifiable, Hashable {
    let id, url: String
  }
  struct Video: Decodable, Identifiable, Hashable {
    let id, url: String
    let posterUrl: String?
    let durationSeconds: Double

    var timeLabel: String { Self.timeLabel(durationSeconds) }

    static func timeLabel(_ durationSeconds: Double) -> String {
      let seconds = max(1, Int(durationSeconds.rounded()))
      return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
  }

  enum Preview: Equatable {
    case photo(Photo)
    case video(Video)
  }

  struct Profile: Decodable, Identifiable, Hashable {
    let id, name, username: String
    let avatarUrl, bio: String?
    let photos: [Photo]
    var video: Video?
    var previewId: String?

    var preview: Preview? {
      if let video, video.id == previewId { return .video(video) }
      if let photo = photos.first(where: { $0.id == previewId }) ?? photos.first { return .photo(photo) }
      return video.map(Preview.video)
    }

    var displayName: String {
      name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? username : name
    }
  }
  struct Invite: Decodable, Identifiable {
    let id, senderId, recipientId, respondentId: String
    let peer: Profile
    let activity, place, address, startsAt, status: String
    let note: String?
    let revision: Int
    func canRespond(_ viewer: String) -> Bool { status == "pending" && viewer == respondentId }
    func canWithdraw(_ viewer: String) -> Bool { status == "pending" && viewer == senderId }
  }
  let profiles: [Profile]
  let me: Profile?
  let enrolled: Bool
  let availablePhotos: [Photo]
  let invitations: [Invite]

  func selectedProfile(id: String?) -> Profile? {
    profiles.first(where: { $0.id == id }) ?? profiles.first
  }

  var editablePhotos: [Photo] {
    var seen = Set<String>()
    return ((me?.photos ?? []) + availablePhotos).filter { seen.insert($0.id).inserted }
  }

  func excluding(_ id: String) -> Self {
    .init(profiles: profiles.filter { $0.id != id }, me: me, enrolled: enrolled, availablePhotos: availablePhotos,
          invitations: invitations.filter { $0.peer.id != id })
  }
}
