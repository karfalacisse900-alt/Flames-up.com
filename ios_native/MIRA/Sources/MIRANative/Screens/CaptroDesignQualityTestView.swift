#if DEBUG
import SwiftUI

/// Simulator-only UI entry points. These never substitute for production data or payments.
public struct CaptroDesignQualityTestView: View {
  @StateObject private var session = MIRAAuthSession()
  @State private var showSheet = false
  @State private var showActions = false
  @State private var text = ""
  private let api = MIRAAPIClient()
  private static let fixtureScope = "polish-screen-\(UUID())"

  public init() {
    if ProcessInfo.processInfo.arguments.contains("--captro-polish-chat")
      || ProcessInfo.processInfo.arguments.contains("--captro-quality-settings")
      || ProcessInfo.processInfo.arguments.contains("--captro-quality-profile")
      || ProcessInfo.processInfo.arguments.contains("--captro-quality-visitor-profile") {
      // Each UI run gets a separate local namespace; production caches are untouched.
      MIRALocalJSONCache.setAccountScope(userId: Self.fixtureScope)
    }
  }

  public var body: some View {
    Group {
      if ProcessInfo.processInfo.arguments.contains("--captro-tea-review") {
        CaptroTeaReviewHost()
      } else if ProcessInfo.processInfo.arguments.contains("--captro-business-review") {
        NavigationStack { CaptroBusinessDirectory(api: CaptroBusinessReviewAPI.make(), isGuest: false) }
      } else if ProcessInfo.processInfo.arguments.contains("--captro-favorites-review") {
        CaptroFavoritesReviewHost()
      } else if ProcessInfo.processInfo.arguments.contains("--captro-presentation-review") {
        CaptroPresentationReviewHost()
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-cover-runtime") {
        CaptroCoverRuntimeTestHost()
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-auth") {
        AuthNativeView(session: session, api: api)
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-settings") {
        SettingsNavigationTestHost(api: CaptroComposerTestAPI.make())
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-appearance") {
        NavigationStack { PreferenceSettingsNativeView() }
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-search") {
        NavigationStack { SearchUsersNativeView(api: api) }
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-composer") {
        CreatePostNativeView(api: CaptroComposerTestAPI.make(), initialCaption:
          ProcessInfo.processInfo.arguments.contains("--captro-composer-legacy-draft") ? "Keep my saved caption." : nil)
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-visitor-profile") {
        NavigationStack { UserProfileNativeView(userId: "profile-visitor-fixture", api: CaptroComposerTestAPI.make()) }
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-profile") {
        ProfileNativeView(api: CaptroComposerTestAPI.make())
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-chat") {
        NavigationStack { ChatNativeView(api: CaptroComposerTestAPI.make(), currentUserId: "composer-ui-test") }
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-story") {
        CaptroStoryPresentationTestHost()
      } else if ProcessInfo.processInfo.arguments.contains("--captro-quality-legal") {
        NavigationStack { PrivacyPolicyView() }
      } else {
        NavigationStack {
          ScrollView {
            VStack(alignment: .leading, spacing: 24) {
              Text("Everyday controls").font(.title2.weight(.semibold))
              MIRAFormInput(title: "Name", text: $text)
              MIRAPrimaryButton("Open sheet") { showSheet = true }
              MIRAPrimaryButton("Unavailable action") {}.disabled(true)
              MIRAPrimaryButton("More actions") { showActions = true }
              MIRAEmptyState(title: "Nothing saved yet", message: "Your saved posts will appear here.", systemImage: "bookmark")
            }
            .padding(24)
          }
          .navigationTitle("Captro UI quality")
          .navigationBarTitleDisplayMode(.inline)
          .background(MIRATheme.Color.appBackground)
        }
        .miraBottomSheet(isPresented: $showSheet) { dismiss in
          VStack(spacing: 0) {
            HStack {
              Text("Saved posts").font(.headline)
              Spacer()
              Button("Done", action: dismiss).frame(minHeight: 44)
            }.padding(.horizontal, 20).padding(.top, 24)
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(0..<30) { index in
                  Text("Saved post \(index)").font(.body).frame(maxWidth: .infinity, alignment: .leading)
                }
              }.padding(20)
            }.accessibilityIdentifier("quality.sheet.scroll")
          }
        }
        .miraActionModal(isPresented: $showActions) { dismiss in
          MIRAActionModalCard {
            MIRAActionModalButton(title: "Save for later", systemImage: "bookmark", action: dismiss)
            MIRAActionModalButton(title: "Cancel", systemImage: "xmark", action: dismiss)
          }
        }
      }
    }
    .environmentObject(MIRALocalization.shared)
    .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("--captro-quality-dark") ? .dark : .light)
    .dynamicTypeSize(ProcessInfo.processInfo.arguments.contains("--captro-quality-large-text") ? .accessibility2 : .large)
  }

}

private struct CaptroStoryPresentationTestHost: View {
  @State private var open = false
  private let api = CaptroComposerTestAPI.make()
  private let group: MIRAStoryGroup = {
    let expiry = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
    let object: [String: Any] = ["userId": "composer-ui-test", "userFullName": "Test Creator",
      "statuses": [["id": "story-ui-test", "userId": "composer-ui-test", "expiresAt": expiry, "text": "Isolated Story fixture"]]]
    return try! JSONDecoder().decode(MIRAStoryGroup.self, from: JSONSerialization.data(withJSONObject: object))
  }()
  var body: some View {
    Button("Open test Story") { open = true }
      .fullScreenCover(isPresented: $open) {
        StoryViewerNativeView(group: group, allGroups: [group], api: api,
          onClose: { open = false }, onReportStory: { _ in })
      }
  }
}

/// Exercises pushes inside a real tab hierarchy, rather than a standalone mockup.
private struct SettingsNavigationTestHost: View {
  let api: MIRAAPIClient
  @State private var openSettings = false
  @State private var tab = MIRATab.profile
  var body: some View {
    TabView(selection: $tab) {
      Text("Home").tag(MIRATab.main).tabItem { Label("Home", systemImage: "house.fill") }
      Text("Notes").tag(MIRATab.notes).tabItem { Label("Notes", systemImage: "note.text") }
      NavigationStack {
        Button("Open Settings") { openSettings = true }
          .navigationTitle("Me")
          .navigationDestination(isPresented: $openSettings) { SettingsNativeView(api: api) }
          .task { openSettings = true }
      }.tag(MIRATab.profile).tabItem { Label("Me", systemImage: "person.fill") }
    }
    .tint(MIRATheme.Color.textPrimary)
    .toolbarBackground(MIRATheme.Color.surface, for: .tabBar)
    .toolbarBackground(.visible, for: .tabBar)
    .background(MIRATheme.Color.appBackground)
  }
}
#endif
