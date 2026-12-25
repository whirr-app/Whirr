import Foundation
import PodcastFeeds
import TestSupport
import Testing

@testable import AppModel

/// The connected Search's Include Podcast Directory checkbox: what it may send to Apple, and how
/// a reset waits for a Follow the listener started.
@MainActor
@Suite("Add feed model in connected Search", .timeLimit(.minutes(1)))
struct AddFeedModelConnectedSearchTests {
  private let feedURL = URL(string: "https://feeds.example.test/mars.xml")!

  private var preview: FeedPreview {
    FeedPreview(
      feedURL: feedURL, title: "Mars Diaries", author: "A Host", artworkURL: nil, synopsis: nil,
      episodeCount: 3, recentEpisodes: [])
  }

  private func show() -> PodcastDirectoryResult {
    PodcastDirectoryResult(
      feedURL: feedURL, title: "Mars Diaries", author: "A Host", artworkURL: nil, episodeCount: 3)
  }

  @Test(arguments: [
    "Mars", "AC/DC", "Fahrenheit 9/11", "J.R.R. Tolkien", "Dr. No", "History: Rome", "What If?",
  ])
  func aPlainTermIsOfferedToTheDirectoryAsTyped(query: String) {
    #expect(AddFeedModel.connectedSearchDirectoryTerm(for: query) == query)
  }

  @Test func surroundingWhitespaceIsTrimmedFromTheOfferedTerm() {
    #expect(AddFeedModel.connectedSearchDirectoryTerm(for: "  Mars ") == "Mars")
  }

  /// Text the connected Search still sends to the listener's own server is never offered to
  /// Apple when the strict classifier reads it as an address.
  @Test(arguments: [
    "", " ", "M", "https://feeds.example.com/show?token=abc", "feed://example.com/rss",
    "www.example.com", "Amazon.com/books", "Node.js/Express", "Notes//Drafts",
  ])
  func linksShortTextAndAddressShapedTermsAreNotOffered(query: String) {
    #expect(AddFeedModel.connectedSearchDirectoryTerm(for: query) == nil)
  }

  @Test func aDeferredClearForgetsTheTermAtOnceAndClearsOnceNothingCommits() async {
    let directory = ConnectedStubDirectory(shows: [show()])
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: ConnectedStubFollowing(), directory: directory)
    model.startSubmission("Mars")
    await waitUntil { model.directoryResults.isEmpty == false }

    model.clearQueryAfterAnyCommit()

    #expect(model.directoryTerm == nil)
    #expect(model.directoryResults.isEmpty)
    #expect(model.isSearchingDirectory == false)
  }

  @Test func aClearDuringAFollowLetsTheFollowFinishExactlyOnceThenClears() async {
    let previews = FakeFeedPreviewProviding()
    previews.hold()
    let following = ConnectedStubFollowing()
    let model = AddFeedModel(
      previews: previews, following: following,
      directory: ConnectedStubDirectory(shows: [show()]))
    model.startSubmission("Mars")
    await waitUntil { model.directoryResults.isEmpty == false }

    let follow = Task { @MainActor in await model.followDirectoryResult(feedURL: feedURL) }
    await previews.waitForRequestCount(1)
    #expect(model.isCommitting)

    model.clearQueryAfterAnyCommit()
    #expect(model.directoryTerm == nil)
    #expect(model.isCommitting)
    #expect(model.directoryResults.isEmpty == false)

    await previews.complete(url: feedURL, with: preview)
    await follow.value

    #expect(await following.calls == 1)
    #expect(model.isDirectoryResultFollowed(feedURL))
    #expect(model.isCommitting == false)
    #expect(model.directoryResults.isEmpty)
    #expect(model.directoryTerm == nil)
  }

  @Test func aNewTickAfterADeferredClearSearchesAfresh() async {
    let directory = ConnectedStubDirectory(shows: [show()])
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: ConnectedStubFollowing(), directory: directory)
    model.startSubmission("Mars")
    await waitUntil { model.directoryResults.isEmpty == false }
    model.clearQueryAfterAnyCommit()

    model.startSubmission("Mars")
    await waitUntil { model.directoryResults.isEmpty == false }

    #expect(await directory.terms == ["Mars", "Mars"])
  }
}

private actor ConnectedStubDirectory: PodcastDirectorySearching {
  private(set) var terms: [String] = []
  private let shows: [PodcastDirectoryResult]

  init(shows: [PodcastDirectoryResult]) { self.shows = shows }

  func search(term: String) async throws -> [PodcastDirectoryResult] {
    terms.append(term)
    return shows
  }

  func searchShows(genre _: String) async throws -> [PodcastDirectoryResult] { shows }

  func searchEpisodes(term _: String) async throws -> [PodcastDirectoryEpisodeResult] { [] }

  func lookUpShow(id _: String, storefront _: String?) async throws -> PodcastDirectoryResult {
    throw PodcastDirectorySearchError.showNotFound
  }
}

private actor ConnectedStubFollowing: NativeFeedFollowing {
  private(set) var calls = 0

  func followedFeedURLs() async throws -> [URL] { [] }

  func follow(_ preview: FeedPreview, subscribedAt: Date) async throws -> Int64 {
    try await follow(preview, credential: nil, subscribedAt: subscribedAt)
  }

  func follow(
    _ preview: FeedPreview, credential _: PodcastFeedCredential?, subscribedAt _: Date
  ) async throws -> Int64 {
    calls += 1
    return Int64(calls)
  }
}
