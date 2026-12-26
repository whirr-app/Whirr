import Foundation
import Observation
import Persistence
import SyncEngine

public enum PodcastEpisodeFilter: String, Sendable, Equatable, Hashable, CaseIterable {
  case all
  case unplayed
  case played
  case downloaded
}

/// Episode list copy that `PodcastCopy`'s state strings do not cover: the filter controls, and the
/// "cache is fine, this filter matches nothing" case. `State.empty`'s copy would tell a user with
/// 20 cached episodes that nothing is cached.
public enum PodcastShowListCopy {
  public static let noEpisodesTitle = "No Episodes"
  public static let noEpisodesSystemImage = "waveform"
  public static let noMatchingEpisodesTitle = "No Matching Episodes"
  public static let noMatchingEpisodesSystemImage = "line.3.horizontal.decrease.circle"
  public static let searchPrompt = "Search episodes"
  public static let clearSearchLabel = "Clear episode search"

  public static func filterLabel(_ filter: PodcastEpisodeFilter) -> String {
    switch filter {
    case .all: "All"
    case .unplayed: "Unplayed"
    case .played: "Played"
    case .downloaded: "Downloads"
    }
  }

  /// Names the filter that is hiding the cached episodes, and how to see them again.
  public static func noMatches(_ filter: PodcastEpisodeFilter) -> String {
    switch filter {
    case .all: "No episodes to show."
    case .unplayed: "Every cached episode is played. Choose All to see them."
    case .played: "No cached episode is played yet. Choose All to see them."
    case .downloaded: "No cached episode is downloaded to this device. Choose All to see them."
    }
  }

  public static func noMatches(_ filter: PodcastEpisodeFilter, query: String) -> String {
    guard LibraryQuickFilter.isEffective(query) else { return noMatches(filter) }
    let subject =
      switch filter {
      case .all: "episodes"
      case .unplayed: "unplayed episodes"
      case .played: "played episodes"
      case .downloaded: "downloaded episodes"
      }
    let displayQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return
      "No \(subject) match “\(displayQuery)”. Try another search or choose a different filter."
  }
}

/// An episode intent that failed with a message already written for the user (the reason a
/// playback start refused, say). The screen shows it verbatim instead of the generic
/// `PodcastCopy.actionFailed`.
public struct PodcastEpisodeIntentFailure: Error, Sendable, Equatable {
  public let message: String

  public init(message: String) {
    self.message = message
  }
}

public protocol PodcastEpisodeIntents: Sendable {
  func play(itemID: String, episodeID: String) async throws
  /// Front of the queue. `addToUpNext` is the far end.
  func playNext(itemID: String, episodeID: String) async throws
  /// Reports what the queue did, so a repeat add can say so rather than claim a mutation.
  @discardableResult
  func addToUpNext(itemID: String, episodeID: String) async throws -> ListeningQueueAppendOutcome
  @discardableResult
  func saveForLater(itemID: String, episodeID: String) async throws -> SavedShelfSaveOutcome
  func removeFromSaved(itemID: String, episodeID: String) async throws
  func download(itemID: String, episodeID: String) async throws
  func pauseDownload(itemID: String, episodeID: String) async throws
  func resumeDownload(itemID: String, episodeID: String) async throws
  /// `source` is the surface the removal came from, for the purge's own rules and trace.
  func removeDownload(
    itemID: String, episodeID: String, source: DownloadPurgeSource
  ) async throws
  /// `duration` is the completed position to record, resolved by the caller from the episode's own
  /// cached row, never the show's (which is the sum of every episode).
  func markAsFinished(itemID: String, episodeID: String, duration: Double?) async throws
  func resetProgress(itemID: String, episodeID: String) async throws
  func removeFromContinueListening(itemID: String, episodeID: String) async throws
  /// The show-level bulk action. One transaction, one drain; see
  /// `ItemProgressIntents.setEpisodesFinished`.
  func markAll(
    itemID: String, episodes: [EpisodeProgressChange], isFinished: Bool
  ) async throws
}

public struct NoOpPodcastEpisodeIntents: PodcastEpisodeIntents, Sendable {
  public init() {}
  public func play(itemID: String, episodeID: String) async throws {}
  public func playNext(itemID: String, episodeID: String) async throws {}
  @discardableResult
  public func addToUpNext(
    itemID: String, episodeID: String
  ) async throws -> ListeningQueueAppendOutcome {
    .appended
  }
  @discardableResult
  public func saveForLater(
    itemID: String, episodeID: String
  ) async throws -> SavedShelfSaveOutcome {
    .saved
  }
  public func removeFromSaved(itemID: String, episodeID: String) async throws {}
  public func download(itemID: String, episodeID: String) async throws {}
  public func pauseDownload(itemID: String, episodeID: String) async throws {}
  public func resumeDownload(itemID: String, episodeID: String) async throws {}
  public func removeDownload(
    itemID: String, episodeID: String, source: DownloadPurgeSource
  ) async throws {}
  public func markAsFinished(itemID: String, episodeID: String, duration: Double?) async throws {}
  public func resetProgress(itemID: String, episodeID: String) async throws {}
  public func removeFromContinueListening(itemID: String, episodeID: String) async throws {}
  public func markAll(
    itemID: String, episodes: [EpisodeProgressChange], isFinished: Bool
  ) async throws {}
}

@MainActor
@Observable
public final class PodcastShowModel {
  public enum State: String, Sendable, Equatable, CaseIterable {
    case loading
    case empty
    case loaded
    case refreshing
    case staleOffline
    case recoverableError
    case partiallyDecoded

    public var copyKey: String { "podcast.\(rawValue)" }
    public var copyText: String { PodcastCopy.state(self) }
  }

  public struct ShowMenuCounts: Sendable, Equatable {
    public let unplayed: Int
    public let played: Int
    public let downloadable: Int
    public let removable: Int

    public init(unplayed: Int, played: Int, downloadable: Int, removable: Int) {
      self.unplayed = unplayed
      self.played = played
      self.downloadable = downloadable
      self.removable = removable
    }
  }

  public private(set) var state: State = .loading
  public private(set) var episodes: [PodcastEpisodeSummary] = [] {
    didSet {
      episodesRevision &+= 1
      dropSelectedSeasonIfGone()
    }
  }
  /// Whether the episode cache has produced its first value for this show. Until it has, an empty
  /// `episodes` means "not read yet", not "nothing cached", and `state` cannot say which because
  /// the appear refresh moves it to `.refreshing` before the first read lands.
  public private(set) var hasReadEpisodeCache = false
  private(set) var prefixArchiveCounts: PodcastArchiveCounts?
  /// Live byte progress for this show's in-flight transfers, keyed by episode id, already floored
  /// to the list quantum by `PodcastReading.observeEpisodeDownloadProgress`. Kept apart from
  /// `episodes` so a transfer's writes never replace the array. Only rows drawing a ring read it
  /// (via `downloadProgressFraction(for:)`, inside their own `body`), so a change invalidates
  /// those rows and nothing else.
  public private(set) var episodeDownloadProgress: [String: Double] = [:]
  public private(set) var diagnostics: PodcastShowDiagnostics?
  /// The show's live, resolved device-side auto-download settings, `nil` until the first
  /// `settingsReading.observeShowSettings(itemID:)` yield. Fed to
  /// `PodcastShowPresentation.diagnosticText` so the "Keeping N newest on this device" hint
  /// tracks Show Settings changes.
  public private(set) var effective: PodcastEffectiveSettings?
  /// A native show's declarations and episode sort; `nil` for a server show and until the first
  /// observation lands.
  public private(set) var showFacts: PodcastShowFacts?
  /// The episode Home's Continue Listening offers for this show (`observeContinueEpisodeID`), or
  /// nil. Whether the page shows it is `PodcastShowViewPresentation.continueEpisode`'s call.
  public private(set) var continueEpisodeID: String?
  public var filter: PodcastEpisodeFilter = .all
  /// The season the list is narrowed to, or `nil` for all. Per page and not persisted; it composes
  /// with `filter` and the search query, and is cleared when its season leaves the cache.
  public private(set) var selectedSeason: String?
  /// Transient, show-local text. It narrows the same visible episode projection the status chips
  /// do, so menu counts and bulk actions cannot silently target rows hidden by the search.
  public var episodeQuery = ""
  public var showArchived = false
  public internal(set) var actionErrorMessage: String?
  public internal(set) var queueFeedbackMessage: String?
  public private(set) var needsAttention = false
  public internal(set) var savedFeedbackMessage: String?
  public internal(set) var continueListeningFeedbackMessage: String?
  /// Single-episode save, batch save and Save Show to Audiobookshelf. Owns its own state and its
  /// stale-result fence; this model hands it the episode list and asks for teardowns.
  public let serverSave: PodcastShowServerSaveModel

  /// The order the episode list is in, or `nil` when the show has no sort control (a server show,
  /// or a native show not yet read).
  public var sortOrder: RSSEpisodeSortOrder? { showFacts?.effectiveSortOrder }

  /// The show's own website, for Share Show. Not yet gated: see `PodcastShowSharePresentation`.
  public var websiteURL: URL? { showFacts?.websiteURL }

  /// Stores the listener's order for this native show. The reader re-emits the episodes in the new
  /// order, so nothing is reordered here. A server show has no such control and ignores the call.
  public func setSortOrder(_ order: RSSEpisodeSortOrder) async {
    guard isNativeFeed, order != sortOrder else { return }
    let itemID = self.itemID
    do {
      try await settingsWriting.setShowEpisodeSortOrder(itemID: itemID, order: order)
      if itemID == self.itemID { actionErrorMessage = nil }
    } catch is CancellationError {
      return
    } catch {
      if itemID == self.itemID { actionErrorMessage = PodcastCopy.actionFailed }
    }
  }

  /// The ring fraction for a downloading episode, or `nil` when no transfer with a known total is
  /// in flight for it. `episodes` reports every downloading row as fraction `0`; this is where the
  /// live value lives.
  public func downloadProgressFraction(for episodeID: String) -> Double? {
    episodeDownloadProgress[episodeID]
  }

  /// Read on every pass of the screen and toolbar, several times per keystroke, so the answer is
  /// kept until one of its inputs changes. Search keys are built only once a query is effective,
  /// and the key cache rebuilds only the episodes whose text has changed since.
  public var filteredEpisodes: [PodcastEpisodeSummary] {
    // Read through the observed accessors even on a cache hit, so a caller stays subscribed to
    // every input of the answer it is handed.
    let episodes = self.episodes
    let filter = self.filter
    let season = selectedSeason
    let fragments = LibraryQuickFilter.fragments(episodeQuery)
    let includeArchived = showArchived || !fragments.isEmpty
    if let memo = filteredEpisodesMemo, memo.episodesRevision == episodesRevision,
      memo.includeArchived == includeArchived, memo.filter == filter, memo.season == season, memo.fragments == fragments
    {
      return memo.result
    }

    let result: [PodcastEpisodeSummary]
    if fragments.isEmpty {
      result =
        filter == .all && season == nil && includeArchived
        ? episodes
        : episodes.filter { (includeArchived || !$0.isArchived) && Self.includes($0, in: filter, season: season) }
    } else {
      let keys = episodeSearchKeys.keys(for: episodes)
      result = zip(episodes, keys).compactMap { episode, key in
        Self.includes(episode, in: filter, season: season)
          && LibraryQuickFilter.matches(fragments: fragments, searchKey: key) ? episode : nil
      }
    }
    filteredEpisodesMemo = FilteredEpisodesMemo(
      episodesRevision: episodesRevision, includeArchived: includeArchived, filter: filter, season: season,
      fragments: fragments,
      result: result)
    return result
  }

  /// The show's distinct seasons, numeric ones ascending and any other text after them, or empty
  /// when the cache carries fewer than two (a picker has nothing to choose then). Empty until the
  /// whole cache has been read: the first-frame prefix is only the newest rows and would offer a
  /// partial list.
  public var availableSeasons: [String] {
    let episodes = self.episodes
    guard hasReadEpisodeCache else { return [] }
    if let memo = availableSeasonsMemo, memo.episodesRevision == episodesRevision {
      return memo.seasons
    }
    let seasons = Self.seasons(in: episodes)
    availableSeasonsMemo = (episodesRevision, seasons)
    return seasons
  }

  /// Narrows the list to `season`, or to every season for `nil`. A season the show does not have
  /// clears the selection rather than leaving a list that can only be empty.
  public func selectSeason(_ season: String?) {
    guard let season = Self.normalizedSeason(season) else {
      selectedSeason = nil
      return
    }
    selectedSeason = availableSeasons.contains(season) ? season : nil
  }

  private func dropSelectedSeasonIfGone() {
    guard let selectedSeason else { return }
    if Self.seasons(in: episodes).contains(selectedSeason) == false { self.selectedSeason = nil }
  }

  private static func normalizedSeason(_ season: String?) -> String? {
    guard let trimmed = season?.trimmingCharacters(in: .whitespacesAndNewlines),
      trimmed.isEmpty == false
    else { return nil }
    return trimmed
  }

  private static func seasons(in episodes: [PodcastEpisodeSummary]) -> [String] {
    let distinct = Set(episodes.compactMap { normalizedSeason($0.seasonNumber) })
    guard distinct.count >= 2 else { return [] }
    return distinct.sorted { lhs, rhs in
      switch (Int(lhs), Int(rhs)) {
      case (let left?, let right?): left != right ? left < right : lhs < rhs
      case (_?, nil): true
      case (nil, _?): false
      case (nil, nil): lhs.localizedStandardCompare(rhs) == .orderedAscending
      }
    }
  }

  /// The first effective query on a long show would otherwise build every episode's search key on
  /// the main actor, a few hundred milliseconds of stall. Focusing the search field starts that
  /// work off it; a keystroke that lands before the warmup finishes builds its keys inline. Returns
  /// `nil` when every episode already has a key or a warmup is already running.
  @discardableResult
  public func warmEpisodeSearchKeys() -> Task<Void, Never>? {
    guard episodeSearchWarmup == nil else { return nil }
    let pending = episodeSearchKeys.pendingSearchFields(for: episodes)
    guard pending.isEmpty == false else { return nil }
    let itemID = itemID
    let task = Task { [weak self] in
      let warmup = await Task.detached(priority: .userInitiated) {
        LibraryQuickFilter.SearchKeyCache.Warmup(pending)
      }.value
      guard let self, Task.isCancelled == false, self.itemID == itemID else { return }
      self.episodeSearchKeys.adopt(warmup)
      self.episodeSearchWarmup = nil
    }
    episodeSearchWarmup = task
    return task
  }

  var episodeSearchKeyComputations: Int { episodeSearchKeys.computedKeyCount }
  var episodeSearchKeyEntryCount: Int { episodeSearchKeys.entryCount }

  static func includes(
    _ episode: PodcastEpisodeSummary, in filter: PodcastEpisodeFilter, season: String?
  ) -> Bool {
    if let season, normalizedSeason(episode.seasonNumber) != season { return false }
    return switch filter {
    case .all: true
    case .unplayed: !episode.isPlayed
    case .played: episode.isPlayed
    case .downloaded: episode.downloadStatus == .completed
    }
  }

  /// The four counts used to build the options menu. The filtered list is materialized once, and
  /// every menu predicate is evaluated in this one pass; the action helpers below remain separate
  /// because bulk actions resolve their targets at action time.
  public var showMenuCounts: ShowMenuCounts {
    let episodes = filteredEpisodes
    var unplayed = 0
    var played = 0
    var downloadable = 0
    var removable = 0

    for episode in episodes {
      if episode.isFinished == false { unplayed += 1 }
      if episode.isFinished == true { played += 1 }
      if episode.isAvailableOnServer && episode.downloadStatus == .notDownloaded {
        downloadable += 1
      }
      if episode.downloadStatus != .notDownloaded && episode.downloadStatus != .deleting {
        removable += 1
      }
    }

    return ShowMenuCounts(
      unplayed: unplayed, played: played, downloadable: downloadable, removable: removable)
  }

  var itemID: String
  let reading: any PodcastReading
  private let refreshing: any PodcastRefreshing
  let episodeIntents: any PodcastEpisodeIntents
  let episodeActionExecutor: PodcastEpisodeIntentExecutor
  let savedStatus: SavedStatusStore?
  let continueListeningVisibility: ContinueListeningVisibilityStore?
  private let settingsReading: any PodcastSettingsReading
  private let settingsWriting: any PodcastSettingsWriting
  private let nativePodcastUnfollowing: any NativePodcastUnfollowing
  private let nativeFeedRecoveryReading: any NativeFeedRecoveryReading
  @ObservationIgnored private var episodesRevision = 0
  @ObservationIgnored private var episodeSearchKeys = LibraryQuickFilter.SearchKeyCache()
  @ObservationIgnored private var filteredEpisodesMemo: FilteredEpisodesMemo?
  @ObservationIgnored private var availableSeasonsMemo: (episodesRevision: Int, seasons: [String])?
  private struct FilteredEpisodesMemo {
    let episodesRevision: Int
    let includeArchived: Bool
    let filter: PodcastEpisodeFilter
    let season: String?
    let fragments: [String]
    let result: [PodcastEpisodeSummary]
  }
  @ObservationIgnored private var observationTask: Task<Void, Never>?
  @ObservationIgnored private var downloadProgressTask: Task<Void, Never>?
  @ObservationIgnored private var diagnosticsTask: Task<Void, Never>?
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var settingsTask: Task<Void, Never>?
  @ObservationIgnored private var showFactsTask: Task<Void, Never>?
  @ObservationIgnored private var continueTask: Task<Void, Never>?
  @ObservationIgnored private var recoveryTask: Task<Void, Never>?
  @ObservationIgnored private var episodeSearchWarmup: Task<Void, Never>?

  /// The active smart list's name, or nil. Play Next queues behind a run, so its confirmation
  /// names the list ("Plays after Commute").
  @ObservationIgnored let activeSmartListName: @MainActor @Sendable () -> String?

  public init(
    itemID: String,
    reading: any PodcastReading,
    nativeEpisodeIDResolving: any NativeEpisodeIDResolving = NoOpNativeEpisodeIDResolving(),
    refreshing: any PodcastRefreshing = NoOpPodcastRefreshing(),
    episodeIntents: any PodcastEpisodeIntents = NoOpPodcastEpisodeIntents(),
    savedStatus: SavedStatusStore? = nil,
    continueListeningVisibility: ContinueListeningVisibilityStore? = nil,
    settingsReading: any PodcastSettingsReading = NoOpPodcastSettingsReading(),
    settingsWriting: any PodcastSettingsWriting = NoOpPodcastSettingsAccess(),
    nativePodcastUnfollowing: (any NativePodcastUnfollowing)? = nil,
    nativeFeedManaging: any NativeFeedManaging = NoOpNativeFeedManaging(),
    nativeFeedRecoveryReading: any NativeFeedRecoveryReading = NoOpNativeFeedRecoveryReading(),
    nativeEpisodeServerSaving: any NativeEpisodeServerSaving = NoOpNativeEpisodeServerSaving(),
    nativeEpisodeServerSaveBatchSaving: any NativeEpisodeServerSaveBatchSaving =
      NoOpNativeEpisodeServerSaveBatchSaving(),
    nativeEpisodeServerSaveRecovering: any NativeEpisodeServerSaveRecovering =
      NoOpNativeEpisodeServerSaveRecovering(),
    nativeEpisodeServerSaveStatusReading: any NativeEpisodeServerSaveStatusReading =
      NoOpNativeEpisodeServerSaveStatusReading(),
    serverPodcastMutationCapabilityReading: any ServerPodcastMutationCapabilityReading =
      NoOpServerPodcastMutationCapabilityReading(),
    nativePodcastSubscriptionsReading: any NativePodcastSubscriptionsReading =
      NoOpNativePodcastSubscriptionsReading(),
    accountIdentityReading: any AccountIdentityReading = NoOpAccountIdentityReading(),
    librarySyncRequester: any LibrarySyncRequesting = NoOpLibrarySyncRequester(),
    nativeShowsReading: any NativePodcastShowsReading = NoOpNativePodcastShowsReading(),
    serverPodcastAutomationSettingsWriting: any ServerPodcastAutomationSettingsWriting =
      NoOpServerPodcastAutomationSettingsWriting(),
    stopPlaybackForUnfollow: @escaping @MainActor @Sendable (String) async throws -> Void = { _ in },
    initialFilter: PodcastEpisodeFilter = .all,
    activeSmartListName: @escaping @MainActor @Sendable () -> String? = { nil }
  ) {
    self.activeSmartListName = activeSmartListName
    self.itemID = itemID
    self.reading = reading
    self.refreshing = refreshing
    self.episodeIntents = episodeIntents
    self.episodeActionExecutor = PodcastEpisodeIntentExecutor(intents: episodeIntents)
    self.savedStatus = savedStatus
    self.continueListeningVisibility = continueListeningVisibility
    self.settingsReading = settingsReading
    self.settingsWriting = settingsWriting
    self.nativePodcastUnfollowing =
      nativePodcastUnfollowing
      ?? NativePodcastUnfollowAction(
        feedManaging: nativeFeedManaging, stopPlayback: stopPlaybackForUnfollow)
    self.nativeFeedRecoveryReading = nativeFeedRecoveryReading
    serverSave = PodcastShowServerSaveModel(
      itemID: itemID,
      reading: reading,
      nativeFeedManaging: nativeFeedManaging,
      nativeEpisodeServerSaving: nativeEpisodeServerSaving,
      nativeEpisodeServerSaveBatchSaving: nativeEpisodeServerSaveBatchSaving,
      nativeEpisodeServerSaveRecovering: nativeEpisodeServerSaveRecovering,
      nativeEpisodeServerSaveStatusReading: nativeEpisodeServerSaveStatusReading,
      nativeEpisodeIDResolving: nativeEpisodeIDResolving,
      serverPodcastMutationCapabilityReading: serverPodcastMutationCapabilityReading,
      nativePodcastSubscriptionsReading: nativePodcastSubscriptionsReading,
      accountIdentityReading: accountIdentityReading,
      librarySyncRequester: librarySyncRequester,
      nativeShowsReading: nativeShowsReading,
      serverPodcastAutomationSettingsWriting: serverPodcastAutomationSettingsWriting)
    filter = initialFilter
    subscribe(itemID: itemID)
    serverSave.attach(host: self)
  }

  deinit {
    observationTask?.cancel()
    downloadProgressTask?.cancel()
    diagnosticsTask?.cancel()
    refreshTask?.cancel()
    settingsTask?.cancel()
    showFactsTask?.cancel()
    continueTask?.cancel()
    recoveryTask?.cancel()
    episodeSearchWarmup?.cancel()
  }

  public func show(itemID: String) {
    guard itemID != self.itemID else { return }
    serverSave.show(itemID: itemID)
    observationTask?.cancel()
    downloadProgressTask?.cancel()
    diagnosticsTask?.cancel()
    refreshTask?.cancel()
    refreshTask = nil
    settingsTask?.cancel()
    showFactsTask?.cancel()
    continueTask?.cancel()
    recoveryTask?.cancel()
    recoveryTask = nil
    self.itemID = itemID
    episodes = []
    episodeSearchKeys = LibraryQuickFilter.SearchKeyCache()
    episodeSearchWarmup?.cancel()
    episodeSearchWarmup = nil
    prefixArchiveCounts = nil
    hasReadEpisodeCache = false
    selectedSeason = nil
    episodeDownloadProgress = [:]
    diagnostics = nil
    effective = nil
    showFacts = nil
    continueEpisodeID = nil
    needsAttention = false
    actionErrorMessage = nil
    queueFeedbackMessage = nil
    savedFeedbackMessage = nil
    continueListeningFeedbackMessage = nil
    state = .loading
    subscribe(itemID: itemID)
  }

  /// The feed id when this show is device-owned. ABS subscriptions remain server-managed.
  var nativeFeedID: Int64? {
    if let feedID = PodcastSourceIdentity(itemId: itemID)?.rssFeedId { return feedID }
    return nil
  }

  public var isNativeFeed: Bool { nativeFeedID != nil }

  /// Deletes a native subscription and its RSS cascade. The caller dismisses the now-invalid show
  /// after a successful deletion; failures use the same bounded action channel as episode intents.
  public func unsubscribe() async -> Bool {
    guard nativeFeedID != nil else { return false }
    actionErrorMessage = nil
    do {
      try await nativePodcastUnfollowing.unfollow(itemID: itemID)
      actionErrorMessage = nil
      return true
    } catch is CancellationError {
      return false
    } catch NativePodcastUnfollowError.playbackStopFailed {
      actionErrorMessage = PodcastCopy.unsubscribePlaybackStopFailed
      return false
    } catch {
      actionErrorMessage = PodcastCopy.unsubscribeFailed
      return false
    }
  }

  /// How young a show's last completed refresh may be for opening its screen to skip the
  /// network. Pull-to-refresh and background passes are never gated by this.
  public static let appearRefreshMaximumAge: TimeInterval = 5 * 60

  public func refresh() async {
    await performRefresh { refreshing, itemID in try await refreshing.refresh(itemID: itemID) }
  }

  /// The screen-appear refresh. A show refreshed within `appearRefreshMaximumAge` renders from
  /// its cache alone; a source that keeps no refresh time refreshes as `refresh()` does.
  public func refreshOnAppear() async {
    await performRefresh { refreshing, itemID in
      try await refreshing.refreshIfStale(
        itemID: itemID, maximumAge: Self.appearRefreshMaximumAge)
    }
  }

  private func performRefresh(
    _ operation:
      @escaping @Sendable (any PodcastRefreshing, String) async throws
      -> PodcastRefreshOutcome
  ) async {
    if let refreshTask {
      await refreshTask.value
      return
    }
    let itemID = self.itemID
    state = .refreshing
    let refreshing = self.refreshing
    let task = Task { [weak self] in
      do {
        let outcome = try await operation(refreshing, itemID)
        guard let self, itemID == self.itemID else { return }
        self.state = outcome == .partial ? .partiallyDecoded : self.settledState
      } catch is CancellationError {
        guard let self, itemID == self.itemID else { return }
        self.state = self.settledState
      } catch {
        guard let self, itemID == self.itemID else { return }
        self.state = self.episodes.isEmpty ? .recoverableError : .staleOffline
      }
    }
    refreshTask = task
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    if itemID == self.itemID { refreshTask = nil }
  }

  private var settledState: State { episodes.isEmpty ? .empty : .loaded }

  /// More rows than the tallest screen shows under the header. The rest arrive with the
  /// observation, below the fold.
  static let firstFrameEpisodeLimit = 24

  private func subscribe(itemID: String) {
    // Taken before the screen's first frame so the page arrives with its rows; the observation's
    // first value lands only after the push has finished. See `PodcastReading.episodePrefix`.
    // A cut-short prefix has not answered for the whole cache, so a filter matching none of its
    // rows must not yet claim that nothing matches.
    if let prefix = reading.episodePrefix(itemId: itemID, limit: Self.firstFrameEpisodeLimit) {
      prefixArchiveCounts = prefix.archiveCounts
      episodes = prefix.episodes
      hasReadEpisodeCache = prefix.isComplete
      if prefix.isComplete || prefix.episodes.isEmpty == false { state = settledState }
    }
    showFacts = reading.showFacts(itemId: itemID)
    let showFactsStream = reading.observeShowFacts(itemId: itemID)
    let episodeStream = reading.observeEpisodes(itemId: itemID)
    let diagnosticsStream = reading.observeShowDiagnostics(itemId: itemID)
    observationTask = Task { [weak self] in
      for await episodes in episodeStream {
        guard let self else { return }
        guard itemID == self.itemID else { return }
        self.prefixArchiveCounts = nil
        self.episodes = episodes
        self.hasReadEpisodeCache = true
        self.serverSave.episodesDidChange(episodes)
        if self.state == .recoverableError, episodes.isEmpty == false {
          self.state = .staleOffline
        } else if self.state == .loading || self.state == .loaded || self.state == .empty {
          self.state = self.settledState
        }
      }
    }
    diagnosticsTask = Task { [weak self] in
      for await diagnostics in diagnosticsStream {
        guard let self else { return }
        guard itemID == self.itemID else { return }
        self.diagnostics = diagnostics
      }
    }
    let downloadProgressStream = reading.observeEpisodeDownloadProgress(itemId: itemID)
    downloadProgressTask = Task { [weak self] in
      for await progress in downloadProgressStream {
        guard let self else { return }
        guard itemID == self.itemID else { return }
        self.episodeDownloadProgress = progress
      }
    }
    showFactsTask = Task { [weak self] in
      for await facts in showFactsStream {
        guard let self else { return }
        guard itemID == self.itemID else { return }
        if self.showFacts != facts { self.showFacts = facts }
      }
    }
    let continueStream = reading.observeContinueEpisodeID(itemId: itemID)
    continueTask = Task { [weak self] in
      for await episodeID in continueStream {
        guard let self, itemID == self.itemID else { return }
        if self.continueEpisodeID != episodeID { self.continueEpisodeID = episodeID }
      }
    }
    let settingsStream = settingsReading.observeShowSettings(itemID: itemID)
    settingsTask = Task { [weak self] in
      for await detail in settingsStream {
        guard let self else { return }
        guard itemID == self.itemID else { return }
        self.effective = detail?.effective
      }
    }
    guard let feedID = nativeFeedID else { return }
    let recoveryStream = nativeFeedRecoveryReading.observeRecoveryFeedIDs()
    recoveryTask = Task { [weak self] in
      for await feedIDs in recoveryStream {
        guard let self, itemID == self.itemID else { return }
        self.needsAttention = feedIDs.contains(feedID)
      }
    }
  }

}

extension PodcastShowModel: PodcastShowServerSaveHost {
  var serverSaveEpisodes: [PodcastEpisodeSummary] { episodes }
  var serverSaveVisibleEpisodes: [PodcastEpisodeSummary] { filteredEpisodes }

  func reportServerSaveActionError(_ message: String?) {
    actionErrorMessage = message
  }
}
