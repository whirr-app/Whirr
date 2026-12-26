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
  func latestEpisodesSection(drawn: [PodcastsRootSection]) -> some View {
    // One read of the player's identity for the whole list: resolving it per row would make every
    // row a dependent of the player. `nowPlayingIdentity` is deduplicated, so this wakes on an
    // identity change, not on the playhead.
    let nowPlaying = playback.nowPlayingIdentity
    let isPlaybackActive = playback.isPlaybackIntended
    let columnWidth = pageColumnWidth
    let columnCount = PodcastsViewPresentation.episodeColumnCount(
      columnWidth: columnWidth, horizontalSizeClass: horizontalSizeClass,
      textWidth: episodeTextWidth, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)

    let selection = PodcastsViewPresentation.latestEpisodeSelection(
      latestModel.podcastEpisodes, drawn: drawn, startedFeatureID: startedFeatureID,
      continueListening: continueListeningItems, columns: columnCount)
    if !selection.features.isEmpty || !selection.remaining.isEmpty {
      BrowseSectionHeaderView(
        title: HomeCopy.latestEpisodesTitle,
        accessibilityHint: HomeCopy.detailHint(section: .newEpisodes, filter: .podcasts),
        onSelect: onOpenLatestEpisodes
      )
      .padding(.horizontal, latestEpisodeInset)
      .padding(.top, HomePodcastsBrowseLayout.shelfTopSpacing(isFirst: drawn.first == .latestEpisodes))
      .padding(.bottom, HomePodcastsBrowseLayout.headerToContentSpacing)

    }
    if columnCount == 2, !selection.features.isEmpty {
      latestEpisodePairRow(
        selection.features, cardWidth: PodcastsViewPresentation.episodeColumnWidth(columnWidth: columnWidth),
        nowPlaying: nowPlaying, isPlaybackActive: isPlaybackActive, showsSeparator: false, isFeatured: true
      )
      .fixedSize(horizontal: false, vertical: true)
      .padding(.bottom, WhirrSpacing.small)
      .transition(.opacity)
    } else if let featured = selection.features.first {
      PodcastEpisodeListRow(
        card: latestEpisodeCardWithMenu(
          featured, nowPlaying: nowPlaying, isPlaybackActive: isPlaybackActive,
          showsDate: true, showsSeparator: false, isFeatured: true),
        cardWidth: columnWidth > 0 ? columnWidth : .infinity,
        horizontalInset: latestEpisodeInset
      )
      .padding(.bottom, WhirrSpacing.small)
      .transition(.opacity)
    }

    switch PodcastsViewPresentation.latestEpisodeLayout(selection.remaining, columns: columnCount) {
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
    showsSeparator: Bool,
    isFeatured: Bool = false, isPaired: Bool = false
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
      onStart: {
        startedFeatureID = isFeatured ? episode.id : nil
        Task { await playback.start(itemID: episode.itemID, episodeID: episode.episodeID) }
      },
      onOpenShow: { onSelectShow(episode.showSummary) },
      onSearch: onSearch,
      showsSeparator: showsSeparator, isFeatured: isFeatured, isPaired: isPaired)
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
    showsSeparator: Bool, isFeatured: Bool = false
  ) -> some View {
    HStack(alignment: .top, spacing: PodcastsViewPresentation.episodeColumnGutter) {
      ForEach(pair) { episode in
        latestEpisodeCardWithMenu(
          episode, nowPlaying: nowPlaying, isPlaybackActive: isPlaybackActive,
          showsDate: true, showsSeparator: showsSeparator, isFeatured: isFeatured, isPaired: true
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
