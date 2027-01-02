import SwiftUI

/// Transactional, nondestructive framing. One album format, independent focal
/// positions per asset. Cancel never replaces the draft or original files.
struct CaptroPostFramingEditor: View {
  @Environment(\.dismiss) private var dismiss
  @State private var items: [MIRAPickedMedia]
  @State private var selected: Int
  @State private var writingOrigin: CGPoint?
  @State private var origin: CaptroPostMediaGeometry?
  @State private var ready = false
  @State private var failure: String?
  @State private var tool: Tool?
  @State private var showingCrop = false
  @State private var preparingEdit = false
  private enum Tool: String, Identifiable {
    case text, adjustments, cover
    var id: String { rawValue }
  }
  @State private var coverMode: Bool
  @State private var originals: [MIRAPickedMedia] = []
  let onCommit: (Int, [MIRAPickedMedia], Bool) -> Void
  let allowsCover: Bool
  let onSave: ([MIRAPickedMedia]) -> Void
  init(items: [MIRAPickedMedia], selected: Int = 0, coverMode: Bool = false, onCommit: @escaping (Int, [MIRAPickedMedia], Bool) -> Void = { _, _, _ in }, allowsCover: Bool = false, onSave: @escaping ([MIRAPickedMedia]) -> Void) {
    _items = State(initialValue: items); _selected = State(initialValue: min(selected, max(0, items.count - 1)))
    _coverMode = State(initialValue: coverMode)
    self.onCommit = onCommit
    self.allowsCover = allowsCover
    self.onSave = onSave
  }
  private var geometry: CaptroPostMediaGeometry {
    items.indices.contains(selected) ? items[selected].postFraming ?? .init(sourceAspectRatio: 0.8) : .init(sourceAspectRatio: 0.8)
  }
  private var clippedWritingIndex: Int? {
    items.indices.first { index in
      guard let framing = items[index].postFraming, let text = items[index].mediaWriting,
        !text.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
      let size = framing.renderedSize(width: 390, isVideo: items[index].kind == .video)
      let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5)
      return !bounds.contains(framing.applying(to: text).textRect(in: size, fill: true))
    }
  }
  @ViewBuilder private func writingHandle(in size: CGSize) -> some View {
    if let stored = items[selected].mediaWriting, !stored.text.isEmpty {
      let viewport = geometry.viewport(in: size, isVideo: items[selected].kind == .video)
      let writing = geometry.applying(to: stored)
      let rect = writing.textRect(in: viewport, fill: true)
      Color.clear
        .frame(width: max(44, rect.width + writing.backingInset * 2),
               height: max(44, rect.height + writing.backingInset * 2))
        .contentShape(Rectangle())
        .background(CaptroWritingDragHandle(move: { translation in
          let start = writingOrigin ?? CGPoint(x: writing.x, y: writing.y)
          writingOrigin = start
          items[selected].mediaWriting = writing.moved(from: start, by: translation, in: viewport)
        }, end: { writingOrigin = nil }))
        .onTapGesture { tool = writing.schemaVersion == 2 ? .cover : .text }
        .accessibilityLabel("Edit or move writing")
        .position(x: (size.width - viewport.width) / 2 + rect.midX,
                  y: (size.height - viewport.height) / 2 + rect.midY)
    }
  }

  var body: some View {
    NavigationStack {
      GeometryReader { page in
        ScrollView {
          VStack(spacing: 16) {
            if ready, items.indices.contains(selected) {
              let ratio = geometry.version == 2 && items[selected].kind == .image
                ? geometry.sourceAspectRatio : geometry.displayAspectRatio
              let width = min(page.size.width - 32, max(160, page.size.height - 190) * ratio)
              let size = geometry.renderedSize(width: width, isVideo: items[selected].kind == .video)
              CaptroPickedMediaPreview(media: items[selected], size: size)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3).onChanged { value in
                  let start = origin ?? geometry
                  if origin == nil { origin = start }
                  var crop = start
                  crop.version = 1
                  let rect = crop.sourceRect(in: size)
                  var updated = start
                  if rect.width > size.width + 0.5 { updated.cropX = min(1, max(0, start.cropX - value.translation.width / (rect.width - size.width))) }
                  if rect.height > size.height + 0.5 { updated.cropY = min(1, max(0, start.cropY - value.translation.height / (rect.height - size.height))) }
                  if updated.cropX != start.cropX || updated.cropY != start.cropY { updated.version = 1 }
                  items[selected].postFraming = updated
                }.onEnded { _ in origin = nil })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Crop preview")
                .accessibilityHint("Use the vertical or horizontal position adjustment below to reposition the media")
                .accessibilityIdentifier("post.crop.preview")
                .overlay { writingHandle(in: size) }
              HStack(spacing: 18) {
                Button { showingCrop.toggle() } label: { Label("Crop", systemImage: "crop") }
                if allowsCover && selected == 0 {
                  Button { tool = .cover } label: { Label("Cover", systemImage: "text.rectangle") }
                }
                Menu {
                  Button("Text") { tool = .text }
                  Button(items[selected].kind == .video ? "Trim" : "Adjust") { tool = .adjustments }
                } label: {
                  Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel("More editing tools")
              }.font(.subheadline).labelStyle(.iconOnly).frame(minHeight: 44)
              if showingCrop {
              Picker("Post format", selection: Binding(get: { geometry.displayAspectRatio }, set: { ratio in
                for index in items.indices {
                  items[index].postFraming?.displayAspectRatio = ratio
                  items[index].postFraming?.version = 1
                }
              })) {
                Text("4:5").tag(0.8); Text("1:1").tag(1.0); Text("3:4").tag(0.75); Text("16:9").tag(16.0 / 9)
              }.pickerStyle(.segmented).accessibilityIdentifier("post.crop.format")
              Text("Drag to frame. Your original stays unchanged.")
                .font(.footnote).foregroundStyle(.secondary)
              }
              if let index = clippedWritingIndex {
                Text("Writing on item \(index + 1) is outside this crop. Reposition the photo or choose another format.")
                  .font(.footnote).foregroundStyle(.red)
              }
              // Adjustable semantic controls remain available to VoiceOver,
              // without adding another visible design toolbar.
              Color.clear.frame(height: 1).accessibilityElement()
                .accessibilityLabel("Vertical crop position")
                .accessibilityValue("\(Int(geometry.cropY * 100)) percent")
                .accessibilityAdjustableAction { direction in adjust(vertical: true, direction: direction) }
              Color.clear.frame(height: 1).accessibilityElement()
                .accessibilityLabel("Horizontal crop position")
                .accessibilityValue("\(Int(geometry.cropX * 100)) percent")
                .accessibilityAdjustableAction { direction in adjust(vertical: false, direction: direction) }
              ScrollView(.horizontal) {
                HStack(spacing: 8) {
                  ForEach(Array(items.enumerated()), id: \.element.localID) { index, item in
                    Button { selected = index; origin = nil } label: {
                      CaptroPickedMediaPreview(media: item, size: CGSize(width: 48, height: 48))
                        .clipped().overlay(Rectangle().stroke(index == selected ? MIRATheme.Color.forest : .clear, lineWidth: 2))
                    }.accessibilityLabel("Item \(index + 1), \(item.kind == .video ? "video" : "photo")")
                      .accessibilityAddTraits(index == selected ? .isSelected : [])
                  }
                }
              }.scrollIndicators(.hidden)
              HStack(spacing: 16) {
                Button { move(by: -1) } label: { Image(systemName: "arrow.left").frame(width: 44, height: 44) }
                  .disabled(selected == 0).accessibilityLabel("Move earlier")
                Button { move(by: 1) } label: { Image(systemName: "arrow.right").frame(width: 44, height: 44) }
                  .disabled(selected + 1 == items.count).accessibilityLabel("Move later")
                Button(role: .destructive) {
                  items.remove(at: selected)
                  selected = min(selected, max(0, items.count - 1))
                } label: { Image(systemName: "trash").frame(width: 44, height: 44) }.accessibilityLabel("Remove item")
              }
            } else if ready && items.isEmpty { Text("No media selected").foregroundStyle(.secondary) }
            else if let failure { Text(failure).foregroundStyle(.secondary) }
            else { ProgressView("Preparing media") }
          }.padding(16).frame(maxWidth: .infinity)
        }
      }
      .background(MIRATheme.Color.appBackground)
      .navigationTitle("Edit media").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { onCommit(selected, originals, coverMode && items.first?.mediaWriting?.schemaVersion == 2); onSave(items); dismiss() }.disabled(preparingEdit || !ready || clippedWritingIndex != nil)
            .accessibilityIdentifier("post.crop.done")
        }
      }
    }
    .tint(MIRATheme.Color.forest)
    .disabled(preparingEdit)
    .fullScreenCover(item: $tool) { tool in
      if items.indices.contains(selected) {
        let index = selected
        let source = items[index]
        switch tool {
        case .text, .cover:
          CaptroMediaWritingEditor(items: [source], coverMode: tool == .cover || (coverMode && index == 0)) { changed in
            if let result = changed.first {
              items[index] = result
              if tool == .cover && index == 0 { coverMode = true }
            }
          }
        case .adjustments:
          MIRANativeMediaEditorView(media: source, mode: .post, startWithTrim: source.kind == .video) { edited in
            preparingEdit = true
            Task {
              var prepared = await edited.preparedForPost()
              if let prior = source.postFraming,
                 source.kind == .video || prepared.postFraming?.sourceAspectRatio == prior.sourceAspectRatio {
                prepared.postFraming = prior
              }
              prepared.postFraming = prepared.postFraming?.homeFrame(albumRatio: source.postFraming?.displayAspectRatio)
              prepared.mediaWriting = source.mediaWriting
              if !originals.contains(source) { originals.append(source) }
              items[index] = prepared
              preparingEdit = false
            }
          }
        }
      }
    }
    .task {
      var prepared: [MIRAPickedMedia] = []
      for item in items { prepared.append(await item.preparedForPost()) }
      guard !Task.isCancelled else { return }
      guard !prepared.isEmpty, prepared.allSatisfy({ $0.sourceDimension?.originalAspectRatio != nil }) else {
        failure = "Couldn’t read this media’s dimensions. Cancel and select it again."
        return
      }
      let albumRatio = prepared.first?.postFraming?.displayAspectRatio
      for index in prepared.indices {
        let frame = prepared[index].postFraming?.homeFrame(albumRatio: albumRatio)
        prepared[index].postFraming = frame
      }
      items = prepared; ready = true
    }
  }
  private func move(by offset: Int) {
    let destination = selected + offset
    guard items.indices.contains(destination) else { return }
    items.swapAt(selected, destination)
    selected = destination
  }

  private func adjust(vertical: Bool, direction: AccessibilityAdjustmentDirection) {
    var next = geometry
    next.version = 1
    let delta = direction == .increment ? 0.05 : -0.05
    if vertical { next.cropY = min(1, max(0, next.cropY + delta)) }
    else { next.cropX = min(1, max(0, next.cropX + delta)) }
    items[selected].postFraming = next
  }
}

struct CaptroPickedMediaPreview: View {
  let media: MIRAPickedMedia
  let size: CGSize
  var shouldPlay = false
  var muted = true
  var soundtrack: MIRAAudiusTrack?
  var musicAPI: MIRAAPIClient?
  @State private var file: URL?
  @State private var error = false
  @State private var previewID = UUID()
  var body: some View {
    Group {
      if let file {
        let preview = CaptroPostMediaView(url: file.absoluteString, geometry: media.postFraming ?? .init(sourceAspectRatio: 0.8),
          size: size, isVideo: media.kind == .video, shouldPlay: shouldPlay, muted: muted, writing: media.mediaWriting)
        if let soundtrack, let musicAPI {
          preview.captroSoundtrack(track: CaptroPostSoundtrack(soundtrack, loops: false), api: musicAPI,
            active: shouldPlay, videoSource: file.absoluteString)
        } else {
          preview
        }
      } else if error { Text("Couldn’t open media. Return and select it again.").font(.footnote) }
      else { ProgressView() }
    }
    .frame(width: size.width, height: size.height)
    .task(id: media.localID) {
      error = false
      if let file { try? FileManager.default.removeItem(at: file); self.file = nil }
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("captro-framing-\(previewID)-\(media.localID).\(URL(fileURLWithPath: media.fileName).pathExtension)")
      do {
        try await Task.detached(priority: .utility) { try media.data.write(to: url, options: .atomic) }.value
        guard !Task.isCancelled else { try? FileManager.default.removeItem(at: url); return }
        file = url
      } catch { self.error = true }
    }
    .onDisappear { if let file { try? FileManager.default.removeItem(at: file); self.file = nil } }
  }
}
