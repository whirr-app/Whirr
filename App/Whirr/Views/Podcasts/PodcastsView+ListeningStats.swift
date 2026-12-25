import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

/// Home's Listening Stats card in podcasts-only. The model is shared with Settings and the pushed
/// Stats screen, and the card opens the same `.homeMore(.listeningStats, …)` route Home's own card
/// does. It is drawn outside `PodcastsRootSection`, so the connected app's stored
/// section order never gains a case.
struct PodcastsListeningStats {
  let model: ListeningStatsModel
  /// Resolves a server title to its catalogue row for the books/podcasts split. The mode has no
  /// catalogue, so it is normally the same lookup the shell already gives Home: none.
  let catalogued: (String) -> ItemSummary?
  let onOpen: () -> Void
}

extension PodcastsView {
  @ViewBuilder var listeningStatsSection: some View {
    // `hasSummary`, not `summary`: the page hears only when the card comes or goes.
    if let listeningStats, filter == .all, listeningStats.model.hasSummary {
      VStack(alignment: .leading, spacing: 0) {
        ListeningStatsCardHost(
          model: listeningStats.model,
          wash: listeningStatsWash,
          horizontalInset: pageColumnInset,
          catalogued: listeningStats.catalogued,
          onOpen: listeningStats.onOpen)
      }
      .padding(.top, HomePodcastsBrowseLayout.shelfTopSpacing(isFirst: false))
    }
  }

  var showsListeningStats: Bool { listeningStats != nil && filter == .all }

  /// Refreshes the card and follows native listening while the page shows it. Run from the page,
  /// as Home does: the card sits in a lazy stack, so a `.task` on it re-ran the refresh each time
  /// it scrolled back into view. The Stats model is account-wide and the card is its only
  /// appearance on this screen, so the page asks rather than a second observer.
  func followListeningStats() async {
    guard showsListeningStats, let listeningStats else { return }
    await listeningStats.model.refresh(trigger: .appearance)
    await listeningStats.model.observeNativeChanges()
  }

  /// The same wash Home's card wears: the Continue Listening lead, neutral when nothing is in
  /// progress.
  private var listeningStatsWash: CoverWash {
    let subject = ListeningStatsScreenPresentation.homeCardWashSubject(
      continueListening: listeningModel.continueListening)
    return subject.map { homeWashProvider.wash(for: $0) } ?? .neutral
  }
}
