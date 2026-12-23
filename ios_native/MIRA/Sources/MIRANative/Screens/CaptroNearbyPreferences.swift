import SwiftUI

@MainActor struct CaptroNearbyPreferences: View {
  let api: MIRAAPIClient
  struct Preferences: Codable, Equatable {
    struct Area: Codable, Equatable {
      let label: String
      let lat, lng: Double
    }
    var enabled = false
    var area: Area?
    var kinds: Set<String> = []
  }

  private let types = [("note","Notes"),("club","Clubs"),("open_call","Open Calls"),("meetup","Meetups")]
  @State private var saved: Preferences?
  @State private var draft = Preferences()
  @State private var picking = false
  @State private var saving = false
  @State private var error: String?

  var body: some View {
    Section {
      if saved != nil {
        Toggle("Nearby activity", isOn: $draft.enabled)
          .onChange(of: draft.enabled) { _, enabled in
            if enabled && draft.kinds.isEmpty { draft.kinds = Set(types.map { $0.0 }) }
          }
        if draft.enabled {
          Button { picking = true } label: {
            HStack {
              Label(draft.area?.label ?? "Choose area", systemImage: "mappin.and.ellipse")
              Spacer()
              Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight: 44)
          }
          ForEach(types, id: \.0) { kind, title in
            Toggle(title, isOn: Binding(
              get: { draft.kinds.contains(kind) },
              set: { if $0 { draft.kinds.insert(kind) } else { draft.kinds.remove(kind) } }
            ))
          }
        }
        if draft != saved {
          Button(saving ? "Saving…" : "Save changes") { Task { await sync(write: true) } }
            .disabled(saving || (draft.enabled && (draft.area == nil || draft.kinds.isEmpty)))
        }
      } else if error == nil { ProgressView().accessibilityLabel("Checking nearby alerts") }
      if let error {
        Text(error).font(.footnote)
        if saved == nil { Button("Retry") { Task { await sync(write: false) } } }
      }
    } footer: {
      Text("Choose a neighborhood, city or campus. Only new public activity nearby is included. Alerts are grouped, at most once every three hours. Your area stays private.")
    }
    .disabled(saving)
    .sheet(isPresented: $picking) {
      CaptroNotesAreaPicker(allowsAllPlaces: false) { area in
        picking = false
        if let area {
          draft.area = .init(label: area.label, lat: (area.lat * 100).rounded() / 100, lng: (area.lng * 100).rounded() / 100)
        }
      }
    }
    .task { if saved == nil { await sync(write: false) } }
  }

  private func sync(write: Bool) async {
    guard !saving else { return }
    let owner = api.presentationScope
    saving = true
    error = nil
    defer { saving = false }
    do {
      let result: Preferences
      if write {
        result = try await api.put("/notifications/nearby", body: draft.enabled ? draft : Preferences())
      } else {
        result = try await api.getFresh("/notifications/nearby")
      }
      guard api.presentationScope == owner else { return }
      draft = result
      saved = result
    } catch {
      guard owner == api.presentationScope else { return }
      self.error = write ? "Couldn’t save your changes. Try again." : "Couldn’t load nearby alerts."
    }
  }
}
