import AppModel
import Persistence
import SwiftUI

/// The podcast slice of Home's Recently Finished, drawn with Home's own cards and reader.
extension PodcastsView {
  var finishedRequest: FinishedRequest {
    FinishedRequest(
      filter: .podcasts, includeRSS: isPodcastsOnly || nativeSubscriptionsEnabled, limit: nil,
      enabled: visibleRootSections.contains(.recentlyFinished) && finishedReader != nil)
  }

  var finishedEntries: [SavedShelfItem] { finished.entries(for: finishedRequest) }

  @ViewBuilder
  func recentlyFinishedSection(isFirst: Bool) -> some View {
    let entries = finishedEntries
    if entries.isEmpty == false {
      HomeShelfView(
        section: HomeViewPresentation.Section(
          kind: .recentlyFinished, title: PodcastsViewPresentation.rootSectionTitle(.recentlyFinished),
          content: .savedEntries(entries)),
        selectedFilter: .podcasts,
        context: shelfCardContext,
        artworkPrefetchController: artworkPrefetchController,
        displayScale: displayScale,
        reduceMotion: reduceMotion,
        horizontalInset: pageColumnInset,
        finishedReference: finished.referenceDate,
        onOpenSection: { _ in onOpenFinished() }
      )
      .padding(.top, HomePodcastsBrowseLayout.shelfTopSpacing(isFirst: isFirst))
    }
  }
}
