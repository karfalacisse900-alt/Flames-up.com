import SwiftUI
import UIKit

extension CaptroEditorialCardContent {
  var hasHomeStampContent: Bool {
    [title, homeStampMetadata, description ?? "", summaryText ?? ""].contains {
      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
  }
}

/// Owned by Home, keyed by post ID; measurements do not change post data.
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
  static func originY(mediaHeight: CGFloat, stampHeight: CGFloat, clearance: CGFloat) -> CGFloat {
    max(mediaHeight * 0.25, mediaHeight - clearance - stampHeight)
  }
}

/// Home has a finished, content-sized annotation. Full copy remains in Details.
struct CaptroFeedMediaStamp: View {
  let content: CaptroEditorialCardContent
  let readingBudget: CGFloat
  let stampWidth: CGFloat
  let maxCaptionLines: Int
  var soundTitle: String? = nil
  var onSound: (() -> Void)? = nil
  let onOpen: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 21
  @ScaledMetric(relativeTo: .subheadline) private var bodySize: CGFloat = MIRATheme.TextStyle.preview.pointSize
  @ScaledMetric(relativeTo: .caption) private var metadataSize: CGFloat = 11.5
  @ScaledMetric(relativeTo: .caption) private var creatorSize: CGFloat = 12.5

  var body: some View {
    card
    .frame(width: compactWidth, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .foregroundStyle(MIRATheme.Color.textPrimary)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("home.post.stamp.text")
  }

  private var compactWidth: CGFloat {
    let textWidths: [CGFloat] = [
      clean(content.title).map { CaptroHomeStampTextBudget.textWidth($0, size: titleSize, weight: .bold) } ?? 0,
      caption.map { CaptroHomeStampTextBudget.textWidth($0, size: bodySize) } ?? 0,
      CaptroHomeStampTextBudget.textWidth(metadata, size: metadataSize, weight: .medium),
      clean(content.availabilityText).map { CaptroHomeStampTextBudget.textWidth($0, size: metadataSize, weight: .semibold) } ?? 0
    ]
    let author = clean(content.username).map { 31 + CaptroHomeStampTextBudget.textWidth($0, size: creatorSize, weight: .semibold) } ?? 0
    let sound = soundTitle.map { 22 + CaptroHomeStampTextBudget.textWidth($0, size: metadataSize, weight: .medium) } ?? 0
    let footer = typeSize.isAccessibilitySize ? max(author, sound) : author + sound + (author > 0 && sound > 0 ? 6 : 0)
    return CaptroHomeStampTextBudget.compactWidth(contentWidth: max(textWidths.max() ?? 0, footer), limit: stampWidth)
  }

  private var captionLines: Int? {
    min(maxCaptionLines, CaptroHomeStampTextBudget.captionLines(title: clean(content.title), metadata: [metadata, clean(content.availabilityText) ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"),
      caption: caption, creator: clean(content.username) != nil, width: compactWidth - 20,
      height: readingBudget, titleSize: titleSize, bodySize: bodySize,
      metadataSize: metadataSize, creatorSize: creatorSize) ?? maxCaptionLines)
  }

  private var card: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let title = clean(content.title) {
      Button(action: onOpen) {
        Text(title)
          .font(.system(size: titleSize, weight: .bold))
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint("Opens post details")
      .accessibilityIdentifier("captro.editorialCard")
      }
      if !metadata.isEmpty {
        Text(metadata).font(.system(size: metadataSize, weight: .medium))
          .foregroundStyle(MIRATheme.Color.forest)
          .lineLimit(1)
          .truncationMode(.tail)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, clean(content.title) == nil ? 0 : 5)
      }
      if let availability = clean(content.availabilityText) {
        Text(availability)
          .font(.system(size: metadataSize, weight: .semibold))
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 5)
          .accessibilityIdentifier("home.post.stamp.availability")
      }
      if let caption {
        Text(caption).font(.system(size: bodySize)).lineSpacing(0)
          .lineLimit(captionLines)
          .truncationMode(.tail)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, metadata.isEmpty ? (clean(content.title) == nil ? 0 : 9) : 9)
          .accessibilityIdentifier("home.post.stamp.caption")
      }
      if clean(content.username) != nil || (soundTitle != nil && onSound != nil) {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
          : AnyLayout(HStackLayout(spacing: 6))
        layout {
          if let username = clean(content.username) {
            Button(action: onOpen) {
              HStack(spacing: 7) {
                RemoteAvatar(url: content.avatarURL, size: 24)
                Text(username).font(.system(size: creatorSize, weight: .semibold))
                  .fixedSize(horizontal: false, vertical: true)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).layoutPriority(1).accessibilityHint("Opens post details")
          }
          if let soundTitle, let onSound {
            CaptroSoundLabel(title: soundTitle, open: onSound)
          }
        }
        .padding(.top, caption != nil || !metadata.isEmpty || clean(content.title) != nil ? 6 : 0)
      }
    }
    .padding(10)
  }

  private var metadata: String { content.homeStampDetails }
  private var caption: String? { clean(content.description) ?? clean(content.summaryText) }
  private func clean(_ value: String?) -> String? {
    let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return value.isEmpty ? nil : value
  }
}

/// Measurement uses the actual width and scaled fonts. No caption is cut by
/// character count, and a short caption receives no reserved empty lines.
enum CaptroHomeStampTextBudget {
  static func compactWidth(contentWidth: CGFloat, limit: CGFloat) -> CGFloat {
    min(max(0, limit), ceil(max(0, contentWidth)) + 20)
  }
  static func textWidth(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular) -> CGFloat {
    text.components(separatedBy: .newlines).map {
      ($0 as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight)]).width
    }.max() ?? 0
  }

  static func textHeight(_ text: String, width: CGFloat, font: UIFont, spacing: CGFloat = 0) -> CGFloat {
    let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = spacing
    return ceil((text as NSString).boundingRect(with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: font, .paragraphStyle: paragraph], context: nil).height)
  }
  static func captionLines(title: String?, metadata: String, caption: String?, creator: Bool,
    width: CGFloat, height: CGFloat, titleSize: CGFloat, bodySize: CGFloat,
    metadataSize: CGFloat, creatorSize: CGFloat) -> Int? {
    guard let caption else { return nil }
    let titleFont = UIFont.systemFont(ofSize: titleSize, weight: .bold)
    let metadataFont = UIFont.systemFont(ofSize: metadataSize, weight: .medium)
    let bodyFont = UIFont.systemFont(ofSize: bodySize)
    var used: CGFloat = 22
    if let title { used += min(textHeight(title, width: width, font: titleFont), ceil(titleFont.lineHeight * 2)) }
    if !metadata.isEmpty {
      used += (title == nil ? 0 : 5) + min(textHeight(metadata, width: width, font: metadataFont), ceil(metadataFont.lineHeight * 2))
    }
    if title != nil || !metadata.isEmpty { used += 9 }
    if creator { used += 11 + max(24, UIFont.systemFont(ofSize: creatorSize, weight: .semibold).lineHeight) }
    let available = max(bodyFont.lineHeight, height - used)
    if textHeight(caption, width: width, font: bodyFont) <= available { return nil }
    return max(1, Int(floor(available / bodyFont.lineHeight)))
  }
}

/// Media keeps its existing dimensions. Only real stamp overflow adds content
/// height below it. No per-post spacer, image stretching, nested scroll view,
/// or async image-size measurement. Accessibility/audio may need real overflow.
struct CaptroMediaStampLayout: Layout {
  let mediaSize: CGSize
  let stampWidth: CGFloat
  let clearance: CGFloat
  let reading: CaptroFeedStampReadingState
  var minimumStampTop: CGFloat = 0
  var visibleMediaRect: CGRect? = nil

  private func placement(_ subviews: Subviews) -> (size: CGSize, y: CGFloat) {
#if CAPTRO_PERFORMANCE_REVIEW
    let work = CaptroScrollWorkMetrics.begin()
    defer { CaptroScrollWorkMetrics.end("stampLayout", start: work) }
#endif
    let visible = visibleMediaRect ?? CGRect(origin: .zero, size: mediaSize)
    let naturalWidth = subviews[1].sizeThatFits(.unspecified).width
    let width = min(stampWidth, ceil(naturalWidth))
    let size = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
    let overlayTop = max(minimumStampTop, visible.minY + CaptroFeedStampGeometry.originY(mediaHeight: visible.height,
      stampHeight: size.height, clearance: clearance))
    // A short landscape frame or accessibility text must not be buried under
    // a mostly white overlay. Real overflow continues below the media instead.
    if size.height > visible.height * 0.60 || overlayTop + size.height > visible.maxY {
      return (size, mediaSize.height + 8)
    }
    return (size, overlayTop)
  }
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let stamp = placement(subviews)
    return CGSize(width: mediaSize.width, height: max(mediaSize.height, stamp.y + stamp.size.height + 12))
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(mediaSize))
    let stamp = placement(subviews)
    let visible = visibleMediaRect ?? CGRect(origin: .zero, size: mediaSize)
    subviews[1].place(at: CGPoint(x: bounds.minX + visible.minX + CaptroFeedStampGeometry.leadingInset(width: visible.width),
      y: bounds.minY + stamp.y), anchor: .topLeading,
      proposal: ProposedViewSize(stamp.size))
  }
}
