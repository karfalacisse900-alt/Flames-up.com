#if DEBUG
import SwiftUI
import UIKit

/// Runtime-only test entry. Uses local generated media and never publishes posts.
public struct CaptroMediaWritingVisualTestView: View {
  @State private var items: [MIRAPickedMedia] = []
  @State private var showEditor = false
  @State private var error: String?
  public init() {}
  private var framingTest: Bool { ProcessInfo.processInfo.arguments.contains("--captro-framing-test") }
  private var freeWritingTest: Bool { ProcessInfo.processInfo.arguments.contains("--qa-free-writing") }
  public var body: some View {
    VStack {
      if let error { Text(error) }
      else if items.isEmpty { ProgressView() }
      else {
        Text(items.first?.mediaWriting?.text ?? "No media text").accessibilityIdentifier("writing.savedText")
        if freeWritingTest {
          ForEach(Array(items.enumerated()), id: \.element.localID) { index, item in
            if let writing = item.mediaWriting {
              Text(String(format: "%.3f,%.3f", Double(writing.x), Double(writing.y)))
                .accessibilityIdentifier("qa.placement.\(index)")
            }
          }
        }
        Button("Edit text on media") { showEditor = true }
        Text(String(items.first?.postFraming?.displayAspectRatio ?? 0)).accessibilityIdentifier("framing.savedRatio")
        Text(String(items.first?.postFraming?.cropY ?? 0)).accessibilityIdentifier("framing.savedCropY")
      }
    }
    .fullScreenCover(isPresented: $showEditor) {
      if framingTest { CaptroPostFramingEditor(items: items) { items = $0 } }
      else { CaptroMediaWritingEditor(items: items) { items = $0 } }
    }
    .task {
      let size = CGSize(width: 480, height: framingTest ? 853 : 600)
      let format = UIGraphicsImageRendererFormat(); format.scale = 1
      items = [0, 1].compactMap { index in
        let size = freeWritingTest && index == 1 ? CGSize(width: 853, height: 480) : size
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
          (index == 0 ? UIColor.systemTeal : UIColor.systemIndigo).setFill()
          context.fill(CGRect(origin: .zero, size: size))
          if framingTest {
            UIColor.systemYellow.setFill(); context.fill(CGRect(x: 0, y: 0, width: size.width, height: 100))
            UIColor.systemPink.setFill(); context.fill(CGRect(x: 0, y: size.height - 100, width: size.width, height: 100))
          }
        }
        guard let data = image.jpegData(compressionQuality: 0.8) else { return nil }
        return MIRAPickedMedia(data: data, kind: .image,
          fileName: "media-writing-\(index).jpg", mimeType: "image/jpeg")
      }
      if freeWritingTest {
        guard let file = Bundle.main.url(forResource: "qa-carousel-mute-clip", withExtension: "mp4"),
              let data = try? Data(contentsOf: file) else { error = "Missing QA video"; return }
        items.append(MIRAPickedMedia(data: data, kind: .video, fileName: file.lastPathComponent, mimeType: "video/mp4"))
        for index in items.indices {
          var item = await items[index].preparedForPost()
          var writing = CaptroMediaWriting.cover(sourceAspectRatio: item.postFraming?.sourceAspectRatio ?? 1)
          writing.text = "Item \(index + 1)"
          writing.x = 0.5; writing.y = 0.5
          item.mediaWriting = writing
          items[index] = item
        }
      }
      if items.count == (freeWritingTest ? 3 : 2) { showEditor = true }
      else { error = "Test media unavailable" }
    }
  }
}
#endif
