import AdSkip
import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// What `PlaybackModel` keeps for Look Back, and its pause and play-from-here transport.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PlaybackLookBackTests {
  private struct Harness {
    let model: PlaybackModel
    let player: FakePlaybackControlling
    let sync: FakePlaybackSyncing
    let downloadReading: FakeDownloadReading
  }

  private func makeHarness() -> Harness {
    let downloadReading = FakeDownloadReading()
    let playback = PlaybackModelHarness(downloadReading: downloadReading)
    return Harness(
      model: playback.model, player: playback.player, sync: playback.sync,
      downloadReading: downloadReading)
  }

  private func prepared(
    itemID: String, episodeID: String? = nil, source: PreparedPlaybackSource
  ) -> PreparedPlayback {
    let tracks = (0..<2).map { index in
      PlaybackFixture.track(
        index: index, startOffset: Double(index) * 600, duration: 600,
        url: source == .local
          ? URL(fileURLWithPath: "/downloads/\(itemID)/\(index).mp3")
          : URL(string: "https://example.test/\(itemID)/\(index).mp3")!,
        mimeType: "audio/mpeg", title: nil)
    }
    return PlaybackFixture.prepared(
      itemID: itemID, episodeID: episodeID, startPosition: 0, duration: 1_200, tracks: tracks,
      chapters: [
        PreparedPlaybackChapter(id: 0, start: 0, end: 500, title: "Opening"),
        PreparedPlaybackChapter(id: 1, start: 500, end: 1_200, title: nil),
      ],
      source: source)
  }

  private func start(_ harness: Harness, _ prepared: PreparedPlayback) async {
    harness.sync.stubStartSession(.success(prepared))
    await harness.model.start(itemID: prepared.itemID, episodeID: prepared.episodeID)
  }

  @Test func aDownloadedBookKeepsItsTracksAndChapters() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .local))

    let lookBack = harness.model.loadedLookBack
    #expect(lookBack?.itemID == "book")
    #expect(
      lookBack?.tracks == [
        LookBackTrack(audio: .file(URL(fileURLWithPath: "/downloads/book/0.mp3")), startOffset: 0, duration: 600),
        LookBackTrack(audio: .file(URL(fileURLWithPath: "/downloads/book/1.mp3")), startOffset: 600, duration: 600),
      ])
    #expect(lookBack?.chapters == [.init(start: 0, title: "Opening"), .init(start: 500, title: "")])
  }

  /// A cold launch shows the restored book without loading it. Look Back is offered for it and
  /// loads it paused, as a chapter skip does, so the sheet has files and a playhead.
  @Test func aRestoredBookLoadsPausedForLookBack() async {
    let bookmarks = FakePlaybackBookmarkStoring()
    let playback = PlaybackModelHarness(bookmarkStore: bookmarks)
    let model = playback.model
    let player = playback.player
    let sync = playback.sync
    #expect(model.isRestoredAudiobook(itemID: "book") == false)
    bookmarks.push(
      PlaybackBookmark(
        serverItemId: "book", title: "Book", author: nil,
        durationSeconds: 1_200, positionSeconds: 700, isFinished: false))
    await waitUntil { model.displayedItem?.serverItemId == "book" }
    #expect(model.isRestoredAudiobook(itemID: "book"))
    #expect(model.isRestoredAudiobook(itemID: "other") == false)
    #expect(await model.loadForLookBack(itemID: "other") == false)

    sync.stubStartSession(.success(prepared(itemID: "book", source: .local)))
    #expect(await model.loadForLookBack(itemID: "book"))

    #expect(model.loadedLookBack?.itemID == "book")
    #expect(model.isRestoredAudiobook(itemID: "book") == false)
    #expect(player.intents.contains { if case .play = $0 { true } else { false } } == false)
    // Already loaded: no second start.
    #expect(await model.loadForLookBack(itemID: "book"))
    #expect(sync.calls.filter { if case .startSession = $0 { true } else { false } }.count == 1)
  }

  /// Listen from here on a book that is not the one playing loads it paused, replacing what was
  /// playing, and starts nothing.
  @Test func anotherDownloadedBookLoadsPausedForPickUp() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "playing", source: .local))
    let playsBefore = harness.player.intents.filter { if case .play = $0 { true } else { false } }
      .count

    harness.sync.stubStartSession(.success(prepared(itemID: "book", source: .local)))
    #expect(await harness.model.loadPausedForPickUp(itemID: "book"))

    #expect(harness.model.loadedLookBack?.itemID == "book")
    #expect(
      harness.player.intents.filter { if case .play = $0 { true } else { false } }.count
        == playsBefore)
    // Already loaded: no second start.
    #expect(await harness.model.loadPausedForPickUp(itemID: "book"))
    #expect(
      harness.sync.calls.filter { if case .startSession = $0 { true } else { false } }.count == 2)
  }

  @Test func aStreamedBookCannotBeProbedForPickUp() async {
    let harness = makeHarness()
    harness.sync.stubStartSession(.success(prepared(itemID: "book", source: .streaming)))
    #expect(await harness.model.loadPausedForPickUp(itemID: "book") == false)
  }

  /// Read from here pauses the book and hands the reader its files and playhead.
  @Test func readFromHerePausesAndTakesThePlayhead() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .local))
    harness.player.isPlaybackIntended = true

    let request = await harness.model.readFromHereRequest(itemID: "book")

    #expect(request?.source == harness.model.loadedLookBack)
    #expect(request?.playhead == harness.model.currentTime)
    #expect(harness.player.intents.last == .pause)
  }

  /// A cold launch's restored book is loaded paused first, as Look Back loads it.
  @Test func readFromHereLoadsARestoredBook() async {
    let bookmarks = FakePlaybackBookmarkStoring()
    let playback = PlaybackModelHarness(bookmarkStore: bookmarks)
    bookmarks.push(
      PlaybackBookmark(
        serverItemId: "book", title: "Book", author: nil,
        durationSeconds: 1_200, positionSeconds: 700, isFinished: false))
    await waitUntil { playback.model.displayedItem?.serverItemId == "book" }
    playback.sync.stubStartSession(.success(prepared(itemID: "book", source: .local)))

    let request = await playback.model.readFromHereRequest(itemID: "book")

    #expect(request?.source.itemID == "book")
    #expect(playback.player.intents.contains { if case .play = $0 { true } else { false } } == false)
  }

  @Test func aStreamedBookHasNoReadFromHere() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .streaming))
    #expect(await harness.model.readFromHereRequest(itemID: "book") == nil)
    #expect(await harness.model.readFromHereRequest(itemID: "other") == nil)
  }

  /// Go There on the pick-up offer replaces another playing book with this one, loaded and
  /// paused, and hands the reader its files and playhead.
  @Test func pickUpRequestReplacesAnotherPlayingBook() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "playing", source: .local))
    harness.player.isPlaybackIntended = true
    let playsBefore = harness.player.intents.filter { if case .play = $0 { true } else { false } }
      .count

    harness.sync.stubStartSession(.success(prepared(itemID: "book", source: .local)))
    let request = await harness.model.pickUpRequest(itemID: "book")

    #expect(request?.source.itemID == "book")
    #expect(request?.playhead == harness.model.currentTime)
    #expect(harness.model.loadedLookBack?.itemID == "book")
    #expect(
      harness.player.intents.filter { if case .play = $0 { true } else { false } }.count
        == playsBefore)
  }

  @Test func pickUpRequestPausesTheLoadedBook() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .local))
    harness.player.isPlaybackIntended = true

    let request = await harness.model.pickUpRequest(itemID: "book")

    #expect(request?.source == harness.model.loadedLookBack)
    #expect(harness.player.intents.last == .pause)
  }

  @Test func aStreamedBookHasNoPickUpRequest() async {
    let harness = makeHarness()
    harness.sync.stubStartSession(.success(prepared(itemID: "book", source: .streaming)))
    #expect(await harness.model.pickUpRequest(itemID: "book") == nil)
  }

  /// The offer's inputs come from this phone's stamps and whether the audio is downloaded.
  @Test func pickUpAudioReadsTheOfferInputs() async {
    let harness = makeHarness()
    let library = FakeLibraryReading()
    let audio = PlaybackPickUpAudio(
      playback: harness.model, downloads: harness.downloadReading, library: library)
    #expect(await audio.offerInputs(itemID: "book") == nil)

    library.stubFormatRecency(
      StoredFormatRecency(
        lastListenedAt: Date(timeIntervalSince1970: 2_000), lastReadAt: nil, audioPosition: 600,
        durationSeconds: 1_200, ebookProgress: 0.1),
      itemId: "book")
    let inputs = await audio.offerInputs(itemID: "book")
    #expect(inputs?.audioFraction == 0.5)
    #expect(inputs?.isAudioDownloaded == (await audio.isAudioDownloaded(itemID: "book")))
  }

  /// Listen from here's audio loads the book paused, then plays only that book.
  @Test func pickUpAudioLoadsThenPlaysTheBook() async {
    let harness = makeHarness()
    let audio = PlaybackPickUpAudio(
      playback: harness.model, downloads: harness.downloadReading, library: FakeLibraryReading())
    harness.sync.stubStartSession(.success(prepared(itemID: "book", source: .local)))

    let source = await audio.loadedSource(itemID: "book")
    #expect(source?.itemID == "book")
    harness.player.isPlaybackIntended = false
    audio.play(itemID: "other", from: 50)
    #expect(harness.player.intents.contains(.seek(toGlobalOffset: 50)) == false)
    audio.play(itemID: "book", from: 321)
    #expect(Array(harness.player.intents.suffix(2)) == [.seek(toGlobalOffset: 321), .play])
  }

  /// A finished book is retained for its metadata but no longer shown, so Look Back is not offered
  /// for it and `loadForLookBack` must not load it on demand.
  @Test func aFinishedRestoredBookIsNotOfferedLookBack() async {
    let player = FakePlaybackControlling()
    let sync = FakePlaybackSyncing()
    let bookmarks = FakePlaybackBookmarkStoring()
    let model = PlaybackModel(
      sync: sync, player: player, account: FakeAccountLifecycle(),
      appLifecycle: FakeAppLifecycle(), bookmarkStore: bookmarks)
    bookmarks.push(
      PlaybackBookmark(
        serverItemId: "book", title: "Book", author: nil,
        durationSeconds: 1_200, positionSeconds: 1_200, isFinished: true))
    await waitUntil { model.displayedItem?.serverItemId == "book" }

    #expect(model.displayedItem?.isFinished == true)
    #expect(model.isRestoredAudiobook(itemID: "book") == false)
    #expect(await model.loadForLookBack(itemID: "book") == false)
    #expect(
      sync.calls.contains { if case .startSession = $0 { true } else { false } } == false,
      "a finished book must not be loaded for Look Back")
  }

  /// The Look Back tip's trigger: a sleep timer pausing a book, streamed or downloaded, and never
  /// an episode, which has Transcript instead.
  @Test func aSleepTimerPausingABookIsReported() async {
    let harness = makeHarness()
    var pauses = 0
    harness.model.onBookSleepTimerPause = { pauses += 1 }

    await start(harness, prepared(itemID: "show", episodeID: "episode", source: .local))
    harness.player.pushProgress(
      PlaybackProgressEvent(
        sequence: 1, itemId: "show", episodeID: "episode", phase: .paused, currentTime: 10,
        listenedDelta: 0, sleepTimerExpiry: .expired))
    await harness.sync.waitForCalls { calls in
      calls.contains(.sleepTimerExpiry(itemID: "show", episodeID: "episode"))
    }
    #expect(pauses == 0)

    await start(harness, prepared(itemID: "book", source: .streaming))
    harness.player.pushProgress(
      PlaybackProgressEvent(
        sequence: 2, itemId: "book", episodeID: nil, phase: .paused, currentTime: 10,
        listenedDelta: 0, sleepTimerExpiry: .expired))
    await harness.sync.waitForCalls { calls in
      calls.contains(.sleepTimerExpiry(itemID: "book", episodeID: nil))
    }
    await waitUntil { pauses == 1 }
    #expect(pauses == 1)
  }

  @Test func aStreamedBookHasNone() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .streaming))
    #expect(harness.model.loadedLookBack == nil)
  }

  @Test func aDownloadedEpisodeHasNone() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "show", episodeID: "episode", source: .local))
    #expect(harness.model.loadedLookBack == nil)
  }

  @Test func aBookPromotedToItsDownloadGainsIt() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .streaming))
    harness.player.isPlaybackIntended = true
    harness.player.state.globalPosition = 10
    harness.player.pushProgress(
      PlaybackProgressEvent(
        sequence: harness.player.intents.count + 1, itemId: "book", episodeID: nil,
        phase: .playing, currentTime: 10, listenedDelta: 0))
    await waitUntil { harness.model.phase == .playing }
    harness.sync.stubPromoteStreamingSessionToLocalDownload(prepared(itemID: "book", source: .local))

    harness.downloadReading.pushStatus(.completed, itemId: "book")
    await waitUntil { harness.model.isStreamingSource == false }
    #expect(harness.model.loadedLookBack?.tracks.count == 2)
  }

  @Test func loadingSomethingElseClearsIt() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .local))
    #expect(harness.model.loadedLookBack != nil)
    await start(harness, prepared(itemID: "other", source: .streaming))
    #expect(harness.model.loadedLookBack == nil)
  }

  // MARK: - A streamed book's source

  /// The stream is Look Back's alone: `loadedLookBack` keeps meaning "local audio exists", so
  /// Read from here and read-along still wait for a download.
  @Test func aStreamedBookRecordsItsStreamForLookBackOnly() async throws {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .streaming))

    #expect(harness.model.loadedLookBack == nil)
    let streamed = try #require(harness.model.loadedStreamedLookBack)
    #expect(
      streamed.tracks.map(\.audio) == [
        .stream(URL(string: "https://example.test/book/0.mp3")!, mimeType: "audio/mpeg", duration: 600),
        .stream(URL(string: "https://example.test/book/1.mp3")!, mimeType: "audio/mpeg", duration: 600),
      ])
    #expect(streamed.tracks.map(\.startOffset) == [0, 600])
    #expect(streamed.chapters.map(\.title) == ["Opening", ""])
    #expect(harness.model.lookBackSource(for: "book") == streamed)
    #expect(harness.model.lookBackSource(for: "other") == nil)
  }

  @Test func aDownloadedBookIsLookBacksSourceOverItsStream() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .local))
    #expect(harness.model.loadedStreamedLookBack == nil)
    #expect(harness.model.lookBackSource(for: "book") == harness.model.loadedLookBack)
  }

  @Test func aStreamedEpisodeHasNoStreamedSource() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "show", episodeID: "episode", source: .streaming))
    #expect(harness.model.loadedStreamedLookBack == nil)
    #expect(harness.model.lookBackSource(for: "show") == nil)
  }

  @Test func aStreamWithANonHTTPTrackHasNoStreamedSource() async {
    let harness = makeHarness()
    let streamed = prepared(itemID: "book", source: .streaming)
    let tracks = streamed.tracks.enumerated().map { index, track in
      PlaybackFixture.track(
        index: index, startOffset: track.startOffset, duration: track.duration,
        url: index == 1 ? URL(string: "ftp://example.test/book/1.mp3")! : track.url,
        mimeType: track.mimeType, title: nil)
    }
    await start(
      harness,
      PlaybackFixture.prepared(
        itemID: "book", episodeID: nil, startPosition: 0, duration: 1_200, tracks: tracks, chapters: [],
        source: .streaming))
    #expect(harness.model.loadedStreamedLookBack == nil)
  }

  @Test func promotionReplacesTheStreamWithTheDownload() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .streaming))
    #expect(harness.model.loadedStreamedLookBack != nil)
    harness.player.isPlaybackIntended = true
    harness.player.state.globalPosition = 10
    harness.player.pushProgress(
      PlaybackProgressEvent(
        sequence: harness.player.intents.count + 1, itemId: "book", episodeID: nil,
        phase: .playing, currentTime: 10, listenedDelta: 0))
    await waitUntil { harness.model.phase == .playing }
    harness.sync.stubPromoteStreamingSessionToLocalDownload(prepared(itemID: "book", source: .local))

    harness.downloadReading.pushStatus(.completed, itemId: "book")
    await waitUntil { harness.model.isStreamingSource == false }
    #expect(harness.model.loadedStreamedLookBack == nil)
    #expect(
      harness.model.lookBackSource(for: "book")?.tracks.first?.audio
        == .file(URL(fileURLWithPath: "/downloads/book/0.mp3")))
  }

  @Test func loadingSomethingElseClearsTheStream() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .streaming))
    await start(harness, prepared(itemID: "other", source: .local))
    #expect(harness.model.loadedStreamedLookBack == nil)
    #expect(harness.model.lookBackSource(for: "book") == nil)
  }

  @Test func pauseSendsNothingWhenAlreadyPaused() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .local))
    harness.player.isPlaybackIntended = false
    let before = harness.player.intents.count
    harness.model.pause()
    #expect(harness.player.intents.count == before)

    harness.player.isPlaybackIntended = true
    harness.model.pause()
    #expect(harness.player.intents.last == .pause)
  }

  @Test func pausingForLookBackPausesAndReturnsThePlayhead() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .local))
    harness.player.isPlaybackIntended = true
    let playhead = harness.model.pauseForLookBack()
    #expect(harness.player.intents.last == .pause)
    #expect(playhead == harness.model.currentTime)
  }

  @Test func playFromAnOffsetSeeksThenPlays() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .local))
    harness.player.isPlaybackIntended = false
    let before = harness.player.intents.count

    harness.model.play(fromGlobalOffset: 321)
    #expect(Array(harness.player.intents.dropFirst(before)) == [.seek(toGlobalOffset: 321), .play])

    harness.player.isPlaybackIntended = true
    harness.model.play(fromGlobalOffset: 100)
    #expect(harness.player.intents.last == .seek(toGlobalOffset: 100))
  }

  /// After a sleep timer closes the session, the next play reopens one, which loads at the saved
  /// position: Listen from here and Read Along must still play from the offset they found.
  /// So must a book the Watch holds a different place for: the listener chose this one.
  @Test(arguments: [nil, 40.0])
  func playFromAnOffsetAfterASleepTimerReopensAtTheOffset(handedOver: Double?) async {
    let harness = makeHarness()
    harness.model.authorizePlaybackStart = { _, _ in .allowed(position: handedOver) }
    await start(harness, prepared(itemID: "book", source: .local))
    harness.player.isPlaybackIntended = false
    harness.player.pushProgress(
      PlaybackProgressEvent(
        sequence: 1, itemId: "book", episodeID: nil, phase: .paused, currentTime: 10,
        listenedDelta: 0, sleepTimerExpiry: .expired))
    await waitUntil { harness.model.nextPlayStartsFresh(itemID: "book", episodeID: nil) }
    harness.sync.stubStartSession(.success(prepared(itemID: "book", source: .local)))
    let before = harness.player.intents.count

    harness.model.play(fromGlobalOffset: 900)

    await waitUntil {
      harness.player.intents.dropFirst(before).contains { intent in
        if case .load = intent { true } else { false }
      }
    }
    let loads = harness.player.intents.dropFirst(before).compactMap { intent -> Double? in
      if case .load(_, let position, _, _) = intent { position } else { nil }
    }
    #expect(loads == [900])
    #expect(harness.player.intents.last == .play)
  }

  /// Resume Listening plays from where this device was, which is no choice of place: a Watch that
  /// has since listened on keeps its own.
  @Test func playFromWhereThisDeviceWasYieldsToTheWatch() async {
    let harness = makeHarness()
    await start(harness, prepared(itemID: "book", source: .local))
    harness.player.isPlaybackIntended = false
    harness.model.freshLocalSessionOnNextPlay = (itemID: "book", episodeID: nil)
    harness.model.authorizePlaybackStart = { _, _ in .allowed(position: 40) }
    let before = harness.player.intents.count

    harness.model.play(fromGlobalOffset: harness.model.currentTime)

    await waitUntil {
      harness.player.intents.dropFirst(before).contains { intent in
        if case .load = intent { true } else { false }
      }
    }
    let loads = harness.player.intents.dropFirst(before).compactMap { intent -> Double? in
      if case .load(_, let position, _, _) = intent { position } else { nil }
    }
    #expect(loads == [40])
  }
}
