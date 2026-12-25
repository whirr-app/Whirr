import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

extension PodcastsView {
  var latestEpisodeInset: CGFloat {
    guard dynamicTypeSize.isAccessibilitySize, pageColumnWidth.isFinite else { return pageColumnInset }
    return pageColumnInset + max(0, (pageColumnWidth - PodcastsViewPresentation.episodeReadingMeasure) / 2)
  }

  @ViewBuilder
  var latestEpisodesSection: some View {
    // One read of the player's identity for the whole list: resolving it per row would make every
    // row a dependent of the player. `nowPlayingIdentity` is deduplicated, so this wakes on an
    // identity change, not on the playhead.
    let nowPlaying = playback.nowPlayingIdentity
    let isPlaybackActive = playback.isPlaybackIntended
    let columnWidth = pageColumnWidth
    let columnCount = PodcastsViewPresentation.episodeColumnCount(
      columnWidth: columnWidth, horizontalSizeClass: horizontalSizeClass,
      textWidth: episodeTextWidth, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)

    switch PodcastsViewPresentation.latestEpisodeLayout(latestModel.podcastEpisodes, columns: columnCount) {
    case .pairs(let pairs):
      let cardWidth = PodcastsViewPresentation.episodeColumnWidth(columnWidth: columnWidth)
      ForEach(Array(pairs.enumerated()), id: \.offset) { pairIndex, pair in
        latestEpisodePairRow(
          pair, cardWidth: cardWidth, nowPlaying: nowPlaying,
          isPlaybackActive: isPlaybackActive, showsSeparator: pairIndex < pairs.count - 1)
      }
    case .days(let sections):
      ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
        dayHeading(section.title, isFirst: index == 0)
        ForEach(section.episodes) { episode in
          latestEpisodeRow(
            episode, nowPlaying: nowPlaying, isPlaybackActive: isPlaybackActive,
            showsSeparator: episode.id != section.episodes.last?.id)
        }
      }
    }
  }

  /// Subordinate to the section's display-type "Latest Episodes" heading: headline weight in
  /// secondary ink, so it orders the cards without competing with their titles.
  private func dayHeading(_ title: String, isFirst: Bool) -> some View {
    Text(title)
      .font(WhirrTypeToken.headline.font)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, latestEpisodeInset)
      .padding(.top, isFirst ? 0 : WhirrSpacing.small)
      .padding(.bottom, WhirrSpacing.xxSmall)
      .accessibilityAddTraits(.isHeader)
  }

  /// The row plus its long-press menu, shared by both column layouts. Swipe actions are added only
  /// by the single-column caller below (`latestEpisodePairRow` explains why).
  private func latestEpisodeCardWithMenu(
    _ episode: HomePodcastEpisode,
    nowPlaying: ListeningIdentity?,
    isPlaybackActive: Bool,
    showsDate: Bool,
    showsSeparator: Bool
  ) -> PodcastEpisodeCardWithMenu {
    PodcastEpisodeCardWithMenu(
      episode: episode,
      nowPlaying: nowPlaying,
      isPlaybackActive: isPlaybackActive,
      showsDate: showsDate,
      placement: .podcastsTabLatestEpisodeRow,
      washProvider: homeWashProvider,
      coverClient: coverClient,
      downloadStatus: downloadStatus,
      playback: playback,
      actions: actions,
      // This row's tap opens the episode itself, not its show.
      onSelect: { onSelectEpisode(episode.itemID, episode.episodeID) },
      onStart: { Task { await playback.start(itemID: episode.itemID, episodeID: episode.episodeID) } },
      onOpenShow: { onSelectShow(episode.showSummary) },
      onSearch: onSearch,
      showsSeparator: showsSeparator)
  }

  private func latestEpisodeRow(
    _ episode: HomePodcastEpisode,
    nowPlaying: ListeningIdentity?,
    isPlaybackActive: Bool,
    showsSeparator: Bool
  ) -> some View {
    PodcastEpisodeListRow(
      card: latestEpisodeCardWithMenu(
        episode, nowPlaying: nowPlaying, isPlaybackActive: isPlaybackActive,
        showsDate: false, showsSeparator: showsSeparator),
      cardWidth: PodcastsViewPresentation.episodeSingleColumnCardWidth(columnWidth: pageColumnWidth),
      horizontalInset: latestEpisodeInset)
  }

  /// Two rows side by side. Neither carries `.podcastEpisodeSwipeActions`: a swipe reveals its
  /// actions across the row's width, and two cards sharing a row would each claim it. Every swipe
  /// action is also in the card's `.itemContextMenu`.
  private func latestEpisodePairRow(
    _ pair: [HomePodcastEpisode],
    cardWidth: CGFloat,
    nowPlaying: ListeningIdentity?,
    isPlaybackActive: Bool,
    showsSeparator: Bool
  ) -> some View {
    HStack(alignment: .top, spacing: PodcastsViewPresentation.episodeColumnGutter) {
      ForEach(pair) { episode in
        latestEpisodeCardWithMenu(
          episode, nowPlaying: nowPlaying, isPlaybackActive: isPlaybackActive,
          showsDate: true, showsSeparator: showsSeparator
        )
        .frame(width: cardWidth)
      }
      // An odd trailing row holds one card at column width in the leading column, not stretched
      // to the pair's width.
      if pair.count == 1 {
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, pageColumnInset)
    .padding(.vertical, PodcastEpisodeCardRowMetrics.verticalInset(for: PodcastEpisodeCardWithMenu.style))
  }
}
