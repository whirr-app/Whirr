import Observation
import Persistence

/// One screen's shared download-state projection.
///
/// A single subscription serves the whole screen. Rows read it synchronously and hold no per-row
/// model (which would open a GRDB `ValueObservation` from throwaway `View.init` calls).
///
/// Coarse: `ItemDownloadPresence` carries no progress fraction, so a download in flight does not
/// invalidate every row. Each projection is replaced whole at every edge, so a read registers on
/// its own identity's cell, and an edge redraws only the rows whose identity changed. Item detail needs per-state copy and keeps its own `ItemDownloadModel`
/// (`observeItemDownloadStatus`).
@MainActor
@Observable
public final class DownloadStatusStore {
  @ObservationIgnored private var presenceByItemID = PresenceCells<String>()
  @ObservationIgnored private var presenceByEpisode = PresenceCells<EpisodeDownloadKey>()
  @ObservationIgnored private var audioPresenceByItemID = PresenceCells<String>()
  @ObservationIgnored private var completedShows = PresenceCells<String>()
  /// Show IDs with at least one episode download presence row. This is stored separately from the
  /// raw episode map so value-only presence changes do not republish this filter membership.
  public private(set) var downloadedPodcastItemIDs: Set<String> = []

  /// True once the item projection has emitted at least once, so an absent key genuinely means
  /// "no downloads" rather than "not read yet". Only a seeding caller needs this; every row
  /// reader already renders the empty map as no-badge and refreshes when it fills.
  public private(set) var hasResolvedPresence = false
  /// The same for the episode projection, which emits on its own: an episode-keyed caller that
  /// must not read a queued download as absent waits for this one.
  public private(set) var hasResolvedEpisodePresence = false
  private var hasResolvedItemAudioPresence = false

  /// True once `audioPresence` can be trusted for any identity: both the item-audio and the
  /// episode projections have emitted. Before then an absent key may just be unread.
  public var hasResolvedAudioPresence: Bool {
    hasResolvedItemAudioPresence && hasResolvedEpisodePresence
  }

  /// Whether any item or episode download has completed, the same thing the Library's Downloaded
  /// filter selects (a show counts through a completed episode). `nil` until both projections
  /// have emitted. Stored, and written only on change, so a reader of this one answer is not
  /// invalidated by every presence change.
  public private(set) var hasCompletedDownload: Bool?

  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var episodeTask: Task<Void, Never>?
  @ObservationIgnored private var audioTask: Task<Void, Never>?

  public init(downloadReading: any DownloadReading) {
    // Subscribed synchronously in `init`, not inside the `Task` below, so the first emission
    // cannot be missed. One store per screen, so real work in `init` is not a scroll-path cost.
    let stream = downloadReading.observeItemDownloadPresence()
    task = Task { [weak self] in
      for await presence in stream {
        guard let self else { return }
        // Assigned wholesale, never merged: an item whose downloads were removed drops out of
        // the map rather than arriving as an explicit `.none`.
        self.presenceByItemID.replace(with: presence)
        if self.hasResolvedPresence == false { self.hasResolvedPresence = true }
        self.updateHasCompletedDownload()
      }
    }

    // A second observation, not a second store: the episode projection is a disjoint set of rows
    // (`DownloadStore.itemPresence` excludes what `episodePresence` selects), and the same
    // shell-scoped instance serves both. The player's overflow menu acts on an episode while
    // every list row acts on an item.
    let episodeStream = downloadReading.observeEpisodeDownloadPresence()
    episodeTask = Task { [weak self] in
      for await presence in episodeStream {
        guard let self else { return }
        self.presenceByEpisode.replace(with: presence)
        var shows: [String: ItemDownloadPresence] = [:]
        for (key, state) in presence where state == .completed {
          shows[key.itemID] = .completed
        }
        self.completedShows.replace(with: shows)
        if self.hasResolvedEpisodePresence == false { self.hasResolvedEpisodePresence = true }
        let downloadedPodcastItemIDs = Set(presence.keys.map(\.itemID))
        if self.downloadedPodcastItemIDs != downloadedPodcastItemIDs {
          self.downloadedPodcastItemIDs = downloadedPodcastItemIDs
        }
        self.updateHasCompletedDownload()
      }
    }

    // A third, audio-only view of the item rows: offline playability turns on audio alone, while
    // the combined projection above folds ebook rows in for the badge and context menus.
    let audioStream = downloadReading.observeItemAudioDownloadPresence()
    audioTask = Task { [weak self] in
      for await presence in audioStream {
        guard let self else { return }
        self.audioPresenceByItemID.replace(with: presence)
        if self.hasResolvedItemAudioPresence == false { self.hasResolvedItemAudioPresence = true }
      }
    }
  }

  deinit {
    task?.cancel()
    episodeTask?.cancel()
    audioTask?.cancel()
  }

  private func updateHasCompletedDownload() {
    let next: Bool? =
      hasResolvedPresence && hasResolvedEpisodePresence
      ? presenceByItemID.contains(.completed) || presenceByEpisode.contains(.completed)
      : nil
    if hasCompletedDownload != next { hasCompletedDownload = next }
  }

  /// This item's coarse download summary, or with `episodeID` that one episode's. An identity
  /// absent from its projection has no download rows.
  public func presence(for itemID: String, episodeID: String? = nil) -> ItemDownloadPresence {
    guard let episodeID else { return presenceByItemID.value(for: itemID) }
    return presenceByEpisode.value(for: EpisodeDownloadKey(itemID: itemID, episodeID: episodeID))
  }

  /// This item's audio download summary, or with `episodeID` that one episode's. Episode rows are
  /// audio already. A show is available through any completed episode, never through a sibling's
  /// download when the caller asks for a specific episode.
  public func audioPresence(for itemID: String, episodeID: String? = nil) -> ItemDownloadPresence {
    guard let episodeID else {
      if completedShows.value(for: itemID) == .completed { return .completed }
      return audioPresenceByItemID.value(for: itemID)
    }
    return presenceByEpisode.value(for: EpisodeDownloadKey(itemID: itemID, episodeID: episodeID))
  }

  /// The "downloaded"/"available offline" badge condition. True only once every live row across
  /// every requested medium has verified locally and at least one live row exists, matching
  /// `ItemDownloadModel.isDownloaded`.
  public func isDownloaded(_ itemID: String) -> Bool {
    presence(for: itemID) == .completed
  }

  /// This item's coarse presence widened into the detailed status item detail renders from. `nil`
  /// until the projection has resolved, since a cold launch cannot tell an undownloaded item from
  /// an unread one.
  ///
  /// Lets the download cluster render on its first frame instead of waiting on
  /// `currentItemDownloadStatusAsync`, which queues behind the sync engine and download writer.
  /// Provisional: `ItemDownloadModel`'s observation replaces it with the exact state.
  public func provisionalStatus(for itemID: String) -> ItemDownloadStatus? {
    guard hasResolvedPresence else { return nil }
    switch presence(for: itemID) {
    case .none: return .notDownloaded
    case .completed: return .completed
    case .deleting: return .deleting
    // `.partial` collapses queued/waiting/in-flight/paused/interrupted/failed. `.queued` is the
    // member that promises least: it offers the same remove affordance they all share and draws
    // no progress arc, so nothing on screen has to be walked back a moment later.
    case .partial: return .queued
    }
  }

  /// The download affordance a menu should offer for this item, or for one of its episodes.
  public func downloadAction(for itemID: String, episodeID: String? = nil)
    -> ItemContextMenuDownloadAction
  {
    switch presence(for: itemID, episodeID: episodeID) {
    case .none: return .download
    case .deleting: return .unavailable
    case .partial, .completed: return .remove
    }
  }
}

/// One projection, held as a plain map for whole-projection questions and as one observable cell
/// per identity a reader has asked about. A cell is made on first read and kept, so a row that
/// asked before its identity appeared hears when it does.
@MainActor
private struct PresenceCells<Key: Hashable> {
  private var values: [Key: ItemDownloadPresence] = [:]
  private var cells: [Key: PresenceCell] = [:]

  mutating func value(for key: Key) -> ItemDownloadPresence {
    if let cell = cells[key] { return cell.value }
    let cell = PresenceCell(value: values[key] ?? .none)
    cells[key] = cell
    return cell.value
  }

  func contains(_ presence: ItemDownloadPresence) -> Bool {
    values.values.contains(presence)
  }

  /// Takes a new projection, writing only the cells whose identity changed.
  mutating func replace(with next: [Key: ItemDownloadPresence]) {
    let previous = values
    values = next
    for key in Set(previous.keys).union(next.keys) where previous[key] != next[key] {
      cells[key]?.value = next[key] ?? .none
    }
  }
}

@MainActor
@Observable
private final class PresenceCell {
  var value: ItemDownloadPresence

  init(value: ItemDownloadPresence) { self.value = value }
}
