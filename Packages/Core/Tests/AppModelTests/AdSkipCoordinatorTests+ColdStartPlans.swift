import AdSkip
import Foundation
import Persistence
import Testing

@testable import AppModel

/// The first arrival in a new process: the plans stored under the library it changes are taken
/// before its decode, so its replan carries them as a warm process's would, instead of querying
/// every episode.
extension AdSkipCoordinatorTests {

  /// Settles `mixedLibrary`, restarts on the same stores, and returns the restarted harness with
  /// its own copy of the library.
  func restartedMixedLibrary(
    measurement: RecordingMeasurement, incremental: Bool = true
  ) async throws -> (Harness, [AdSkipLocalEpisode]) {
    let first = try Harness(measurement: measurement, incremental: incremental)
    await first.run(Self.mixedLibrary(first))
    await first.coordinator.stop()
    let harness = try Harness(reusing: first, measurement: measurement, incremental: incremental)
    return (harness, Self.mixedLibrary(harness))
  }

  @Test func afterARestartAnArrivalSharingNoAudioQueriesOnlyItself() async throws {
    let measurement = RecordingMeasurement()
    let (harness, library) = try await restartedMixedLibrary(measurement: measurement)
    measurement.reset()

    await harness.run(
      library + [harness.episode("n", transcript: Self.transcript(Self.programme("n", count: 160)))])

    #expect(measurement.queries == 1)
    #expect(measurement.pairChecks == 6)
    let warm = try await arrivalCost(incremental: true) { harness in
      harness.episode("n", transcript: Self.transcript(Self.programme("n", count: 160)))
    }
    #expect(try await Self.outcome(of: harness) == warm.outcome)
  }

  /// Under full replans a restart changes nothing: every episode is queried.
  @Test func afterARestartFullReplansStillQueryEveryEpisode() async throws {
    let measurement = RecordingMeasurement()
    let (harness, library) = try await restartedMixedLibrary(
      measurement: measurement, incremental: false)
    measurement.reset()

    await harness.run(
      library + [harness.episode("n", transcript: Self.transcript(Self.programme("n", count: 160)))])

    #expect(measurement.queries == 7)
    #expect(measurement.pairChecks == 0)
  }

  /// A link changed while the process was down re-keys the library, so nothing is stored under
  /// its key and the arrival replans in full, as a warm link change does.
  @Test func afterARestartWithALinkChangeTheArrivalReplansInFull() async throws {
    let measurement = RecordingMeasurement()
    var (harness, library) = try await restartedMixedLibrary(measurement: measurement)
    library[4] = harness.episode(
      "z1", transcript: Self.transcript(Self.programme("z1") + Self.zedAd + Self.programme("z1x")),
      linked: [Harness.identity("z0")])
    measurement.reset()

    await harness.run(
      library + [harness.episode("n", transcript: Self.transcript(Self.programme("n", count: 160)))])

    #expect(measurement.queries == 7)
    #expect(measurement.pairChecks == 0)
  }

  /// A restart before every arrival: each settles as full replans do, and the stored plans save
  /// queries.
  @Test func incrementalReplansSettleAsFullOnesWithARestartBeforeEveryArrival() async throws {
    var present: [Int] = []
    let steps = (0..<6).map { index -> Step in
      present.append(index)
      return .present(present)
    }
    let queries = try await Self.expectIncrementalMatchesFull(
      Self.mixedLibrary, steps, restartBefore: Set(1..<6))
    #expect(queries.incremental < queries.full)
  }
}
