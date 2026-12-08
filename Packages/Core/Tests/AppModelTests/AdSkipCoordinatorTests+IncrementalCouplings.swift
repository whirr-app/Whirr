import AdSkip
import Foundation
import Persistence
import Testing

@testable import AppModel

/// Incremental replans against the plan facts beyond stage-1 windows: cross-show alignments,
/// which a vetoed candidate needs, and sub-floor stings, which ask for stage-2 windows. Each must
/// be carried through an arrival that cannot change it, and settle as full replans do.
extension AdSkipCoordinatorTests {

  /// a and b (rss:1) and c (rss:2) carry a promo the classifier vetoes, so only c's alignment can
  /// serve it; u0 and u1 share nothing.
  func crossShowLibrary(_ harness: Harness) -> [AdSkipLocalEpisode] {
    vetoingPromos(harness)
    return [
      harness.episode("a", transcript: Self.withPromo("a"), show: "rss:1"),
      harness.episode("b", transcript: Self.withPromo("b"), show: "rss:1"),
      harness.episode("c", transcript: Self.withPromo("c"), show: "rss:2"),
      harness.episode("u0", transcript: Self.transcript(Self.programme("u0", count: 160))),
      harness.episode("u1", transcript: Self.transcript(Self.programme("u1", count: 160))),
    ]
  }

  @Test func crossShowAlignmentsSettleAsFullReplansDo() async throws {
    let library = { (harness: Harness) in self.crossShowLibrary(harness) }
    // The other show arriving last, then first, each followed by unrelated arrivals.
    for order in [[0, 3, 1, 4, 2], [2, 0, 3, 1, 4]] {
      var present: [Int] = []
      let steps = order.map { index -> Step in
        present.append(index)
        return .present(present)
      }
      let queries = try await Self.expectIncrementalMatchesFull(library, steps)
      #expect(queries.incremental < queries.full, "\(order)")
    }

    // Not vacuous: the promo is served only through c's alignment.
    let harness = try Harness()
    await harness.run(library(harness))
    #expect(try await harness.ranges("a").count == 1)
    #expect(try await harness.ranges("c", show: "rss:2").count == 1)
  }

  /// `segmentLibrary`'s sting asks for stage-2 windows; an unrelated arrival keeps both stung
  /// episodes' plans, and they settle and transcribe as full replans do.
  @Test func aStingIsCarriedThroughAnUnrelatedArrival() async throws {
    let library = { (harness: Harness) in
      self.segmentLibrary(harness) + [
        harness.episode("u", transcript: Self.transcript(Self.programme("u", count: 160)))
      ]
    }
    let queries = try await Self.expectIncrementalMatchesFull(
      library, [.present([0, 1]), .present([0, 1, 2])])
    #expect(queries.incremental < queries.full)

    // Not vacuous: the sting's segment is served.
    let harness = try Harness()
    await harness.run(library(harness))
    #expect(try await harness.ranges("a").count == 1)
  }
}
