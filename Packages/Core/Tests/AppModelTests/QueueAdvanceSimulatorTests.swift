import Foundation
import Persistence
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// Random listening through Up Next, over the real `PlaybackModel`, `PlaybackQueueCoordinator` and
/// `PlayerController`. After each event the right
/// title is loaded, playing or paused as it should be, Up Next holds exactly the rows nobody has
/// started, and a sleep countdown runs until it is replaced or nothing is left to play.
///
/// `WHIRR_QUEUE_SIM_SEEDS=1-1000` asks for more seeds than the ordinary run's.
@MainActor
@Suite(.timeLimit(.minutes(10)))
struct QueueAdvanceSimulatorTests {
  @Test func upNextIsPlayedInOrderWithNothingLostOrRepeated() async {
    for seed in Self.seeds {
      var random = SeededGenerator(seed: seed)
      let events = (0..<12).map { _ in QueueEvent.random(using: &random) }
      if let failure = await QueueAdvanceSimulation().run(events) {
        Issue.record("seed \(seed): \(failure)\n\(events)")
        return
      }
    }
  }

  /// The countdown carries into the next title, and ends with the last one. Ending it is not the
  /// listener turning it off, which would stop a Focus starting its own timer at the next play.
  @Test(arguments: [QueueEvent.finish(times: 1), .skipPastEnd])
  fileprivate func aSleepCountdownEndsWhenUpNextRunsOut(ending: QueueEvent) async {
    let failure = await QueueAdvanceSimulation().run([.start(0), .add(1), .sleepIn, ending, ending])
    #expect(failure == nil)
  }

  @Test func aLostAdvanceIsCaught() async {
    let simulation = QueueAdvanceSimulation()
    simulation.engine.losesEndings = true
    let failure = await simulation.run([.start(0), .add(1), .finish(times: 1)], patience: 0.2)
    #expect(failure != nil)
  }

  private static var seeds: ClosedRange<UInt64> {
    let bounds = (ProcessInfo.processInfo.environment["WHIRR_QUEUE_SIM_SEEDS"] ?? "").split(separator: "-")
      .compactMap { UInt64($0) }
    return bounds.count == 2 && bounds[0] <= bounds[1] ? bounds[0]...bounds[1] : 1...25
  }
}

private enum QueueEvent: Sendable {
  case start(Int)
  case add(Int)
  case pause, play
  /// The audio runs out, and the player hears of it this many times.
  case finish(times: Int)
  case skipPastEnd
  /// A sleep countdown far longer than the history.
  case sleepIn
  /// A sleep timer for the end of the title, which then ends.
  case sleepThenFinish
  /// A title chosen in the moment the last one ends.
  case finishAndStart(Int)
  /// Something the last title's audio had left to say.
  case oldEnding

  static func random(using random: inout SeededGenerator) -> QueueEvent {
    let title = Int.random(in: 0..<5, using: &random)
    switch Int.random(in: 0..<22, using: &random) {
    case 0..<3: return .start(title)
    case 3..<9: return .add(title)
    case 9: return .pause
    case 10: return .play
    case 11..<14: return .finish(times: Int.random(in: 1...2, using: &random))
    case 14, 15: return .skipPastEnd
    case 16: return .sleepThenFinish
    case 17, 18: return .finishAndStart(title)
    case 19, 20: return .sleepIn
    default: return .oldEnding
    }
  }
}

@MainActor
private final class QueueAdvanceSimulation {
  let engine = QueueEngine()
  private let sync = FakePlaybackSyncing()
  private let queue = FakeListeningQueueStoring()
  private let model: PlaybackModel
  private let player: PlayerController
  /// Preparations asked for, and how many have been answered.
  private var answered = 0
  private var nextRow: Int64 = 1
  /// Requests to play that have not returned; the next event waits for them.
  private var requests = 0
  /// Store calls made before the last ending, whose search for a next title must finish.
  private var callsBeforeEnding: Int?

  // What should be true.
  private var loaded: Int?
  private var isPlaying = false
  private var rows: [Int] = []
  /// Nil when either answer is right: a title chosen as the last one ends may come first or second.
  private var hasCountdown: Bool? = false

  init() {
    player = PlayerController(engine: engine, clock: SystemPlaybackClock())
    model = PlaybackModel(
      sync: sync, player: player, account: FakeAccountLifecycle(), appLifecycle: FakeAppLifecycle(),
      bookmarkStore: FakePlaybackBookmarkStoring(), listeningQueue: queue)
    sync.holdStartSession()
  }

  func run(_ events: [QueueEvent], patience: TimeInterval = 5) async -> String? {
    var starts: [Task<Void, Never>] = []
    var failure: String?
    for event in events where failure == nil {
      // Anything that came late to the last event shows here.
      if isSettled(mayHaveStarted: nil) == false { failure = "after the event before \(event): \(state)" }
      let optional = await apply(event, starts: &starts)
      var isDone = false
      let deadline = Date().addingTimeInterval(patience)
      while isDone == false, Date() < deadline {
        isDone = await awaitCondition("the queue settling", timeout: 0.05, recordingIssue: false) {
          answerPreparations()
          return isSettled(mayHaveStarted: optional)
        }.isObserved
      }
      if isDone == false { failure = "after \(event): \(state)" }
      rows = queued
      hasCountdown = playerHasCountdown
    }
    sync.releaseStartSession(with: .failure(CancellationError()))
    for start in starts { await start.value }
    await model.stop()
    return failure
  }

  /// Returns a title that may have started and lost to the listener's choice, so its row may be gone.
  private func apply(_ event: QueueEvent, starts: inout [Task<Void, Never>]) async -> Int? {
    switch event {
    case .start(let title): starts.append(start(title))
    case .add(let title):
      // The menus offer no way to queue what is playing.
      guard rows.contains(title) == false, title != loaded else { break }
      rows.append(title)
      queue.stubRows(queue.rows + [row(title)])
    case .pause:
      if loaded != nil { isPlaying = false }
      player.send(.pause)
    case .play:
      guard let loaded else { break }
      isPlaying = true
      starts.append(request { await $0.play(itemID: Self.name(loaded), episodeID: nil) })
    case .finish(let times):
      guard isPlaying else { break }
      for _ in 0..<times { engine.end() }
      advance(plays: true)
    case .skipPastEnd:
      guard loaded != nil else { break }
      player.send(.skip(by: 500))
      advance(plays: true)
    case .sleepIn:
      guard loaded != nil else { break }
      hasCountdown = true
      player.send(.setSleepTimer(.sixtyMinutes))
    case .sleepThenFinish:
      guard isPlaying else { break }
      hasCountdown = false
      player.send(.setSleepTimer(.endOfItem))
      engine.end()
      advance(plays: false)
    case .finishAndStart(let title):
      guard isPlaying, loaded != title else { break }
      engine.end()
      rows.removeAll { $0 == loaded }
      let next = rows.first
      if next == nil, hasCountdown == true { hasCountdown = nil }
      // Lets the ending get anywhere from nowhere to the next title's preparation.
      for _ in 0..<title { await Task { @MainActor in }.value }
      starts.append(start(title))
      return next == title ? nil : next
    case .oldEnding: engine.endBefore()
    }
    return nil
  }

  private func start(_ title: Int) -> Task<Void, Never> {
    loaded = title
    isPlaying = true
    rows.removeAll { $0 == title }
    return request { await $0.start(itemID: Self.name(title)) }
  }

  private func request(_ ask: @escaping @MainActor (PlaybackModel) async -> Void) -> Task<Void, Never> {
    requests += 1
    return Task {
      await ask(model)
      requests -= 1
    }
  }

  private func advance(plays: Bool) {
    if rows.contains(where: { $0 != loaded }) == false { callsBeforeEnding = queue.calls.count }
    rows.removeAll { $0 == loaded }
    loaded = rows.isEmpty ? nil : rows.removeFirst()
    isPlaying = plays && loaded != nil
    if loaded == nil { hasCountdown = false }
  }

  private func isSettled(mayHaveStarted optional: Int?) -> Bool {
    let isRight =
      requests == 0 && hasSearched && model.loadedItemID == loaded.map(Self.name)
      && model.activeItemID == model.loadedItemID
      && engine.isPlaying == isPlaying && (model.phase == .playing) == isPlaying
      && (hasCountdown ?? playerHasCountdown) == playerHasCountdown && player.sleepTimerTurnOffCount == 0
    return isRight && (queued == rows || (optional != nil && queued == rows.filter { $0 != optional }))
  }

  /// Nothing else shows that an empty Up Next has been looked at: a title added before then plays.
  private var hasSearched: Bool {
    guard let callsBeforeEnding else { return true }
    return queue.calls.dropFirst(callsBeforeEnding).contains(.peekNextLive)
  }

  private var playerHasCountdown: Bool { player.state.sleepTimer.mode != .off }

  private var queued: [Int] { queue.identities.compactMap { Int($0.itemID.dropFirst(5)) } }

  private var state: String {
    "loaded \(model.loadedItemID ?? "nothing") in \(model.phase), sounding \(engine.isPlaying), queued \(queued), "
      + "sleep timer \(player.state.sleepTimer.mode); "
      + "wanted \(loaded.map(Self.name) ?? "nothing"), playing \(isPlaying), queued \(rows), "
      + "countdown \(hasCountdown.map(String.init) ?? "either")"
  }

  private func answerPreparations() {
    let asked = sync.calls.compactMap { call in
      if case .startSession(let itemID, _) = call { itemID } else { nil }
    }
    while answered < asked.count, sync.startSessionGate.parkedCount > 0 {
      sync.releaseNextStartSession(with: .success(Self.prepared(asked[answered])))
      answered += 1
    }
  }

  private static func name(_ title: Int) -> String { "book-\(title)" }

  private func row(_ title: Int) -> ListeningQueueItem {
    defer { nextRow += 1 }
    return ListeningQueueItem(
      id: nextRow, position: rows.count, identity: ListeningIdentity.audiobook(itemID: Self.name(title))!,
      primaryTitle: Self.name(title), secondaryTitle: "", category: .audiobook, isTombstone: false, chapter: nil)
  }

  private static func prepared(_ itemID: String) -> PreparedPlayback {
    PreparedPlayback(
      itemID: itemID, episodeID: nil, startPosition: 0, duration: 100,
      tracks: [
        PreparedPlaybackTrack(
          index: 0, startOffset: 0, duration: 100, url: URL(string: "https://example.test/\(itemID).mp3")!,
          mimeType: "audio/mpeg", title: itemID)
      ],
      chapters: [], source: .streaming)
  }
}

/// Ready as soon as it is loaded, and at the end when told.
@MainActor
private final class QueueEngine: AudioEngine {
  let events: AsyncStream<AudioEngineEvent>
  private let continuation: AsyncStream<AudioEngineEvent>.Continuation
  private var generation = 0
  private(set) var isPlaying = false
  /// A planted fault.
  var losesEndings = false

  init() { (events, continuation) = AsyncStream.makeStream() }

  func end() {
    isPlaying = false
    if losesEndings == false { continuation.yield(.trackFinished(generation: generation)) }
  }

  func endBefore() { continuation.yield(.trackFinished(generation: generation - 1)) }

  func load(track: PlaybackTrack, localOffset: Double, rate: Double, generation: Int, trim: PlayerTrimMap?) {
    self.generation = generation
    continuation.yield(.ready(generation: generation))
  }
  func play() { isPlaying = true }
  func pause() { isPlaying = false }
  func seek(toLocalOffset offset: Double) { continuation.yield(.ready(generation: generation)) }
  func setRate(_ rate: Double) {}
  func setVolume(_ volume: Double) {}
  func setBoundary(atLocalOffset offset: Double?) {}
  func stop() { isPlaying = false }
}

extension SeededGenerator: RandomNumberGenerator {}
