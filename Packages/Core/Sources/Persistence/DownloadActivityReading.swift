import Foundation
import GRDB

/// One audible thing on its way to the phone: an audiobook (all its audio tracks as one transfer),
/// an Audiobookshelf episode, or a native episode. Ebooks and PDF supplements are never entries;
/// they finish before a row is worth reading.
public struct DownloadActivityEntry: Sendable, Equatable, Identifiable {
  public enum Kind: Sendable, Equatable {
    case audiobook
    case episode
  }

  /// Stable across emissions and unique across the three sources.
  public let id: String
  public let kind: Kind
  /// The server item id, or the reserved `rss:<feedId>` id of a native show.
  public let itemID: String
  public let episodeID: String?
  public let title: String
  /// The book's author or the episode's show.
  public let subtitle: String?
  /// A native episode's own artwork, else its feed's. `nil` for Audiobookshelf entries, whose
  /// cover is served by item id.
  public let artworkURL: URL?
  /// A native entry's feed URL, which keys its artwork; `nil` for Audiobookshelf entries.
  public let artworkFeedURL: URL?
  public let status: ItemDownloadStatus
  /// Why the app downloaded it, or `nil` for a download by hand.
  public let source: DownloadRequestSource?
  public let receivedBytes: Int64
  /// `nil` while a native feed's enclosure length is unknown.
  public let expectedBytes: Int64?

  public init(
    id: String, kind: Kind, itemID: String, episodeID: String?, title: String, subtitle: String?,
    artworkURL: URL?, artworkFeedURL: URL? = nil, status: ItemDownloadStatus, source: DownloadRequestSource?,
    receivedBytes: Int64, expectedBytes: Int64?
  ) {
    self.id = id
    self.kind = kind
    self.itemID = itemID
    self.episodeID = episodeID
    self.title = title
    self.subtitle = subtitle
    self.artworkURL = artworkURL
    self.artworkFeedURL = artworkFeedURL
    self.status = status
    self.source = source
    self.receivedBytes = receivedBytes
    self.expectedBytes = expectedBytes
  }
}

/// Everything still downloading, queued, waiting or stopped part-way, across both download spines.
public protocol DownloadActivityReading: Sendable {
  /// Emits when membership, state or a transfer's 1% step changes, so a running transfer redraws
  /// at most a hundred times.
  func observeDownloadActivity() -> AsyncStream<[DownloadActivityEntry]>
  /// The same set with exact byte counts, for sampling a transfer's speed between 1% steps.
  func currentDownloadActivity() async throws -> [DownloadActivityEntry]
}

public struct DefaultDownloadActivityReading: DownloadActivityReading, Sendable {
  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  public func observeDownloadActivity() -> AsyncStream<[DownloadActivityEntry]> {
    ObservationBridge.stream(
      in: database.dbWriter,
      observation:
        ValueObservation
        .tracking { db in
          try DownloadActivityProjection.entries(db).map(DownloadActivityProjection.quantized)
        }
        .removeDuplicates())
  }

  public func currentDownloadActivity() async throws -> [DownloadActivityEntry] {
    try await database.readAsync { db in try DownloadActivityProjection.entries(db) }
  }
}

/// The default for graphs with no download store: nothing is ever in flight.
public struct NoOpDownloadActivityReading: DownloadActivityReading, Sendable {
  public init() {}
  public func observeDownloadActivity() -> AsyncStream<[DownloadActivityEntry]> {
    AsyncStream { $0.finish() }
  }
  public func currentDownloadActivity() async throws -> [DownloadActivityEntry] { [] }
}

enum DownloadActivityProjection {
  /// Received bytes floored to 1% of the total, or to a mebibyte when the total is unknown.
  static func quantizedBytes(received: Int64, expected: Int64?) -> Int64 {
    let step: Int64 =
      if let expected, expected > 0 { max(expected / 100, 1) } else { 1_048_576 }
    if let expected, expected > 0, received >= expected { return received }
    return (received / step) * step
  }

  static func quantized(_ entry: DownloadActivityEntry) -> DownloadActivityEntry {
    let received = quantizedBytes(received: entry.receivedBytes, expected: entry.expectedBytes)
    let status: ItemDownloadStatus =
      if case .downloading = entry.status {
        .downloading(progressFraction: fraction(received: received, expected: entry.expectedBytes))
      } else {
        entry.status
      }
    return DownloadActivityEntry(
      id: entry.id, kind: entry.kind, itemID: entry.itemID, episodeID: entry.episodeID,
      title: entry.title, subtitle: entry.subtitle, artworkURL: entry.artworkURL,
      artworkFeedURL: entry.artworkFeedURL, status: status,
      source: entry.source, receivedBytes: received, expectedBytes: entry.expectedBytes)
  }

  static func entries(_ db: Database) throws -> [DownloadActivityEntry] {
    let entries = try audiobookshelfEntries(db) + nativeEntries(db)
    return entries.sorted { $0.id < $1.id }
  }

  private static func fraction(received: Int64, expected: Int64?) -> Double {
    guard let expected, expected > 0 else { return 0 }
    return min(max(Double(received) / Double(expected), 0), 1)
  }

  private static func isInFlight(_ status: ItemDownloadStatus) -> Bool {
    switch status {
    case .notDownloaded, .deleting, .completed: false
    case .waitingForWiFi, .queued, .downloading, .paused, .pausedAuth, .interrupted, .failed: true
    }
  }

  // MARK: - Audiobookshelf

  private struct GroupKey: Hashable {
    let itemRowID: Int64
    let episodeRowID: Int64?
  }

  /// Audio rows only, of items with at least one unfinished audio row, so a large finished library
  /// costs nothing here. A book is grouped by item, an episode by item and episode.
  private static func audiobookshelfEntries(_ db: Database) throws -> [DownloadActivityEntry] {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT download.itemId AS itemRowID, download.podcastEpisodeId AS episodeRowID,
               download.state AS state, download.holdReason AS holdReason,
               download.errorCategory AS errorCategory,
               download.autoRetryNotBefore IS NOT NULL AS retryScheduled,
               download.expectedBytes AS expectedBytes,
               download.receivedBytes AS receivedBytes, download.origin AS origin,
               download.requestSource AS requestSource,
               item.serverItemId AS serverItemId, item.title AS itemTitle, item.author AS author,
               podcastEpisode.serverEpisodeId AS serverEpisodeId,
               podcastEpisode.title AS episodeTitle
        FROM download
        JOIN item ON item.id = download.itemId
        LEFT JOIN podcastEpisode ON podcastEpisode.id = download.podcastEpisodeId
        WHERE download.mediaKind = 'audio' AND item.softDeleted = 0
          AND download.itemId IN (
            SELECT itemId FROM download
            WHERE mediaKind = 'audio' AND state NOT IN ('completed', 'deleting'))
        ORDER BY download.id
        """)
    var order: [GroupKey] = []
    var grouped: [GroupKey: [Row]] = [:]
    for row in rows {
      let key = GroupKey(itemRowID: row["itemRowID"], episodeRowID: row["episodeRowID"])
      if grouped[key] == nil { order.append(key) }
      grouped[key, default: []].append(row)
    }
    return order.compactMap { key in
      guard let group = grouped[key], let first = group.first else { return nil }
      let projections = group.map {
        DownloadStatusProjection(
          expectedBytes: $0["expectedBytes"], receivedBytes: $0["receivedBytes"],
          state: $0["state"], holdReason: $0["holdReason"], errorCategory: $0["errorCategory"],
          retryScheduled: $0["retryScheduled"])
      }
      let status = DownloadStatusReducer.reduce(projections)
      guard isInFlight(status) else { return nil }
      let live = projections.filter { $0.state != .deleting }
      let itemID: String = first["serverItemId"]
      let source = DownloadRequestSource.resolved(
        stamped: first["requestSource"], origin: first["origin"])
      let received = live.reduce(into: Int64(0)) { $0 += $1.receivedBytes }
      let expected = live.reduce(into: Int64(0)) { $0 += $1.expectedBytes }
      if key.episodeRowID != nil, let episodeID: String = first["serverEpisodeId"] {
        return DownloadActivityEntry(
          id: "episode:\(itemID)/\(episodeID)", kind: .episode, itemID: itemID,
          episodeID: episodeID, title: first["episodeTitle"], subtitle: first["itemTitle"],
          artworkURL: nil, status: status, source: source, receivedBytes: received,
          expectedBytes: expected)
      }
      guard key.episodeRowID == nil else { return nil }
      return DownloadActivityEntry(
        id: "item:\(itemID)", kind: .audiobook, itemID: itemID, episodeID: nil,
        title: first["itemTitle"], subtitle: first["author"], artworkURL: nil, status: status,
        source: source, receivedBytes: received, expectedBytes: expected)
    }
  }

  // MARK: - Native

  private static func nativeEntries(_ db: Database) throws -> [DownloadActivityEntry] {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT download.state AS state, download.holdReason AS holdReason,
               download.errorCode AS errorCode,
               download.autoRetryNotBefore IS NOT NULL AS retryScheduled,
               download.expectedBytes AS expectedBytes,
               download.actualBytes AS actualBytes, download.origin AS origin,
               download.requestSource AS requestSource,
               episode.feedId AS feedId, episode.identityKey AS identityKey,
               episode.title AS episodeTitle, episode.artworkURL AS episodeArtworkURL,
               feed.title AS feedTitle, feed.artworkURL AS feedArtworkURL,
               feed.feedURL AS feedURL
        FROM rssDownload AS download
        JOIN rssEpisode AS episode ON episode.id = download.episodeId
        JOIN rssFeed AS feed ON feed.id = episode.feedId
        WHERE download.state NOT IN ('completed', 'deleting')
        """)
    return rows.compactMap { row in
      let feedID: Int64 = row["feedId"]
      guard let itemID = PodcastSourceIdentity.rss(feedId: feedID)?.itemId else { return nil }
      let episodeID: String = row["identityKey"]
      let expected: Int64? = row["expectedBytes"]
      let received: Int64 = row["actualBytes"]
      let status = nativeStatus(
        state: row["state"], holdReason: row["holdReason"], errorCode: row["errorCode"],
        retryScheduled: row["retryScheduled"], fraction: fraction(received: received, expected: expected))
      let artwork = (row["episodeArtworkURL"] as String?) ?? (row["feedArtworkURL"] as String?)
      return DownloadActivityEntry(
        id: "episode:\(itemID)/\(episodeID)", kind: .episode, itemID: itemID,
        episodeID: episodeID, title: (row["episodeTitle"] as String?) ?? "Untitled episode",
        subtitle: row["feedTitle"], artworkURL: artwork.flatMap(URL.init(string:)),
        artworkFeedURL: (row["feedURL"] as String?).flatMap(URL.init(string:)), status: status,
        source: DownloadRequestSource.resolved(stamped: row["requestSource"], origin: row["origin"]),
        receivedBytes: received, expectedBytes: expected)
    }
  }

  /// A native row's state in the shared vocabulary. A feed-credential hold reads as paused for
  /// sign-in: both wait for the listener to supply a credential.
  private static func nativeStatus(
    state: DownloadState, holdReason: RSSDownloadHoldReason?, errorCode: DownloadErrorCategory?,
    retryScheduled: Bool, fraction: Double
  ) -> ItemDownloadStatus {
    switch state {
    case .pending:
      switch holdReason {
      case .waitingForWiFi: .waitingForWiFi
      case .feedCredentials: .pausedAuth
      case nil: .queued
      }
    case .downloading: .downloading(progressFraction: fraction)
    case .paused: .paused
    case .pausedAuth: .pausedAuth
    case .interrupted: .interrupted
    case .failed: .failed(category: errorCode ?? .unknown, retryScheduled: retryScheduled)
    case .deleting: .deleting
    case .completed: .completed
    }
  }
}
