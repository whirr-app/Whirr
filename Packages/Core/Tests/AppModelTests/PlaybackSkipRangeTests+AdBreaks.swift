import Foundation
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// The loaded episode's breaks as the player will skip them, published for the scrubber.
extension PlaybackSkipRangeTests {

  @MainActor
  @Test("only the unfinished restored episode can supply preview breaks")
  func restoredBreakPreview() {
    let (model, _, _) = Self.makeModel(source: FakeSource())
    model.presentation.setDisplayedItem(PlaybackModelTests.bookmark(itemID: "show", episodeID: "episode-a"))
    model.refreshNowPlayingIdentity()
    #expect(model.adBreakPreviewIdentity?.episodeID == "episode-a")

    model.setActive(itemID: "show", episodeID: "episode-b")
    #expect(model.adBreakPreviewIdentity == nil)
    model.setActive(itemID: nil, episodeID: nil)
    model.presentation.setDisplayedItem(
      PlaybackModelTests.bookmark(itemID: "show", episodeID: "episode-a", isFinished: true))
    model.refreshNowPlayingIdentity()
    #expect(model.adBreakPreviewIdentity == nil)
    model.presentation.setDisplayedItem(PlaybackModelTests.bookmark(itemID: "book"))
    model.refreshNowPlayingIdentity()
    #expect(model.adBreakPreviewIdentity == nil)
  }

  static let midRoll = PlayerSkipRange(start: 59, end: 70, endsItem: false)

  @MainActor
  @Test("a local load publishes the ranges joined as the player joins them")
  func localLoadPublishesJoinedBreaks() async throws {
    let source = FakeSource()
    source.ranges.withLock { $0[Self.file] = [Self.ad, Self.midRoll] }
    let (model, _, sync) = Self.makeModel(source: source)
    sync.stubStartSession(.success(Self.prepared(source: .local)))

    await model.start(itemID: "show", episodeID: "episode-a")

    #expect(await waitUntil { model.adBreaks != nil })
    #expect(model.adBreaks?.breaks == [.init(start: 30, end: 70, endsItem: false)])
  }

  @MainActor
  @Test("a streamed episode and an empty answer publish no breaks")
  func streamAndEmptyAnswerPublishNothing() async throws {
    let source = FakeSource()
    let (model, player, sync) = Self.makeModel(source: source)
    sync.stubStartSession(.success(Self.prepared(source: .streaming)))
    await model.start(itemID: "show", episodeID: "episode-a")
    #expect(model.adBreaks == nil)
    #expect(!model.enhancements.isAwaitingAdBreaks)

    let other = URL(fileURLWithPath: "/downloads/show/episode-b.mp3")
    sync.stubStartSession(.success(Self.prepared(source: .local, episodeID: "episode-b", file: other)))
    await model.start(itemID: "show", episodeID: "episode-b")
    let episodeB = PlayerIntent.setSkipRanges(itemID: "show", episodeID: "episode-b", ranges: [])
    #expect(await waitUntil { player.intents.contains(episodeB) })
    #expect(!model.enhancements.isAwaitingAdBreaks)
    #expect(model.adBreaks == nil)
  }

  @MainActor
  @Test("changed ranges republish the breaks")
  func changeSignalRepublishes() async throws {
    let source = FakeSource()
    let (model, player, sync) = Self.makeModel(source: source)
    sync.stubStartSession(.success(Self.prepared(source: .local)))
    await model.start(itemID: "show", episodeID: "episode-a")
    #expect(await waitUntil { player.intents.contains(Self.setRanges([])) })
    #expect(model.adBreaks == nil)

    source.ranges.withLock { $0[Self.file] = [Self.ad] }
    source.signalChange()

    #expect(await waitUntil { model.adBreaks != nil })
    #expect(model.adBreaks?.breaks == [.init(start: 30, end: 50, endsItem: false)])
  }

  @MainActor
  @Test("an answer for a file no longer loaded publishes nothing")
  func staleAnswerPublishesNothing() async throws {
    let source = GatedSource()
    let playback = PlaybackModelHarness(skipRanges: source)
    let model = playback.model
    let player = playback.player
    let sync = playback.sync
    sync.stubStartSession(.success(Self.prepared(source: .local)))
    await model.start(itemID: "show", episodeID: "episode-a")
    #expect(await source.gate.waitUntilParked(count: 1) == .observed)

    let other = URL(fileURLWithPath: "/downloads/show/episode-b.mp3")
    sync.stubStartSession(.success(Self.prepared(source: .local, episodeID: "episode-b", file: other)))
    await model.start(itemID: "show", episodeID: "episode-b")
    try #require(await source.gate.waitUntilParked(count: 2) == .observed)

    model.presentation.setDisplayedItem(PlaybackModelTests.bookmark(itemID: "show", episodeID: "episode-b"))
    #expect(model.adBreakPreviewIdentity?.episodeID == "episode-b")
    source.answerOldest([Self.ad])
    source.answerOldest([])
    let episodeB = PlayerIntent.setSkipRanges(itemID: "show", episodeID: "episode-b", ranges: [])
    #expect(await waitUntil { player.intents.contains(episodeB) })
    #expect(model.adBreakPreviewIdentity == nil)
    #expect(model.adBreaks == nil)
  }

  @MainActor
  @Test("the next load and an unload clear the breaks")
  func nextLoadAndUnloadClearTheBreaks() async throws {
    let source = FakeSource()
    source.ranges.withLock { $0[Self.file] = [Self.ad] }
    let (model, _, sync) = Self.makeModel(source: source)
    sync.stubStartSession(.success(Self.prepared(source: .local)))
    await model.start(itemID: "show", episodeID: "episode-a")
    #expect(await waitUntil { model.adBreaks != nil })

    sync.stubStartSession(.success(Self.prepared(source: .streaming, episodeID: "episode-b")))
    await model.start(itemID: "show", episodeID: "episode-b")
    #expect(model.adBreaks == nil)

    sync.stubStartSession(.success(Self.prepared(source: .local)))
    await model.start(itemID: "show", episodeID: "episode-a")
    #expect(await waitUntil { model.adBreaks != nil })

    await model.stop()
    #expect(model.adBreaks == nil)
  }

  @MainActor
  @Test("Undo hides the undone ranges at once and across a re-send that still holds them")
  func undoHidesTheBreakAcrossAResend() async throws {
    let source = FakeSource()
    let later = PlayerSkipRange(start: 80, end: 90, endsItem: false)
    source.ranges.withLock { $0[Self.file] = [Self.ad, later] }
    let (model, player, sync) = Self.makeModel(source: source)
    sync.stubStartSession(.success(Self.prepared(source: .local)))
    await model.start(itemID: "show", episodeID: "episode-a")
    #expect(await waitUntil { model.adBreaks?.count == 2 })
    player.pushProgress(
      PlaybackProgressEvent(
        sequence: 9, itemId: "show", episodeID: "episode-a", phase: .seeking, currentTime: 50,
        listenedDelta: 0, skippedRange: Self.ad))
    #expect(await waitUntil { model.lastSkip != nil })

    model.undoLastSkip()
    #expect(model.adBreaks?.breaks == [.init(start: 80, end: 90, endsItem: false)])

    // The coordinator's worker has not tombstoned the ad yet, so a re-send still carries it.
    let resends = source.requests.withLock { $0.count }
    source.signalChange()
    #expect(await waitUntil { source.requests.withLock { $0.count } > resends })
    #expect(await waitUntil { player.intents.filter { $0 == Self.setRanges([Self.ad, later]) }.count >= 2 })
    #expect(model.adBreaks?.breaks == [.init(start: 80, end: 90, endsItem: false)])
  }

  @MainActor
  @Test("an undo covering part of a joined break leaves the rest of it published")
  func partialUndoKeepsTheUncoveredPart() async throws {
    let source = FakeSource()
    source.ranges.withLock { $0[Self.file] = [Self.ad, Self.midRoll] }
    let (model, player, sync) = Self.makeModel(source: source)
    sync.stubStartSession(.success(Self.prepared(source: .local)))
    await model.start(itemID: "show", episodeID: "episode-a")
    #expect(await waitUntil { model.adBreaks?.count == 1 })
    // Playback entered the joined break at the mid-roll, so the reducer skipped only that.
    player.pushProgress(
      PlaybackProgressEvent(
        sequence: 9, itemId: "show", episodeID: "episode-a", phase: .seeking, currentTime: 70,
        listenedDelta: 0, skippedRange: Self.midRoll))
    #expect(await waitUntil { model.lastSkip != nil })

    model.undoLastSkip()

    #expect(model.adBreaks?.breaks == [.init(start: 30, end: 50, endsItem: false)])
  }
}
