import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

extension SleepRewindOfferModelTests {
  /// 23:00 UTC; the trace runs an hour from here, book seconds 1,000 to 4,600.
  static let t0 = Date(timeIntervalSince1970: 1_800_010_800)
  static let startPosition: Double = 1_000
  static let endPosition: Double = startPosition + 3_600
  static let closedAt = t0.addingTimeInterval(3_600)
  static let onset = t0.addingTimeInterval(30 * 60)
  static let asleep = SleepInterval(start: onset, end: onset.addingTimeInterval(6 * 3_600), kind: .asleep)

  @MainActor
  final class Clock {
    var now = SleepRewindOfferModelTests.t0
    func set(_ date: Date) { now = date }
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
  }

  @MainActor
  struct Harness {
    let clock = Clock()
    let store = FakeListeningTraceStore()
    let sleep = FakeSleepDataReading()
    let preferences: InMemorySleepRewindPreferences
    let bookmarks = FakePlaybackBookmarkStoring()
    let playback: PlaybackModelHarness
    let model: SleepRewindOfferModel

    init(enabled: Bool = true) {
      preferences = InMemorySleepRewindPreferences(isEnabled: enabled)
      playback = PlaybackModelHarness(bookmarkStore: bookmarks)
      let clock = clock
      model = SleepRewindOfferModel(
        dependencies: SleepRewindDependencies(
          traceStore: store, sleepData: sleep, preferences: preferences),
        playback: playback.model, now: { clock.now })
    }

    func trace(
      _ phase: PlayerPhase, position: Double, delta: Double, item: String = "book",
      sleepTimerExpired: Bool = false
    ) {
      model.trace(
        PlaybackProgressEvent(
          sequence: 0, itemId: item, phase: phase, currentTime: position, listenedDelta: delta,
          sleepTimerExpiry: sleepTimerExpired ? .expired : .none),
        rate: 1)
    }

    /// Two-second playing ticks for `minutes`, from `from` book seconds.
    func play(minutes: Int, from: Double) {
      for tick in 1...(minutes * 30) {
        clock.advance(2)
        trace(.playing, position: from + Double(tick * 2), delta: 2)
      }
    }

    /// A cold launch: the book is shown from its bookmark, not loaded.
    func restore(position: Double) async {
      bookmarks.push(
        PlaybackBookmark(
          serverItemId: "book", title: "Book", author: nil, durationSeconds: 20_000,
          positionSeconds: position, isFinished: false))
      await waitUntil { playback.model.isRestoredAudiobook(itemID: "book") }
    }

    /// The book loaded and paused at `position`.
    func load(position: Double) async {
      playback.sync.stubStartSession(
        .success(PlaybackFixture.prepared(itemID: "book", duration: 20_000, source: .streaming)))
      await playback.model.start(itemID: "book", episodeID: nil)
      playback.player.pushProgress(
        PlaybackProgressEvent(
          sequence: 1, itemId: "book", phase: .paused, currentTime: position, listenedDelta: 0))
      await waitUntil { playback.model.currentTime == position }
    }

    /// Two-second playing ticks for `seconds` through the loaded book's player, from `from` book
    /// seconds, so the live playhead moves as the trace sees it.
    func playLoaded(seconds: Int, from: Double) async {
      for tick in 1...(seconds / 2) {
        clock.advance(2)
        playback.player.pushProgress(
          PlaybackProgressEvent(
            sequence: Int(from) + tick * 2, itemId: "book", phase: .playing,
            currentTime: from + Double(tick * 2), listenedDelta: 2))
      }
      let end = from + Double(seconds / 2 * 2)
      await waitUntil { playback.model.currentTime == end }
    }

    /// An hour's trace that stopped at `closedAt`, the stretch armed, and the night's sleep.
    func armWithNight(sleep intervals: [SleepInterval] = [SleepRewindOfferModelTests.asleep]) async {
      let samples = (0...240).map { step in
        ListeningTraceSample(
          itemID: "book",
          recordedAt: SleepRewindOfferModelTests.t0.addingTimeInterval(Double(step) * 15),
          position: SleepRewindOfferModelTests.startPosition + Double(step) * 15, runId: 1,
          closing: step == 240 ? .stop : nil)
      }
      await store.seed(samples)
      await sleep.set(intervals)
      preferences.candidate = SleepRewindCandidate(
        itemID: "book", closedAt: SleepRewindOfferModelTests.closedAt)
    }

    /// A restored book with the offer showing.
    func offered() async {
      await restore(position: SleepRewindOfferModelTests.endPosition)
      await armWithNight()
      clock.set(SleepRewindOfferModelTests.closedAt.addingTimeInterval(8 * 60 * 60))
      model.playerOpened(itemID: "book")
      await model.check(itemID: "book")
    }
  }
}

actor FakeListeningTraceStore: ListeningTraceStoring {
  private var samples: [ListeningTraceSample] = []

  func seed(_ samples: [ListeningTraceSample]) { self.samples += samples }
  func all() -> [ListeningTraceSample] { samples }

  func append(_ samples: [ListeningTraceSample]) async throws { self.samples += samples }

  func samples(itemID: String, from: Date, to: Date) async throws -> [ListeningTraceSample] {
    samples.filter { $0.itemID == itemID && $0.recordedAt >= from && $0.recordedAt <= to }
  }

  func latestSample(itemID: String) async throws -> ListeningTraceSample? {
    samples.last { $0.itemID == itemID }
  }

  func prune(olderThan cutoff: Date) async throws { samples.removeAll { $0.recordedAt < cutoff } }
  func clear() async throws { samples = [] }
}

actor FakeSleepDataReading: SleepDataReading {
  private var intervals: [SleepInterval] = []
  private(set) var windows: [DateInterval] = []
  private(set) var accessRequests = 0
  /// Held, a read waits in `sleepIntervals` until released, so a test can act while it is in flight.
  nonisolated let reads = TestGate<Void>(label: "sleepIntervals")
  private nonisolated let opened = OpenedObservations()
  /// How many observations have been opened; counted as each opens, so a zero needs no wait.
  nonisolated var observations: Int { opened.count }

  nonisolated var isAvailable: Bool { true }

  func set(_ intervals: [SleepInterval]) { self.intervals = intervals }

  /// What HealthKit's observer reports when the Watch's night lands, on the latest observation.
  nonisolated func announceChange() { opened.latest?.yield() }

  /// What HealthKit's observer does on an error: the latest observation finishes.
  nonisolated func endObservation() { opened.latest?.finish() }

  nonisolated func sleepDataChanges() -> AsyncStream<Void> {
    let (changes, continuation) = AsyncStream.makeStream(of: Void.self)
    opened.open(continuation)
    return changes
  }

  func sleepIntervals(in window: DateInterval) async -> [SleepInterval] {
    windows.append(window)
    // Answered as of the query, as HealthKit is: a night set while this read is parked is not seen.
    let answer = intervals.filter { $0.end > window.start && $0.start < window.end }
    await reads.pass {}
    return answer
  }

  func requestAccess() async { accessRequests += 1 }
}

private final class OpenedObservations: @unchecked Sendable {
  private let lock = NSLock()
  private var continuations: [AsyncStream<Void>.Continuation] = []
  var count: Int { lock.withLock { continuations.count } }
  var latest: AsyncStream<Void>.Continuation? { lock.withLock { continuations.last } }
  func open(_ continuation: AsyncStream<Void>.Continuation) {
    lock.withLock { continuations.append(continuation) }
  }
}
