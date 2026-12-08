import AdSkip
import Foundation
import ReaderCore
import Synchronization
import TestSupport
import Testing

@testable import AppModel

/// The player as read-along sees it, scripted. `tick()` is one playhead tick.
@MainActor
final class FakeReadAlongPlayback: ReadAlongPlayback {
  var loaded: LookBackSource?
  var currentTime: Double = 0
  var playing = true
  var currentRate = 1.0
  private var continuation: AsyncStream<Void>.Continuation?

  init(source: LookBackSource?) {
    loaded = source
  }

  func source(itemID: String) -> LookBackSource? {
    loaded?.itemID == itemID ? loaded : nil
  }

  func playhead(itemID: String) -> Double? {
    source(itemID: itemID) == nil ? nil : currentTime
  }

  func isPlaying(itemID: String) -> Bool { source(itemID: itemID) != nil && playing }

  func rate(itemID: String) -> Double { currentRate }

  func changes() -> AsyncStream<Void> {
    continuation?.finish()
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    self.continuation = continuation
    return stream
  }

  func tick() {
    continuation?.yield()
  }
}

/// Transcripts yielded and resumed, in order.
final class ReadAlongTranscriptLog: Sendable {
  private let entries = Mutex<[String]>([])
  func append(_ entry: String) { entries.withLock { $0.append(entry) } }
  var all: [String] { entries.withLock { $0 } }
}

/// A read-along model on `PickUpScenario`'s book: word `w` is spoken at `w × 0.4` s, and element
/// `eN` holds words `60N..<60N+60`. Elements 4 and 5 split into two 30-word sentences each.
@MainActor
struct ReadAlongHarness {
  let scenario: PickUpScenario
  let model: ReadAlongModel
  let renderer: FakeEPUBRendering
  let playback: FakeReadAlongPlayback
  let transcriber: LookBackCoordinatorTests.ScriptedTranscriber
  let log: ReadAlongTranscriptLog

  init(
    scenario: PickUpScenario = PickUpScenario(),
    words: [String]? = nil,
    playhead: Double = 100,
    isTooHot: @escaping @Sendable () -> Bool = { false },
    transcriber: LookBackCoordinatorTests.ScriptedTranscriber? = nil
  ) {
    self.scenario = scenario
    let renderer = FakeEPUBRendering()
    for element in [4, 5] {
      let words = scenario.book.words[(element * 60)..<(element * 60 + 60)]
      renderer.readAlongSentences["e\(element)"] = [
        BookTextSentence(id: "e\(element).s0", text: words.prefix(30).joined(separator: " ")),
        BookTextSentence(id: "e\(element).s1", text: words.suffix(30).joined(separator: " ")),
      ]
    }
    let playback = FakeReadAlongPlayback(source: scenario.source)
    playback.currentTime = playhead
    let transcriber = transcriber ?? narrating(scenario, words: words)
    let log = ReadAlongTranscriptLog()
    let coordinator = ReadAlongCoordinator(
      dependencies: .init(
        gate: TranscriberGate(), transcriber: transcriber,
        yieldTranscripts: { log.append("yield") }, resumeTranscripts: { log.append("resume") },
        isTooHot: isTooHot))
    model = ReadAlongModel(
      itemID: scenario.source.itemID, text: scenario.book.text, renderer: renderer,
      dependencies: ReadAlongDependencies(coordinator: coordinator, playback: playback))
    self.renderer = renderer
    self.playback = playback
    self.transcriber = transcriber
    self.log = log
  }

  /// Ticks the playhead until `condition` holds.
  @discardableResult
  func tick(
    until condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
  ) async -> Bool {
    await waitUntil(sourceLocation: sourceLocation) {
      playback.tick()
      return condition()
    }
  }

  /// Starts following and waits for the first window to land.
  func following(sourceLocation: SourceLocation = #_sourceLocation) async {
    model.follow()
    await tick(until: { model.status == .following }, sourceLocation: sourceLocation)
  }

  /// Ticks until the windows asked for and the status stop changing, for asserting that
  /// something does not happen.
  func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
    await awaitQuiescence("read-along settled", sourceLocation: sourceLocation) {
      playback.tick()
      return "\(transcriber.windows.count) \(String(describing: model.status))"
    }
  }
}
