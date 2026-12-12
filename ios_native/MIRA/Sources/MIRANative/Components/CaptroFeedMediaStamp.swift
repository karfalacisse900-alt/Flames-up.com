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
    // Match the existing 14pt trailing margin and 44pt save target, with
    // another 8pt between the stamp and the star even at larger text sizes.
    let available = mediaWidth - leadingInset(width: mediaWidth) - 14 - 44 - 8
    return max(0, min(available, mediaWidth * (accessibility ? 0.90 : 0.70)))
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
  let authorWidth: CGFloat
  let soundWidth: CGFloat
  let width: CGFloat
  let inset: CGFloat
  let clearance: CGFloat
  let placement: Placement

  enum Placement: Equatable { case overlay, hidden }

  init(post: MIRAPost, mediaSize: CGSize, clearance: CGFloat, accessibility: Bool,
       captionSize: CGFloat, creatorSize: CGFloat, soundSize: CGFloat) {
    // Keep the two visible lines clear of playback controls even in a short
    // 16:9 frame. VoiceOver and Details still expose the complete text.
    self.captionSize = min(20, captionSize)
    self.creatorSize = min(17, creatorSize)
    self.soundSize = min(17, soundSize)
    self.clearance = clearance
    inset = CaptroFeedStampGeometry.leadingInset(width: mediaSize.width)
    username = post.detailCreatorHandle
    let coverOnly = post.isCoverPost || post.mediaWriting(at: 0)?.showsStamp == false
    let text = post.detailCaption.components(separatedBy: .newlines).joined(separator: " ")
    caption = coverOnly || text.isEmpty ? nil : text
    inlineSound = post.hasAudio ? post.audioDisplayTitle ?? "Music" : nil

    // An intentional cover without music stays untouched. With music show
    // just the author and song, never a second copy of the cover writing.
    placement = coverOnly && inlineSound == nil ? .hidden : .overlay
    let limit = CaptroFeedStampGeometry.stampWidth(mediaWidth: mediaSize.width, accessibility: accessibility)
    let contentLimit = max(0, limit - 20)
    let textWidth = CaptroHomeStampTextBudget.textWidth(caption ?? "", font: .systemFont(ofSize: self.captionSize))
    let creatorFont = UIFont.systemFont(ofSize: self.creatorSize, weight: .semibold)
    let author = 24 + 6 + CaptroHomeStampTextBudget.textWidth(username, font: creatorFont)
    let footer: CGFloat
    if let title = inlineSound {
      let soundFont = UIFont.systemFont(ofSize: self.soundSize, weight: .medium)
      let song = max(44, 1.25 * self.soundSize + 5 + CaptroHomeStampTextBudget.textWidth(title, font: soundFont))
      // Give each label a readable share, then reuse any width the shorter
      // one doesn't need. The avatar and disc always keep their own space.
      let available = max(0, contentLimit - 10)
      let reservedSound = min(song, max(44, floor(available * 0.44)))
      authorWidth = min(author, max(0, available - reservedSound))
      soundWidth = min(song, available - authorWidth)
      footer = authorWidth + 10 + soundWidth
    } else {
      authorWidth = min(author, contentLimit)
      soundWidth = 0
      footer = authorWidth
    }
    width = CaptroHomeStampTextBudget.compactWidth(contentWidth: max(textWidth, footer), limit: limit)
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
        }
        .frame(width: stamp.authorWidth, alignment: .leading)
        .allowsHitTesting(false).accessibilityHidden(true)
        if let title = stamp.inlineSound {
          CaptroSoundLabel(title: title, size: stamp.soundSize, width: stamp.soundWidth, open: onSound)
        }
      }
    }
    .frame(width: max(0, stamp.width - 20), alignment: .leading)
    .padding(10)
    .foregroundStyle(.black)
    .background {
      // This is a sibling of Sound, not a gesture wrapping the Sound button.
      Button(action: onOpen) {
        Rectangle().fill(.white).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel([stamp.caption, stamp.username].compactMap { $0 }.joined(separator: ", "))
      .accessibilityHint("Opens post details")
      .accessibilityIdentifier("captro.editorialCard")
    }
    .overlay(Rectangle().strokeBorder(.black, lineWidth: 1).allowsHitTesting(false))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("home.post.stamp")
  }
}
