import Foundation
import Persistence
import PodcastFeeds

public protocol FeedPreviewProviding: Sendable {
  func preview(for url: URL) async throws -> FeedPreview
  func preview(for url: URL, credential: PodcastFeedCredential?) async throws -> FeedPreview
}

extension FeedPreviewClient: FeedPreviewProviding {}

extension FeedPreviewProviding {
  public func preview(for url: URL, credential: PodcastFeedCredential?) async throws -> FeedPreview {
    try await preview(for: url)
  }
}

/// Maps a parsed preview into the primitive, device-owned subscription store.
public protocol NativeFeedFollowing: Sendable {
  func follow(_ preview: FeedPreview, subscribedAt: Date) async throws -> Int64
  func follow(
    _ preview: FeedPreview, credential: PodcastFeedCredential?, subscribedAt: Date
  ) async throws -> Int64
  /// The credential-free feed URLs already followed on this device.
  func followedFeedURLs() async throws -> [URL]
  /// The followed feeds with their store IDs, so a followed directory result can open its show.
  func followedFeeds() async throws -> [FollowedNativeFeed]
}

/// One followed feed. `feedID` is nil where the follower knows only the address.
public struct FollowedNativeFeed: Sendable, Equatable {
  public let feedURL: URL
  public let feedID: Int64?

  public init(feedURL: URL, feedID: Int64?) {
    self.feedURL = feedURL
    self.feedID = feedID
  }
}

extension NativeFeedFollowing {
  public func follow(
    _ preview: FeedPreview, credential: PodcastFeedCredential?, subscribedAt: Date
  ) async throws -> Int64 {
    try await follow(preview, subscribedAt: subscribedAt)
  }

  public func followedFeedURLs() async throws -> [URL] { [] }

  public func followedFeeds() async throws -> [FollowedNativeFeed] {
    try await followedFeedURLs().map { FollowedNativeFeed(feedURL: $0, feedID: nil) }
  }
}

/// Followed feeds matched by `AddFeedModel.followKey`, with each store ID the follower reported.
struct FollowedFeedIndex: Sendable, Equatable {
  private var keys: Set<String> = []
  private var feedIDs: [String: Int64] = [:]

  init(_ feeds: [FollowedNativeFeed] = []) {
    for feed in feeds { insert(feed.feedURL, feedID: feed.feedID) }
  }

  func contains(_ feedURL: URL) -> Bool { keys.contains(AddFeedModel.followKey(feedURL)) }

  func feedID(for feedURL: URL) -> Int64? { feedIDs[AddFeedModel.followKey(feedURL)] }

  mutating func insert(_ feedURL: URL, feedID: Int64?) {
    let key = AddFeedModel.followKey(feedURL)
    keys.insert(key)
    if let feedID { feedIDs[key] = feedID }
  }

  mutating func formUnion(_ other: FollowedFeedIndex) {
    keys.formUnion(other.keys)
    feedIDs.merge(other.feedIDs) { _, newer in newer }
  }
}

public struct NoOpNativeFeedFollowing: NativeFeedFollowing {
  public init() {}

  public func follow(_ preview: FeedPreview, subscribedAt: Date) async throws -> Int64 {
    throw NoOpNativeFeedFollowingUnavailable()
  }
}

private struct NoOpNativeFeedFollowingUnavailable: Error {}

public enum FollowFeedError: Error, Sendable, Equatable {
  case alreadyFollowing(existingFeedId: Int64)
}

public struct RSSFeedFollowing: NativeFeedFollowing {
  private let store: RSSFeedStore
  private let credentialStore: (any PodcastFeedCredentialStoring)?

  public init(
    store: RSSFeedStore, credentialStore: (any PodcastFeedCredentialStoring)? = nil
  ) {
    self.store = store
    self.credentialStore = credentialStore
  }

  public func follow(_ preview: FeedPreview, subscribedAt: Date) async throws -> Int64 {
    try await follow(preview, credential: nil, subscribedAt: subscribedAt)
  }

  public func follow(
    _ preview: FeedPreview, credential: PodcastFeedCredential?, subscribedAt: Date
  ) async throws -> Int64 {
    do {
      let feedID = try await store.subscribe(
        feedURL: preview.feedURL, title: preview.title, author: preview.author,
        synopsis: preview.synopsis, artworkURL: preview.artworkURL, subscribedAt: subscribedAt,
        recoveryReason: credential == nil ? nil : .credentialStorageFailed)
      guard let credential else { return feedID }

      try Task.checkCancellation()
      guard let credentialStore else { throw FeedCredentialPersistenceUnavailable() }
      try credentialStore.save(credential, forFeedID: feedID)
      try Task.checkCancellation()
      try await store.clearRecovery(feedId: feedID)
      return feedID
    } catch let error as RSSFeedStoreError {
      if case .duplicateFeed(let existingFeedId) = error {
        throw FollowFeedError.alreadyFollowing(existingFeedId: existingFeedId)
      }
      throw error
    }
  }

  public func followedFeedURLs() async throws -> [URL] {
    try await store.fetchFeeds().compactMap { URL(string: $0.feedURL) }
  }

  public func followedFeeds() async throws -> [FollowedNativeFeed] {
    try await store.fetchFeeds().compactMap { feed in
      URL(string: feed.feedURL).map { FollowedNativeFeed(feedURL: $0, feedID: feed.id) }
    }
  }
}

private struct FeedCredentialPersistenceUnavailable: Error {}
