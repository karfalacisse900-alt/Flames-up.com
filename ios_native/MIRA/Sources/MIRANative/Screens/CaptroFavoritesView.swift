import SwiftUI

struct CaptroFavoritePicker: View {
  let postID: String
  let api: MIRAAPIClient
  @ObservedObject private var store: CaptroFavoritesStore
  @Environment(\.dismiss) private var dismiss
  @State private var original: CaptroFavoriteState?
  @State private var selected: Set<String> = []
  @State private var loading = true
  @State private var saving = false
  @State private var error: String?
  @State private var naming = false
  @State private var name = ""
  init(postID: String, api: MIRAAPIClient) {
    self.postID=postID; self.api=api; _store=ObservedObject(wrappedValue: api.favorites)
  }
  var body: some View {
    NavigationStack {
      List {
        Text("Only you can see your saved posts.").font(.footnote).foregroundStyle(.secondary)
        if loading && store.collections.isEmpty {
          ProgressView().accessibilityLabel("Loading collections")
        }
        if let error { Text(error).foregroundStyle(.red); Button("Retry") { Task { await load() } } }
        ForEach(store.collections) { collection in
          Button {
            if selected.contains(collection.id) { selected.remove(collection.id) }
            else if selected.count < 20 { selected.insert(collection.id) }
          } label: {
            HStack {
              FavoriteCollectionPreview(collection: collection)
              Text(collection.name).foregroundStyle(MIRATheme.Color.textPrimary)
              Spacer()
              if original == nil {
                Color.clear.frame(width: 20, height: 20)
              } else {
                Image(systemName: selected.contains(collection.id) ? "checkmark.circle.fill" : "circle")
              }
            }.frame(minHeight: 44)
          }
          .accessibilityLabel(collection.name)
          .accessibilityValue(original == nil ? (loading ? "Loading" : "Unavailable") : (selected.contains(collection.id) ? "Selected" : "Not selected"))
          .disabled(loading || saving || original == nil)
        }
        Button("New collection") { name=""; naming=true }.disabled(loading || saving || original == nil)
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden).background(MIRATheme.Color.appBackground)
      .navigationTitle("Save to collections").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            guard let original else { return }; saving=true
            Task {
              if await store.organize(previous: original, collectionIDs: selected) { dismiss() }
              else { error="Couldnâ€™t save your choices. Cancel or reload to try again." }
              saving=false
            }
          }.disabled(loading || saving || original == nil)
        }
      }
      .overlay(alignment: .top) { CaptroFavoriteNotice(store: store) }
      .alert("New collection", isPresented: $naming) {
        TextField("Name", text: $name)
        Button("Cancel", role: .cancel) {}
        Button("Create") { Task {
          do { try await store.manageCollection(name: name.trimmingCharacters(in: .whitespacesAndNewlines)) }
          catch { self.error=error.localizedDescription }
        } }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count>80)
      } message: { Text("Use up to 80 characters. Only you can see this collection.") }
      .task { await load() }
      .onChange(of: store.accountID) { _, _ in dismiss() }
      .interactiveDismissDisabled(saving)
    }
  }
  private func load() async {
    loading = true
    error = nil
    defer { loading = false }
    do {
      async let page = store.page()
      async let membership = store.loadState(postID: postID)
      let (_, state) = try await (page, membership)
      try Task.checkCancellation()
      original = state
      selected = Set(state.collectionIds)
    } catch is CancellationError {
    } catch {
      guard !Task.isCancelled else { return }
      self.error = error.localizedDescription
    }
  }
}

private struct FavoriteCollectionPreview: View {
  let collection: CaptroFavoriteCollection
  var body: some View {
    Group {
      if let url=collection.previews?.first?.favoriteThumbnailURL {
        RemoteMediaView(url: url, isVideo: false, contentMode: .fill, maxPixelSize: 160, plainBackground: true)
      } else { Image(systemName: "square.stack").foregroundStyle(.secondary) }
    }.frame(width: 40,height:40).clipped().background(MIRATheme.Color.surfaceSoft).accessibilityHidden(true)
  }
}

struct CaptroFavoritesView: View {
  let api: MIRAAPIClient
  @ObservedObject private var store: CaptroFavoritesStore
  private let collectionID: String?
  @State private var showsCollections = false
  @State private var entries: [CaptroFavoriteEntry] = []
  @State private var entriesOwner: String?
  @State private var loadedVersion: Int?
  @State private var savedPosition: String?
  @State private var collectionPosition: String?
  @State private var loading = true
  @State private var pageError: String?
  @State private var accessDenied = false
  @State private var nextOffset = 0
  @State private var hasMore = false
  @State private var error: String?
  @State private var request = UUID()
  @State private var name = ""
  @State private var editingID: String?
  @State private var naming = false
  @State private var deleting: CaptroFavoriteCollection?
  @State private var managing = false

  init(api: MIRAAPIClient, collectionID: String? = nil) {
    self.api = api
    self.collectionID = collectionID
    _store = ObservedObject(wrappedValue: api.favorites)
  }

  private var title: String {
    guard let collectionID else { return "Saved" }
    return store.collections.first { $0.id == collectionID }?.name ?? "Collection"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Label("Only you", systemImage: "lock.fill")
        .font(.footnote).foregroundStyle(.secondary)
        .padding(.horizontal, 16).padding(.vertical, 8)
      if collectionID == nil {
        ViewThatFits(in: .horizontal) {
          tabs
          ScrollView(.horizontal, showsIndicators: false) { tabs }
        }
      }
      Divider()

      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if let error {
            VStack(alignment: .leading, spacing: 4) {
              Text(error).font(.footnote)
              Button {
                Task { await load(reset: true) }
              } label: {
                Text("Retry").frame(minHeight: 44).contentShape(Rectangle())
              }
            }.padding(.vertical, 8)
          }
          if showsCollections && !accessDenied {
            ForEach(store.collections) { collection in
              collectionRow(collection).id(collection.id)
              Divider()
            }
            if store.collections.isEmpty {
              emptyRow("No collections yet. Tap + to create one.")
            }
          } else if entriesOwner == store.accountID && !entries.isEmpty {
            ForEach(entries) { entry in
              savedRow(entry).id(entry.id)
              Divider()
            }
            if hasMore {
              if let pageError {
                Text(pageError).font(.footnote).foregroundStyle(.secondary).padding(.top, 8)
              }
              Button {
                Task { await load(reset: false) }
              } label: {
                Text(pageError == nil ? "Load more" : "Retry")
                  .frame(minHeight: 44).contentShape(Rectangle())
              }.disabled(loading)
            }
          } else {
            emptyRow(collectionID == nil ? "Nothing saved yet. Tap a postâ€™s star to save it." : "No saved posts in this collection.")
          }
        }
        .scrollTargetLayout()
        .padding(.horizontal, 16)
      }
      .scrollPosition(id: showsCollections ? $collectionPosition : $savedPosition)
      .id(showsCollections)
      .refreshable { await load(reset: true) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(MIRATheme.Color.appBackground)
    .foregroundStyle(MIRATheme.Color.textPrimary)
    .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    .toolbarRole(.editor)
    .miraHideTabBarOnAppear()
    .toolbar {
      if collectionID == nil {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            editingID = nil
            name = ""
            naming = true
          } label: {
            Image(systemName: "plus").frame(minWidth: 44, minHeight: 44)
          }.accessibilityLabel("New collection")
        }
      }
    }
    .overlay(alignment: .top) { CaptroFavoriteNotice(store: store) }
    .disabled(managing)
    .task(id: store.changeVersion) {
      // Returning from details must not replace multiple loaded pages with page one.
      guard entriesOwner != store.accountID || loadedVersion != store.changeVersion else { return }
      await load(reset: true)
    }
    .onChange(of: store.accountID) { _, _ in
      entries = []
      entriesOwner = nil
      loadedVersion = nil
      savedPosition = nil
      collectionPosition = nil
      hasMore = false
      nextOffset = 0
      pageError = nil
      accessDenied = false
      naming = false
      deleting = nil
      error = nil
      showsCollections = false
    }
    .alert(editingID == nil ? "New collection" : "Rename collection", isPresented: $naming) {
      TextField("Name", text: $name)
      Button("Cancel", role: .cancel) {}
      Button("Save") { manage(id: editingID, name: name.trimmingCharacters(in: .whitespacesAndNewlines)) }
        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 80)
    } message: { Text("Private to you. Up to 80 characters.") }
    .confirmationDialog("Delete collection?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                        titleVisibility: .visible, presenting: deleting) { collection in
      Button("Delete collection", role: .destructive) { manage(id: collection.id, name: nil) }
      Button("Cancel", role: .cancel) {}
    } message: { _ in Text("The posts in this collection will stay in All saved.") }
  }

  private var tabs: some View {
    HStack(spacing: 20) {
      tab("All saved", collections: false)
      tab("Collections", collections: true)
    }
    .fixedSize(horizontal: true, vertical: false)
    .padding(.horizontal, 16)
  }

  private func tab(_ title: String, collections: Bool) -> some View {
    let selected = showsCollections == collections
    return Button { showsCollections = collections } label: {
      Text(title)
        .font(.subheadline.weight(selected ? .semibold : .regular))
        .foregroundStyle(selected ? MIRATheme.Color.textPrimary : MIRATheme.Color.textSecondary)
        .padding(.horizontal, 4).frame(minHeight: 44)
        .overlay(alignment: .bottom) {
          if selected { Rectangle().frame(height: 2) }
        }
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }

  @ViewBuilder private func emptyRow(_ message: String) -> some View {
    if loading && entriesOwner != store.accountID {
      ProgressView().frame(maxWidth: .infinity, minHeight: 56).accessibilityLabel("Loading saved items")
    } else if error == nil {
      Text(message).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 16)
    }
  }

  private func collectionRow(_ collection: CaptroFavoriteCollection) -> some View {
    HStack(spacing: 8) {
      NavigationLink {
        CaptroFavoritesView(api: api, collectionID: collection.id)
      } label: {
        HStack(spacing: 12) {
          FavoriteCollectionPreview(collection: collection)
          Text(collection.name).font(.body)
          Spacer()
          Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
        }.frame(minHeight: 52).contentShape(Rectangle())
      }.buttonStyle(.plain)
      Menu {
        Button("Rename") { editingID = collection.id; name = collection.name; naming = true }
        Button("Delete collection", role: .destructive) { deleting = collection }
      } label: {
        Image(systemName: "ellipsis").frame(width: 44, height: 44)
      }.accessibilityLabel("Manage \(collection.name)")
    }
  }

  @ViewBuilder private func savedRow(_ entry: CaptroFavoriteEntry) -> some View {
    if let post = entry.post {
      NavigationLink {
        PostDetailNativeView(post: post, api: api).miraHideTabBarOnAppear()
      } label: {
        HStack(spacing: 12) {
          Group {
            if let url = post.favoriteThumbnailURL {
              RemoteMediaView(url: url, isVideo: false, contentMode: .fill, maxPixelSize: 200, plainBackground: true)
            } else { Image(systemName: "doc.text").foregroundStyle(.secondary) }
          }.frame(width: 54, height: 54).clipped().accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 3) {
            if !post.titleText.isEmpty { Text(post.titleText).font(.body.weight(.medium)).lineLimit(2) }
            let handle = post.userUsername?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Text(handle.isEmpty ? post.authorDisplayName : handle).font(.subheadline).foregroundStyle(.secondary)
          }
          Spacer(minLength: 4)
          Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 8).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityIdentifier("favorites.post.\(entry.id)")
    } else {
      HStack {
        Text("Post unavailable").foregroundStyle(.secondary)
        Spacer()
        Button {
          Task {
            do { await store.remove(state: try await store.loadState(postID: entry.id)) }
            catch { self.error = error.localizedDescription }
          }
        } label: {
          Text("Remove").frame(minHeight: 44).contentShape(Rectangle())
        }
      }.frame(minHeight: 44)
    }
  }

  private func manage(id: String?, name: String?) {
    guard !managing else { return }
    managing = true
    Task {
      defer { managing = false }
      do {
        try await store.manageCollection(id: id, name: name)
        if id == nil { showsCollections = true }
      } catch is CancellationError {
      } catch { self.error = error.localizedDescription }
    }
  }

  private func load(reset: Bool) async {
    if loading && !reset { return }
    let owner = store.accountID
    let version = store.changeVersion
    let token = UUID()
    request = token
    loading = true
    error = nil
    pageError = nil
    defer { if request == token { loading = false } }
    do {
      let page = try await store.page(collectionID: collectionID, offset: reset ? 0 : nextOffset)
      guard request == token, !Task.isCancelled, owner == store.accountID else { return }
      if reset {
        entries = page.entries
      } else {
        let ids = Set(entries.map(\.id))
        entries += page.entries.filter { !ids.contains($0.id) }
      }
      entriesOwner = owner
      loadedVersion = version
      accessDenied = false
      hasMore = page.hasMore
      nextOffset = page.nextOffset
    } catch is CancellationError {
    } catch {
      guard request == token, !Task.isCancelled, owner == store.accountID else { return }
      if CaptroRefreshFailure.deniesFeedAccess(error) {
        entries = []
        entriesOwner = nil
        loadedVersion = nil
        hasMore = false
        accessDenied = true
      }
      if reset || accessDenied {
        self.error = error.localizedDescription
      } else {
        pageError = CaptroRefreshFailure.message(error, content: "more saved posts", cached: false)
      }
    }
  }
}

private extension MIRAPost {
  // A missing video thumbnail must not download/decode the original movie
  // through the image cache just to draw a small collection preview.
  var favoriteThumbnailURL: String? {
    thumbnailMediaURLs.first(where: { !$0.isVideoURL }) ?? posterMediaURLs.first(where: { !$0.isVideoURL }) ?? feedMediaURLs.first(where: { !$0.isVideoURL })
  }
}
