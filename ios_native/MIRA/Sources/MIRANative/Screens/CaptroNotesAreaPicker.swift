import SwiftUI
import CoreLocation

/// This origin is used only in a discovery request. Never bind it to a post draft.
@MainActor struct CaptroNotesAreaPicker: View {
  var allowsAllPlaces = true
  let choose: (CaptroNotesArea?) -> Void
  @Environment(\.dismiss) private var dismiss
  @StateObject private var location = ApproximateArea()
  @State private var searching = false
  @State private var selection: MIRAExactPostPlace?

  var body: some View {
    NavigationStack {
      List {
        Button { location.request() } label: {
          HStack {
            Label("Use my approximate location", systemImage: "location")
            if location.pending { ProgressView() }
          }
        }.disabled(location.pending)
        Button { location.cancel(); searching = true } label: {
          Label("Search for an area", systemImage: "magnifyingglass")
        }
        if allowsAllPlaces {
          Button { location.cancel(); choose(nil) } label: { Label("All places", systemImage: "globe") }
        }
        if let error = location.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
      }
      .listStyle(.plain)
      .navigationTitle("Choose area").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .sheet(isPresented: $searching, onDismiss: applySelection) {
        PostLocationPickerSheet(meetingSpot: false, selectedPlace: $selection, onClose: nil, choosingArea: true)
      }
      .onChange(of: location.result) { _, area in if let area { choose(area) } }
    }
    .onDisappear { location.cancel() }
    .presentationDetents([.medium, .large])
    .tint(CaptroTeaStyle.accent)
  }

  private func applySelection() {
    guard let place = selection, let lat = place.latitude, let lng = place.longitude else { return }
    choose(CaptroNotesArea(label: place.displayName, city: place.city ?? place.displayName,
      region: place.region ?? "", lat: (lat * 1000).rounded() / 1000, lng: (lng * 1000).rounded() / 1000))
  }
}

@MainActor private final class ApproximateArea: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
  @Published var pending = false
  @Published var error: String?
  @Published var result: CaptroNotesArea?
  private var manager: CLLocationManager?
  private var waitingForFix = false
  private let geocoder = CLGeocoder()

  func request() {
    error = nil
    pending = true
    let manager = CLLocationManager()
    self.manager = manager
    manager.desiredAccuracy = kCLLocationAccuracyKilometer
    manager.delegate = self
    if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    else { locationManagerDidChangeAuthorization(manager) }
  }

  func cancel() {
    manager?.delegate = nil
    manager = nil
    waitingForFix = false
    geocoder.cancelGeocode()
    pending = false
  }

  private func failed() {
    cancel()
    error = "Location is unavailable. Search for an area or choose All places."
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard pending, manager === self.manager else { return }
    switch manager.authorizationStatus {
    case .authorizedAlways, .authorizedWhenInUse:
      guard !waitingForFix else { return }
      waitingForFix = true
      manager.requestLocation()
    case .notDetermined: break
    default: failed()
    }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    if manager === self.manager { failed() }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard manager === self.manager else { return }
    guard pending, let fix = locations.last, fix.horizontalAccuracy >= 0 else { failed(); return }
    manager.delegate = nil
    let lat = (fix.coordinate.latitude * 100).rounded() / 100
    let lng = (fix.coordinate.longitude * 100).rounded() / 100
    Task {
      let point = CLLocation(latitude: lat, longitude: lng)
      let areas = try? await geocoder.reverseGeocodeLocation(point)
      guard pending, self.manager === manager else { return }
      guard let place = areas?.first, let city = place.locality ?? place.subAdministrativeArea else { failed(); return }
      pending = false
      result = CaptroNotesArea(label: place.subLocality ?? city, city: city, region: place.administrativeArea ?? "",
                               lat: lat, lng: lng)
    }
  }
}
