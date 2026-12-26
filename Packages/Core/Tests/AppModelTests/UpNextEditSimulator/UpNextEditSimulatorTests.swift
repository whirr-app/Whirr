import Foundation
import Persistence
import Testing

@testable import AppModel

/// Random editing of Up Next over the real `ListeningQueueStore` and `ListeningQueueModel`, with the
/// database closed and opened again partway. After
/// each edit the store, the screen, the next title and the list Download Up Next works from all
/// agree with a plain list of what was asked for.
///
/// An ordinary run keeps to a few seeds, two written histories and one planted fault.
/// `WHIRR_UP_NEXT_SIM_SEEDS=1-1000` runs those seeds instead, checks that they reach everything a
/// history can, and plants every fault.
@MainActor
@Suite(.timeLimit(.minutes(10)))
struct UpNextEditSimulatorTests {
  @Test func upNextHoldsWhatWasAskedFor() async throws {
    var reached: Set<String> = []
    for seed in Self.hunt ?? 1...4 {
      let run = try await Self.run(seed: seed)
      reached.formUnion(run.reached)
      if let failure = run.failure { Issue.record("seed \(seed): \(failure)") }
    }
    guard Self.hunt != nil else { return }
    // A history that stops reaching one of these tests less than it says.
    #expect(UpNextEditSimulation.reachable.subtracting(reached).isEmpty)
  }

  /// A book asked for by the chapter, then whole, then by the chapter again, across a relaunch.
  @Test func aBookIsQueuedWholeOrByTheChapter() async throws {
    try await Self.expectNoFailure([
      .add(0, chapter: 1), .add(4, chapter: nil), .add(0, chapter: 0), .add(2, chapter: nil), .remove(row: 0),
      .relaunch, .add(0, chapter: nil), .move(row: 1, to: 0), .playNext(0, chapter: 2), .playNextTogether([5, 0]),
      .start(row: 0, returning: 4), .relaunch,
    ])
  }

  /// A Clear is undone once, exactly, and not after another edit, too long or a relaunch.
  @Test func aClearIsUndoneExactlyOrNotAtAll() async throws {
    let fill: [UpNextEdit] = [
      .add(0, chapter: 1), .add(4, chapter: nil), .add(0, chapter: 2), .add(2, chapter: nil), .removeDownload(0),
      .withdraw(2),
    ]
    try await Self.expectNoFailure(
      fill + [
        .clear, .undo, .undo, .clear, .add(5, chapter: nil), .undo, .add(1, chapter: 1), .clear,
        .playNext(1, chapter: 0),
        .undo, .clear, .wait, .undo, .add(6, chapter: nil), .clear, .relaunch, .undo,
      ])
  }

  @Test(arguments: hunt == nil ? [.moveOffByOne] : FaultyQueue.Fault.allCases)
  func aPlantedFaultIsCaught(_ fault: FaultyQueue.Fault) async throws {
    for seed in 1...100 as ClosedRange<UInt64> {
      let run = try await Self.run(seed: seed) { FaultyQueue(store: $0, fault: fault) }
      guard run.failure == nil else {
        #expect(try await Self.run(seed: seed).failure == nil, "the history is sound without the fault")
        return
      }
    }
    Issue.record("no seed caught \(fault)")
  }

  private static func expectNoFailure(_ edits: [UpNextEdit]) async throws {
    let failure = try await UpNextEditSimulation().run(edits)
    #expect(failure == nil)
  }

  private static func run(
    seed: UInt64, fault: @escaping UpNextEditSimulation.Fault = { $0 }
  ) async throws -> (failure: String?, reached: Set<String>) {
    var random = SeededGenerator(seed: seed)
    let edits = (0..<40).map { _ in UpNextEdit.random(using: &random) }
    let simulation = try await UpNextEditSimulation(fault: fault)
    let failure = try await simulation.run(edits)
    return (failure.map { "\($0)\n\(edits)" }, simulation.reached)
  }

  nonisolated private static let hunt: ClosedRange<UInt64>? = {
    let bounds = (ProcessInfo.processInfo.environment["WHIRR_UP_NEXT_SIM_SEEDS"] ?? "").split(separator: "-")
      .compactMap { UInt64($0) }
    return bounds.count == 2 && bounds[0] <= bounds[1] ? bounds[0]...bounds[1] : nil
  }()
}
