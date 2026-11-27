import SwiftUI
import UIKit
import CoreText

/// Versioned, source-relative artwork. Never changes the media bytes.
public struct CaptroMediaWriting: Codable, Hashable {
  public var schemaVersion = 1
  public var text = ""
  public var style = "bold"
  public var alignment = "left"
  public var color = "white"
  public var readability = false
  public var x: CGFloat = 0.5
  public var y: CGFloat = 0.20
  public var width: CGFloat = 0.82
  public var size = "medium"
  public var sourceAspectRatio: CGFloat = 1
  public var showsStamp: Bool? = nil
  public var homeAspectRatio: CGFloat? = nil
  public var cropX: CGFloat? = nil
  public var cropY: CGFloat? = nil

  public init() {}
  public static func cover(sourceAspectRatio: CGFloat = 1) -> Self {
    var value = Self(); value.schemaVersion = 2; value.style = "handwritten"
    value.alignment = "center"; value.y = 0.46; value.width = 0.60
    value.color = "black"; value.readability = true
    value.sourceAspectRatio = sourceAspectRatio; value.showsStamp = false
    let sourceHeightToWidth = sourceAspectRatio.isFinite && sourceAspectRatio > 0 ? 1 / sourceAspectRatio : 1
    value.homeAspectRatio = 1 / MIRAMediaSizing.homeDisplayRatio(sourceHeightToWidth)
    return value
  }
  public var characterLimit: Int { schemaVersion == 2 ? 70 : 60 }

  public var fontFraction: CGFloat { schemaVersion == 2 ? 0.057 : size == "small" ? 0.065 : size == "large" ? 0.105 : 0.085 }
  public func font(mediaWidth: CGFloat, visibleWidth: CGFloat? = nil) -> UIFont {
    // Cover type is proportional to the visible image, not the uncropped source.
    // It never grows to fill a short phrase or shrinks to hide overflow.
    makeFont(points: (schemaVersion == 2 ? (visibleWidth ?? mediaWidth) : mediaWidth) * fontFraction)
  }
  private func makeFont(points: CGFloat) -> UIFont {
    if style == "handwritten" {
      CaptroCoverTypography.register()
      return UIFont(name: "WalterTurncoat-Regular", size: points) ?? UIFont.systemFont(ofSize: points, weight: .medium)
    }
    if style == "editorial" || style == "classic" {
      let base = UIFont.systemFont(ofSize: points, weight: .semibold)
      return UIFont(descriptor: base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor, size: points)
    }
    let base = UIFont.systemFont(ofSize: points, weight: style == "bold" ? .heavy : .medium)
    return style == "bold"
      ? UIFont(descriptor: base.fontDescriptor.withSymbolicTraits(.traitCondensed) ?? base.fontDescriptor, size: points)
      : base
  }
  public func measuredSize(mediaWidth: CGFloat, visibleWidth: CGFloat? = nil) -> CGSize {
    let font = font(mediaWidth: mediaWidth, visibleWidth: visibleWidth)
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment == "center" ? .center : alignment == "right" ? .right : .left
    if schemaVersion == 2 { paragraph.lineSpacing = -2 }
    let availableWidth = schemaVersion == 2
      ? max(1, min(mediaWidth * width, (visibleWidth ?? mediaWidth) * 0.60) - 14)
      : mediaWidth * width
    let renderedText = schemaVersion == 2 ? text.uppercased() : text
    let longestLine = renderedText.components(separatedBy: .newlines)
      .map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    let textWidth = schemaVersion == 2 ? min(availableWidth, max(64, ceil(longestLine) + 3)) : availableWidth
    let rect = (renderedText as NSString).boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font, .paragraphStyle: paragraph], context: nil)
    return CGSize(width: textWidth, height: max(font.lineHeight, ceil(rect.height)))
  }
  public var validationMessage: String? {
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
    if text.count > characterLimit { return "Keep \(schemaVersion == 2 ? "Cover headlines" : "visual writing") to \(characterLimit) characters or fewer." }
    let maximumLines = schemaVersion == 2 ? 5 : 4
    if text.components(separatedBy: .newlines).count > maximumLines { return "Use up to \(maximumLines) short lines." }
    // Use a canonical source width, not device pixels or Dynamic Type, to keep
    // published creative geometry reproducible. Accessible text remains separate.
    let font = font(mediaWidth: 1000)
    if schemaVersion == 2 {
      let availableWidth = 1000 * min(width, 0.60) - 14
      let longest = text.uppercased().split(whereSeparator: \.isWhitespace)
        .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
      if longest > availableWidth { return "Shorten the longest word so the headline fits on the photograph." }
    }
    if measuredSize(mediaWidth: 1000).height > ceil(font.lineHeight * CGFloat(maximumLines)) + 1 {
      return schemaVersion == 2 ? "Use up to five short lines. Shorten the headline to continue."
        : "Use up to four short lines. Shorten the phrase or choose Small."
    }
    return nil
  }
  public var tint: Color {
    switch color {
    case "black": return Color(red: 0.06, green: 0.07, blue: 0.06)
    case "green": return Color(red: 0.06, green: 0.20, blue: 0.13)
    case "cream": return Color(red: 0.98, green: 0.96, blue: 0.88)
    default: return .white
    }
  }
  public func sourceRect(in container: CGSize, fill: Bool) -> CGRect {
    let ratio = sourceAspectRatio.isFinite && sourceAspectRatio > 0 ? sourceAspectRatio : 1
    let source = CGSize(width: ratio, height: 1)
    let factor = fill ? max(container.width / source.width, container.height) : min(container.width / source.width, container.height)
    let size = CGSize(width: source.width * factor, height: factor)
    return CGRect(x: (container.width - size.width) * (fill ? (cropX ?? 0.5) : 0.5),
      y: (container.height - size.height) * (fill ? (cropY ?? 0.5) : 0.5), width: size.width, height: size.height)
  }
  var backingInset: CGFloat { readability ? (schemaVersion == 2 ? 7 : 5) : 0 }

  func moved(from origin: CGPoint, by delta: CGSize, in viewport: CGSize) -> Self {
    var moved = self
    let source = sourceRect(in: viewport, fill: true)
    guard source.width > 0, source.height > 0 else { return self }
    let bounds = textRect(in: viewport, fill: true).insetBy(dx: -backingInset, dy: -backingInset)
    func center(_ proposed: CGFloat, length: CGFloat, available: CGFloat) -> CGFloat {
      let inset = min(length / 2, available / 2)
      return min(available - inset, max(inset, proposed))
    }
    let x = center(source.minX + origin.x * source.width + delta.width, length: bounds.width, available: viewport.width)
    let y = center(source.minY + origin.y * source.height + delta.height, length: bounds.height, available: viewport.height)
    moved.x = (x - source.minX) / source.width
    moved.y = (y - source.minY) / source.height
    return moved
  }

  public func textRect(in container: CGSize, fill: Bool) -> CGRect {
    let source = sourceRect(in: container, fill: fill)
    let size = measuredSize(mediaWidth: source.width, visibleWidth: container.width)
    return CGRect(x: source.minX + source.width * x - size.width / 2,
      y: source.minY + source.height * y - size.height / 2, width: size.width, height: size.height)
  }
}

/// Tolerates legacy filter/native-editor records without rendering them twice.
public struct CaptroMediaWritingEnvelope: Codable, Hashable {
  public var type: String?
  public var mediaIndex: Int?
  public var mediaId: String? = nil
  public var writing: CaptroMediaWriting?

  public init(type: String?, mediaIndex: Int?, writing: CaptroMediaWriting?) {
    self.type = type; self.mediaIndex = mediaIndex; self.writing = writing
  }
  private enum CodingKeys: String, CodingKey { case type, mediaIndex, mediaId, writing }
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    type = try? container.decode(String.self, forKey: .type)
    mediaIndex = try? container.decode(Int.self, forKey: .mediaIndex)
    mediaId = try? container.decode(String.self, forKey: .mediaId)
    // A legacy or future editor record must not prevent the whole feed loading.
    writing = try? container.decode(CaptroMediaWriting.self, forKey: .writing)
    if let version = writing?.schemaVersion, ![1, 2].contains(version) { writing = nil }
  }
}

extension MIRAPost {
  func mediaWriting(at index: Int) -> CaptroMediaWriting? {
    // Most feed media has no writing. Do not canonicalize/hash every carousel
    // URL merely to discover that there is no overlay to look up.
    guard let editorOverlays, !editorOverlays.isEmpty else { return nil }
    var identity: String?
    var resolvedIdentity = false
    return editorOverlays.first {
      guard $0.type == "media_writing", [1, 2].contains($0.writing?.schemaVersion ?? 0),
            $0.writing?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return false }
      guard let mediaID = $0.mediaId else { return $0.mediaIndex == index }
      if !resolvedIdentity {
        identity = mediaIdentity(at: index)
        resolvedIdentity = true
      }
      return mediaID == identity
    }?.writing
  }
  /// Bind legacy positional records at ingestion, before any in-session edits.
  func bindingWritingIdentities() -> MIRAPost {
    guard let editorOverlays, editorOverlays.contains(where: { $0.mediaId == nil }) else { return self }
    var value = self
    value.editorOverlays = editorOverlays.map { original in
      var item = original
      if item.mediaId == nil, let index = item.mediaIndex {
        item.mediaId = mediaIdentity(at: index)
      }
      return item
    }
    return value
  }
  var isCoverPost: Bool { creationIntent == "cover" }
}

enum CaptroCoverTypography {
  // The bundled Apache-2.0 face is loaded once. No font download at runtime.
  private static let registered: Void = {
    if let url = Bundle.module.url(forResource: "WalterTurncoat-Regular", withExtension: "ttf") {
      CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
  }()
  static func register() { _ = registered }
}

struct CaptroMediaWritingLayer: View {
  let writing: CaptroMediaWriting
  let container: CGSize
  var fill = true
  var caption: String? = nil

  var body: some View {
    if !writing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
    let source = writing.sourceRect(in: container, fill: fill)
    let rect = writing.textRect(in: container, fill: fill)
    let backingPadding: CGFloat = writing.schemaVersion == 2 ? 7 : 5
    Text(writing.schemaVersion == 2 ? writing.text.uppercased() : writing.text)
      .font(Font(writing.font(mediaWidth: source.width, visibleWidth: container.width)))
      .lineSpacing(writing.schemaVersion == 2 ? -2 : 0)
      .foregroundStyle(writing.tint)
      .multilineTextAlignment(writing.alignment == "center" ? .center : writing.alignment == "right" ? .trailing : .leading)
      .fixedSize(horizontal: false, vertical: true)
      .frame(width: rect.width, alignment: writing.alignment == "center" ? .center : writing.alignment == "right" ? .trailing : .leading)
      .padding(writing.readability ? backingPadding : 0)
      .background(writing.readability ? (writing.color == "black" || writing.color == "green" ? Color.white : Color.black) : .clear)
      .overlay { if writing.readability { Rectangle().strokeBorder(writing.color == "black" || writing.color == "green" ? Color.black : Color.white, lineWidth: writing.schemaVersion == 2 ? 1 : 0.7) } }
      .position(x: rect.midX, y: rect.midY)
      .accessibilityLabel(writing.text)
      .accessibilityHidden(writing.text.trimmingCharacters(in: .whitespacesAndNewlines) == caption?.trimmingCharacters(in: .whitespacesAndNewlines))
      .allowsHitTesting(false)
    }
  }
}

/// The form can scroll normally until a pan starts on the writing itself.
/// Giving that pan priority at the scroll view prevents vertical drags
/// from being cancelled halfway through. Taps still reach the text editor.
struct CaptroWritingDragHandle: UIViewRepresentable {
  let move: (CGSize) -> Void
  let end: () -> Void

  func makeUIView(context: Context) -> Handle {
    let handle = Handle()
    handle.isUserInteractionEnabled = false
    return handle
  }

  func updateUIView(_ handle: Handle, context: Context) {
    handle.move = move
    handle.end = end
  }

  final class Handle: UIView, UIGestureRecognizerDelegate {
    var move: ((CGSize) -> Void)?
    var end: (() -> Void)?
    private lazy var pan: UIPanGestureRecognizer = {
      let recognizer = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
      recognizer.maximumNumberOfTouches = 1
      recognizer.delegate = self
      return recognizer
    }()

    override func didMoveToWindow() {
      super.didMoveToWindow()
      pan.view?.removeGestureRecognizer(pan)
      guard window != nil else { return }
      var ancestor = superview
      while let view = ancestor {
        if let scroll = view as? UIScrollView {
          scroll.addGestureRecognizer(pan)
          scroll.panGestureRecognizer.require(toFail: pan)
          return
        }
        ancestor = view.superview
      }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      window != nil && bounds.contains(touch.location(in: self))
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
      switch recognizer.state {
      case .began, .changed, .ended:
        let translation = recognizer.translation(in: window)
        move?(CGSize(width: translation.x, height: translation.y))
        if recognizer.state == .ended { end?() }
      case .cancelled, .failed: end?()
      default: break
      }
    }
  }
}
