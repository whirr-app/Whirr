import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The chronological destination never applies the Home preview's media balance.
struct RecentlyFinishedView: View {
  let reader: any RecentlyFinishedReading
  let filter: MediaFilter
  let includeRSS: Bool
  let coverClient: any ArtworkServing
  let downloadStatus: DownloadStatusStore
  let actions: ItemActionsModel
  let playback: PlaybackModel
  let onSelectItem: (ItemSummary) -> Void
  let onPresentReader: (String, String, ItemMediaCategory) -> Void
  let onSelectEpisode: (String, String) -> Void
  let onSearch: (String) -> Void
  @Environment(\.calendar) private var calendar
  @State private var provider: HomeWashProvider
  @State private var results = FinishedResults()
  @State private var limit = 50

  init(
    reader: any RecentlyFinishedReading, filter: MediaFilter, includeRSS: Bool,
    coverClient: any ArtworkServing, paletteService: CoverPaletteService, downloadStatus: DownloadStatusStore,
    actions: ItemActionsModel, playback: PlaybackModel, onSelectItem: @escaping (ItemSummary) -> Void,
    onPresentReader: @escaping (String, String, ItemMediaCategory) -> Void,
    onSelectEpisode: @escaping (String, String) -> Void, onSearch: @escaping (String) -> Void
  ) {
    self.reader = reader
    self.filter = filter
    self.includeRSS = includeRSS
    self.coverClient = coverClient
    self.downloadStatus = downloadStatus
    self.actions = actions
    self.playback = playback
    self.onSelectItem = onSelectItem
    self.onPresentReader = onPresentReader
    self.onSelectEpisode = onSelectEpisode
    self.onSearch = onSearch
    _provider = State(
      initialValue: HomeWashProvider(
        service: paletteService,
        displaySize: WhirrMetric.thumbnailCoverSize, displayScale: 1, artworkRole: .libraryThumbnail))
  }

  var body: some View {
    let request = FinishedRequest(filter: filter, includeRSS: includeRSS, limit: limit)
    let entries = results.entries(for: request)
    Group {
      if !results.loaded(request) {
        LoadingStateView(message: "Loading…")
      } else if entries.isEmpty {
        HintStateView(
          message: HomeCopy.moreEmptyMessage(section: .recentlyFinished, filter: filter),
          systemImage: "checkmark.circle")
      } else {
        list(entries)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(WhirrColorToken.editorialBackground.color.ignoresSafeArea())
    .navigationTitle(HomeCopy.sectionTitle(.recentlyFinished))
    .itemActionErrorAlert(actions)
    .modifier(FinishedObservation(results: results, reader: reader, request: request))
  }

  private func list(_ entries: [SavedShelfItem]) -> some View {
    let days = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.activityDate) }
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        Text("Last 30 days · \(MediaFilterCopy.label(for: filter))")
          .font(.subheadline).foregroundStyle(.secondary)
        ForEach(days.keys.sorted(by: >), id: \.self) { date in
          let rows = days[date] ?? []
          Text(PodcastCopy.dayHeading(for: date, now: results.referenceDate, calendar: calendar))
            .font(.title3.bold()).accessibilityAddTraits(.isHeader).padding(.top, WhirrSpacing.large)
          ForEach(rows) { entry in
            row(entry, separator: entry.id != rows.last?.id)
          }
        }
        if results.hasMore {
          ProgressView().frame(maxWidth: .infinity).padding()
            .id(entries.count)
            .onAppear { limit = max(limit, entries.count + 50) }
        }
      }
      .swipeActionsContainerWhereSupported()
      .padding(.horizontal, WhirrSpacing.medium)
      .frame(maxWidth: 760)
      .frame(maxWidth: .infinity)
    }
    .primaryScrollEdgeEffect()
  }

  @ViewBuilder
  private func row(_ entry: SavedShelfItem, separator: Bool) -> some View {
    if let episode = entry.episode {
      let playing = PodcastsViewPresentation.isPlaying(
        episode: episode, nowPlaying: playback.nowPlayingIdentity,
        isPlaybackActive: playback.isPlaybackIntended)
      WideCompactCard(
        episode: episode, provider: provider, coverClient: coverClient,
        downloadStatus: downloadStatus, playback: playback, isPlaying: playing, isSelecting: false,
        dimsWhenUnavailableOffline: true, showsSeparator: separator,
        onSelect: { onSelectEpisode(episode.itemID, episode.episodeID) },
        onPlay: {
          if playing {
            playback.togglePlayPause(itemID: episode.itemID, episodeID: episode.episodeID)
          } else {
            Task { await playback.start(itemID: episode.itemID, episodeID: episode.episodeID) }
          }
        }
      )
      .itemContextMenu(
        ItemMenuSubject(
          episode: episode, coverClient: coverClient, playback: playback,
          actions: actions), placement: .homeMoreRow, onOpen: { onSelectItem(episode.showSummary) }, onSearch: onSearch
      )
      .podcastEpisodeSwipeActions(
        episode: episode, nowPlaying: playback.nowPlayingIdentity, playback: playback, actions: actions)
    } else if let summary = entry.itemSummary {
      let badge = HomeRowPresentation.badgeLabel(for: entry.category, hasReadableEbook: summary.hasReadableEbook)
      WideCompactCard(
        item: summary.washSubject, provider: provider, coverClient: coverClient,
        title: summary.title, subtitle: summary.author, metadata: badge,
        accessibilityLabel: [summary.title, summary.author, badge, FinishedDates.caption(entry.activityDate)]
          .compactMap { $0 }.joined(separator: ", "),
        showsSeparator: separator, offlineTitle: OfflineTitle(itemID: summary.serverItemId, category: entry.category),
        coverAuthor: summary.author,
        inlineContent: {
          OfflineBadgeRow(itemID: summary.serverItemId, downloadStatus: downloadStatus, isCompact: true)
        },
        trailingContent: { EmptyView() }, bookZoomSource: nil
      ) { content in
        Button {
          onSelectItem(summary)
        } label: {
          content
        }.buttonStyle(.plain)
      }
      .itemContextMenu(
        ItemMenuSubject(
          summary: summary, title: summary.title, category: entry.category, playbackStatus: { .finished },
          coverClient: coverClient, source: summary.providerArtworkSource, revision: summary.artworkRevision,
          playback: playback, actions: actions), placement: .homeMoreRow,
        onOpen: { onSelectItem(summary) },
        onRead: { onPresentReader(summary.serverItemId, summary.title, entry.category) }, onSearch: onSearch
      )
      .itemSwipeActions(
        ItemSwipeSubject(
          itemID: summary.serverItemId, episodeID: nil, category: entry.category,
          hasReadableEbook: summary.hasReadableEbook, playbackStatus: .finished,
          durationSeconds: summary.durationSeconds),
        prefersReading: filter == .ebooks, isSelecting: false, nowPlaying: playback.nowPlayingIdentity,
        playback: playback, actions: actions,
        onRead: { onPresentReader(summary.serverItemId, summary.title, entry.category) })
    }
  }
}
