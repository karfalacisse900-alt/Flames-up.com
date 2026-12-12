import SwiftUI
import UIKit

/// Owned by Home, keyed by post ID. Playback belongs to the post, not a slide.
struct CaptroFeedStampReadingState: Equatable {
  var expanded = false
  var collapsedHeight: CGFloat = 0
  var pausedMediaIDs: Set<String> = []
  var mutedMediaIDs: Set<String> = []
}

enum CaptroFeedStampGeometry {
  static func leadingInset(width: CGFloat) -> CGFloat { min(22, max(16, width * 0.054)) }

  static func stampWidth(mediaWidth: CGFloat, accessibility: Bool) -> CGFloat {
    min(mediaWidth - leadingInset(width: mediaWidth) * 2, mediaWidth * (accessibility ? 0.90 : 0.70))
  }

  static func fitsOverlay(mediaSize: CGSize, stampHeight: CGFloat, clearance: CGFloat, minimumTop: CGFloat) -> Bool {
    // Keep at least three quarters of a short frame unobstructed. Never slide a
    // stamp down over the page dots to make room for authored cover writing.
    stampHeight <= mediaSize.height * 0.25 && mediaSize.height - clearance - stampHeight >= minimumTop
  }
}

/// Derive placement once for the whole carousel. A delayed image or a new
/// selected slide must never change the vertical size of the feed row.
struct CaptroHomeStamp {
  let caption: String?
  let username: String
  let captionSize: CGFloat
  let creatorSize: CGFloat
  let soundSize: CGFloat
  let inlineSound: String?
  let belowSound: String?
  let width: CGFloat
  let inset: CGFloat
  let clearance: CGFloat
  let placement: Placement

  enum Placement: Equatable { case overlay, below, hidden }

  init(post: MIRAPost, mediaSize: CGSize, clearance: CGFloat, minimumTop: CGFloat, accessibility: Bool,
       captionSize: CGFloat, creatorSize: CGFloat, soundSize: CGFloat) {
    self.captionSize = captionSize
    self.creatorSize = creatorSize
    self.soundSize = soundSize
    self.clearance = clearance
    inset = CaptroFeedStampGeometry.leadingInset(width: mediaSize.width)
    username = post.detailCreatorHandle
    // Retain the original text and line breaks in Details. Never promote a
    // generated title, place, activity metadata or cover writing to the caption.
    let text = post.detailCaption.components(separatedBy: .newlines).joined(separator: " ")
    caption = text.isEmpty ? nil : text
    let title = post.hasAudio ? post.audioDisplayTitle ?? "Music" : nil
    guard !post.isCoverPost, post.mediaWriting(at: 0)?.showsStamp != false else {
      placement = .hidden
      width = 0
      inlineSound = nil
      belowSound = title
      return
    }

    let captionFont = UIFont.systemFont(ofSize: captionSize)
    let creatorFont = UIFont.systemFont(ofSize: creatorSize, weight: .semibold)
    let soundFont = UIFont.systemFont(ofSize: soundSize, weight: .medium)
    let captionHeight = caption == nil ? 0 : ceil(captionFont.lineHeight) + 4
    let stampHeight = 20 + captionHeight + max(24, ceil(creatorFont.lineHeight))
    let canOverlay = !accessibility && CaptroFeedStampGeometry.fitsOverlay(mediaSize: mediaSize,
      stampHeight: stampHeight, clearance: clearance, minimumTop: minimumTop)
    placement = canOverlay ? .overlay : .below

    let limit = CaptroFeedStampGeometry.stampWidth(mediaWidth: mediaSize.width, accessibility: !canOverlay)
    let textWidth = CaptroHomeStampTextBudget.textWidth(text, font: captionFont)
    let authorWidth = 24 + 6 + CaptroHomeStampTextBudget.textWidth(username, font: creatorFont)
    // Keep the complete song name beside its disc or give it a separate row.
    // A song that spills out of the stamp must not make the stamp wider.
    let soundWidth = title.map { max(44, 1.25 * soundSize + 5 + CaptroHomeStampTextBudget.textWidth($0, font: soundFont)) } ?? 0
    let footer = authorWidth + 10 + soundWidth
    let fitsSound = !accessibility && title != nil && footer + 20 <= limit
    inlineSound = fitsSound ? title : nil
    belowSound = fitsSound ? nil : title
    width = CaptroHomeStampTextBudget.compactWidth(contentWidth: max(textWidth, fitsSound ? footer : authorWidth), limit: limit)
  }
}

enum CaptroHomeStampTextBudget {
  static func compactWidth(contentWidth: CGFloat, limit: CGFloat) -> CGFloat {
    min(max(0, limit), ceil(max(0, contentWidth)) + 20)
  }
  static func textWidth(_ text: String, font: UIFont) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font]).width)
  }
}

struct CaptroFeedMediaStamp: View {
  let stamp: CaptroHomeStamp
  let avatarURL: String?
  let onSound: () -> Void
  let onOpen: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let caption = stamp.caption {
        Text(caption)
          .font(.system(size: stamp.captionSize))
          .lineLimit(1)
          .truncationMode(.tail)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      HStack(spacing: 10) {
        HStack(spacing: 6) {
          RemoteAvatar(url: avatarURL, size: 24)
          Text(stamp.username)
            .font(.system(size: stamp.creatorSize, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.tail)
        }.allowsHitTesting(false).accessibilityHidden(true)
        if let title = stamp.inlineSound {
          CaptroSoundLabel(title: title, size: stamp.soundSize, open: onSound)
            .layoutPriority(1)
        }
      }
    }
    .frame(width: max(0, stamp.width - 20), alignment: .leading)
    .padding(10)
    .foregroundStyle(MIRATheme.Color.textPrimary)
    .background {
      // This is a sibling of Sound, not a gesture wrapping the Sound button.
      Button(action: onOpen) {
        Rectangle().fill(MIRATheme.Color.surface).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel([stamp.caption, stamp.username].compactMap { $0 }.joined(separator: ", "))
      .accessibilityHint("Opens post details")
      .accessibilityIdentifier("captro.editorialCard")
    }
    .overlay(Rectangle().strokeBorder(MIRATheme.Color.textPrimary, lineWidth: 1).allowsHitTesting(false))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("home.post.stamp")
  }
}
