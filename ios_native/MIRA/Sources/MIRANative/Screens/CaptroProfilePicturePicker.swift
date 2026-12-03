import SwiftUI
import PhotosUI
import UIKit

struct CaptroSavedAvatarChoice: Codable {
  let imageURL: String
  let choice: CaptroAvatarChoice?
}

struct CaptroAvatarChoice: Codable, Equatable {
  let name: String
  var background: Int = 0
}

enum CaptroAvatarArtwork {
  static let names = ["01-rust-knit", "02-amber-frames", "03-blue-scarf", "04-rugby-green", "05-lavender-kerchief", "06-gold-jacket", "07-brick-headscarf", "08-sage-braid", "09-brass-hoops", "10-rose-jacket", "31-sailor-collar", "32-ochre-vest", "33-forest-beret", "34-cherry-frames", "35-cream-bow", "36-stitched-sun", "37-blue-neckerchief", "38-moss-cap", "39-cobalt-coat", "40-mustard-braid"]
  static let labels = ["Original", "Cream", "Sage", "Sky blue", "Lilac", "Blush", "Sand"]
  static let colors: [UIColor] = [.white, UIColor(red: 0.98, green: 0.95, blue: 0.86, alpha: 1), UIColor(red: 0.83, green: 0.89, blue: 0.81, alpha: 1), UIColor(red: 0.84, green: 0.92, blue: 0.97, alpha: 1), UIColor(red: 0.91, green: 0.86, blue: 0.96, alpha: 1), UIColor(red: 0.98, green: 0.87, blue: 0.88, alpha: 1), UIColor(red: 0.92, green: 0.87, blue: 0.77, alpha: 1)]

  static func image(_ choice: CaptroAvatarChoice) -> UIImage? {
    guard names.contains(choice.name), colors.indices.contains(choice.background),
          let original = UIImage(named: choice.name, in: .module, compatibleWith: nil) else { return nil }
    guard choice.background != 0 else { return original }
    guard let source = original.cgImage,
          let mask = UIImage(named: choice.name + "-paper", in: .module, compatibleWith: nil)?.cgImage else { return nil }
    let width = source.width, height = source.height, count = width * height * 4
    var pixels = [UInt8](repeating: 0, count: count)
    var paper = [UInt8](repeating: 0, count: count)
    let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    let space = CGColorSpaceCreateDeviceRGB()
    guard let a = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: info),
          let b = CGContext(data: &paper, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: info) else { return nil }
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    a.draw(source, in: rect); b.draw(mask, in: rect)
    var r: CGFloat = 0, g: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    colors[choice.background].getRed(&r, green: &g, blue: &blue, alpha: &alpha)
    let factors = [r, g, blue]
    for index in stride(from: 0, to: count, by: 4) where paper[index + 3] > 0 {
      let amount = CGFloat(paper[index + 3]) / 255
      for channel in 0..<3 {
        pixels[index + channel] = UInt8((CGFloat(pixels[index + channel]) * (1 - amount + amount * factors[channel])).rounded())
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let result = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
    return UIImage(cgImage: result)
  }
}

struct CaptroProfilePicturePicker: View {
  let onChoose: (UIImage, CaptroAvatarChoice?) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var choice: CaptroAvatarChoice?
  @State private var photoItem: PhotosPickerItem?
  @State private var photo: UIImage?
  @State private var zoom: CGFloat = 1
  @State private var offset = CGSize.zero
  @State private var loadingPhoto = false
  @State private var photoRevision = UUID()
  @State private var error: String?
  @GestureState private var drag = CGSize.zero
  @GestureState private var magnification: CGFloat = 1
  init(initialChoice: CaptroAvatarChoice? = nil, onChoose: @escaping (UIImage, CaptroAvatarChoice?) -> Void) {
    self.onChoose = onChoose
    _choice = State(initialValue: initialChoice)
  }

  private let side: CGFloat = 260
  private var scale: CGFloat { min(5, max(1, zoom * magnification)) }

  private func frame(for image: UIImage, scale: CGFloat, offset: CGSize) -> CGRect {
    let fit = max(side / image.size.width, side / image.size.height) * scale
    let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
    let x = min((size.width - side) / 2, max(-(size.width - side) / 2, offset.width))
    let y = min((size.height - side) / 2, max(-(size.height - side) / 2, offset.height))
    return CGRect(x: (side - size.width) / 2 + x, y: (side - size.height) / 2 + y, width: size.width, height: size.height)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 20) {
          if let choice, let image = CaptroAvatarArtwork.image(choice) {
            Image(uiImage: image).resizable().scaledToFit().frame(width: side, height: side).clipShape(Circle())
            VStack(alignment: .leading, spacing: 12) {
              Text("Background").font(.headline)
              ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                  ForEach(CaptroAvatarArtwork.labels.indices, id: \.self) { index in
                    Button { self.choice?.background = index } label: {
                      VStack(spacing: 5) {
                        Circle().fill(Color(uiColor: CaptroAvatarArtwork.colors[index])).frame(width: 36, height: 36)
                          .overlay(Circle().stroke(.gray.opacity(0.5), lineWidth: 1))
                          .overlay { if choice.background == index { Image(systemName: "checkmark").foregroundStyle(.black) } }
                        Text(CaptroAvatarArtwork.labels[index]).font(.caption)
                      }.frame(minWidth: 44, minHeight: 58)
                    }.buttonStyle(.plain).accessibilityAddTraits(choice.background == index ? .isSelected : [])
                  }
                }
              }
            }
          } else if let photo {
            let bounds = frame(for: photo, scale: scale, offset: CGSize(width: offset.width + drag.width, height: offset.height + drag.height))
            Image(uiImage: photo).resizable().frame(width: bounds.width, height: bounds.height)
              .position(x: bounds.midX, y: bounds.midY).frame(width: side, height: side).clipShape(Circle())
              .contentShape(Circle())
              .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in
                  let rect = frame(for: photo, scale: zoom, offset: CGSize(width: offset.width + value.translation.width, height: offset.height + value.translation.height))
                  offset = CGSize(width: rect.midX - side / 2, height: rect.midY - side / 2)
                })
              .simultaneousGesture(MagnificationGesture().updating($magnification) { value, state, _ in state = value }
                .onEnded { zoom = min(5, max(1, zoom * $0)) })
              .accessibilityLabel("Profile photo crop preview")
            Text("Drag to position. Pinch to zoom.").font(.caption).foregroundStyle(.secondary)
            Slider(value: $zoom, in: 1...5).accessibilityLabel("Photo zoom")
          }
          PhotosPicker(selection: $photoItem, matching: .images) { Label("Choose from Photos", systemImage: "photo") }.frame(minHeight: 44)
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            ForEach(CaptroAvatarArtwork.names, id: \.self) { name in
              Button { photoRevision = UUID(); loadingPhoto = false; choice = CaptroAvatarChoice(name: name); photo = nil; photoItem = nil } label: {
                Image(name, bundle: .module).resizable().scaledToFit().clipShape(Circle())
                  .overlay(Circle().stroke(choice?.name == name ? MIRATheme.Color.forest : .clear, lineWidth: 2))
              }.buttonStyle(.plain).accessibilityLabel("Captro avatar \(name.dropFirst(3).replacingOccurrences(of: "-", with: " "))")
            }
          }
          if let error { Text(error).foregroundStyle(.red) }
        }.padding(20)
      }.background(MIRATheme.Color.appBackground)
        .navigationTitle("Profile picture").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .topBarTrailing) {
            Button("Use picture") {
              if let choice, let image = CaptroAvatarArtwork.image(choice) { onChoose(CaptroProfilePhotoExport.render(image, side: side, rect: CGRect(x: 0, y: 0, width: side, height: side)), choice); dismiss() }
              else if let photo {
                let rect = frame(for: photo, scale: zoom, offset: offset)
                let image = CaptroProfilePhotoExport.render(photo, side: side, rect: rect)
                onChoose(image, nil); dismiss()
              }
            }.disabled(loadingPhoto || (choice == nil && photo == nil))
          }
        }
        .onChange(of: photoItem) { _, item in
          photoRevision = UUID()
          let revision = photoRevision
          guard let item else { loadingPhoto = false; return }
          loadingPhoto = true
          Task {
            let data = try? await item.loadTransferable(type: Data.self)
            guard revision == photoRevision, photoItem == item else { return }
            loadingPhoto = false
            guard let data, let image = UIImage(data: data) else { error = "Couldn’t open that photo."; return }
            photo = image; choice = nil; zoom = 1; offset = .zero; error = nil
          }
        }
    }
  }
}

// Export the same visible circle, not the square pixels concealed by the preview.
enum CaptroProfilePhotoExport {
  static func render(_ photo: UIImage, side: CGFloat, rect: CGRect) -> UIImage {
    let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = false
    return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
      context.cgContext.addEllipse(in: CGRect(x: 0, y: 0, width: side, height: side))
      context.cgContext.clip()
      photo.draw(in: rect)
    }
  }
}
