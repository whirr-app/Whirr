import Foundation
import Persistence
import PlayerCore
import Testing

@testable import AppModel

@Suite struct ListeningTraceSamplerTests {

  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  private static func input(
    _ phase: PlayerPhase = .playing, at seconds: TimeInterval, position: Double,
    delta: Double = 1, rate: Double = 1, item: String = "book-1", episode: String? = nil,
    sleepTimerExpired: Bool = false
  ) -> ListeningTraceSampler.Input {
    ListeningTraceSampler.Input(
      itemID: item, episodeID: episode, phase: phase, position: position, listenedDelta: delta,
      sleepTimerExpired: sleepTimerExpired, rate: rate, now: t0.addingTimeInterval(seconds))
  }

  /// Plays `from...to` clock seconds at 1×, a tick every 2 s, starting at `position`.
  private static func play(
    _ sampler: inout ListeningTraceSampler, from: Int, to: Int, position: Double, rate: Double = 1
  ) -> [ListeningTraceSample] {
    stride(from: from, through: to, by: 2).flatMap { second in
      sampler.ingest(
        input(
          at: TimeInterval(second), position: position + Double(second - from) * rate, delta: 2,
          rate: rate)
      ).samples
    }
  }

  @Test func samplesEveryFifteenSecondsOfClockTime() {
    var sampler = ListeningTraceSampler()
    let samples = Self.play(&sampler, from: 0, to: 60, position: 100)

    #expect(
      samples.map(\.recordedAt.timeIntervalSince1970) == [0, 16, 32, 48].map { Self.t0.timeIntervalSince1970 + $0 })
    #expect(Set(samples.map(\.runId)).count == 1)
    #expect(samples.allSatisfy { $0.closing == nil })
  }

  @Test func aSeekBreaksTheRunAndTheNextTickOpensANewOne() {
    var sampler = ListeningTraceSampler()
    let first = Self.play(&sampler, from: 0, to: 20, position: 100)
    let seek = sampler.ingest(Self.input(.seeking, at: 21, position: 500, delta: 0))
    let second = Self.play(&sampler, from: 22, to: 24, position: 500)

    #expect(seek.samples.count == 1)
    #expect(seek.samples[0].closing == .break)
    #expect(seek.samples[0].position == 120)
    #expect(seek.samples[0].runId == first[0].runId)
    #expect(seek.stretchEnd == nil)
    #expect(second.first?.position == 500)
    #expect(second.first?.runId != first[0].runId)
  }

  @Test func aPlayingTickWithNoCreditedListeningBreaksTheRun() {
    var sampler = ListeningTraceSampler()
    _ = Self.play(&sampler, from: 0, to: 10, position: 100)
    let jump = sampler.ingest(Self.input(at: 12, position: 900, delta: 0))

    #expect(jump.samples.map(\.closing) == [.break])
    #expect(jump.stretchEnd == nil)
  }

  @Test func aRateChangeBreaksTheRunAndRestartsItAtOnce() {
    var sampler = ListeningTraceSampler()
    let first = Self.play(&sampler, from: 0, to: 10, position: 100)
    let changed = sampler.ingest(Self.input(at: 12, position: 112, delta: 2, rate: 1.5))

    #expect(changed.samples.map(\.closing) == [.break, nil])
    #expect(changed.samples[0].runId == first[0].runId)
    #expect(changed.samples[1].runId != first[0].runId)
    #expect(changed.samples[1].position == 112)
  }

  @Test func aTrimSilencesCutWithCreditedListeningDoesNotBreak() {
    var sampler = ListeningTraceSampler()
    _ = Self.play(&sampler, from: 0, to: 10, position: 100)
    // The reducer credits a tick that crossed a cut, so the position leaps but the delta stays.
    let cut = sampler.ingest(Self.input(at: 12, position: 125, delta: 2))

    #expect(cut.samples.isEmpty)
  }

  @Test(arguments: [PlayerPhase.paused, .ended, .idle, .failed(AudioEngineFailure(isRecoverable: false, message: "x"))])
  func aStopPhaseClosesTheRunAndEndsTheStretch(_ phase: PlayerPhase) {
    var sampler = ListeningTraceSampler()
    let first = Self.play(&sampler, from: 0, to: 20, position: 100)
    let stop = sampler.ingest(Self.input(phase, at: 21, position: 121, delta: 0))

    #expect(stop.samples.count == 1)
    #expect(stop.samples[0].closing == .stop)
    #expect(stop.samples[0].runId == first[0].runId)
    #expect(stop.samples[0].position == 121)
    #expect(stop.stretchEnd?.itemID == "book-1")
    #expect(stop.stretchEnd?.playedSeconds == 22)
  }

  @Test func aSleepTimerExpiryStops() {
    var sampler = ListeningTraceSampler()
    _ = Self.play(&sampler, from: 0, to: 10, position: 100)
    let expiry = sampler.ingest(
      Self.input(.paused, at: 11, position: 111, delta: 0, sleepTimerExpired: true))

    #expect(expiry.samples.map(\.closing) == [.stop])
    #expect(expiry.stretchEnd != nil)
  }

  @Test func anItemChangeStopsTheOldItemWhereItWasLastHeard() {
    var sampler = ListeningTraceSampler()
    _ = Self.play(&sampler, from: 0, to: 10, position: 100)
    let change = sampler.ingest(Self.input(at: 30, position: 5, delta: 2, item: "book-2"))

    #expect(change.samples.count == 2)
    #expect(change.samples[0].itemID == "book-1")
    #expect(change.samples[0].closing == .stop)
    #expect(change.samples[0].position == 110)
    #expect(change.samples[0].recordedAt == Self.t0.addingTimeInterval(10))
    #expect(change.samples[1].itemID == "book-2")
    #expect(change.stretchEnd?.itemID == "book-1")
  }

  @Test(arguments: [PlayerPhase.buffering, .stalled, .ready, .preparing])
  func waitingPhasesNeitherBreakNorStop(_ phase: PlayerPhase) {
    var sampler = ListeningTraceSampler()
    let first = Self.play(&sampler, from: 0, to: 10, position: 100)
    let wait = sampler.ingest(Self.input(phase, at: 12, position: 110, delta: 0))
    let resumed = Self.play(&sampler, from: 40, to: 40, position: 110)

    #expect(wait.samples.isEmpty)
    #expect(wait.stretchEnd == nil)
    #expect(resumed.map(\.runId) == [first[0].runId])
    #expect(resumed.first?.closing == nil)
  }

  @Test func stretchesCountListeningAcrossBreaks() {
    var sampler = ListeningTraceSampler()
    _ = Self.play(&sampler, from: 0, to: 10, position: 100)
    _ = sampler.ingest(Self.input(.seeking, at: 11, position: 400, delta: 0))
    _ = Self.play(&sampler, from: 12, to: 20, position: 400)
    let stop = sampler.ingest(Self.input(.paused, at: 21, position: 409, delta: 0))

    #expect(stop.stretchEnd?.playedSeconds == 22)
  }

  @Test func aStopAfterABreakRecordsAOneSampleStoppedRun() {
    var sampler = ListeningTraceSampler()
    let first = Self.play(&sampler, from: 0, to: 10, position: 100)
    _ = sampler.ingest(Self.input(.seeking, at: 11, position: 400, delta: 0))
    let stop = sampler.ingest(Self.input(.paused, at: 12, position: 400, delta: 0))

    #expect(stop.samples.map(\.closing) == [.stop])
    #expect(stop.samples[0].runId != first[0].runId)
    #expect(stop.stretchEnd != nil)
  }

  @Test func episodesAreIgnored() {
    var sampler = ListeningTraceSampler()
    let step = sampler.ingest(Self.input(at: 0, position: 1, episode: "episode-1"))

    #expect(step.samples.isEmpty)
    #expect(step.stretchEnd == nil)
  }

  @Test func aPauseWithNothingPlayingWritesNothing() {
    var sampler = ListeningTraceSampler()
    let step = sampler.ingest(Self.input(.paused, at: 0, position: 1, delta: 0))

    #expect(step.samples.isEmpty)
    #expect(step.stretchEnd == nil)
  }

  @Test func resetForgetsTheOpenRunWithoutWriting() {
    var sampler = ListeningTraceSampler()
    _ = Self.play(&sampler, from: 0, to: 10, position: 100)
    sampler.reset()
    let stop = sampler.ingest(Self.input(.paused, at: 11, position: 111, delta: 0))

    #expect(stop.samples.isEmpty)
    #expect(stop.stretchEnd == nil)
  }

  @Test func runIdsKeepIncreasingWithinOneMillisecond() {
    var sampler = ListeningTraceSampler()
    let a = sampler.ingest(Self.input(at: 0, position: 1, delta: 1))
    _ = sampler.ingest(Self.input(.seeking, at: 0, position: 50, delta: 0))
    let b = sampler.ingest(Self.input(at: 0, position: 50, delta: 1))

    #expect(b.samples[0].runId > a.samples[0].runId)
  }
}
