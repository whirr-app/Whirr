import Foundation
import Persistence
import PodcastFeeds
import TestSupport
import Testing

@testable import AppModel

@MainActor
@Suite("Add feed model show links", .timeLimit(.minutes(1)))
struct AddFeedModelShowLinkTests {
  private let appleLink =
    "https://podcasts.apple.com/gb/podcast/the-rest-is-history/id1537788786?i=1000650000000"
  private let feedURL = URL(string: "https://feeds.example.test/history.xml")!
  private var preview: FeedPreview {
    FeedPreview(
      feedURL: feedURL, title: "The Rest Is History", author: "Goalhanger",
      artworkURL: nil, synopsis: nil, episodeCount: 500)
  }

  @Test func anApplePodcastsLinkResolvesThroughLookupAndPreviewsTheFeed() async {
    let directory = LookupStubDirectory(lookup: .success(directoryResult()))
    let previews = FakeFeedPreviewProviding(result: .success(preview))
    let following = LookupStubFollowing()
    let model = AddFeedModel(previews: previews, following: following, directory: directory)

    await model.submit(appleLink)

    #expect(model.phase == .preview(preview))
    #expect(await directory.lookups == [.init(id: "1537788786", storefront: "gb")])
    #expect(previews.urls == [feedURL])
    #expect(await directory.terms.isEmpty)

    await model.follow()
    #expect(model.isFollowed)
    #expect(await following.previews.map(\.feedURL) == [feedURL])
  }

  @Test func anOvercastLinkResolvesThroughLookupWithoutAStorefront() async {
    let directory = LookupStubDirectory(lookup: .success(directoryResult()))
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: LookupStubFollowing(), directory: directory)

    await model.submit("https://overcast.fm/itunes1537788786/the-rest-is-history")

    #expect(model.phase == .preview(preview))
    #expect(await directory.lookups == [.init(id: "1537788786", storefront: nil)])
  }

  @Test func aShowWithoutAPublicFeedSaysSo() async {
    let previews = FakeFeedPreviewProviding(result: .success(preview))
    let model = AddFeedModel(
      previews: previews, following: LookupStubFollowing(),
      directory: LookupStubDirectory(lookup: .failure(PodcastDirectorySearchError.showNotFound)))

    await model.submit(appleLink)

    #expect(model.phase == .failed(.noPublicFeed))
    #expect(previews.requestCount == 0)
  }

  @Test func aLookupTransportFailureIsUnreachable() async {
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: LookupStubFollowing(),
      directory: LookupStubDirectory(lookup: .failure(URLError(.notConnectedToInternet))))

    await model.submit(appleLink)

    #expect(model.phase == .failed(.unreachable))
  }

  @Test func aNewerSubmitWinsOverALookupStillInFlight() async {
    let directory = LookupStubDirectory(lookup: .success(directoryResult()), holdsLookups: true)
    let previews = FakeFeedPreviewProviding(result: .success(preview))
    let other = URL(string: "https://feeds.example.test/other.xml")!
    let otherPreview = FeedPreview(
      feedURL: other, title: "Other", author: nil, artworkURL: nil, synopsis: nil,
      episodeCount: 1)
    previews.stubResult(.success(otherPreview), for: other)
    let model = AddFeedModel(
      previews: previews, following: LookupStubFollowing(), directory: directory)

    let stale = Task { await model.submit(appleLink) }
    await directory.waitForLookup()
    #expect(model.isLoadingPreview)
    await model.submit(other.absoluteString)
    await directory.releaseLookups()
    await stale.value

    #expect(model.phase == .preview(otherPreview))
    #expect(previews.urls == [other])
  }

  @Test func aPlainFeedAddressNeverCallsLookup() async {
    let directory = LookupStubDirectory(lookup: .success(directoryResult()))
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: LookupStubFollowing(), directory: directory)

    await model.submit(feedURL.absoluteString)

    #expect(model.phase == .preview(preview))
    #expect(await directory.lookups.isEmpty)
  }

  private func directoryResult() -> PodcastDirectoryResult {
    PodcastDirectoryResult(
      feedURL: feedURL, title: "The Rest Is History", author: "Goalhanger", artworkURL: nil,
      episodeCount: 500)
  }
}

private actor LookupStubDirectory: PodcastDirectorySearching {
  struct Lookup: Equatable {
    let id: String
    let storefront: String?
  }

  private(set) var lookups: [Lookup] = []
  private(set) var terms: [String] = []
  private let lookup: Result<PodcastDirectoryResult, any Error>
  private let gate: TestGate<Void>?

  init(lookup: Result<PodcastDirectoryResult, any Error>, holdsLookups: Bool = false) {
    self.lookup = lookup
    // Stays parked through cancellation: a real lookup runs to completion once started.
    gate =
      holdsLookups
      ? TestGate(label: "LookupStubDirectory lookup", ignoresCancellation: true) : nil
    gate?.hold()
  }

  func search(term: String) async throws -> [PodcastDirectoryResult] {
    terms.append(term)
    return []
  }

  func searchShows(genre _: String) async throws -> [PodcastDirectoryResult] { [] }

  func searchEpisodes(term _: String) async throws -> [PodcastDirectoryEpisodeResult] { [] }

  func lookUpShow(id: String, storefront: String?) async throws -> PodcastDirectoryResult {
    lookups.append(Lookup(id: id, storefront: storefront))
    if let gate { await gate.pass() }
    return try lookup.get()
  }

  func waitForLookup() async {
    await gate?.waitUntilParked()
  }

  func releaseLookups() {
    gate?.release()
  }
}

private actor LookupStubFollowing: NativeFeedFollowing {
  private(set) var previews: [FeedPreview] = []

  func followedFeedURLs() async throws -> [URL] { [] }

  func follow(_ preview: FeedPreview, subscribedAt: Date) async throws -> Int64 {
    try await follow(preview, credential: nil, subscribedAt: subscribedAt)
  }

  func follow(
    _ preview: FeedPreview, credential _: PodcastFeedCredential?, subscribedAt _: Date
  ) async throws -> Int64 {
    previews.append(preview)
    return Int64(previews.count)
  }
}
