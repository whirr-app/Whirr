import Testing

@testable import ReaderCore

/// The freshness guard's tolerance: half the resource's span, between two and five points.
@Suite struct ServerLocationFreshnessTests {
  @Test func aShortResourceGetsTheTwoPointFloor() {
    #expect(ServerLocationFreshness.tolerance(resourceSpan: 0.01) == 0.02)
    #expect(ServerLocationFreshness.accepts(resolved: 0.30, resourceSpan: 0.01, fraction: 0.319))
    #expect(
      ServerLocationFreshness.accepts(resolved: 0.30, resourceSpan: 0.01, fraction: 0.321) == false)
  }

  @Test func aMediumResourceGetsHalfItsSpan() {
    #expect(ServerLocationFreshness.tolerance(resourceSpan: 0.08) == 0.04)
    #expect(ServerLocationFreshness.accepts(resolved: 0.30, resourceSpan: 0.08, fraction: 0.339))
    #expect(
      ServerLocationFreshness.accepts(resolved: 0.30, resourceSpan: 0.08, fraction: 0.341) == false)
  }

  @Test func aLongResourceIsCappedAtFivePoints() {
    #expect(ServerLocationFreshness.tolerance(resourceSpan: 0.4) == 0.05)
    #expect(ServerLocationFreshness.accepts(resolved: 0.30, resourceSpan: 0.4, fraction: 0.251))
    #expect(
      ServerLocationFreshness.accepts(resolved: 0.30, resourceSpan: 0.4, fraction: 0.249) == false)
  }

  @Test func withoutAFractionTheCFIIsAccepted() {
    #expect(ServerLocationFreshness.accepts(resolved: 0.9, resourceSpan: 0.01, fraction: nil))
  }

  @Test func aNegativeSpanIsTreatedAsNone() {
    #expect(ServerLocationFreshness.tolerance(resourceSpan: -1) == 0.02)
  }
}
