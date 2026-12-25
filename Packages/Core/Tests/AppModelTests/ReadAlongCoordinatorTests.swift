import AdSkip
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AppModel

/// `ReadAlongCoordinator`: transcripts yielded once for the whole time following, the gate taken
/// one burst at a time, and a clean release however a burst ends.
@Suite struct ReadAlongCoordinatorTests {
  private typealias ScriptedTranscriber = LookBackCoordinatorTests.ScriptedTranscriber
  private typealias BlockingTranscriber = TranscriberGateTests.BlockingTranscriber

  private final class Log: Sendable {
    private let entries = Mutex<[String]>([])
    func append(_ entry: String) { entries.withLock { $0.append(entry) } }
    var all: [String] { entries.withLock { $0 } }
  }

  private final class Reports: Sendable {
    private let entries = Mutex<[ReadAlongBurstReport]>([])
    func append(_ report: ReadAlongBurstReport) { entries.withLock { $0.append(report) } }
    var all: [ReadAlongBurstReport] { entries.withLock { $0 } }
  }

  private func segment(
    _ name: String, _ start: Double, _ end: Double, offset: Double = 0
  ) -> LookBackSegment {
    LookBackSegment(
      audio: .file(URL(fileURLWithPath: "/\(name)")), localWindow: TimeSpan(start: start, end: end),
      startOffset: offset)
  }

  private func coordinator(
    _ gate: TranscriberGate, _ transcriber: any EpisodeTranscribing, log: Log = Log(),
    reports: Reports = Reports(), isTooHot: @escaping @Sendable () -> Bool = { false }
  ) -> ReadAlongCoordinator {
    ReadAlongCoordinator(
      dependencies: .init(
        gate: gate, transcriber: transcriber,
        yieldTranscripts: { log.append("yield") }, resumeTranscripts: { log.append("resume") },
        isTooHot: isTooHot, report: { reports.append($0) }))
  }

  private func eventually(
    sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
  ) async {
    _ = await awaitCondition("condition", sourceLocation: sourceLocation, until: condition)
  }

  @Test func transcriptsAreYieldedOnceAndResumedOnceHoweverOftenItStartsAndStops() async {
    let log = Log()
    let coordinator = coordinator(TranscriberGate(), ScriptedTranscriber { _, _ in [] }, log: log)

    await coordinator.start()
    await coordinator.start()
    await coordinator.stop()
    await coordinator.stop()

    #expect(log.all == ["yield", "resume"])
  }

  @Test func stoppingWithoutStartingResumesNothing() async {
    let log = Log()
    let coordinator = coordinator(TranscriberGate(), ScriptedTranscriber { _, _ in [] }, log: log)

    await coordinator.stop()

    #expect(log.all.isEmpty)
  }

  @Test func anAdSkipCallRunsBetweenTwoBursts() async throws {
    let gate = TranscriberGate()
    let log = Log()
    let adSkip = Mutex<Task<Void, any Error>?>(nil)
    let transcriber = ScriptedTranscriber { _, window in
      log.append("burst \(Int(window.start))")
      if window.start == 0 {
        let task = Task {
          try await gate.acquire(for: .adSkip)
          log.append("adSkip")
          await gate.release()
        }
        adSkip.withLock { $0 = task }
        _ = await awaitCondition("ad skip queued", until: { await gate.waitingCount == 1 })
      }
      return []
    }
    let coordinator = coordinator(gate, transcriber, log: log)

    _ = try await coordinator.transcribe([segment("a", 0, 300)])
    try await adSkip.withLock { $0 }?.value
    _ = try await coordinator.transcribe([segment("a", 300, 600)])

    #expect(log.all == ["burst 0", "adSkip", "burst 300"])
    #expect(await gate.isHeldForTesting == false)
  }

  @Test func aCancelledBurstReleasesTheGate() async throws {
    let gate = TranscriberGate()
    let transcriber = BlockingTranscriber()
    let coordinator = coordinator(gate, transcriber)
    let burst = Task { try await coordinator.transcribe([segment("a", 0, 60)]) }
    await transcriber.waitUntilStarted("a")

    burst.cancel()
    await transcriber.finish("a")

    await #expect(throws: CancellationError.self) { try await burst.value }
    #expect(await gate.isHeldForTesting == false)
  }

  @Test func lookBackQueuedBehindABurstGoesNext() async throws {
    let gate = TranscriberGate()
    let transcriber = BlockingTranscriber()
    let coordinator = coordinator(gate, transcriber)
    let order = Mutex<[String]>([])
    let burst = Task { try await coordinator.transcribe([segment("a", 0, 60)]) }
    await transcriber.waitUntilStarted("a")
    let session = Task {
      try await gate.acquire(for: .session)
      order.withLock { $0.append("session") }
      await gate.release()
    }
    await eventually { await gate.waitingCount == 1 }
    let lookBack = Task {
      try await gate.acquire(for: .lookBack)
      order.withLock { $0.append("lookBack") }
      await gate.release()
    }
    await eventually { await gate.waitingCount == 2 }

    await transcriber.finish("a")
    _ = try await burst.value
    try await session.value
    try await lookBack.value

    #expect(order.withLock { $0 } == ["lookBack", "session"])
  }

  @Test func aHotDeviceStopsTheBurstBeforeItTakesTheGate() async throws {
    let gate = TranscriberGate()
    let transcriber = ScriptedTranscriber { _, _ in [] }
    let coordinator = coordinator(gate, transcriber, isTooHot: { true })

    await #expect(throws: ReadAlongTooHot.self) {
      try await coordinator.transcribe([segment("a", 0, 60)])
    }
    #expect(transcriber.windows.isEmpty)
    #expect(await gate.isHeldForTesting == false)
  }

  @Test func eachBurstReportsItsAudioAndNothingOfItsWords() async throws {
    let reports = Reports()
    let transcriber = ScriptedTranscriber { _, window in
      [TranscriptWord(text: "secret", start: window.start + 1, end: window.start + 2)]
    }
    let coordinator = coordinator(TranscriberGate(), transcriber, reports: reports)

    let words = try await coordinator.transcribe([segment("a", 0, 200), segment("b", 0, 100, offset: 200)])

    #expect(words.count == 2)
    let report = try #require(reports.all.first)
    #expect(reports.all.count == 1)
    #expect(report.audioSeconds == 300)
    #expect(report.recognitionSeconds >= 0)
    #expect(report.waitSeconds >= 0)
  }
}
