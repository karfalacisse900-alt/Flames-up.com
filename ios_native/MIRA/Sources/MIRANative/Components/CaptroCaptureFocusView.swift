import SwiftUI

/// Media stays mounted while sheets open. Navigation recognizers belong only to
/// the media hit surface, never to the stamp, creator or action controls.
struct CaptroCaptureFocusView<Media: View, Identity: View, Actions: View>: View {
  let captureID: String
  let positionLabel: String
  let linkLabel: String?
  let linkTitle: String?
  let caption: String?
  let onPrevious: () -> Void
  let onNext: () -> Void
  let onClose: () -> Void
  let onOpenLink: () -> Void
  let onHold: (Bool) -> Void
  let ownStory: Bool
  let media: Media
  let identity: Identity
  let actions: Actions
  @State private var drag: CGFloat = 0
  @State private var downwardDrag: CGFloat = 0
  @GestureState private var touching = false
  @State private var began: Date?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    GeometryReader { viewport in
      storyPanel
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .offset(y: reduceMotion ? 0 : downwardDrag)
        .environment(\.colorScheme, .light)
        .frame(maxWidth: 600)
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 12 : min(40, viewport.size.height * 0.045))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(Color.black.ignoresSafeArea())
    .preferredColorScheme(.dark)
    .onChange(of: captureID) { _, _ in
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { drag = 0; downwardDrag = 0 }
    }
  }

  private var storyPanel: some View {
    VStack(alignment: .leading, spacing: 0) {
      identity.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 6)
      GeometryReader { geometry in
        let width = geometry.size.width
        VStack(alignment: .leading, spacing: 0) {
          GeometryReader { mediaBounds in
            media
              .frame(width: mediaBounds.size.width, height: mediaBounds.size.height)
              .offset(x: drag)
          }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(storySwipeGesture(width: width))
            .onChange(of: touching) { _, down in onHold(down); if !down { began = nil } }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(positionLabel)
            .accessibilityAction(named: "Next story", onNext)
            .accessibilityAction(named: "Previous story", onPrevious)

          let hasCaption = !(caption ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          if let caption, hasCaption, linkLabel != nil || ownStory {
            captionBlock(caption, height: geometry.size.height)
              .padding(.horizontal, 16).padding(.top, 8)
          }
          HStack(alignment: .center, spacing: 8) {
            if let linkLabel {
              Button(action: onOpenLink) {
                HStack(spacing: 6) {
                  if let linkTitle {
                    Text(linkLabel).font(.caption.weight(.semibold)).foregroundStyle(.purple)
                    Text(linkTitle)
                  } else { Text(linkLabel) }
                  Image(systemName: "arrow.up.right").font(.footnote)
                }.font(.subheadline).padding(.horizontal, 9).padding(.vertical, 5)
                  .overlay(Rectangle().strokeBorder(.gray.opacity(0.55), lineWidth: 0.7))
                  .frame(minHeight: 44).contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityIdentifier("story.openStamp")
            } else if let caption, hasCaption, !ownStory { captionBlock(caption, height: geometry.size.height) }
            if !ownStory { Spacer(minLength: 0) }
            actions
          }.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 12)
        }
      }
    }
    .foregroundStyle(.black)
    .accessibilityIdentifier("story.roundedPanel")
  }

  private func captionBlock(_ caption: String, height: CGFloat) -> some View {
    ViewThatFits(in: .vertical) {
      captionText(caption)
      ScrollView { captionText(caption) }.frame(height: height * 0.4)
    }.frame(maxHeight: height * 0.4, alignment: .top).fixedSize(horizontal: false, vertical: true)
  }

  private func captionText(_ caption: String) -> some View {
    Text(caption).font(.body)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityIdentifier("story.caption")
  }

  private func storySwipeGesture(width: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .updating($touching) { _, down, _ in down = true }
      .onChanged { swipe in
        if began == nil { began = swipe.time }
        if abs(swipe.translation.width) > abs(swipe.translation.height) * 1.2 {
          drag = reduceMotion ? 0 : max(-64, min(64, swipe.translation.width * 0.28))
          downwardDrag = 0
        } else if swipe.translation.height > 0 {
          downwardDrag = swipe.translation.height * 0.65
          drag = 0
        }
      }
      .onEnded { swipe in
        let x = swipe.translation.width
        let y = swipe.translation.height
        if abs(x) < 12, abs(y) < 12, let began, swipe.time.timeIntervalSince(began) < 0.35 {
          if swipe.location.x < width / 2 { onPrevious() } else { onNext() }
        } else if y > 110, abs(y) > abs(x) * 1.4 { onClose(); return }
        if abs(x) > 44, abs(x) > abs(y) * 1.3,
           abs(x) > width * 0.16 || abs(swipe.predictedEndTranslation.width) > width * 0.4 {
          if x < 0 { onNext() } else { onPrevious() }
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0 : 0.18)) { drag = 0; downwardDrag = 0 }
      }
  }
}
