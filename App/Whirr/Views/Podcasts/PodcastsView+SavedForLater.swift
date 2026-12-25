import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

extension PodcastsView {
  /// The cards' environment for every Home-style shelf this root draws, so Continue Listening and
  /// Saved for Later share one set of callbacks and cannot drift.
  var shelfCardContext: HomeShelfCardContext {
    HomeShelfCardContext(
      coverClient: coverClient,
      playback: playback,
      actions: actions,
      washProvider: homeWashProvider,
      opensContinueCardImmediately: sectionPreferences.opensContinueCardImmediately,
      itemCardPlacement: .podcastsTabContinueListeningCard,
      callbacks: HomeShelfCardActions(
        onSelectItem: onSelectShow,
        onPresentReader: { _, _, _ in
          assertionFailure("A podcast continuation cannot open the reader")
        },
        onResumeListening: { itemID, episodeID in
          Task { await playback.start(itemID: itemID, episodeID: episodeID) }
        },
        onSelectDownloadedPodcast: onSelectDownloadedShow,
        onSelectEpisode: onSelectEpisode,
        onSearch: onSearch))
  }

  /// Home's Saved for Later shelf over `HomeModel.savedForLater`, drawn only when it has entries.
  /// The heading's route is the shell's (`PodcastsViewPresentation.savedForLaterRoute`).
  @ViewBuilder
  func savedForLaterSection(isFirst: Bool) -> some View {
    let entries = listeningModel.savedForLater
    if entries.isEmpty == false {
      HomeShelfView(
        section: HomeViewPresentation.Section(
          kind: .savedForLater, title: HomeCopy.savedForLaterTitle,
          content: .savedEntries(entries)),
        selectedFilter: .podcasts,
        context: shelfCardContext,
        artworkPrefetchController: artworkPrefetchController,
        displayScale: displayScale,
        reduceMotion: reduceMotion,
        horizontalInset: pageColumnInset,
        onOpenSection: { _ in onOpenSavedForLater() }
      )
      .padding(.top, HomePodcastsBrowseLayout.shelfTopSpacing(isFirst: isFirst))
    }
  }
}
