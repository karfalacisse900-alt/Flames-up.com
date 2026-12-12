import PhotosUI
import SwiftUI
import UIKit

/// Existing Captro references and phone selections share one ordering in the
/// editor. A local ID never leaves the app, even if an upload needs a retry.
private struct MeetEditorMedia: Identifiable {
  let id: String
  let thumbnailURL: String?
  let local: MIRAPickedMedia?
  let thumbnail: UIImage?
  let duration: Double?

  init(photo: CaptroMeetSnapshot.Photo) {
    id = photo.id
    thumbnailURL = photo.url
    local = nil
    thumbnail = nil
    duration = nil
  }

  init(video: CaptroMeetSnapshot.Video) {
    id = video.id
    thumbnailURL = video.posterUrl
    local = nil
    thumbnail = nil
    duration = video.durationSeconds
  }

  init(selection: MIRAPickedMedia, thumbnail: UIImage) {
    id = "local-" + selection.localID.uuidString
    thumbnailURL = nil
    local = selection
    self.thumbnail = thumbnail
    duration = selection.sourceDimension?.durationSeconds
  }
}

struct MeetEnrollment: View {
  @ObservedObject var store: MeetStore
  @Environment(\.dismiss) private var dismiss
  @State private var bio: String
  @State private var photos: [MeetEditorMedia]
  @State private var video: MeetEditorMedia?
  @State private var previewID: String?
  @State private var pickedPhotos: [PhotosPickerItem] = []
  @State private var pickedVideo: PhotosPickerItem?
  @State private var uploader: MIRAMediaUploadService
  @State private var message: String?
  @State private var progress: String?
  @State private var confirmingLeave = false
  @State private var scope: String
  private let photoLimit = 6
  private let bioLimit = 280

  init(store: MeetStore) {
    self.store = store
    let me = store.snapshot?.me
    _scope = State(initialValue: store.api.presentationScope)
    _bio = State(initialValue: me?.bio ?? "")
    _photos = State(initialValue: (me?.photos ?? []).map(MeetEditorMedia.init(photo:)))
    _video = State(initialValue: me?.video.map(MeetEditorMedia.init(video:)))
    _previewID = State(initialValue: me?.previewId)
    _uploader = State(initialValue: MIRAMediaUploadService(api: store.api, target: .meet))
  }

  private var busy: Bool { store.saving || !pickedPhotos.isEmpty || pickedVideo != nil }

  private var preview: String? {
    if let previewID, photos.contains(where: { $0.id == previewID }) || video?.id == previewID { return previewID }
    return photos.first?.id ?? video?.id
  }

  private var otherPhotos: [CaptroMeetSnapshot.Photo] {
    (store.snapshot?.editablePhotos ?? []).filter { item in !photos.contains { $0.id == item.id } }
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          bioSection
          Divider()
          photoSection
          Divider()
          videoSection
          if store.snapshot?.enrolled == true {
            Divider()
            Button("Leave Meet", role: .destructive) { confirmingLeave = true }
              .frame(minHeight: 44)
              .confirmationDialog("Leave Meet?", isPresented: $confirmingLeave, titleVisibility: .visible) {
                Button("Leave Meet", role: .destructive) { save(leaving: true) }
              } message: {
                Text("Your profile will no longer appear in Meet.")
              }
          }
        }
        .padding(20)
        .disabled(busy)
      }
      .scrollDismissesKeyboard(.interactively)
      .background(MIRATheme.Color.appBackground)
      .navigationTitle("Meet profile").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }.disabled(store.saving)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { save() }.disabled(busy || bio.count > bioLimit)
        }
      }
      .safeAreaInset(edge: .bottom) {
        if let progress {
          HStack { ProgressView(); Text(progress) }
            .font(.subheadline).padding().frame(maxWidth: .infinity)
            .background(MIRATheme.Color.appBackground)
        } else if let error = message ?? store.error {
          Text(error).font(.footnote).foregroundStyle(MIRATheme.Color.textError)
            .padding().frame(maxWidth: .infinity, alignment: .leading)
            .background(MIRATheme.Color.appBackground)
        }
      }
    }
    .tint(CaptroTeaStyle.accent)
    .interactiveDismissDisabled(store.saving)
    .task(id: pickedPhotos) {
      guard !pickedPhotos.isEmpty else { return }
      await prepare(pickedPhotos, kind: .image)
      if !Task.isCancelled { pickedPhotos = [] }
    }
    .task(id: pickedVideo) {
      guard let item = pickedVideo else { return }
      await prepare([item], kind: .video)
      if !Task.isCancelled { pickedVideo = nil }
    }
  }

  private var bioSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Bio").font(.headline)
        Spacer()
        if bio.isEmpty { Text("Optional").foregroundStyle(.secondary) }
        else {
          Text("\(bio.count) / \(bioLimit)").font(.subheadline)
            .foregroundStyle(bio.count > bioLimit ? MIRATheme.Color.textError : Color.secondary)
        }
      }
      TextField("A little about you", text: $bio, axis: .vertical)
        .lineLimit(4...8).accessibilityLabel("Meet bio")
        .padding(12).overlay(RoundedRectangle(cornerRadius: 10).stroke(CaptroTeaStyle.separator))
    }
  }

  private var photoSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Public photos · \(photos.count) of \(photoLimit)").font(.headline)
      if !photos.isEmpty {
        Text("Tap a photo or video to choose your Meet preview.").font(.footnote).foregroundStyle(.secondary)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
          ForEach(photos) { photo in
            choice(photo, isVideo: false) {
              photos.removeAll { $0.id == photo.id }
              if previewID == photo.id { previewID = nil }
            }
          }
        }
      }
      if photos.count < photoLimit {
        PhotosPicker(selection: $pickedPhotos, maxSelectionCount: photoLimit - photos.count,
                     selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current) {
          pickerLabel("Add photos", icon: "photo.on.rectangle")
        }
        if !otherPhotos.isEmpty {
          DisclosureGroup("Choose from Captro") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
              ForEach(otherPhotos) { photo in
                let item = MeetEditorMedia(photo: photo)
                Button {
                  if photos.count < photoLimit && !photos.contains(where: { $0.id == item.id }) { photos.append(item) }
                } label: {
                  thumbnail(item, isVideo: false)
                }.buttonStyle(.plain).accessibilityLabel("Add Captro photo")
              }
            }.padding(.top, 8)
          }.frame(minHeight: 44)
        }
      }
    }
  }

  private var videoSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Profile video").font(.headline)
        Spacer()
        Text("Optional").foregroundStyle(.secondary)
      }
      if let video {
        choice(video, isVideo: true) {
          self.video = nil
          if previewID == video.id { previewID = nil }
        }
      }
      PhotosPicker(selection: $pickedVideo, matching: .videos, preferredItemEncoding: .current) {
        pickerLabel(video == nil ? "Add video" : "Replace video", icon: "video")
      }
      Text("One video up to \(Int(CaptroPostVideoLimits.maxDurationSeconds)) seconds. It doesn’t count as a photo.")
        .font(.footnote).foregroundStyle(.secondary)
    }
  }

  private func pickerLabel(_ text: String, icon: String) -> some View {
    Label(text, systemImage: icon).padding(.horizontal, 14)
      .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
      .overlay(RoundedRectangle(cornerRadius: 9).stroke(CaptroTeaStyle.separator))
      .contentShape(Rectangle())
  }

  private func choice(_ item: MeetEditorMedia, isVideo: Bool, remove: @escaping () -> Void) -> some View {
    let selected = preview == item.id
    return ZStack(alignment: .topLeading) {
      Button { previewID = item.id } label: {
        thumbnail(item, isVideo: isVideo)
          .overlay(alignment: .topTrailing) {
            if selected {
              Image(systemName: "checkmark.circle.fill").font(.title2)
                .symbolRenderingMode(.palette).foregroundStyle(.white, CaptroTeaStyle.accent).padding(8)
            }
          }
          .overlay(alignment: .bottomLeading) {
            if selected {
              Text("Preview").font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
                .foregroundStyle(.white).background(CaptroTeaStyle.accent, in: Capsule()).padding(6)
            }
          }
      }
      .accessibilityLabel(isVideo ? "Use video as Meet preview" : "Use photo as Meet preview")
      .accessibilityAddTraits(selected ? .isSelected : [])
      Button(action: remove) {
        Image(systemName: "xmark").font(.caption.bold()).foregroundStyle(.white)
          .frame(width: 24, height: 24).background(.black.opacity(0.64), in: Circle())
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }.accessibilityLabel(isVideo ? "Remove video" : "Remove photo")
    }.buttonStyle(.plain)
  }

  private func thumbnail(_ item: MeetEditorMedia, isVideo: Bool) -> some View {
    MIRATheme.Color.surfaceSoft.aspectRatio(isVideo ? 16.0 / 9.0 : 1, contentMode: .fit)
      .overlay {
        if let image = item.thumbnail {
          Image(uiImage: image).resizable().scaledToFill()
        } else {
          MIRACachedImage(url: item.thumbnailURL, maxPixelSize: isVideo ? 900 : 360) { image in
            image.resizable().scaledToFill()
          } placeholder: {
            Image(systemName: isVideo ? "video" : "photo").foregroundStyle(.secondary)
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: isVideo ? 10 : 4))
      .overlay(alignment: .bottomTrailing) {
        if isVideo, let duration = item.duration, duration.isFinite, duration > 0 {
          Text(CaptroMeetSnapshot.Video.timeLabel(duration))
            .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
            .padding(5).background(.black.opacity(0.64), in: RoundedRectangle(cornerRadius: 5)).padding(6)
        }
      }
      .contentShape(Rectangle())
  }

  private func prepare(_ items: [PhotosPickerItem], kind: MIRAPickedMediaKind) async {
    message = nil
    store.error = nil
    progress = kind == .image ? "Preparing photos…" : "Preparing video…"
    defer { if !Task.isCancelled { progress = nil } }
    for item in items {
      do {
        try Task.checkCancellation()
        let media = try await CaptroPostMediaPicker.load(item, maximumVideoSeconds: CaptroPostVideoLimits.maxDurationSeconds)
        guard media.kind == kind, let thumbnail = await CaptroCaptureReview.thumbnail(media, maxPixelSize: kind == .image ? 360 : 900)
        else { throw MIRAAPIError.emptyResponse }
        guard !Task.isCancelled, scope == store.api.presentationScope else { return }
        let selection = MeetEditorMedia(selection: media, thumbnail: thumbnail)
        if kind == .video {
          if let prior = video, previewID == prior.id { previewID = selection.id }
          video = selection
        } else if photos.count < photoLimit {
          photos.append(selection)
        }
      } catch {
        guard !Task.isCancelled else { return }
        if let issue = error as? MIRAAPIError, case .server = issue {
          message = issue.errorDescription
        } else {
          message = "Couldn’t read a selection. Try choosing it again in Photos."
        }
      }
    }
  }

  private func save(leaving: Bool = false) {
    guard !busy, scope == store.api.presentationScope else { return }
    message = nil
    Task {
      let success = await store.save {
        if leaving { return .init(enrolled: false, bio: "", photoIds: [], videoId: nil, previewId: nil) }
        return try await enrollment()
      }
      progress = nil
      if success { dismiss() }
    }
  }

  private func enrollment() async throws -> MeetStore.Enrollment {
    var photoIDs: [String] = []
    var videoID: String?
    var savedPreview: String?
    for item in photos + (video.map { [$0] } ?? []) {
      try Task.checkCancellation()
      guard scope == store.api.presentationScope else { throw CancellationError() }
      let id: String
      if let media = item.local {
        progress = media.kind == .image ? "Uploading and checking photos…" : "Uploading and checking video…"
        let result = try await uploader.uploadResult(media)
        guard scope == store.api.presentationScope else { throw CancellationError() }
        guard let assetID = result.mediaAssetId, !assetID.isEmpty else { throw MIRAAPIError.emptyResponse }
        id = media.kind == .image ? "media:" + assetID : assetID
      } else {
        id = item.id
      }
      if video?.id == item.id { videoID = id } else { photoIDs.append(id) }
      if previewID == item.id { savedPreview = id }
    }
    progress = "Saving profile…"
    return .init(enrolled: true, bio: bio.trimmingCharacters(in: .whitespacesAndNewlines),
                 photoIds: photoIDs, videoId: videoID, previewId: savedPreview)
  }
}
