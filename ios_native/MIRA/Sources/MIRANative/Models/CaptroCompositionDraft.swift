import Foundation

enum CaptroWritingIntent: String, Codable, CaseIterable, Identifiable {
  case free
  case wantTo = "want_to"
  case lookingFor = "looking_for"
  case concern
  case cover
  var id: String { rawValue }
  var title: String {
    switch self { case .free: return "Photo or video"; case .wantTo: return "Want to"; case .lookingFor: return "Looking for"; case .concern: return "Concern"; case .cover: return "Cover" }
  }
  var byline: String {
    switch self { case .free: return ""; case .wantTo: return "wants to"; case .lookingFor: return "is looking for"; case .concern: return "is concerned about"; case .cover: return "Cover" }
  }
  var placeholder: String {
    switch self { case .free, .wantTo, .lookingFor, .concern: return "Write something…"; case .cover: return "Add a caption (optional)…" }
  }
}

enum CaptroCompositionAudience: String, Codable, CaseIterable, Identifiable {
  case everyone = "public"
  case followers, friends
  case onlyMe = "private"
  var id: String { rawValue }
  var title: String {
    switch self { case .everyone: return "Public"; case .followers: return "Followers"; case .friends: return "Friends"; case .onlyMe: return "Only me" }
  }
  var explanation: String {
    switch self {
    case .everyone: return "Visible to people allowed to view your profile."
    case .followers: return "Visible to your followers and friends."
    case .friends: return "Visible to your Captro friends."
    case .onlyMe: return "Visible only to you."
    }
  }
  var icon: String { self == .everyone ? "globe" : self == .onlyMe ? "lock" : "person.2" }
}

/// One editing source of truth. UI/presentation and upload resources live outside it.
/// Scheduling is retained while switching intents, but never submitted for Concern.
struct CaptroCompositionDraft {
  var intent: CaptroWritingIntent = .free
  var audience: CaptroCompositionAudience = .everyone
  var time: Date?
  var title = "" // Structured object name; ordinary writing has no separate title field.
  var bodyText = ""
  var mediaItems: [MIRAPickedMedia] = []
  var originalMediaItems: [MIRAPickedMedia] = []
  var selectedStampKind: CaptroStampKind = .social
  var hasSelectedStamp = false
  var momentType = "Thought"
  var eventDraft = CaptroEventDraft()
  var commerceDraft = CaptroCommerceDraft()
  var postResponse: CaptroPostResponseDraft?
  var selectedPlace: MIRAExactPostPlace?
  var requestID = UUID().uuidString
  var structured: Bool { [.club, .event, .meetup, .deal].contains(selectedStampKind) }
  var requiresMeetingSpot: Bool { selectedStampKind == .meetup || selectedStampKind == .event }

  // Earlier drafts can carry a restricted post audience, listing audience, or both.
  // Never widen either until the author explicitly chooses to make the draft public.
  var requiresPublicConfirmation: Bool {
    structured && !CaptroActivityCreation.allowsPublicListing(visibility: audience.rawValue, listingAudience: commerceDraft.audience)
  }

  mutating func confirmPublicActivity() {
    guard structured else { return }
    audience = .everyone
    if commerceDraft.audience != "approval" { commerceDraft.audience = "anyone" }
  }

  var publishVisibility: String? {
    guard !requiresPublicConfirmation else { return nil }
    return structured ? CaptroCompositionAudience.everyone.rawValue : audience.rawValue
  }

  mutating func selectActivityPlace(_ place: MIRAExactPostPlace?) {
    guard !requiresMeetingSpot || place?.isMeetingSpot == true else { return }
    selectedPlace = place
    if let zone = place?.timeZoneID { eventDraft.timeZone = zone }
    if requiresMeetingSpot {
      eventDraft.venueName = place?.displayName ?? ""
      eventDraft.address = place?.formattedAddress ?? ""
      eventDraft.city = place?.city ?? ""
    }
  }

  var hasSelectedMeetingSpot: Bool {
    guard let place = selectedPlace, place.isMeetingSpot else { return false }
    return eventDraft.venueName == place.displayName && eventDraft.address == place.formattedAddress
      && eventDraft.city == place.city
  }

  var isCover: Bool { intent == .cover }
  var submittedIntent: String? { isCover ? CaptroWritingIntent.cover.rawValue : nil }
  var submittedTime: String? {
    guard !structured, intent != .free, intent != .concern, !isCover, let time else { return nil }
    return ISO8601DateFormatter().string(from: time)
  }
  var hasWriting: Bool { !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  // Prospective rule only: legacy drafts retain their original writing and data.
  var mediaRequirementMessage: String? {
    !structured && mediaItems.isEmpty && !hasWriting ? "Add writing, a photo or a video to publish." : nil
  }
  var bodyCharacterLimit: Int { !structured && !mediaItems.isEmpty ? 220 : 500 }
  var titleValidationMessage: String? {
    !mediaItems.isEmpty && title.count > 60 ? "Keep the title within 60 characters. Your writing has not been removed." : nil
  }
  var writingValidationMessage: String? {
    if bodyText.count > bodyCharacterLimit {
      return "Keep \(bodyCharacterLimit == 220 ? "media captions" : "your message") within \(bodyCharacterLimit) characters. Your writing has not been removed."
    }
    return titleValidationMessage
  }
}

struct CaptroCreationCapabilities: Decodable {
  let structuredTypes: [String]
  var mediaWritingVersion: Int? = nil
}

/// A camera handoff must not overwrite a saved draft or exceed the post limit.
/// Overflow stays with the caller until the user explicitly makes room and retries.
enum CaptroComposerMediaHandoff {
  static let maximumItems = 10

  static func merge(existing: [MIRAPickedMedia], incoming: [MIRAPickedMedia])
    -> (media: [MIRAPickedMedia], pending: [MIRAPickedMedia]) {
    var media = existing
    var pending: [MIRAPickedMedia] = []
    var ids = Set(existing.map(\.localID))
    // Older disk drafts do not retain localID. Capture filenames contain a UUID,
    // so keep the existing filename fallback when returning from that draft.
    var names = Set(existing.map(\.fileName))
    for item in incoming {
      guard !ids.contains(item.localID), !names.contains(item.fileName) else { continue }
      ids.insert(item.localID); names.insert(item.fileName)
      if media.count < maximumItems { media.append(item) }
      else { pending.append(item) }
    }
    return (media, pending)
  }
}
