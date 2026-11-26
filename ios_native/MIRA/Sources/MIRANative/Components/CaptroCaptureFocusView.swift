import SwiftUI

/// Media stays mounted while sheets open. Navigation recognizers belong only to
/// the background hit surface, never to the stamp, creator or reply controls.
struct CaptroCaptureFocusView<Media: View, Identity: View, Actions: View>: View {
  let captureID: String
  let positionLabel: String
  let linkLabel: String?
  let caption: String?
  let onPrevious: () -> Void
  let onNext: () -> Void
  let onClose: () -> Void
  let onOpenLink: () -> Void
  let media: Media
  let identity: Identity
  let actions: Actions
  @State private var drag: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      identity.padding(.horizontal, 16).padding(.vertical, 6)
      Divider()
      GeometryReader { geometry in
        let width = geometry.size.width
        VStack(alignment: .leading, spacing: 0) {
          media
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(x: drag)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(storySwipeGesture(width: width))
            .simultaneousGesture(
              SpatialTapGesture().onEnded { value in
                if value.location.x < width * 0.4 { onPrevious() }
                else if value.location.x > width * 0.6 { onNext() }
              }
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel(positionLabel)
            .accessibilityAction(named: "Next story", onNext)
            .accessibilityAction(named: "Previous story", onPrevious)

          if let caption, !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ViewThatFits(in: .vertical) {
              captionText(caption)
              ScrollView { captionText(caption) }.frame(height: geometry.size.height * 0.4)
            }
            .frame(maxHeight: geometry.size.height * 0.4, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.vertical, 8)
          }
          if let linkLabel {
            Button(action: onOpenLink) {
              HStack(spacing: 5) {
                Text(linkLabel).underline()
                Image(systemName: "arrow.right").font(.footnote)
              }
              .font(.subheadline).frame(minHeight: 44)
            }
            .buttonStyle(.plain).padding(.horizontal, 16)
            .accessibilityIdentifier("story.openStamp")
          }
        }
      }
      actions
    }
    .foregroundStyle(.black)
    .background(Color.white.ignoresSafeArea())
    .preferredColorScheme(.light)
    .onChange(of: captureID) { _, _ in drag = 0 }
  }

  private func captionText(_ caption: String) -> some View {
    Text(caption).font(.body)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityIdentifier("story.caption")
  }

  private func storySwipeGesture(width: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 18)
      .onChanged { swipe in
        if abs(swipe.translation.width) > abs(swipe.translation.height) * 1.2 {
          drag = swipe.translation.width
        }
      }
      .onEnded { swipe in
        let x = swipe.translation.width
        let y = swipe.translation.height
        if y > 110, abs(y) > abs(x) * 1.4 { onClose(); return }
        if abs(x) > 44, abs(x) > abs(y) * 1.3,
           abs(x) > width * 0.16 || abs(swipe.predictedEndTranslation.width) > width * 0.4 {
          if x < 0 { onNext() } else { onPrevious() }
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0 : 0.18)) { drag = 0 }
      }
  }
}
