import Foundation

public protocol SpotlightEpisodeDigesting: Sendable {
  func episodeDigest(identityKey: String) -> String
}

/// A local resolution result. Only the fingerprint and digest identify RSS media outside the
/// process. Its playback id pair is device-local and the episode key may be an enclosure URL.
public struct SpotlightLibraryEntry: Equatable, Sendable {
  public enum Kind: String, Sendable, CaseIterable {
    /// `book` can be played. An `ebook` has a document and no audio, so it is only ever opened.
    case book, ebook, show, episode, author, series
  }

  public let kind: Kind
  public let title: String
  public let itemID: String
  public let libraryID: String?
  public let episodeID: String?
  public let feedFingerprint: String?
  public let episodeDigest: String?
  public let author: String?
  public let narrator: String?
  public let series: String?
  public let showTitle: String?
  public let publishedAt: Date?
  public let duration: Double?
  public let bookCount: Int?
  public let inProgress: Bool
  public let downloaded: Bool
  public let queued: Bool
  public let finished: Bool
  public let lastActivity: Date?
  public let continueEpisode: Bool

  /// The item whose cover stands in for a row without its own. Only a series borrows one.
  public private(set) var artworkItemID: String?
  public private(set) var serverUpdatedAt: Date?
  public let artworkURL: URL?
  public let feedURL: URL?

  public init(
    kind: Kind, title: String, itemID: String, libraryID: String? = nil,
    episodeID: String? = nil, feedFingerprint: String? = nil, episodeDigest: String? = nil,
    author: String? = nil, narrator: String? = nil, series: String? = nil,
    showTitle: String? = nil, publishedAt: Date? = nil, duration: Double? = nil,
    bookCount: Int? = nil, inProgress: Bool = false, downloaded: Bool = false,
    queued: Bool = false, finished: Bool = false, lastActivity: Date? = nil,
    continueEpisode: Bool = false, serverUpdatedAt: Date? = nil, artworkURL: URL? = nil, feedURL: URL? = nil
  ) {
    self.kind = kind
    self.title = title
    self.itemID = itemID
    self.libraryID = libraryID
    self.episodeID = episodeID
    self.feedFingerprint = feedFingerprint
    self.episodeDigest = episodeDigest
    self.author = author
    self.narrator = narrator
    self.series = series
    self.showTitle = showTitle
    self.publishedAt = publishedAt
    self.duration = duration
    self.bookCount = bookCount
    self.inProgress = inProgress
    self.downloaded = downloaded
    self.queued = queued
    self.finished = finished
    self.lastActivity = lastActivity
    self.continueEpisode = continueEpisode
    self.serverUpdatedAt = serverUpdatedAt
    self.artworkURL = artworkURL
    self.feedURL = feedURL
  }

  /// This row drawing another item's cover, at that item's artwork revision.
  public func borrowingCover(of item: Self) -> Self {
    var copy = self
    copy.artworkItemID = item.itemID
    copy.serverUpdatedAt = item.serverUpdatedAt
    return copy
  }
}
