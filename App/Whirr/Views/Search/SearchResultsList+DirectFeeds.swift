import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// What the connected Search hands its results list for followed direct feeds. Taps arrive here
/// already wrapped in `SearchView.navigatingAway`.
struct SearchDirectFeedsContent {
  let results: SearchViewPresentation.DirectFeedResults
  let hasMoreEpisodes: Bool
  let isLoadingMoreEpisodes: Bool
  let onLoadMoreEpisodes: () -> Void
  let onSelectShow: (ItemSummary) -> Void
  /// The show's `rss:<feedId>` identity and the episode's identity key.
  let onSelectEpisode: (String, String) -> Void
}

/// The direct-feed sections: the server rows' layout and hairlines, with the feed's own artwork. No
/// context menu or swipe actions, as on the podcasts-only Search.
extension SearchResultsList {
  @ViewBuilder
  func directFeedSections(_ content: SearchDirectFeedsContent) -> some View {
    if content.results.shows.isEmpty == false {
      Section {
        sectionTitleRow(title: SearchViewPresentation.directFeedsTitle)
        ForEach(content.results.shows) { show in
          directFeedShowRow(
            show, showsSeparator: show.id != content.results.shows.last?.id,
            onSelect: content.onSelectShow)
        }
      }
    }
    if content.results.episodes.isEmpty == false {
      Section {
        sectionTitleRow(title: SearchViewPresentation.directFeedEpisodesTitle)
        ForEach(content.results.episodes) { episode in
          directFeedEpisodeRow(
            episode, showsSeparator: episode.id != content.results.episodes.last?.id,
            onSelect: content.onSelectEpisode)
        }
        if content.hasMoreEpisodes {
          loadMoreRow(
            isLoading: content.isLoadingMoreEpisodes, action: content.onLoadMoreEpisodes)
        }
      }
    }
  }

  private func directFeedShowRow(
    _ show: ItemSummary, showsSeparator: Bool, onSelect: @escaping (ItemSummary) -> Void
  ) -> some View {
    directFeedCard(
      lines: SearchCardLines(
        title: show.title, series: nil,
        contributorCandidates: [show.author].compactMap { $0 }.filter { $0.isEmpty == false }),
      cover: {
        CoverImageView(
          itemID: show.serverItemId, title: show.title,
          displaySize: SearchViewPresentation.cardCoverSize, client: coverClient,
          source: show.providerArtworkSource, author: show.author,
          revision: show.artworkRevision)
      },
      showsSeparator: showsSeparator,
      action: { onSelect(show) })
  }

  private func directFeedEpisodeRow(
    _ episode: RSSSearchEpisode, showsSeparator: Bool,
    onSelect: @escaping (String, String) -> Void
  ) -> some View {
    let showSource = makeProviderArtworkSource(
      itemID: episode.itemID, artworkURL: episode.artworkURL,
      artworkFeedURL: episode.artworkFeedURL)
    let episodeSource =
      makeEpisodeArtworkSource(
        itemID: episode.itemID, episodeArtworkURL: episode.episodeArtworkURL,
        artworkFeedURL: episode.artworkFeedURL) ?? showSource
    return directFeedCard(
      lines: SearchCardLines(
        title: episode.title, series: nil,
        contributorCandidates: [PodcastSearchViewPresentation.episodeDetail(episode)]),
      cover: {
        CoverImageView(
          itemID: episode.itemID, title: episode.showTitle,
          displaySize: SearchViewPresentation.cardCoverSize, client: coverClient,
          source: episodeSource, fallbackSource: showSource, revision: .unversioned)
      },
      showsSeparator: showsSeparator,
      action: { onSelect(episode.itemID, episode.episodeID) })
  }

  private func directFeedCard<Cover: View>(
    lines: SearchCardLines, @ViewBuilder cover: () -> Cover, showsSeparator: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      SearchResultCard(lines: lines, cover: cover) { EmptyView() }
        // As the server rows: the padding is inside the label so it is part of the tap shape.
        .padding(.vertical, Self.rowVerticalPadding)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .plainRowSeparator(isShown: showsSeparator, leadingInset: Self.itemSeparatorLeadingInset)
    .plainArtworkListRow(horizontalInset: pageInset)
    .accessibilityElement(children: .combine)
  }
}
