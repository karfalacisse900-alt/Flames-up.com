import SwiftUI

/// Keep a stable, silent bottom extent while paging or retrying in the background.
struct CaptroFeedPaginationFooter: View {
  var body: some View {
    Color.clear.frame(maxWidth: .infinity, minHeight: 60)
      .accessibilityHidden(true)
      .accessibilityIdentifier("home.pagination")
  }
}
