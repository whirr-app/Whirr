import ABSApi
import AppModel
import DesignSystem
import Persistence
import PodcastFeeds
import SwiftUI

/// Local results remain loaded while the listener browses explicitly requested directory hits.
struct PodcastSearchView: View {
  @Environment(\.episodeArchive) private var archive
  @Bindable var model: PodcastSearchModel
  let discovery: AddFeedModel
  let paletteService: CoverPaletteService
  let coverClient: any ArtworkServing
  let onSelectGenre: (String) -> Void
  let onSelectShow: (ItemSummary) -> Void
  /// The show's `rss:<feedId>` identity and the episode's identity key.
  let onSelectEpisode: (String, String) -> Void
  let onPreviewLink: (String) -> Void
  /// Opens a show followed from a directory page, by its `rss:<feedId>` identity.
  let onOpenFollowedShow: (String) -> Void
  @State private var queryText = ""
  @State private var directorySelected = false
  @FocusState private var searchIsFocused: Bool

  private var field: Binding<String> {
    Binding(
      get: { queryText },
      set: { value in
        guard !discovery.isCommitting, value != queryText else { return }
        discovery.clearQuery()
        directorySelected = false
        queryText = value
        let local = PodcastSearchViewPresentation.localQuery(value)
        if local != model.query { model.updateQuery(local) }
      })
  }

  var body: some View {
    PodcastDirectoryHost(
      model: discovery, artworkClient: coverClient, paletteService: paletteService,
      openShow: openFollowedShow
    ) { directory in
      List {
        Group {
          if discovery.directoryTerm != nil {
            Picker("Search in", selection: $directorySelected) {
              Text("Library").tag(false)
              Text("Directory").tag(true)
            }
            .pickerStyle(.segmented)
          }
          if directorySelected && discovery.directoryTerm != nil {
            directory
          } else {
            localContent
          }
        }
        .listRowBackground(Color.clear)
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(WhirrColorToken.editorialBackground.color.ignoresSafeArea())
      .primaryScrollEdgeEffect()
      .scrollDismissesKeyboard(.immediately)
    }
    .navigationTitle("Search")
    .searchable(text: field, prompt: "Search shows and episodes or paste a link")
    .searchFocused($searchIsFocused)
    .searchPresentationToolbarBehavior(.avoidHidingContent)
    .onSubmit(of: .search, submit)
    .onChange(of: model.query, initial: true) { _, value in
      if value != PodcastSearchViewPresentation.localQuery(queryText) { queryText = value }
    }
    .onChange(of: discovery.directoryFollowingURL) { previous, current in
      if let previous, current == nil, discovery.isDirectoryResultFollowed(previous), !model.query.isEmpty {
        model.updateQuery(model.query)
      }
    }
    .task { await discovery.loadFollowedFeeds() }
  }

  private func submit() {
    guard !discovery.isCommitting else { return }
    searchIsFocused = false
    switch PodcastSearchInput(queryText) {
    case .link(let address):
      field.wrappedValue = ""
      onPreviewLink(address)
    case .term(let term) where term.count >= 2:
      if discovery.directoryTerm != term { discovery.startSubmission(term) }
      directorySelected = true
    default: break
    }
  }

  @ViewBuilder private var localContent: some View {
    switch PodcastSearchInput(queryText) {
    case .empty:
      PodcastDiscoveryIdle(showsHeading: true) { genre in
        navigatingAway { onSelectGenre(genre) }
      }
      .disabled(discovery.isCommitting)
    case .link:
      Button("Preview podcast", action: submit)
    case .invalidLink:
      Text("Paste a complete podcast link on its own.")
    case .term(let term):
      if term.count < 2 {
        Text("Keep typing to search.")
      } else {
        if discovery.directoryTerm == nil {
          Button(action: submit) {
            Label("Search Podcast Directory", systemImage: "magnifyingglass")
          }
        }
        localResults
      }
    }
  }

  @ViewBuilder private var localResults: some View {
    if model.showsFailed || model.episodesFailed {
      Button("Couldn’t search your entire library. Retry") { model.updateQuery(model.query) }
    }
    if case .searching = model.state {
      ProgressView("Searching…")
    } else if case .empty = model.state, !model.showsFailed, !model.episodesFailed {
      Text("No matches in your library")
    }
    if case .results(let shows, let episodes) = model.state {
      if shows.isEmpty == false {
        Section(PodcastSearchViewPresentation.showsTitle) {
          ForEach(shows) { show in showRow(show) }
        }
      }
      if episodes.isEmpty == false {
        Section(PodcastSearchViewPresentation.episodesTitle) {
          ForEach(episodes) { episode in episodeRow(episode) }
          if model.pageFailed {
            Button("Retry loading more episodes") { model.loadMoreEpisodes() }
          } else if model.hasMoreEpisodes {
            LoadMoreIndicator(
              accessibilityLabel: PodcastSearchViewPresentation.loadingMoreLabel,
              onAppear: { model.loadMoreEpisodes() }
            )
            .listRowSeparator(.hidden)
          }
        }
      }
    }
  }

  private func showRow(_ show: ItemSummary) -> some View {
    Button {
      navigatingAway { onSelectShow(show) }
    } label: {
      row(
        cover: {
          CoverImageView(
            itemID: show.serverItemId, title: show.title,
            displaySize: WhirrMetric.thumbnailCoverSize, client: coverClient,
            source: show.providerArtworkSource, author: show.author,
            revision: show.artworkRevision)
        },
        title: show.title, detail: show.author, caption: nil)
    }
    .buttonStyle(.plain)
  }

  private func episodeRow(_ episode: RSSSearchEpisode) -> some View {
    let archived =
      ListeningIdentity.archivable(episode.itemID, episode.episodeID).map { archive?.contains($0) == true } ?? false
    let showSource = makeProviderArtworkSource(
      itemID: episode.itemID, artworkURL: episode.artworkURL,
      artworkFeedURL: episode.artworkFeedURL)
    let episodeSource =
      makeEpisodeArtworkSource(
        itemID: episode.itemID, episodeArtworkURL: episode.episodeArtworkURL,
        artworkFeedURL: episode.artworkFeedURL) ?? showSource
    return Button {
      navigatingAway { onSelectEpisode(episode.itemID, episode.episodeID) }
    } label: {
      row(
        cover: {
          CoverImageView(
            itemID: episode.itemID, title: episode.showTitle,
            displaySize: WhirrMetric.thumbnailCoverSize, client: coverClient,
            source: episodeSource, fallbackSource: showSource, revision: .unversioned)
        },
        title: episode.title, detail: archived ? "Archived" : nil,
        caption: PodcastSearchViewPresentation.episodeDetail(episode))
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      EpisodeArchiveButton(itemID: episode.itemID, episodeID: episode.episodeID)
        .tint(.indigo)
    }
    .contextMenu { EpisodeArchiveButton(itemID: episode.itemID, episodeID: episode.episodeID) }
  }

  private func row<Cover: View>(
    @ViewBuilder cover: () -> Cover, title: String, detail: String?, caption: String?
  ) -> some View {
    HStack(spacing: WhirrSpacing.small) {
      cover()
        .frame(width: WhirrMetric.thumbnailCoverSize, height: WhirrMetric.thumbnailCoverSize)
      VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
        Text(title)
          .font(.headline)
          .lineLimit(2)
        if let detail, detail.isEmpty == false {
          Text(detail)
            .font(.subheadline)
            .foregroundStyle(WhirrColorToken.textSecondary.color)
            .lineLimit(1)
        }
        if let caption, caption.isEmpty == false {
          Text(caption)
            .font(.caption)
            .foregroundStyle(WhirrColorToken.textSecondary.color)
            .lineLimit(1)
        }
      }
      .multilineTextAlignment(.leading)
      Spacer(minLength: 0)
    }
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private var openFollowedShow: (String) -> Void {
    { itemID in navigatingAway { onOpenFollowedShow(itemID) } }
  }

  /// Puts the search field away, then hands off a turn later, as `SearchView` does: a destination
  /// pushed in the same update removes the field first and leaves the keyboard up.
  private func navigatingAway(_ navigate: @escaping () -> Void) {
    searchIsFocused = false
    Task {
      await Task.yield()
      navigate()
    }
  }
}
