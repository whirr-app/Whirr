import Foundation
import PodcastFeeds

/// Plain display values keep the App target independent of `PodcastFeeds`.
public struct AddFeedPreviewDisplay: Sendable, Equatable {
  public let title: String
  public let author: String?
  public let artworkURL: URL?
  public let episodeCount: Int

  public init(title: String, author: String?, artworkURL: URL?, episodeCount: Int) {
    self.title = title
    self.author = author
    self.artworkURL = artworkURL
    self.episodeCount = episodeCount
  }
}

public enum AddFeedError: Error, Sendable, Equatable {
  case invalidAddress
  case unreachable
  case notAFeed
  /// A pasted show link resolved to a show the directory lists without a public feed.
  case noPublicFeed
  /// The feed is larger than the app will download or parse.
  case feedTooLarge
  /// The host refused the feed or says it is gone.
  case feedUnavailable
  case alreadyFollowing
  case couldNotFollow

  /// Whether the same request can succeed on another attempt, so the surface may offer one.
  public var canRetry: Bool {
    switch self {
    case .unreachable, .notAFeed, .couldNotFollow: true
    case .invalidAddress, .noPublicFeed, .feedTooLarge, .feedUnavailable, .alreadyFollowing: false
    }
  }
}

extension AddFeedError {
  init(feedPreviewError error: FeedPreviewError) {
    switch error {
    case .invalidURL: self = .invalidAddress
    case .unreachable: self = .unreachable
    case .notAFeed: self = .notAFeed
    case .tooLarge: self = .feedTooLarge
    case .unavailable: self = .feedUnavailable
    }
  }
}

public struct DirectoryPodcastDisplay: Sendable, Equatable, Identifiable {
  public var id: URL { feedURL }
  public let feedURL: URL
  public let title: String
  public let author: String?
  public let artworkURL: URL?
  public let episodeCountText: String?
  /// Genre and episode count, whichever the directory supplied.
  public let metadataText: String?

  init(_ result: PodcastDirectoryResult) {
    feedURL = result.feedURL
    title = result.title
    author = result.author
    artworkURL = result.artworkURL
    episodeCountText = result.episodeCount.map(AddFeedSheetPresentation.episodeCountText)
    metadataText = AddFeedSheetPresentation.directoryMetadataText(
      genre: result.genre, episodeCount: result.episodeCount)
  }
}

/// One episode result row. It opens its show's preview rather than playing anything: the result
/// carries no enclosure, and Follow happens on the show's page.
public struct DirectoryPodcastEpisodeDisplay: Sendable, Equatable, Identifiable {
  public var id: String { episodeID }
  public let episodeID: String
  /// The show's feed URL, which is also the preview this row opens.
  public let feedURL: URL
  public let title: String
  public let showTitle: String
  public let artworkURL: URL?
  /// Published date and length, whichever the directory stated.
  public let metadataText: String?

  init(_ result: PodcastDirectoryEpisodeResult) {
    episodeID = result.id
    feedURL = result.feedURL
    title = result.title
    showTitle = result.showTitle
    artworkURL = result.artworkURL
    let parts = [
      result.publishedAt.map(PodcastCopy.podcastPublishedDate),
      result.duration.flatMap { $0 > 0 ? PodcastCopy.duration(seconds: $0) : nil },
    ].compactMap(\.self)
    metadataText = parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}
