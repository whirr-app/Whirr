import ABSApi
import AppModel
import Foundation
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import Whirr

@Suite("Followed show artwork warm pass", .timeLimit(.minutes(1)))
@MainActor
struct FollowedShowArtworkWarmPassTests {
  @Test("snapshot diff selects a new show and changed artwork, but not an unchanged show")
  func snapshotDiff() throws {
    var policy = FollowedShowArtworkWarmPass.Policy()
    let unchanged = try #require(Self.show(id: "rss:1", artwork: "one.jpg"))
    let changed = try #require(Self.show(id: "rss:2", artwork: "old.jpg"))
    let changedAgain = try #require(Self.show(id: "rss:2", artwork: "new.jpg"))
    let first = NativePodcastShowsSnapshot(mode: .alphabetical, shows: [unchanged, changed])
    let second = NativePodcastShowsSnapshot(
      mode: .alphabetical, shows: [unchanged, changedAgain])

    #expect(policy.candidates(from: first).map(\.itemID) == ["rss:1", "rss:2"])
    #expect(policy.candidates(from: second).map(\.itemID) == ["rss:2"])
  }

  @Test("a constrained network defers work until the constraint clears")
  func constrainedNetworkSkips() async throws {
    let provider = WarmArtworkProvider()
    let network = FakeNetworkConditions(isConstrainedOrCellular: true)
    let pass = Self.makePass(provider: provider, network: network)
    let show = try #require(Self.show(id: "rss:1", artwork: "one.jpg"))

    _ = await awaitCondition("the pass observes the network", until: { network.subscriberCount > 0 })
    pass.receive(.init(mode: .alphabetical, shows: [show]))
    await Task.yield()
    #expect(await provider.fetchCount == 0)

    network.simulateChange(isConstrainedOrCellular: false)
    _ = await awaitCondition("unconstrained warm fetch", until: { await provider.fetchCount == 1 })
    #expect(await provider.fetchCount == 1)
  }

  @Test("background suspends work and foreground resumes it")
  func backgroundSuspendsAndForegroundResumes() async throws {
    let provider = WarmArtworkProvider()
    let lifecycle = FakeAppLifecycle()
    let pass = Self.makePass(provider: provider, lifecycle: lifecycle)
    let show = try #require(Self.show(id: "rss:1", artwork: "one.jpg"))

    _ = await awaitCondition(
      "the pass observes the lifecycle", until: { lifecycle.lifecycleSubscriberCount > 0 })
    lifecycle.simulateBackground()
    pass.receive(.init(mode: .alphabetical, shows: [show]))
    await Task.yield()
    #expect(await provider.fetchCount == 0)

    lifecycle.simulateForeground()
    _ = await awaitCondition("foreground warm fetch", until: { await provider.fetchCount == 1 })
    #expect(await provider.fetchCount == 1)
  }

  @Test("a matching evidence record and held bytes require no transfer")
  func matchingEvidenceIsIdempotent() async throws {
    let provider = WarmArtworkProvider()
    let records = FakeCoverPaletteRecordStoring()
    let show = try #require(Self.show(id: "rss:1", artwork: "one.jpg"))
    let source = try #require(show.providerArtworkSource)
    let key = Self.key(for: show, source: source)
    await provider.seed(Data([1]), for: key)
    await records.seed(
      CoverPaletteRecord(
        itemId: show.serverItemId,
        artworkKey: CoverPaletteWriter.recordIdentity(for: key),
        accentHue: nil,
        accentSaturation: nil,
        accentBrightness: nil,
        averageRed: 0.2,
        averageGreen: 0.3,
        averageBlue: 0.4,
        extractedAt: Date()))
    let pass = Self.makePass(provider: provider, records: records)

    pass.receive(.init(mode: .alphabetical, shows: [show]))
    _ = await awaitCondition("idempotent record read", until: { await records.batchFetchCount == 1 })
    await Task.yield()

    #expect(await provider.fetchCount == 0)
    #expect(await records.batchFetchCount == 1)
  }

  /// The pass keys its rows on the player's scale and revision. Without the revision, a show with
  /// a real revision saves a row the player never reads.
  @Test("the warmed key is the player's card key, under the player's identity")
  func warmedKeyIsThePlayersCardKey() throws {
    var policy = FollowedShowArtworkWarmPass.Policy()
    let show = try #require(
      Self.show(id: "rss:1", artwork: "one.jpg", updatedAt: Date(timeIntervalSince1970: 1_000)))
    let source = try #require(show.providerArtworkSource)
    let candidate = try #require(
      policy.candidates(from: .init(mode: .alphabetical, shows: [show])).first)

    let key = FollowedShowArtworkWarmPass.key(for: candidate)
    let playerKey = ExpandedPlayerView.paletteArtworkKey(
      itemID: show.serverItemId, coverClient: WarmArtworkProvider(), source: source, displayScale: 3,
      revision: show.artworkRevision)

    #expect(show.artworkRevision != .unversioned)
    #expect(key == CoverPaletteSource.cardKey(for: playerKey))
    #expect(
      CoverPaletteWriter.recordIdentity(for: key) == CoverPaletteWriter.recordIdentity(for: playerKey))
  }

  @Test("only one transfer is active while the next candidate waits")
  func transferCapIsOne() async throws {
    let provider = WarmArtworkProvider(blockFetch: true)
    let pass = Self.makePass(provider: provider)
    let first = try #require(Self.show(id: "rss:1", artwork: "one.jpg"))
    let second = try #require(Self.show(id: "rss:2", artwork: "two.jpg"))

    pass.receive(.init(mode: .alphabetical, shows: [first, second]))
    _ = await awaitCondition("first warm fetch", until: { await provider.fetchCount == 1 })
    await Task.yield()
    #expect(await provider.fetchCount == 1)

    await provider.releaseFetch()
    _ = await awaitCondition("second warm fetch", until: { await provider.fetchCount == 2 })
    #expect(await provider.fetchCount == 2)
  }

  // MARK: - Latest episodes' own artwork

  @Test("episode candidates keep Latest's newest-first order, skip episodes without own art, dedupe")
  func episodeCandidates() throws {
    var policy = FollowedShowArtworkWarmPass.Policy()
    let first = Self.episode(id: "a", art: "a.jpg")
    let plain = Self.episode(id: "b", art: nil)
    let second = Self.episode(id: "c", art: "c.jpg")

    let candidates = policy.episodeCandidates(from: [first, plain, second])

    #expect(candidates.map(\.kind) == [.episode, .episode])
    #expect(
      candidates.map(\.source) == [
        try #require(Self.episodeSource("a.jpg")), try #require(Self.episodeSource("c.jpg")),
      ])
    #expect(candidates.allSatisfy { $0.revision == .unversioned })
    #expect(policy.episodeCandidates(from: [first, plain, second]).isEmpty)
  }

  @Test("the warm is capped at 30 episodes")
  func episodeLimit() {
    #expect(FollowedShowArtworkWarmPass.Policy.episodeLimit == 30)
  }

  @Test("a show is queued ahead of every episode; an episode joins the back")
  func queueInsertion() throws {
    let show = FollowedShowArtworkWarmPass.Candidate(
      itemID: "rss:9", source: try #require(Self.episodeSource("show.jpg")), revision: .unversioned)
    let episode = FollowedShowArtworkWarmPass.Candidate(
      itemID: "rss:1", source: try #require(Self.episodeSource("e.jpg")), revision: .unversioned,
      kind: .episode)
    let pending = [show, episode, episode]
    typealias Policy = FollowedShowArtworkWarmPass.Policy

    #expect(Policy.insertionIndex(for: .show, requeue: false, in: pending) == 1)
    #expect(Policy.insertionIndex(for: .episode, requeue: false, in: pending) == 3)
    #expect(Policy.insertionIndex(for: .show, requeue: true, in: pending) == 0)
    // A cancelled episode resumes first among episodes, never ahead of a queued show.
    #expect(Policy.insertionIndex(for: .episode, requeue: true, in: pending) == 1)
    #expect(Policy.insertionIndex(for: .episode, requeue: true, in: []) == 0)
  }

  @Test("a show that arrives while an episode transfers is warmed before the next episode")
  func showOvertakesQueuedEpisodes() async throws {
    let provider = WarmArtworkProvider(blockFetch: true)
    let pass = Self.makePass(provider: provider)
    let show = try #require(Self.show(id: "rss:2", artwork: "two.jpg"))
    let showSource = try #require(show.providerArtworkSource)

    pass.receiveLatest([Self.episode(id: "a", art: "a.jpg"), Self.episode(id: "b", art: "b.jpg")])
    _ = await awaitCondition("first episode fetch", until: { await provider.fetchCount == 1 })
    pass.receive(.init(mode: .alphabetical, shows: [show]))
    await provider.releaseFetch()
    _ = await awaitCondition("three fetches", until: { await provider.fetchCount == 3 })

    #expect(await provider.fetchedKeys.map(\.source)[1] == showSource)
  }

  @Test("an episode whose bytes are held is skipped, and episodes never touch the palette")
  func heldEpisodeBytesSkip() async throws {
    let provider = WarmArtworkProvider()
    let records = FakeCoverPaletteRecordStoring()
    var policy = FollowedShowArtworkWarmPass.Policy()
    let held = Self.episode(id: "a", art: "a.jpg")
    let cold = Self.episode(id: "b", art: "b.jpg")
    let heldKey = FollowedShowArtworkWarmPass.key(
      for: try #require(policy.episodeCandidates(from: [held]).first))
    await provider.seed(Data([1]), for: heldKey)
    let pass = Self.makePass(provider: provider, records: records)

    pass.receiveLatest([held, cold])
    _ = await awaitCondition("cold episode fetch", until: { await provider.fetchCount == 1 })
    await Task.yield()

    #expect(await provider.fetchedKeys.map(\.source) == [try #require(Self.episodeSource("b.jpg"))])
    #expect(await records.batchFetchCount == 0)
  }

  @Test("nothing warms while native subscriptions are off, and turning them on resumes")
  func subscriptionsToggleGates() async throws {
    let provider = WarmArtworkProvider()
    let subscriptions = FakeNativePodcastSubscriptionsReading(enabled: false)
    let pass = Self.makePass(provider: provider, subscriptions: subscriptions)
    let show = try #require(Self.show(id: "rss:1", artwork: "one.jpg"))

    _ = await awaitCondition(
      "the pass observes the toggle", until: { subscriptions.observeEnabledCallCount > 0 })
    pass.receive(.init(mode: .alphabetical, shows: [show]))
    pass.receiveLatest([Self.episode(id: "a", art: "a.jpg")])
    await Task.yield()
    #expect(await provider.fetchCount == 0)

    subscriptions.stubEnabled(true)
    _ = await awaitCondition("show and episode fetched", until: { await provider.fetchCount == 2 })
    #expect(await provider.fetchCount == 2)
  }

  private static func episode(id: String, art: String?) -> HomePodcastEpisode {
    HomePodcastEpisode(
      itemID: "rss:1", showTitle: "Show", showAuthor: nil, episodeID: id, title: id, subtitle: nil,
      publishedAt: Date(timeIntervalSince1970: 1_000), durationSeconds: nil,
      artworkURL: URL(string: "https://cdn.example.com/show.jpg"),
      artworkFeedURL: URL(string: "https://feed.example.com/feed.xml"),
      episodeArtworkURL: art.flatMap { URL(string: "https://cdn.example.com/\($0)") })
  }

  private static func episodeSource(_ art: String) -> ArtworkSource? {
    makeEpisodeArtworkSource(
      itemID: "rss:1", episodeArtworkURL: URL(string: "https://cdn.example.com/\(art)"),
      artworkFeedURL: URL(string: "https://feed.example.com/feed.xml"))
  }

  private static func makePass(
    provider: WarmArtworkProvider,
    records: FakeCoverPaletteRecordStoring = FakeCoverPaletteRecordStoring(),
    network: FakeNetworkConditions = FakeNetworkConditions(),
    lifecycle: FakeAppLifecycle = FakeAppLifecycle(),
    subscriptions: FakeNativePodcastSubscriptionsReading? = nil
  ) -> FollowedShowArtworkWarmPass {
    let artwork = ProviderArtworkClient(abs: provider, rss: provider)
    return FollowedShowArtworkWarmPass(
      reading: FakeNativePodcastShowsReading(), artworkClient: artwork,
      service: CoverPaletteService(recordStore: records, coverClient: artwork),
      networkConditions: network, lifecycle: lifecycle, subscriptions: subscriptions)
  }

  private static func key(for show: ItemSummary, source: ArtworkSource) -> ArtworkKey {
    FollowedShowArtworkWarmPass.key(
      for: .init(itemID: show.serverItemId, source: source, revision: show.artworkRevision))
  }

  private static func show(id: String, artwork: String, updatedAt: Date? = nil) -> ItemSummary? {
    ItemSummary.fixture(
      serverItemId: id, mediaKind: "podcast", title: id, author: nil, durationSeconds: nil,
      category: .podcast, artworkURL: URL(string: "https://cdn.example.com/\(artwork)"),
      artworkFeedURL: URL(string: "https://feed.example.com/feed.xml"), serverUpdatedAt: updatedAt)
  }
}

private actor WarmArtworkProvider: ArtworkServing {
  nonisolated let defaultSource: ArtworkSource? = nil
  private var bytes: [ArtworkKey: Data] = [:]
  private(set) var fetchCount = 0
  private(set) var fetchedKeys: [ArtworkKey] = []
  private var blockFetches: Bool
  private var fetchContinuation: CheckedContinuation<Void, Never>?

  init(blockFetch: Bool = false) {
    blockFetches = blockFetch
  }

  func seed(_ data: Data, for key: ArtworkKey) {
    bytes[key] = data
  }

  func fetch(_ key: ArtworkKey) async throws -> CoverImageResult {
    fetchCount += 1
    fetchedKeys.append(key)
    if blockFetches {
      await withCheckedContinuation { fetchContinuation = $0 }
    }
    let data = bytes[key] ?? Data([1])
    bytes[key] = data
    return CoverImageResult(data: data, contentType: "image/png")
  }

  func data(for key: ArtworkKey) async -> Data? {
    bytes[key]
  }

  func needsRefresh(_ key: ArtworkKey) async -> Bool { false }

  func releaseFetch() {
    fetchContinuation?.resume()
    fetchContinuation = nil
    blockFetches = false
  }
}
