import Foundation
import Observation
import Persistence

/// Local RSS search shared by both shells. Explicit discovery belongs to the podcast screens.
@MainActor
@Observable
public final class PodcastSearchModel {
  public enum State: Sendable, Equatable {
    /// Nothing typed, or the field was cleared.
    case idle
    /// Typed, but below `minimumQueryLength`. Nothing was read.
    case queryTooShort
    /// A settled query whose first local read has not answered, and nothing older is on screen.
    case searching
    case results(shows: [ItemSummary], episodes: [RSSSearchEpisode])
    /// The local read has no rows. Consult the group failure flags before presenting an empty state.
    case empty
  }

  public private(set) var showsFailed = false
  public private(set) var episodesFailed = false
  public private(set) var pageFailed = false

  public private(set) var state: State = .idle
  public private(set) var query: String = ""
  /// More episodes follow the ones in `state`; `loadMoreEpisodes()` fetches them.
  public private(set) var hasMoreEpisodes = false
  public private(set) var isLoadingMoreEpisodes = false

  private let reading: any RSSSearchReading
  private let clock: any SearchClock
  private let minimumQueryLength: Int
  private let showLimit: Int
  private let episodePageSize: Int

  @ObservationIgnored private var searchTask: Task<Void, Never>?
  @ObservationIgnored private var loadMoreTask: Task<Void, Never>?
  /// Advanced by every query change. A debounced or paging attempt started under an
  /// earlier generation checks it before touching state, so a late answer cannot overwrite a
  /// newer query's.
  private var generation = GenerationFence()

  public init(
    reading: any RSSSearchReading,
    clock: any SearchClock = SystemSearchClock(),
    minimumQueryLength: Int = 2,
    showLimit: Int = 50,
    episodePageSize: Int = 25
  ) {
    self.reading = reading
    self.clock = clock
    self.minimumQueryLength = minimumQueryLength
    self.showLimit = showLimit
    self.episodePageSize = episodePageSize
  }

  // MARK: - Local search

  public func updateQuery(_ newQuery: String) {
    query = newQuery
    searchTask?.cancel()
    loadMoreTask?.cancel()
    let token = generation.advance()
    showsFailed = false
    episodesFailed = false
    pageFailed = false
    hasMoreEpisodes = false
    isLoadingMoreEpisodes = false

    let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    // Connected Search mirrors its raw field here, so a feed address (which may carry a private
    // token) reads as nothing typed rather than becoming a query.
    guard trimmed.isEmpty == false, SearchModel.isLinkShaped(trimmed) == false else {
      state = .idle
      return
    }
    guard trimmed.count >= minimumQueryLength else {
      state = .queryTooShort
      return
    }
    // Older rows stay up while the new ones load, so typing does not flash the screen.
    if case .results = state {} else { state = .searching }

    searchTask = Task { [weak self] in
      guard let self else { return }
      await self.clock.sleep()
      guard Task.isCancelled == false else { return }
      await self.performSearch(query: trimmed, token: token)
    }
  }

  private func performSearch(query: String, token: GenerationFence.Token) async {
    let reading = reading
    let showLimit = showLimit
    let episodePageSize = episodePageSize
    async let shows = try? reading.searchShows(query: query, limit: showLimit, offset: 0)
    async let episodes = try? reading.searchEpisodes(
      query: query, limit: episodePageSize, offset: 0)
    let (showPage, episodePage) = await (shows, episodes)
    guard generation.isCurrent(token) else { return }

    showsFailed = showPage == nil
    episodesFailed = episodePage == nil
    let showRows = showPage?.rows ?? []
    let episodeRows = episodePage?.rows ?? []
    guard showRows.isEmpty == false || episodeRows.isEmpty == false else {
      state = .empty
      return
    }
    hasMoreEpisodes = episodePage?.hasMore ?? false
    state = .results(shows: showRows, episodes: episodeRows)
  }

  /// Appends the next page of episodes to the settled query. A no-op while one is loading, when
  /// there is no more, or when the query changes before it answers.
  public func loadMoreEpisodes() {
    guard hasMoreEpisodes || pageFailed, isLoadingMoreEpisodes == false,
      case .results(let shows, let episodes) = state,
      let token = generation.currentToken
    else { return }
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    pageFailed = false
    isLoadingMoreEpisodes = true
    loadMoreTask = Task { [weak self] in
      guard let self else { return }
      let page = try? await self.reading.searchEpisodes(
        query: trimmed, limit: self.episodePageSize, offset: episodes.count)
      guard self.generation.isCurrent(token) else { return }
      self.isLoadingMoreEpisodes = false
      guard let page else {
        // A failed page needs an explicit retry. The connected list still uses only
        // hasMoreEpisodes to decide whether to trigger a read on scroll.
        self.hasMoreEpisodes = false
        self.pageFailed = true
        return
      }
      let known = Set(episodes.map(\.id))
      self.state = .results(
        shows: shows, episodes: episodes + page.rows.filter { known.contains($0.id) == false })
      self.hasMoreEpisodes = page.hasMore
    }
  }
}
