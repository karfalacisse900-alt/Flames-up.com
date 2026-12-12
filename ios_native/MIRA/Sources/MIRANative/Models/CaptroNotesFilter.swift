/// Keep stored values stable across upgrades. Activities opens from Clubs.
enum CaptroNotesFilter: String {
  case all = "All"
  case clubs = "Clubs"
  case activities = "Activities"

  static let tabs: [Self] = [.all, .clubs]

  static func restore(_ saved: String) -> Self {
    Self(rawValue: saved) ?? .all
  }

  var selectedTab: Self { self == .activities ? .clubs : self }
}
