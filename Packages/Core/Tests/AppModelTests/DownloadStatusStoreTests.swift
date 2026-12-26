import Foundation
import Observation
import Persistence
import TestSupport
import Testing

@testable import AppModel

/// One `DownloadReading.observeItemDownloadPresence` subscription serves a whole screen's rows,
/// instead of two GRDB `ValueObservation`s per visible row re-running on every write to
/// `item`/`download`.
@MainActor
@Suite struct DownloadStatusStoreTests {

  @Test func constructionOpensExactlyOneSubscriptionRegardlessOfHowManyItemsAreRead() {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)

    for index in 0..<50 {
      _ = store.presence(for: "item-\(index)")
      _ = store.isDownloaded("item-\(index)")
    }

    #expect(reading.presenceSubscriptionCount == 1)
  }

  @Test func anItemAbsentFromTheProjectionIsNotDownloaded() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushPresence(["item-1": .completed])
    await waitUntil("item-1 presence to read completed") { store.presence(for: "item-1") == .completed }

    #expect(store.presence(for: "item-2") == .none)
    #expect(store.isDownloaded("item-2") == false)
  }

  @Test func isDownloadedIsTrueOnlyForCompleted() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushPresence([
      "done": .completed, "partial": .partial, "going": .deleting,
    ])
    await waitUntil("presence for done to read completed") { store.presence(for: "done") == .completed }

    #expect(store.isDownloaded("done"))
    #expect(store.isDownloaded("partial") == false)
    #expect(store.isDownloaded("going") == false)
  }

  @Test func aLaterEmissionReplacesTheWholeProjection() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushPresence(["item-1": .completed, "item-2": .partial])
    await waitUntil("item-2 presence to read partial") { store.presence(for: "item-2") == .partial }

    // A removal drops the key entirely rather than emitting `.none` for it, so the store must
    // adopt the new map wholesale instead of merging into the old one.
    reading.pushPresence(["item-1": .completed])
    await waitUntil("item-2 presence to clear") { store.presence(for: "item-2") == ItemDownloadPresence.none }

    #expect(store.presence(for: "item-1") == .completed)
  }

  @Test func episodePresenceIsReadByTheFullShowEpisodeIdentity() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushEpisodePresence([
      EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-1"): .completed,
      EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-2"): .deleting,
    ])
    await waitUntil("show-1 ep-1 presence to read completed") {
      store.presence(for: "show-1", episodeID: "ep-1") == .completed
    }

    #expect(store.downloadAction(for: "show-1", episodeID: "ep-1") == .remove)
    #expect(store.downloadAction(for: "show-1", episodeID: "ep-2") == .unavailable)
    // An absent episode, and the show itself, are both untouched by the episode projection.
    #expect(store.downloadAction(for: "show-1", episodeID: "ep-3") == .download)
    #expect(store.presence(for: "show-1") == ItemDownloadPresence.none)
  }

  @Test func downloadedPodcastItemIDsComeFromEpisodePresence() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushEpisodePresence([
      EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-1"): .partial,
      EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-2"): .deleting,
      EpisodeDownloadKey(itemID: "show-2", episodeID: "ep-3"): .completed,
    ])

    await waitUntil("downloaded podcast items to be show-1 and show-2") {
      store.downloadedPodcastItemIDs == Set(["show-1", "show-2"])
    }

    #expect(store.downloadedPodcastItemIDs == Set(["show-1", "show-2"]))
  }

  @Test func byteProgressDoesNotChangeDownloadedPodcastMembership() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    let firstEpisode = EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-1")
    let secondEpisode = EpisodeDownloadKey(itemID: "show-2", episodeID: "ep-2")
    reading.pushEpisodePresence([
      firstEpisode: .partial,
      secondEpisode: .completed,
    ])
    await waitUntil("downloaded podcast items to be show-1 and show-2") {
      store.downloadedPodcastItemIDs == Set(["show-1", "show-2"])
    }

    let membershipChanges = ObservationChangeFlag()
    withObservationTracking {
      _ = store.downloadedPodcastItemIDs
    } onChange: {
      membershipChanges.mark()
    }

    let publishedMembership = store.downloadedPodcastItemIDs
    reading.pushEpisodePresence([
      firstEpisode: .completed,
      secondEpisode: .deleting,
    ])
    await waitUntil("show-1 ep-1 presence to read completed") {
      store.presence(for: "show-1", episodeID: "ep-1") == .completed
    }

    #expect(membershipChanges.didChange == false)
    #expect(store.downloadedPodcastItemIDs == publishedMembership)
  }

  @Test func episodePresenceOpensExactlyOneSubscription() {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)

    for index in 0..<50 {
      _ = store.presence(for: "show-1", episodeID: "ep-\(index)")
    }

    #expect(reading.episodePresenceSubscriptionCount == 1)
  }

  @Test("no provisional status exists before the first presence emission")
  func provisionalStatusIsUnavailableUntilPresenceResolves() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)

    #expect(store.hasResolvedPresence == false)
    #expect(store.provisionalStatus(for: "item-1") == nil)

    reading.pushPresence(["item-1": .completed])
    await waitUntil("first presence snapshot to resolve") { store.hasResolvedPresence }

    #expect(store.provisionalStatus(for: "item-1") == .completed)
  }

  @Test("a resolved projection answers for absent items too")
  func provisionalStatusMapsEveryPresenceOntoADetailStatus() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushPresence(["done": .completed, "partial": .partial, "going": .deleting])
    await waitUntil("first presence snapshot to resolve") { store.hasResolvedPresence }

    #expect(store.provisionalStatus(for: "done") == .completed)
    #expect(store.provisionalStatus(for: "going") == .deleting)
    // `.partial` collapses seven detailed states, so it seeds the one that promises least: the
    // remove affordance is right for all of them and `.queued` draws no progress arc.
    #expect(store.provisionalStatus(for: "partial") == .queued)
    #expect(store.provisionalStatus(for: "absent") == .notDownloaded)
  }

  @Test("an empty projection still counts as resolved")
  func anEmptyFirstEmissionResolvesTheProjection() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushPresence([:])

    #expect(await waitUntil("first presence snapshot to resolve") { store.hasResolvedPresence })
    #expect(store.provisionalStatus(for: "item-1") == .notDownloaded)
  }

  @Test("each projection resolves on its own first emission")
  func episodePresenceResolvesSeparately() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushPresence([:])
    await waitUntil("first presence snapshot to resolve") { store.hasResolvedPresence }
    // An episode's queued download reads as absent until its own projection has emitted.
    #expect(store.hasResolvedEpisodePresence == false)

    reading.pushEpisodePresence([EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-1"): .partial])
    #expect(await waitUntil("first episode presence snapshot to resolve") { store.hasResolvedEpisodePresence })
    #expect(store.presence(for: "show-1", episodeID: "ep-1") == .partial)
  }

  @Test func downloadActionMapsPresenceToTheRowAffordance() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushPresence(["done": .completed, "partial": .partial, "going": .deleting])
    await waitUntil("presence for done to read completed") { store.presence(for: "done") == .completed }

    #expect(store.downloadAction(for: "absent") == .download)
    #expect(store.downloadAction(for: "done") == .remove)
    #expect(store.downloadAction(for: "partial") == .remove)
    #expect(store.downloadAction(for: "going") == .unavailable)
  }

  // MARK: - Any completed download

  @Test func hasCompletedDownloadIsUnknownUntilBothProjectionsResolve() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    #expect(store.hasCompletedDownload == nil)

    reading.pushPresence(["item-1": .completed])
    await waitUntil("first presence snapshot to resolve") { store.hasResolvedPresence }
    #expect(store.hasCompletedDownload == nil, "the episode projection has not answered yet")

    reading.pushEpisodePresence([:])
    #expect(await waitUntil("a completed download to be reported") { store.hasCompletedDownload == true })
  }

  @Test func hasCompletedDownloadCountsEpisodeOnlyShows() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)

    reading.pushPresence([:])
    reading.pushEpisodePresence([EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-1"): .completed])

    #expect(await waitUntil("a completed download to be reported") { store.hasCompletedDownload == true })
  }

  @Test func queuedDownloadIsNotCompleted() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)

    reading.pushPresence(["item-1": .partial, "item-2": .deleting])
    reading.pushEpisodePresence([EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-1"): .partial])

    #expect(await waitUntil("completed downloads to clear") { store.hasCompletedDownload == false })
  }

  @Test("audio presence reads the audio-only projection, not the combined one")
  func audioPresenceIgnoresTheCombinedItemProjection() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushPresence(["mixed": .partial, "ebook": .completed])
    reading.pushAudioPresence(["mixed": .completed])
    await waitUntil("audio presence for mixed to read completed") { store.audioPresence(for: "mixed") == .completed }

    #expect(store.presence(for: "mixed") == .partial)
    #expect(store.audioPresence(for: "ebook") == ItemDownloadPresence.none)
    #expect(reading.audioPresenceSubscriptionCount == 1)
  }

  @Test("an episode's audio presence is its episode presence")
  func episodeAudioPresenceReadsTheEpisodeProjection() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushEpisodePresence([EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-1"): .completed])
    await waitUntil("show-1 ep-1 audio presence to read completed") {
      store.audioPresence(for: "show-1", episodeID: "ep-1") == .completed
    }

    #expect(store.audioPresence(for: "show-1") == .completed)
    #expect(store.audioPresence(for: "show-1", episodeID: "ep-2") == ItemDownloadPresence.none)
    reading.pushEpisodePresence([EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-1"): .partial])
    await waitUntil("episode no longer complete") {
      store.audioPresence(for: "show-1", episodeID: "ep-1") == .partial
    }
    #expect(store.audioPresence(for: "show-1") != .completed)
  }

  @Test("audio presence resolves only once both the audio and episode projections have emitted")
  func audioPresenceResolvesAfterBothProjections() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushAudioPresence([:])
    reading.pushPresence([:])
    await waitUntil("first presence snapshot to resolve") { store.hasResolvedPresence }
    #expect(store.hasResolvedAudioPresence == false)

    reading.pushEpisodePresence([:])
    #expect(await waitUntil("first audio presence snapshot to resolve") { store.hasResolvedAudioPresence })
  }

  @Test func storeDeinitializesWhileItsObservationStreamsRemainAlive() async {
    let reading = FakeDownloadReading()
    weak var observer: DownloadStatusStore?
    var store: DownloadStatusStore?

    do {
      store = DownloadStatusStore(downloadReading: reading)
      observer = store
      reading.pushPresence(["item-1": .completed])
      #expect(await waitUntil("first presence snapshot to resolve") { store?.hasResolvedPresence == true })
      store = nil
    }

    #expect(await waitUntil("the store to deallocate") { observer == nil })
  }

  /// Every card on screen reads its own presence. One episode's edge must reach its card alone,
  /// not every card that read any presence; the projection itself is replaced whole each time.
  @Test func anEdgeInvalidatesOnlyTheReadersOfItsIdentity() async {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    let moving = EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-1")
    let steady = EpisodeDownloadKey(itemID: "show-1", episodeID: "ep-2")
    reading.pushPresence(["book-1": .completed])
    reading.pushAudioPresence(["book-1": .completed])
    reading.pushEpisodePresence([steady: .completed])
    await waitUntil("audio and book presence snapshots to resolve") {
      store.hasResolvedAudioPresence && store.hasResolvedPresence
    }

    let steadyReaders = ObservationChangeFlag()
    withObservationTracking {
      _ = store.presence(for: "show-1", episodeID: "ep-2")
      _ = store.audioPresence(for: "show-1", episodeID: "ep-2")
      _ = store.presence(for: "book-1")
      _ = store.audioPresence(for: "book-1")
      _ = store.isDownloaded("book-1")
    } onChange: {
      steadyReaders.mark()
    }
    let movingReader = ObservationChangeFlag()
    withObservationTracking {
      _ = store.presence(for: "show-1", episodeID: "ep-1")
    } onChange: {
      movingReader.mark()
    }

    reading.pushEpisodePresence([steady: .completed, moving: .partial])
    reading.pushPresence(["book-1": .completed, "book-2": .partial])
    reading.pushAudioPresence(["book-1": .completed, "book-2": .partial])
    await waitUntil("moving card's presence edges to arrive") {
      store.presence(for: "show-1", episodeID: "ep-1") == .partial
        && store.presence(for: "book-2") == .partial && store.audioPresence(for: "book-2") == .partial
    }

    #expect(movingReader.didChange)
    #expect(steadyReaders.didChange == false, "a card redrew for another identity's edge")
  }
}

private final class ObservationChangeFlag: @unchecked Sendable {
  private(set) var didChange = false

  func mark() { didChange = true }
}
