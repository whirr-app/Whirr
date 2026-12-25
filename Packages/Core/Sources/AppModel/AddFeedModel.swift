import Foundation
import Observation
import Persistence
import PodcastFeeds

@MainActor
@Observable
public final class AddFeedModel {
  public enum Phase: Sendable, Equatable {
    case empty
    case loadingPreview
    case preview(FeedPreview)
    case following(FeedPreview)
    case followed(feedId: Int64)
    case failed(AddFeedError)
  }

  public enum DirectoryPhase: Sendable, Equatable {
    case idle
    case searching
    case results([PodcastDirectoryResult])
    case failed(AddFeedError)
  }

  public enum DirectoryEpisodePhase: Sendable, Equatable {
    case idle
    case searching
    case results([PodcastDirectoryEpisodeResult])
    case failed(AddFeedError)
  }

  /// The directory result whose detail page is open, and how far its feed preview has got.
  public enum DirectoryDetailPhase: Sendable, Equatable {
    case idle
    case loading(URL)
    case loaded(URL, FeedPreview)
    case failed(URL, AddFeedError)
  }

  public private(set) var phase: Phase = .empty
  public private(set) var directoryPhase: DirectoryPhase = .idle
  /// The episode search that runs beside a typed query. A genre tap leaves it idle.
  public private(set) var directoryEpisodePhase: DirectoryEpisodePhase = .idle
  /// The genre chip whose results are showing. Both headings come from the list, never from a
  /// result's own localised `primaryGenreName`.
  public private(set) var directoryGenre: String?
  /// The episode row that opened the current preview, so the preview can name it.
  /// Internal rather than private so the discovery extension can record and clear it; nothing
  /// about the episode is fetched, played or downloaded (ADR 0004).
  var directoryPreviewEpisode: PodcastDirectoryEpisodeResult?
  public private(set) var directoryDetailPhase: DirectoryDetailPhase = .idle
  public private(set) var directoryFollowingURL: URL?
  public private(set) var directoryFollowErrors: [URL: AddFeedError] = [:]
  public private(set) var didExtractCredentials = false
  /// Feeds known to be followed, loaded alongside each search or preview so a followed podcast
  /// shows its state, and can open its show, before any follow is attempted.
  private var followedFeeds = FollowedFeedIndex()
  /// OPML import is a one-off migration step, so the sheet offers it only to a device that
  /// followed nothing when the sheet opened; Settings keeps it available afterwards.
  private var startedWithoutFollows = false

  public var offersOPMLImport: Bool {
    startedWithoutFollows && isIdle
  }

  public var previewDisplay: AddFeedPreviewDisplay? {
    switch phase {
    case .preview(let preview), .following(let preview):
      AddFeedPreviewDisplay(
        title: preview.title, author: preview.author, artworkURL: preview.artworkURL,
        episodeCount: preview.episodeCount)
    default:
      nil
    }
  }

  public var isLoadingPreview: Bool {
    if case .loadingPreview = phase { return true }
    return false
  }

  public var isFollowing: Bool {
    if case .following = phase { return true }
    return false
  }

  public var isFollowed: Bool {
    if case .followed = phase { return true }
    return false
  }

  /// The native item identity for a single successful follow, retained until the sheet's
  /// dismissal callback has handed it to the shell.
  public var followedFeedItemID: String? {
    guard case .followed(let feedId) = phase else { return nil }
    return PodcastSourceIdentity.rss(feedId: feedId)?.itemId
  }

  public var canFollow: Bool {
    if case .preview = phase { return isPreviewFollowed == false }
    return false
  }

  public var isPreviewFollowed: Bool {
    guard case .preview(let preview) = phase else { return false }
    return followedFeeds.contains(preview.feedURL)
  }

  public func isDirectoryResultFollowed(_ feedURL: URL) -> Bool {
    followedFeeds.contains(feedURL)
  }

  /// The followed show a directory result belongs to, so its detail can open it. Nil until the
  /// feed is followed, or where the follower reported no store ID for it.
  public func followedShowItemID(for feedURL: URL) -> String? {
    followedFeeds.feedID(for: feedURL).flatMap { PodcastSourceIdentity.rss(feedId: $0)?.itemId }
  }

  public var failure: AddFeedError? {
    if case .failed(let error) = phase { return error }
    return nil
  }

  private let previews: any FeedPreviewProviding
  private let following: any NativeFeedFollowing
  private let directory: any PodcastDirectorySearching
  private let now: @Sendable () -> Date
  private struct PendingPreview: Sendable {
    // Preview equality covers display data, so retain the requested feed identity separately.
    let sourceURL: URL
    let preview: FeedPreview
    let credential: PodcastFeedCredential?
  }
  private var pendingPreview: PendingPreview?
  @ObservationIgnored private var rowFollowTask: Task<Void, Never>?
  @ObservationIgnored var submissionTask: Task<Void, Never>?
  /// Set by `clearQueryAfterAnyCommit()` while a row Follow runs; the Follow clears on settling.
  @ObservationIgnored var clearsWhenCommitSettles = false
  public internal(set) var directoryTerm: String?
  private var operationGeneration = 0
  // The sheet launches short-lived waiter tasks, but the model owns the actual network/store work.
  // Ignoring this task avoids publishing task bookkeeping as observable UI state.
  @ObservationIgnored private var operationTask: Task<Void, Never>?
  // The detail load has its own generation and task so that opening a detail never cancels a row
  // follow in flight, and a row follow never cancels a detail load.
  private var detailGeneration = 0
  @ObservationIgnored private var detailTask: Task<Void, Never>?

  public init(
    previews: any FeedPreviewProviding,
    following: any NativeFeedFollowing,
    directory: any PodcastDirectorySearching = NoOpPodcastDirectorySearch(),
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.previews = previews
    self.following = following
    self.directory = directory
    self.now = now
  }

  deinit {
    submissionTask?.cancel()
    rowFollowTask?.cancel()
    operationTask?.cancel()
    detailTask?.cancel()
  }

  /// Called as the sheet appears. A read failure leaves the import offer hidden.
  public func loadFollowedFeeds() async {
    let generation = operationGeneration
    guard let feeds = try? await following.followedFeeds(), !Task.isCancelled,
      ownsOperation(generation), directoryFollowingURL == nil
    else { return }
    followedFeeds = FollowedFeedIndex(feeds)
    startedWithoutFollows = feeds.isEmpty
  }

  public func submit(_ rawInput: String) async {
    switch PodcastSearchInput(rawInput) {
    case .empty, .invalidLink:
      clearQuery()
      phase = .failed(.invalidAddress)
    case .link(let address):
      resetDirectoryResults()
      directoryPreviewEpisode = nil
      if let link = URL(string: address).flatMap(DirectoryShowLink.init(url:)) {
        await loadPreview(fromShowLink: link)
      } else {
        await loadPreview(from: address)
      }
    case .term(let term):
      await searchDirectory(for: term)
    }
  }

  /// A typed query sends the show search and the episode search together, each with its own
  /// outcome: one failing never blanks the other. A newer submit supersedes both.
  func searchDirectory(for term: String, retry: Bool = false) async {
    let keepShows = retry && hasSettledResults(directoryPhase)
    let keepEpisodes = retry && hasSettledResults(directoryEpisodePhase)
    let generation = beginDirectorySearch()
    directoryGenre = nil
    let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.isEmpty == false else {
      resetDirectoryResults()
      return
    }
    if !keepShows { directoryPhase = .searching }
    if !keepEpisodes { directoryEpisodePhase = .searching }
    directoryFollowErrors = [:]
    let directory = self.directory
    let following = self.following
    let task = Task { @MainActor [weak self] in
      async let followed = Self.loadFollowedFeedKeys(following)
      async let shows: DirectorySearchOutcome<[PodcastDirectoryResult]>? =
        keepShows ? nil : Self.searchOutcome { try await directory.search(term: trimmed) }
      async let episodes: DirectorySearchOutcome<[PodcastDirectoryEpisodeResult]>? =
        keepEpisodes
        ? nil
        : Self.searchOutcome {
          try await directory.searchEpisodes(term: trimmed)
        }
      let (showsOutcome, episodesOutcome, followedKeys) = await (shows, episodes, followed)
      guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
      if retry {
        // A visible row can be followed while the other group retries.
        self.followedFeeds.formUnion(followedKeys)
      } else {
        self.followedFeeds = followedKeys
      }
      if let showsOutcome {
        self.directoryPhase = showsOutcome.phase(
          idle: .idle, results: { .results($0) }, failed: { .failed($0) })
      }
      if let episodesOutcome {
        self.directoryEpisodePhase = episodesOutcome.phase(
          idle: .idle, results: { .results($0) }, failed: { .failed($0) })
      }
    }
    operationTask = task
    await task.value
  }

  /// Browses one of `browseGenres`. The client caches a genre's results for its lifetime, so a
  /// second tap of the same chip sends no request.
  public func searchGenre(_ genre: String) async {
    let generation = beginDirectorySearch()
    directoryTerm = nil
    directoryEpisodePhase = .idle
    directoryFollowErrors = [:]
    let trimmed = genre.trimmingCharacters(in: .whitespacesAndNewlines)
    guard PodcastDirectoryGenre.names.contains(trimmed) else {
      resetDirectoryResults()
      return
    }
    directoryGenre = trimmed
    directoryPhase = .searching
    let directory = self.directory
    let following = self.following
    let task = Task { @MainActor [weak self] in
      async let followed = Self.loadFollowedFeedKeys(following)
      let outcome = await Self.searchOutcome {
        try await directory.searchShows(genre: trimmed)
      }
      let followedKeys = await followed
      guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
      self.followedFeeds = followedKeys
      self.directoryPhase = outcome.phase(
        idle: .idle, results: { .results($0) }, failed: { .failed($0) })
    }
    operationTask = task
    await task.value
  }

  /// Loads the feed preview behind a displayed directory result for its detail page. Opening the
  /// result already loaded is free, and opening one that failed retries it.
  public func openDirectoryDetail(feedURL: URL) async {
    guard directoryShowResult(for: feedURL) != nil else { return }
    if case .loaded(let loadedURL, _) = directoryDetailPhase, loadedURL == feedURL { return }
    detailTask?.cancel()
    detailGeneration &+= 1
    let generation = detailGeneration
    directoryDetailPhase = .loading(feedURL)
    let previews = self.previews
    let task = Task { @MainActor [weak self] in
      let outcome: DirectoryDetailPhase
      do {
        let preview = try await previews.preview(for: feedURL, credential: nil)
        outcome = .loaded(feedURL, preview)
      } catch let error as FeedPreviewError {
        outcome = .failed(feedURL, AddFeedError(feedPreviewError: error))
      } catch is CancellationError {
        return
      } catch {
        outcome = .failed(feedURL, .unreachable)
      }
      guard Task.isCancelled == false, let self, self.detailGeneration == generation else { return }
      self.directoryDetailPhase = outcome
    }
    detailTask = task
    await task.value
  }

  public func closeDirectoryDetail() {
    detailTask?.cancel()
    detailTask = nil
    detailGeneration &+= 1
    directoryDetailPhase = .idle
    directoryPreviewEpisode = nil
  }

  /// A directory hit is already the visible preview. Follow still validates and enriches it from
  /// the bounded feed transport before committing the device-owned row. A search can yield several
  /// podcasts worth following, so success marks the row followed and leaves the sheet open.
  public func followDirectoryResult(feedURL: URL) async {
    guard directoryShowResult(for: feedURL) != nil,
      directoryFollowingURL == nil,
      isDirectoryResultFollowed(feedURL) == false
    else { return }
    let generation = operationGeneration
    directoryFollowingURL = feedURL
    directoryFollowErrors[feedURL] = nil
    let previews = self.previews
    let following = self.following
    let now = self.now
    // An open detail page has already fetched this feed; following from it costs no second GET.
    var detailPreview: FeedPreview?
    if case .loaded(let loadedURL, let loaded) = directoryDetailPhase, loadedURL == feedURL {
      detailPreview = loaded
    }
    let task = Task { @MainActor [weak self, detailPreview] in
      do {
        let preview: FeedPreview
        if let detailPreview {
          preview = detailPreview
        } else {
          preview = try await previews.preview(for: feedURL, credential: nil)
        }
        try Task.checkCancellation()
        let feedID = try await following.follow(preview, credential: nil, subscribedAt: now())
        guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
        self.followedFeeds.insert(feedURL, feedID: feedID)
        self.settleDirectoryFollow()
      } catch let error as FeedPreviewError {
        guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
        self.directoryFollowErrors[feedURL] = AddFeedError(feedPreviewError: error)
        self.settleDirectoryFollow()
      } catch let error as FollowFeedError {
        guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
        if case .alreadyFollowing(let existingFeedId) = error {
          self.followedFeeds.insert(feedURL, feedID: existingFeedId)
        }
        self.settleDirectoryFollow()
      } catch is CancellationError {
        guard let self, self.ownsOperation(generation) else { return }
        self.settleDirectoryFollow()
      } catch {
        guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
        self.directoryFollowErrors[feedURL] = .couldNotFollow
        self.settleDirectoryFollow()
      }
    }
    rowFollowTask = task
    await task.value
  }

  /// A row Follow has ended, one way or another. A clear asked for while it ran happens now.
  private func settleDirectoryFollow() {
    directoryFollowingURL = nil
    if clearsWhenCommitSettles { clearQuery() }
  }

  public func loadPreview(from rawInput: String) async {
    let generation = beginOperation()
    directoryFollowingURL = nil
    pendingPreview = nil
    let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let candidate = Self.candidate(trimmed) else {
      didExtractCredentials = false
      phase = .failed(.invalidAddress)
      return
    }
    didExtractCredentials = candidate.credential != nil
    await runPreview(generation: generation) { candidate }
  }

  /// One Lookup request turns the link's directory ID into the feed URL (ADR 0004 class 3), then
  /// the ordinary preview runs within the same operation, so a newer submit supersedes either step.
  private func loadPreview(fromShowLink link: DirectoryShowLink) async {
    let generation = beginOperation()
    directoryFollowingURL = nil
    pendingPreview = nil
    didExtractCredentials = false
    let directory = self.directory
    await runPreview(generation: generation) {
      let show = try await directory.lookUpShow(id: link.showID, storefront: link.storefront)
      return Candidate(url: show.feedURL, credential: nil)
    }
  }

  private func runPreview(
    generation: Int, resolve: @escaping @Sendable () async throws -> Candidate
  ) async {
    phase = .loadingPreview
    let previews = self.previews
    let following = self.following
    let task = Task { @MainActor [weak self] in
      do {
        async let followed = Self.loadFollowedFeedKeys(following)
        let candidate = try await resolve()
        try Task.checkCancellation()
        let preview = try await previews.preview(
          for: candidate.url, credential: candidate.credential)
        let followedKeys = await followed
        guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
        self.followedFeeds = followedKeys
        self.pendingPreview = PendingPreview(
          sourceURL: candidate.url, preview: preview, credential: candidate.credential)
        self.phase = .preview(preview)
      } catch is CancellationError {
        return
      } catch {
        guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
        self.phase = .failed(Self.previewFailure(error))
      }
    }
    operationTask = task
    await task.value
  }

  private nonisolated static func previewFailure(_ error: any Error) -> AddFeedError {
    switch error {
    case let error as FeedPreviewError: AddFeedError(feedPreviewError: error)
    case PodcastDirectorySearchError.showNotFound: .noPublicFeed
    default: .unreachable
    }
  }

  public func follow() async {
    guard case .preview(let preview) = phase,
      let pendingPreview,
      pendingPreview.sourceURL == preview.feedURL,
      pendingPreview.preview == preview
    else { return }
    let generation = beginOperation()
    phase = .following(pendingPreview.preview)
    let following = self.following
    let now = self.now
    let task = Task { @MainActor [weak self] in
      do {
        let feedID = try await following.follow(
          pendingPreview.preview, credential: pendingPreview.credential, subscribedAt: now())
        guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
        self.pendingPreview = nil
        self.phase = .followed(feedId: feedID)
      } catch let error as FollowFeedError {
        guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
        if case .alreadyFollowing(let existingFeedId) = error {
          self.followedFeeds.insert(preview.feedURL, feedID: existingFeedId)
          self.phase = .preview(preview)
        }
      } catch is CancellationError {
        guard let self, self.ownsOperation(generation) else { return }
        self.phase = .preview(preview)
      } catch {
        guard Task.isCancelled == false, let self, self.ownsOperation(generation) else { return }
        self.phase = .failed(.couldNotFollow)
      }
    }
    operationTask = task
    await task.value
  }

  /// Nothing has been asked for, or the query was cleared: the sheet shows its idle state.
  public var isIdle: Bool {
    phase == .empty && directoryPhase == .idle && directoryEpisodePhase == .idle
  }

  /// Returns to the idle state when the field is cleared. Unlike `reset()`, the sheet stays open,
  /// so the followed marks and the OPML offer survive. A cancelled follow returns without clearing
  /// `directoryFollowingURL` (the next operation is expected to), and `followDirectoryResult`
  /// refuses while it is set, so it is cleared here rather than left to the cancelled task.
  public func clearQuery() {
    submissionTask?.cancel()
    submissionTask = nil
    invalidateOperation()
    closeDirectoryDetail()
    phase = .empty
    resetDirectoryResults()
    directoryFollowingURL = nil
    directoryFollowErrors = [:]
    pendingPreview = nil
    didExtractCredentials = false
    clearsWhenCommitSettles = false
  }

  public func reset() {
    clearQuery()
    followedFeeds = FollowedFeedIndex()
    startedWithoutFollows = false
  }

  /// Clears both result groups and the genre chip. Callers that also name an episode preview or
  /// follow state clear those themselves.
  private func resetDirectoryResults() {
    directoryPhase = .idle
    directoryEpisodePhase = .idle
    directoryGenre = nil
    directoryTerm = nil
  }

  /// What a typed search and a genre browse share: supersede the running operation and return to
  /// a blank sheet with no preview, follow or detail state.
  private func beginDirectorySearch() -> Int {
    let generation = beginOperation()
    closeDirectoryDetail()
    pendingPreview = nil
    didExtractCredentials = false
    phase = .empty
    directoryFollowingURL = nil
    return generation
  }

  private func beginOperation() -> Int {
    invalidateOperation()
    return operationGeneration
  }

  private func invalidateOperation() {
    rowFollowTask?.cancel()
    operationTask?.cancel()
    operationTask = nil
    operationGeneration &+= 1
  }

  private func ownsOperation(_ generation: Int) -> Bool {
    generation == operationGeneration
  }

  /// A failed read only costs the pre-marking; a follow still meets the store's duplicate check.
  private nonisolated static func loadFollowedFeedKeys(
    _ following: any NativeFeedFollowing
  ) async -> FollowedFeedIndex {
    guard let feeds = try? await following.followedFeeds() else { return FollowedFeedIndex() }
    return FollowedFeedIndex(feeds)
  }

  /// Directory and stored spellings of one feed routinely differ in scheme, host case and a
  /// trailing slash, so matching compares this key rather than the raw URL.
  nonisolated static func followKey(_ url: URL) -> String {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return url.absoluteString
    }
    components.user = nil
    components.password = nil
    components.fragment = nil
    components.scheme = "https"
    components.host = components.host?.lowercased()
    if components.port == 80 || components.port == 443 { components.port = nil }
    while components.path.count > 1, components.path.hasSuffix("/") {
      components.path.removeLast()
    }
    return components.string ?? url.absoluteString
  }

  /// A failed directory request reports the provider as unreachable, as it always has; a
  /// cancellation is distinguished so one abandoned search cannot clear a newer one's state.
  private enum DirectorySearchOutcome<Value: Sendable>: Sendable {
    case success(Value)
    case failure(AddFeedError)
    case cancelled

    /// A cancelled search leaves its group idle; success and failure map onto the group's phase.
    func phase<Phase>(
      idle: Phase, results: (Value) -> Phase, failed: (AddFeedError) -> Phase
    ) -> Phase {
      switch self {
      case .success(let value): results(value)
      case .failure(let error): failed(error)
      case .cancelled: idle
      }
    }
  }

  private nonisolated static func searchOutcome<Value: Sendable>(
    _ operation: @Sendable () async throws -> Value
  ) async -> DirectorySearchOutcome<Value> {
    do {
      return .success(try await operation())
    } catch is CancellationError {
      return .cancelled
    } catch {
      return .failure(.unreachable)
    }
  }

  private struct Candidate: Sendable {
    let url: URL
    let credential: PodcastFeedCredential?
  }

  private static func candidate(_ value: String) -> Candidate? {
    guard value.isEmpty == false, var components = URLComponents(string: value) else { return nil }
    let carriesUser = components.percentEncodedUser != nil
    let carriesPassword = components.percentEncodedPassword != nil
    guard carriesUser == carriesPassword else { return nil }

    let credential: PodcastFeedCredential?
    if carriesUser {
      guard let username = components.user, let password = components.password,
        let basic = try? PodcastFeedCredential.basic(username: username, password: password)
      else { return nil }
      credential = basic
      components.percentEncodedUser = nil
      components.percentEncodedPassword = nil
    } else {
      credential = nil
    }

    guard let cleanURL = components.url, let endpoint = FeedEndpoint(url: cleanURL) else {
      return nil
    }
    return Candidate(url: endpoint.url, credential: credential)
  }
}
