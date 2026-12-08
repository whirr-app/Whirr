import Foundation
import Testing

@testable import Whirr

/// Read Along's thermal threshold: it follows for an hour, so it stops at serious, a
/// step before Look Back's critical.
@MainActor
@Suite struct ReadAlongCompositionTests {
  @Test func followingStopsFromSeriousThermalStateUp() {
    #expect(ReadAlongComposition.isTooHot(.nominal) == false)
    #expect(ReadAlongComposition.isTooHot(.fair) == false)
    #expect(ReadAlongComposition.isTooHot(.serious))
    #expect(ReadAlongComposition.isTooHot(.critical))
  }
}
