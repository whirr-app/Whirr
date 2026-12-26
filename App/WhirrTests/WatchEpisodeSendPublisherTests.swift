import ABSApi
import AppModel
import Foundation
import Persistence
import Synchronization
import Testing
import WatchProtocol

@testable import Whirr

@MainActor
@Suite("Watch episode send publisher", .serialized)
struct WatchEpisodeSendPublisherTests {

  // MARK: - Offers

  @Test func offerNamesTheEnclosureAndMetadataWithoutAPhoneDownload() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    fixture.overrideFacts(
      episode: 0, position: 42, lastListenedAt: Fixture.date(5),
      chapters: [try WatchEpisodeChapter(title: "Intro", start: 0, end: 30)])
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    let offer = try #require(try fixture.offers().last)
    let first = try #require(offer.entries.first)
    #expect(offer.entries.map(\.selection) == [fixture.selection(0)])
    #expect(first.revision == 1)
    #expect(first.title == "Episode 1")
    #expect(first.showTitle == "Watch Show")
    #expect(first.enclosureURL == URL(string: "https://cdn.invalid/0.mp3"))
    #expect(first.declaredBytes == 100)
    #expect(first.mimeType == "audio/mpeg")
    #expect(first.duration == 600)
    #expect(first.chapters.map(\.title) == ["Intro"])
    #expect(first.position == 42)
    #expect(first.lastListenedAt == Fixture.date(5))
    // The request alone puts the row in the offer; there is no phone download to wait for.
    #expect(offer.generation == 1)
    #expect(offer.watchInstallID == nil)
    #expect(try await fixture.copies.copy(episodeId: fixture.episodeID(0))?.state == .wanted)
  }

  @Test func theOfferMovesAnEpisodeNumberFromTheTitleToTheShowLine() {
    let numbered = WatchEpisodeSendPublisher.offerTitles(
      episodeTitle: "247. Why It Will Backfire", storedNumber: nil, feedTitle: "The Show")
    #expect(numbered.title == "Why It Will Backfire")
    #expect(numbered.showTitle == "Ep 247 · The Show")

    let mismatched = WatchEpisodeSendPublisher.offerTitles(
      episodeTitle: "10. Things", storedNumber: 3, feedTitle: "The Show")
    #expect(mismatched.title == "10. Things")
    #expect(mismatched.showTitle == "The Show")

    let untitled = WatchEpisodeSendPublisher.offerTitles(
      episodeTitle: nil, storedNumber: nil, feedTitle: nil)
    #expect(untitled.title == "Episode")
    #expect(untitled.showTitle == "Podcast")
  }

  @Test func theOfferIsSizedFromThePhonesCopyThenTheFeedThenTheDuration() {
    // The phone's finished copy is measured, so it beats the feed's declared length.
    #expect(
      WatchEpisodeSendPublisher.offerBytes(downloaded: 57_790_052, declared: 100, duration: 3_600)
        == 57_790_052)
    #expect(
      WatchEpisodeSendPublisher.offerBytes(downloaded: nil, declared: 100, duration: 3_600) == 100)
    // No size at all: an hour at 192 kbps, rather than nothing and a 1 GiB reservation.
    #expect(
      WatchEpisodeSendPublisher.offerBytes(downloaded: nil, declared: nil, duration: 3_600)
        == 86_400_000)
    #expect(
      WatchEpisodeSendPublisher.offerBytes(downloaded: 0, declared: -1, duration: 3_600)
        == 86_400_000)
    #expect(WatchEpisodeSendPublisher.offerBytes(downloaded: nil, declared: nil, duration: nil) == nil)
    #expect(WatchEpisodeSendPublisher.offerBytes(downloaded: nil, declared: nil, duration: .nan) == nil)
    // An estimate past the per-episode ceiling is no estimate; the Watch reserves the ceiling.
    #expect(
      WatchEpisodeSendPublisher.offerBytes(downloaded: nil, declared: nil, duration: 100_000)
        == nil)
  }

  /// A launch without the database builds the publisher on a later Watch event, when transfers may
  /// already be running.
  @Test func buildingThePublisherLeavesADownloadInProgressAlone() async throws {
    let fixture = try await Fixture()
    let downloads = try RSSDownloadStore(database: fixture.database)
    let id = try #require(
      try downloads.claimOrCreate(
        episodeId: fixture.episodeID(0), origin: .manual, decidedStamp: Fixture.date(0)
      ).id)
    _ = try downloads.transition(downloadId: id, to: .downloading)

    _ = WatchEpisodeSendPublisher.production(
      database: fixture.database, credentialStore: nil,
      sender: WatchEpisodeSendPublisher.Sender(isWatchInstalled: { false }, sendOffer: { _ in false }))

    #expect(try downloads.fetch(downloadId: id)?.state == .downloading)
  }

  @Test func theOfferCarriesTheSizeOfThePhonesFinishedCopy() async throws {
    let fixture = try await Fixture()
    let downloads = try RSSDownloadStore(database: fixture.database)
    let id = try #require(
      try downloads.claimOrCreate(
        episodeId: fixture.episodeID(0), origin: .manual, decidedStamp: Fixture.date(0)
      ).id)
    _ = try downloads.transition(downloadId: id, to: .downloading)
    _ = try downloads.complete(downloadId: id, actualBytes: 4_096)
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    var sent: [Data] = []
    let publisher = WatchEpisodeSendPublisher.production(
      database: fixture.database, credentialStore: InMemoryFeedCredentialStore(),
      sender: WatchEpisodeSendPublisher.Sender(
        isWatchInstalled: { true },
        sendOffer: {
          sent.append($0)
          return true
        }))

    publisher.refresh()
    await publisher.settle()

    let offer = try WatchWireCodec.decode(WatchEpisodeSendOffer.self, from: try #require(sent.last))
    #expect(offer.entries.first?.declaredBytes == 4_096)
  }

  @Test func offerListsRowsNewestRequestFirst() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(1), now: Fixture.date(20))
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    let offer = try #require(try fixture.offers().last)
    #expect(offer.entries.map(\.selection) == [fixture.selection(1), fixture.selection(0)])
    #expect(offer.generation == 2, "two requests, one generation each")
  }

  @Test func aFinishedEpisodeIsOfferedFromTheBeginning() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    // A finished episode's stored position sits at its end. The phone's own Play restarts such a
    // title from the beginning, so the copy must carry that position rather than the stored one.
    fixture.overrideFacts(
      episode: 0, position: 600, lastListenedAt: Fixture.date(5), finished: true)
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    let entry = try #require(try fixture.offers().last?.entries.first)
    #expect(entry.position == 0)
    #expect(entry.lastListenedAt == Fixture.date(5))
  }

  @Test func anEpisodeWithoutAnEnclosureIsNotOffered() async throws {
    let fixture = try await Fixture()
    fixture.setEnclosureURL(nil, episode: 0)
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    #expect(try fixture.offers().last?.entries.isEmpty == true)
  }

  @Test func anEnclosureTheWireRejectsIsNotOffered() async throws {
    let fixture = try await Fixture()
    // Embedded credentials are never put on the wire (ADR 0020 Decision 2).
    fixture.setEnclosureURL(
      URL(string: "https://user:secret@cdn.invalid/0.mp3"), episode: 0)
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    #expect(try fixture.offers().last?.entries.isEmpty == true)
    #expect(
      WatchEnclosureURL.isValid(URL(string: "https://user:secret@cdn.invalid/0.mp3")!) == false)
  }

  @Test func aPrivateFeedsEpisodeIsNotOffered() async throws {
    let fixture = try await Fixture()
    fixture.setPrivateFeed(true, for: 0)
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(1), now: Fixture.date(20))
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    let offer = try #require(try fixture.offers().last)
    #expect(offer.entries.map(\.selection) == [fixture.selection(1)])
  }

  @Test func aFeedWithADeviceHeldCredentialIsPrivateAndAnUnreadableStoreFailsClosed() throws {
    let store = InMemoryFeedCredentialStore()
    #expect(WatchEpisodeSendEligibility.isPrivateFeed(feedId: 7, credentialStore: store) == false)

    try store.save(
      try FeedCredential(authorization: "Basic d2hhdGV2ZXI6c2VjcmV0"), forFeedID: 7)

    #expect(WatchEpisodeSendEligibility.isPrivateFeed(feedId: 7, credentialStore: store))
    #expect(
      WatchEpisodeSendEligibility.isPrivateFeed(feedId: 7, credentialStore: nil),
      "an unreadable credential store must not make a private feed look public")
  }

  @Test func anEpisodeTheWireRejectsIsNotOffered() async throws {
    let fixture = try await Fixture(episodeCount: 2, longSecondIdentityKey: true)
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(1), now: Fixture.date(20))
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    let offer = try #require(try fixture.offers().last)
    #expect(offer.entries.map(\.selection) == [fixture.selection(0)])
    #expect(
      WatchEpisodeSendEligibility.selection(
        feedId: fixture.feedID, identityKey: fixture.episodeRecord(1).identityKey) == nil)
  }

  @Test func anIdenticalOfferIsNotResentButANewGenerationIs() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()
    publisher.refresh()
    await publisher.settle()
    #expect(try fixture.offers().count == 1)

    publisher.refresh()
    await publisher.settle()
    #expect(try fixture.offers().count == 1, "a refresh with no change must not queue the same offer")

    _ = try await fixture.copies.request(episodeId: fixture.episodeID(1), now: Fixture.date(20))
    publisher.refresh()
    await publisher.settle()
    #expect(try fixture.offers().count == 2)
    #expect(try fixture.offers().last?.generation == 2)
  }

  @Test func anEmptyDesiredSetSendsNothing() async throws {
    let fixture = try await Fixture()
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    #expect(try fixture.offers().isEmpty)
  }

  @Test func nothingIsSentWhileTheWatchAppIsNotInstalled() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    fixture.installed = false
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    #expect(try fixture.offers().isEmpty)
  }

  // MARK: - Inventory truth

  @Test func aSignedOutWatchKeepsTheCopyInTheOffer() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()
    publisher.refresh()
    await publisher.settle()
    let generation = try await fixture.copies.setState().generation

    try await fixture.applyInventory(
      sequence: 1, acknowledged: UInt64(generation), acceptsCopies: false)
    publisher.refresh()
    await publisher.settle()

    #expect(try await fixture.copies.copy(episodeId: fixture.episodeID(0))?.state == .waitingForWatch)
    #expect(try fixture.offers().last?.entries.map(\.selection) == [fixture.selection(0)])
  }

  @Test func aReadyInventoryMarksTheCopyDeliveredAndKeepsItAMember() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()
    publisher.refresh()
    await publisher.settle()
    let generation = try await fixture.copies.setState().generation

    try await fixture.applyInventory(
      sequence: 1, acknowledged: UInt64(generation), acceptsCopies: true,
      entries: [
        try WatchEpisodeInventoryEntry(
          selection: fixture.selection(0), revision: 1, state: .ready, committedBytes: 4_096)
      ])
    publisher.refresh()
    await publisher.settle()

    let copy = try #require(try await fixture.copies.copy(episodeId: fixture.episodeID(0)))
    #expect(copy.state == .delivered)
    #expect(try fixture.offers().last?.entries.map(\.selection) == [fixture.selection(0)])
  }

  @Test func anAcknowledgedGenerationSendsNoOfferButTheMemberStays() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()
    publisher.refresh()
    await publisher.settle()
    let generation = try await fixture.copies.setState().generation
    try await fixture.applyInventory(
      sequence: 1, acknowledged: UInt64(generation), acceptsCopies: true)

    publisher.refresh()
    await publisher.settle()

    #expect(try fixture.offers().count == 1, "an acknowledged generation is not offered again")
    #expect(try await fixture.copies.copy(episodeId: fixture.episodeID(0))?.state == .wanted)
  }

  /// A Watch whose copies moved to a new store (ADR 0022) acknowledges a lower generation. The
  /// offer it already received must go again, though nothing on the phone changed.
  @Test func aWatchThatLostItsAppliedSetIsSentTheOfferAgain() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()
    publisher.refresh()
    await publisher.settle()
    let generation = try await fixture.copies.setState().generation
    try await fixture.applyInventory(sequence: 1, acknowledged: UInt64(generation), acceptsCopies: true)
    publisher.refresh()
    await publisher.settle()
    #expect(try fixture.offers().count == 1)

    try await fixture.applyInventory(sequence: 2, acknowledged: 0, acceptsCopies: true)
    publisher.refresh()
    await publisher.settle()

    #expect(try fixture.offers().count == 2, "a reset Watch was not offered its set again")
    #expect(try fixture.offers().last?.generation == UInt64(generation))
    #expect(try fixture.offers().last?.entries.map(\.selection) == [fixture.selection(0)])
  }

  // MARK: - The phone's place

  /// The Watch starts a sent episode from the phone's place when the phone was heard last, so a
  /// listen there has to reach it though nothing about the set of copies changed.
  @Test func aPlaceThatSettledOnThePhoneIsOfferedAtTheSameRevision() async throws {
    let fixture = try await Fixture()
    let publisher = try await fixture.acknowledgedCopy()

    fixture.overrideFacts(episode: 0, position: 240, lastListenedAt: Fixture.date(50))
    await publisher.placeSettled(episodeIds: [fixture.episodeID(0)])
    await publisher.settle()

    let offers = try fixture.offers()
    #expect(offers.count == 2)
    let entry = try #require(offers.last?.entries.first)
    #expect(entry.position == 240)
    #expect(entry.lastListenedAt == Fixture.date(50))
    #expect(entry.revision == 1, "a new revision would download the episode again")
    #expect(try await fixture.copies.copy(episodeId: fixture.episodeID(0))?.state == .delivered)
  }

  /// A pause and the close after it settle at one place, and so does a takeover's close.
  @Test func aPlaceAlreadyOfferedIsNotOfferedAgain() async throws {
    let fixture = try await Fixture()
    let publisher = try await fixture.acknowledgedCopy()
    fixture.overrideFacts(episode: 0, position: 240, lastListenedAt: Fixture.date(50))

    for _ in 0..<2 {
      await publisher.placeSettled(episodeIds: [fixture.episodeID(0)])
      await publisher.settle()
    }
    try await fixture.applyInventory(
      sequence: 2, acknowledged: UInt64(try await fixture.copies.setState().generation),
      acceptsCopies: true, entries: [fixture.ready(0)])
    publisher.refresh()
    await publisher.settle()

    #expect(try fixture.offers().count == 2)
  }

  /// The Watch may already have taken this generation, so a place that only a repeat of it carried
  /// still owes the Watch a new one.
  @Test func aPlaceThatOnlyARepeatedOfferCarriedIsOfferedAgain() async throws {
    let fixture = try await Fixture()
    let publisher = try await fixture.acknowledgedCopy()
    fixture.overrideFacts(episode: 0, position: 240, lastListenedAt: Fixture.date(50))
    await publisher.placeSettled(episodeIds: [fixture.episodeID(0)])
    await publisher.settle()

    fixture.overrideFacts(episode: 0, position: 480, lastListenedAt: Fixture.date(90))
    publisher.refresh()
    await publisher.settle()
    await publisher.placeSettled(episodeIds: [fixture.episodeID(0)])
    await publisher.settle()

    let offers = try fixture.offers()
    #expect(offers.last?.entries.first?.position == 480)
    #expect(offers.last?.generation == (offers.dropFirst().first?.generation).map { $0 + 1 })
  }

  /// A Watch listen the phone stores is the Watch's own place; sending it back tells it nothing.
  @Test func aStoredWatchListenIsNotOfferedBack() async throws {
    let fixture = try await Fixture()
    let publisher = try await fixture.acknowledgedCopy()

    fixture.overrideFacts(episode: 0, position: 300, lastListenedAt: Fixture.date(60))
    publisher.refresh()
    await publisher.settle()

    #expect(try fixture.offers().count == 1)
  }

  @Test func aPlaceInAnEpisodeNotOnTheWatchWritesNothing() async throws {
    let fixture = try await Fixture()
    let publisher = try await fixture.acknowledgedCopy()
    let generation = try await fixture.copies.setState().generation

    fixture.overrideFacts(episode: 1, position: 240, lastListenedAt: Fixture.date(50))
    await publisher.placeSettled(episodeIds: [fixture.episodeID(1)])
    await publisher.settle()

    #expect(try await fixture.copies.setState().generation == generation)
    #expect(try fixture.offers().count == 1)
  }

  /// The Watch forgets an episode an offer leaves out, so one it had no room for has to stay in
  /// every later offer or it is never taken back.
  @Test func anEpisodeTheWatchHadNoRoomForStaysInTheNextOffer() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()
    publisher.refresh()
    await publisher.settle()
    try await fixture.applyInventory(
      sequence: 1, acknowledged: 1, acceptsCopies: true,
      entries: [
        try WatchEpisodeInventoryEntry(
          selection: fixture.selection(0), revision: 1, state: .declined, declineReason: .storageFull)
      ])

    _ = try await fixture.copies.request(episodeId: fixture.episodeID(1), now: Fixture.date(20))
    publisher.refresh()
    await publisher.settle()

    #expect(
      try fixture.offers().last?.entries.map(\.selection)
        == [fixture.selection(1), fixture.selection(0)])
  }

  @Test func aSettledPlaceIsToldToCloudSyncAndTheWatch() {
    let cloud = SettleRecorder()
    let watch = SettleRecorder()
    let observers = RSSPlaceSettleObservers(
      cloud: cloud, watch: { ids in for id in ids { watch.playbackPositionSettled(episodeId: id) } })

    observers.playbackPositionSettled(episodeId: 7)
    observers.playbackPositionSettled(episodeId: nil)

    #expect(cloud.episodes == [7, nil])
    #expect(watch.episodes == [7])
  }

  nonisolated private final class SettleRecorder: PodcastPlaybackSettleObserving {
    private let told = Mutex<[Int64?]>([])
    var episodes: [Int64?] { told.withLock { $0 } }
    func playbackPositionSettled(episodeId: Int64?) { told.withLock { $0.append(episodeId) } }
  }

  @Test func aFailedDownloadIsRetriedAtANewRevision() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()
    publisher.refresh()
    await publisher.settle()
    let generation = try await fixture.copies.setState().generation

    try await fixture.applyInventory(
      sequence: 1, acknowledged: UInt64(generation), acceptsCopies: true,
      entries: [
        try WatchEpisodeInventoryEntry(
          selection: fixture.selection(0), revision: 1, state: .failed,
          failureReason: .httpStatus)
      ])
    publisher.refresh()
    await publisher.settle()
    let failed = try #require(try await fixture.copies.copy(episodeId: fixture.episodeID(0)))
    #expect(failed.state == .failed)
    #expect(try fixture.offers().last?.entries.first?.revision == 1)

    // Try Again is a new request: the store bumps the revision and the Watch re-queues the entry.
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(40))
    publisher.refresh()
    await publisher.settle()

    let copy = try #require(try await fixture.copies.copy(episodeId: fixture.episodeID(0)))
    #expect(copy.revision == 2)
    #expect(copy.state == .wanted)
    #expect(try fixture.offers().last?.entries.first?.revision == 2)
  }

  // MARK: - Played episodes

  @Test func aFinishRecordedAfterTheRequestRemovesTheCopy() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    fixture.overrideFacts(episode: 0, finished: true, stateUpdatedAt: Fixture.date(20))
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    #expect(try await fixture.copies.copy(episodeId: fixture.episodeID(0))?.state == .removed)
    #expect(try fixture.offers().last?.entries.isEmpty == true)
  }

  @Test func aFinishRecordedBeforeTheRequestDoesNotRemoveTheCopy() async throws {
    let fixture = try await Fixture()
    fixture.overrideFacts(episode: 0, finished: true, stateUpdatedAt: Fixture.date(5))
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()

    publisher.refresh()
    await publisher.settle()

    #expect(try await fixture.copies.copy(episodeId: fixture.episodeID(0))?.state == .wanted)
    #expect(try fixture.offers().last?.entries.map(\.selection) == [fixture.selection(0)])
  }

  /// The setting is the listener's: off keeps a finished episode on the Watch until they remove it.
  @Test func aPlayedEpisodeStaysWhenRemovingPlayedEpisodesIsOff() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    fixture.overrideFacts(episode: 0, finished: true, stateUpdatedAt: Fixture.date(20))
    let publisher = fixture.publisher(removesPlayedEpisodes: { false })

    publisher.refresh()
    await publisher.settle()

    #expect(try await fixture.copies.copy(episodeId: fixture.episodeID(0))?.state == .wanted)
    #expect(try fixture.offers().last?.entries.map(\.selection) == [fixture.selection(0)])
  }

  /// RSS episodes belong to the phone, like the follows they come from, so an Audiobookshelf
  /// sign-out leaves the Watch's set, and the copies on it, alone (ADR 0022).
  @Test func anAudiobookshelfSignOutKeepsTheWatchEpisodes() async throws {
    let fixture = try await Fixture()
    _ = try await fixture.copies.request(episodeId: fixture.episodeID(0), now: Fixture.date(10))
    let publisher = fixture.publisher()
    publisher.refresh()
    await publisher.settle()
    let generation = try await fixture.copies.setState().generation
    let runtime = WatchCompanionRuntime()
    runtime.episodeSendPublisher = publisher

    runtime.clearAudiobookshelfSendForAccountChange()
    await publisher.settle()

    #expect(try await fixture.copies.copy(episodeId: fixture.episodeID(0)) != nil)
    #expect(try await fixture.copies.setState().generation == generation)
  }

  // MARK: - Fixture

  @MainActor
  final class Fixture {
    let database: AppDatabase
    let feedID: Int64
    let copies: RSSWatchCopyStore
    private var records: [Int64: RSSEpisodeRecord] = [:]
    private var orderedIDs: [Int64] = []
    private var factsOverrides:
      [Int64: (position: Double, lastListenedAt: Date?, finished: Bool, stateUpdatedAt: Date?)] = [:]
    private var enclosureOverrides: [Int64: URL?] = [:]
    private var chapterOverrides: [Int64: [WatchEpisodeChapter]] = [:]
    private var privateFeedOverrides: Set<Int64> = []
    private(set) var offersData: [Data] = []
    var installed = true
    var now = Fixture.date(10)

    init(episodeCount: Int = 3, longSecondIdentityKey: Bool = false) async throws {
      let database = try AppDatabase.inMemory()
      self.database = database
      let feedID = try await RSSFeedStore(database: database).subscribe(
        feedURL: URL(string: "https://feeds.invalid/watch.xml")!, title: "Watch Show",
        author: nil, synopsis: nil, artworkURL: nil, subscribedAt: Fixture.date(0))
      self.feedID = feedID
      _ = try await RSSEpisodeStore(database: database).applyRefresh(
        feedId: feedID,
        episodes: (0..<episodeCount).map { index in
          RSSEpisodeUpsert(
            identityKey: longSecondIdentityKey && index == 1
              ? String(repeating: "a", count: 600) : "episode-\(index)",
            guid: "episode-\(index)",
            title: "Episode \(index + 1)",
            enclosureURL: URL(string: "https://cdn.invalid/\(index).mp3")!,
            enclosureType: "audio/mpeg", declaredBytes: 100,
            publishedAt: Fixture.date(TimeInterval(index)))
        })
      let fetched = try await database.readAsync { db in
        try RSSEpisodeRecord.fetchAll(
          db, sql: "SELECT * FROM rssEpisode WHERE feedId = ? ORDER BY publishedAt",
          arguments: [feedID])
      }
      var byID: [Int64: RSSEpisodeRecord] = [:]
      var ordered: [Int64] = []
      for record in fetched {
        guard let id = record.id else { continue }
        byID[id] = record
        ordered.append(id)
      }
      self.records = byID
      self.orderedIDs = ordered
      self.copies = RSSWatchCopyStore(database: database)
    }

    func episodeID(_ index: Int) -> Int64 { orderedIDs[index] }
    func episodeRecord(_ index: Int) -> RSSEpisodeRecord { records[orderedIDs[index]]! }

    func selection(_ index: Int) -> WatchNativeSelection {
      WatchEpisodeSendEligibility.selection(
        feedId: feedID, identityKey: episodeRecord(index).identityKey)!
    }

    func overrideFacts(
      episode index: Int, position: Double = 0, lastListenedAt: Date? = nil,
      finished: Bool = false, stateUpdatedAt: Date? = nil,
      chapters: [WatchEpisodeChapter] = []
    ) {
      factsOverrides[episodeID(index)] = (position, lastListenedAt, finished, stateUpdatedAt)
      chapterOverrides[episodeID(index)] = chapters
    }

    func setEnclosureURL(_ url: URL?, episode index: Int) {
      enclosureOverrides.updateValue(url, forKey: episodeID(index))
    }

    func setPrivateFeed(_ isPrivate: Bool, for index: Int) {
      if isPrivate {
        privateFeedOverrides.insert(episodeID(index))
      } else {
        privateFeedOverrides.remove(episodeID(index))
      }
    }

    func facts(for episodeId: Int64) -> WatchEpisodeOfferFacts? {
      guard let record = records[episodeId] else { return nil }
      let override = factsOverrides[episodeId]
      let enclosureURL: URL?
      if let custom = enclosureOverrides[episodeId] {
        enclosureURL = custom
      } else {
        enclosureURL = URL(string: record.enclosureURL)
      }
      return WatchEpisodeOfferFacts(
        feedId: record.feedId, identityKey: record.identityKey,
        title: record.title ?? "Episode", showTitle: "Watch Show",
        duration: 600, enclosureURL: enclosureURL, declaredBytes: record.declaredBytes,
        mimeType: "audio/mpeg", chapters: chapterOverrides[episodeId] ?? [],
        position: override?.position ?? 0, lastListenedAt: override?.lastListenedAt,
        finished: override?.finished ?? false, stateUpdatedAt: override?.stateUpdatedAt,
        isPrivateFeed: privateFeedOverrides.contains(episodeId))
    }

    func episodeID(feedId: Int64, identityKey: String) -> Int64? {
      records.values.first { $0.feedId == feedId && $0.identityKey == identityKey }?.id
    }

    func publisher(
      removesPlayedEpisodes: @escaping @MainActor () -> Bool = { true }
    ) -> WatchEpisodeSendPublisher {
      makePublisher(removesPlayedEpisodes: removesPlayedEpisodes)
    }

    func applyInventory(
      sequence: UInt64, acknowledged: UInt64, acceptsCopies: Bool,
      entries: [WatchEpisodeInventoryEntry] = []
    ) async throws {
      let inventory = try WatchEpisodeInventory(
        watchInstallID: Fixture.installID, sequence: sequence,
        acknowledgedGeneration: acknowledged, acceptsCopies: acceptsCopies, entries: entries,
        budgetTotalBytes: 2_000_000_000, budgetUsedBytes: 0, observedAt: Fixture.date(30))
      let data = try WatchWireCodec.encode(inventory)
      // A throwaway suite: the inbox saves its projection, which must not reach the real defaults.
      let defaults = UserDefaults(suiteName: "watch.publisher.tests.\(UUID().uuidString)")!
      let inbox = WatchEpisodeInventoryInbox(
        copies: copies, record: WatchDownloadStatusRecord(defaults: defaults),
        episodeIDs: { [weak self] feedId, keys in
          guard let self else { return [:] }
          var result: [String: Int64] = [:]
          for key in keys {
            if let id = self.episodeID(feedId: feedId, identityKey: key) { result[key] = id }
          }
          return result
        })
      await inbox.receive(data, now: Fixture.date(30))
    }

    func ready(_ index: Int) throws -> WatchEpisodeInventoryEntry {
      try WatchEpisodeInventoryEntry(
        selection: selection(index), revision: 1, state: .ready, committedBytes: 4_096)
    }

    /// Episode 0 sent, on the Watch and acknowledged, after one offer.
    func acknowledgedCopy() async throws -> WatchEpisodeSendPublisher {
      _ = try await copies.request(episodeId: episodeID(0), now: Fixture.date(10))
      let publisher = publisher()
      publisher.refresh()
      await publisher.settle()
      try await applyInventory(
        sequence: 1, acknowledged: UInt64(try await copies.setState().generation),
        acceptsCopies: true, entries: [ready(0)])
      return publisher
    }

    func offers() throws -> [WatchEpisodeSendOffer] {
      try offersData.map { try WatchWireCodec.decode(WatchEpisodeSendOffer.self, from: $0) }
    }

    private func makePublisher(
      removesPlayedEpisodes: @escaping @MainActor () -> Bool = { true }
    ) -> WatchEpisodeSendPublisher {
      WatchEpisodeSendPublisher(
        copies: copies,
        reader: WatchEpisodeSendPublisher.Reader(
          facts: { [weak self] in self?.facts(for: $0) }),
        sender: WatchEpisodeSendPublisher.Sender(
          isWatchInstalled: { [weak self] in self?.installed ?? false },
          sendOffer: { [weak self] data in
            self?.offersData.append(data)
            return true
          }),
        now: { [weak self] in self?.now ?? Fixture.date(10) },
        debounce: .zero,
        removesPlayedEpisodes: removesPlayedEpisodes)
    }

    static let installID = "0f0e0d0c-0b0a-4908-8706-050403020100"

    static func date(_ offset: TimeInterval) -> Date {
      Date(timeIntervalSince1970: 1_790_000_000 + offset)
    }
  }
}
