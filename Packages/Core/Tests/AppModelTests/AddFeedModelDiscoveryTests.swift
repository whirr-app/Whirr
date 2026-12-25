import Foundation
import PodcastFeeds
import TestSupport
import Testing

@testable import AppModel

@MainActor
@Suite("Add feed model discovery", .timeLimit(.minutes(1)))
struct AddFeedModelDiscoveryTests {
  private let feedURL = URL(string: "https://feeds.example.test/x.xml")!
  private let episodeFeedURL = URL(string: "https://feeds.example.test/episodes.xml")!
  private let publishedAt = Date(timeIntervalSince1970: 1_756_893_600)

  private var preview: FeedPreview {
    FeedPreview(
      feedURL: episodeFeedURL, title: "The Show", author: "A Host",
      artworkURL: URL(string: "https://images.example.test/show.jpg"), synopsis: "<p>About</p>",
      episodeCount: 12,
      recentEpisodes: [
        FeedPreviewEpisode(
          title: "An Episode", publishedAt: publishedAt, duration: 3723, synopsis: nil)
      ])
  }

  private func show() -> PodcastDirectoryResult {
    PodcastDirectoryResult(
      feedURL: feedURL, title: "Found", author: "Host", artworkURL: nil, episodeCount: 4,
      genre: "Humour")
  }

  private func episode() -> PodcastDirectoryEpisodeResult {
    PodcastDirectoryEpisodeResult(
      feedURL: episodeFeedURL, showTitle: "The Show", title: "An Episode",
      publishedAt: publishedAt, duration: 3723,
      artworkURL: URL(string: "https://images.example.test/show.jpg"), episodeGuid: "guid-1")
  }

  @Test func supportedPodcastSchemesPreviewOverHTTPSOnly() async {
    let directory = DiscoveryStubDirectory()
    let previews = FakeFeedPreviewProviding(result: .success(preview))
    let model = AddFeedModel(previews: previews, following: DiscoveryStubFollowing(), directory: directory)
    for scheme in ["feed", "pcast", "itpc"] {
      await model.submit("\(scheme)://feeds.example.test/x.xml")
    }
    #expect(previews.urls == [feedURL, feedURL, feedURL])
    #expect(await directory.terms.isEmpty)
    #expect(await directory.episodeTerms.isEmpty)
  }

  @Test func cancellingBeforeDispatchAndSeparateScreens() async {
    let directory = DiscoveryStubDirectory()
    let previews = FakeFeedPreviewProviding(result: .success(preview))
    let tab = AddFeedModel(previews: previews, following: DiscoveryStubFollowing(), directory: directory)
    let sheet = AddFeedModel(previews: previews, following: DiscoveryStubFollowing(), directory: directory)
    tab.startSubmission("old")
    tab.clearQuery()
    tab.startSubmission("space")
    tab.startSubmission("space")
    await waitUntil { tab.isDirectorySearchEmpty }
    sheet.reset()
    #expect(tab.directoryTerm == "space")
    #expect(await directory.terms == ["space"])
    #expect(await directory.episodeTerms == ["space"])
    #expect(previews.urls.isEmpty)
  }

  @Test func retryRetainsSuccessfulShowsAndEpisodeIdentity() async throws {
    let directory = DiscoveryStubDirectory()
    await directory.setShows([show()])
    await directory.setEpisodes([episode()])
    await directory.failNextEpisodeSearch()
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)
    model.startSubmission("space")
    await waitUntil { model.directoryFailure != nil }
    #expect(model.directoryResults.count == 1)
    model.retryDiscovery()
    await waitUntil { !model.directoryEpisodeResults.isEmpty }
    #expect(model.directoryResults.count == 1)
    #expect(await directory.terms == ["space"])
    #expect(await directory.episodeTerms == ["space", "space"])
    let row = try #require(model.directoryEpisodeResults.first)
    _ = model.directoryPreview(for: row)
    #expect(model.directoryPreviewEpisode?.episodeGuid == "guid-1")
    #expect(model.directoryPreviewEpisode?.publishedAt == publishedAt)
  }

  @Test func pastedAddressesNeverBecomeDirectoryTerms() async {
    let directory = DiscoveryStubDirectory()
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)
    for input in [
      "feed://example.org/feed", "pcast://example.org/x", "itpc://example.org/x",
      "Listen at https://example.org/private?key=test", "https//example.org/feed",
      "example.org/feed?token=test", "ftp://example.org/x", "//example.org/feed",
    ] {
      await model.submit(input)
    }
    #expect(await directory.terms.isEmpty)
    #expect(await directory.episodeTerms.isEmpty)
    await model.submit("History: Rome")
    #expect(await directory.terms == ["History: Rome"])
  }

  @Test func openingTheSheetSendsNoDirectoryRequest() async {
    let directory = DiscoveryStubDirectory()
    await directory.setShows([show()])
    await directory.setEpisodes([episode()])
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)

    // The sheet's `.task` is the only work that runs as it appears.
    await model.loadFollowedFeeds()

    #expect(model.isIdle)
    #expect(await directory.terms.isEmpty)
    #expect(await directory.genres.isEmpty)
    #expect(await directory.episodeTerms.isEmpty)
  }

  @Test func aTypedQuerySendsTheShowAndEpisodeSearchesTogether() async {
    let directory = DiscoveryStubDirectory()
    await directory.setShows([show()])
    await directory.setEpisodes([episode()])
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)

    await model.submit("a show name")

    #expect(await directory.terms == ["a show name"])
    #expect(await directory.episodeTerms == ["a show name"])
    #expect(await directory.genres.isEmpty)
    #expect(model.directoryResults.map(\.title) == ["Found"])
    #expect(model.directoryShowsHeading == AddFeedSheetPresentation.directoryShowsSectionTitle)
    #expect(model.directoryEpisodeResults.map(\.title) == ["An Episode"])
    #expect(model.directoryEpisodeResults.first?.showTitle == "The Show")
    #expect(model.directoryEpisodeResults.first?.metadataText == "Sep 3, 2025 · 1h 2m")
    #expect(model.directoryEpisodesHeading == AddFeedSheetPresentation.directoryEpisodesSectionTitle)
  }

  @Test func anEpisodeResultOpensItsShowsPreviewWhenTheShowIsNotAmongTheResults() async {
    let directory = DiscoveryStubDirectory()
    await directory.setEpisodes([episode()])
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)
    await model.submit("episode")

    #expect(model.directoryResults.isEmpty)
    #expect(model.directoryShowDisplay(for: episodeFeedURL)?.title == "The Show")
    #expect(model.directoryShowDisplay(for: episodeFeedURL)?.artworkURL == episode().artworkURL)

    await model.openDirectoryDetail(feedURL: episodeFeedURL)

    let detail = model.directoryDetail(for: episodeFeedURL)
    #expect(detail?.title == "The Show")
    #expect(detail?.author == nil)
    guard case .loaded(_, let episodes) = detail?.content else {
      Issue.record("expected the show's preview to load, got \(String(describing: detail?.content))")
      return
    }
    #expect(episodes.map(\.title) == ["An Episode"])
  }

  @Test func anEpisodeTapNamesTheEpisodeInItsShowsPreview() async throws {
    let directory = DiscoveryStubDirectory()
    await directory.setEpisodes([episode()])
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)
    await model.submit("episode")

    let tapped = try #require(model.directoryEpisodeResults.first)
    _ = model.directoryPreview(for: tapped)
    await model.openDirectoryDetail(feedURL: episodeFeedURL)

    #expect(
      model.directoryDetail(for: episodeFeedURL)?.episodeLine
        == "From your search: An Episode")
  }

  @Test func aShowTapDoesNotNameAnEpisodeEvenAfterAnEpisodeTap() async throws {
    let directory = DiscoveryStubDirectory()
    // The same show, so the preview would keep naming the episode if the tap did not clear it.
    await directory.setShows([
      PodcastDirectoryResult(
        feedURL: episodeFeedURL, title: "The Show", author: "A Host", artworkURL: nil,
        episodeCount: 12, genre: "Humour")
    ])
    await directory.setEpisodes([episode()])
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)
    await model.submit("episode")

    let tappedEpisode = try #require(model.directoryEpisodeResults.first)
    _ = model.directoryPreview(for: tappedEpisode)
    await model.openDirectoryDetail(feedURL: episodeFeedURL)
    #expect(model.directoryDetail(for: episodeFeedURL)?.episodeLine != nil)

    let tappedShow = try #require(model.directoryResults.first)
    _ = model.directoryPreview(for: tappedShow)
    await model.openDirectoryDetail(feedURL: episodeFeedURL)

    #expect(model.directoryDetail(for: episodeFeedURL)?.episodeLine == nil)
  }

  @Test func resetClearsTheNamedEpisode() async throws {
    let directory = DiscoveryStubDirectory()
    await directory.setEpisodes([episode()])
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)
    await model.submit("episode")
    let tapped = try #require(model.directoryEpisodeResults.first)
    _ = model.directoryPreview(for: tapped)
    await model.openDirectoryDetail(feedURL: episodeFeedURL)
    #expect(model.directoryDetail(for: episodeFeedURL)?.episodeLine != nil)

    model.reset()
    #expect(model.directoryPreviewEpisode == nil)

    // The same show, reopened without an episode tap, is no longer named by the old search.
    await model.submit("episode")
    await model.openDirectoryDetail(feedURL: episodeFeedURL)
    #expect(model.directoryDetail(for: episodeFeedURL)?.episodeLine == nil)
  }

  @Test func followingFromAnEpisodeOpenedPreviewFollowsTheShow() async {
    let directory = DiscoveryStubDirectory()
    await directory.setEpisodes([episode()])
    let following = DiscoveryStubFollowing()
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: following, directory: directory)
    await model.submit("episode")
    await model.openDirectoryDetail(feedURL: episodeFeedURL)

    await model.followDirectoryResult(feedURL: episodeFeedURL)

    // Follow happens on the show's preview, reached from the episode row.
    #expect(model.isDirectoryResultFollowed(episodeFeedURL))
    #expect(await following.calls == 1)
  }

  @Test func aGenreChipSendsOnlyTheGenreSearchAndHeadsItWithTheChipsName() async {
    let directory = DiscoveryStubDirectory()
    // The result's own genre is the storefront's localised, narrower name; the heading must not use
    // it.
    await directory.setShows([show()])
    await directory.setEpisodes([episode()])
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)

    await model.searchGenre("Comedy")

    #expect(await directory.genres == ["Comedy"])
    #expect(await directory.terms.isEmpty)
    #expect(await directory.episodeTerms.isEmpty)
    #expect(model.directoryShowsHeading == "Comedy")
    #expect(model.directoryEpisodeResults.isEmpty)
  }

  @Test func anUnknownGenreIsRefusedWithoutASearch() async {
    let directory = DiscoveryStubDirectory()
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)

    await model.searchGenre("Arts & Crafts")

    #expect(await directory.genres.isEmpty)
    #expect(model.directoryShowsHeading == nil)
  }

  @Test func clearingTheQueryHidesBothGroupsAndTheChipHeading() async {
    let directory = DiscoveryStubDirectory()
    await directory.setShows([show()])
    await directory.setEpisodes([episode()])
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)

    await model.submit("a show name")
    model.clearQuery()

    #expect(model.isIdle)
    #expect(model.directoryResults.isEmpty)
    #expect(model.directoryEpisodeResults.isEmpty)
    #expect(model.directoryShowsHeading == nil)
    #expect(model.directoryEpisodesHeading == nil)
  }

  @Test func anEmptyTypedSearchSettlesEmptyRatherThanIdle() async {
    let directory = DiscoveryStubDirectory()
    let model = AddFeedModel(
      previews: FakeFeedPreviewProviding(result: .success(preview)),
      following: DiscoveryStubFollowing(), directory: directory)

    await model.submit("nothing matches")

    #expect(model.isIdle == false)
    #expect(model.isDirectorySearchEmpty)
  }
}

private actor DiscoveryStubDirectory: PodcastDirectorySearching {
  private(set) var terms: [String] = []
  private(set) var genres: [String] = []
  private(set) var episodeTerms: [String] = []
  private var shows: [PodcastDirectoryResult] = []
  private var episodes: [PodcastDirectoryEpisodeResult] = []

  func search(term: String) async throws -> [PodcastDirectoryResult] {
    terms.append(term)
    return shows
  }

  func searchShows(genre: String) async throws -> [PodcastDirectoryResult] {
    genres.append(genre)
    return shows
  }

  private var failEpisodes = false
  func failNextEpisodeSearch() { failEpisodes = true }

  func searchEpisodes(term: String) async throws -> [PodcastDirectoryEpisodeResult] {
    episodeTerms.append(term)
    if failEpisodes {
      failEpisodes = false
      throw PodcastDirectorySearchError.showNotFound
    }
    return episodes
  }

  func lookUpShow(id _: String, storefront _: String?) async throws -> PodcastDirectoryResult {
    throw PodcastDirectorySearchError.showNotFound
  }

  func setShows(_ shows: [PodcastDirectoryResult]) { self.shows = shows }
  func setEpisodes(_ episodes: [PodcastDirectoryEpisodeResult]) { self.episodes = episodes }
}

private actor DiscoveryStubFollowing: NativeFeedFollowing {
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
