import Testing

@testable import Whirr

/// How Home's overlay placeholder enters and leaves.
@Suite("Home view state transitions")
struct HomeViewStateTransitionTests {

  @Test("the placeholder waits for the filter row's height, so it never lands and then jumps down")
  func placeholderWaitsForFilterRowMeasurement() {
    #expect(HomeViewPresentation.placeholderIsPlaceable(filterRowHeight: 0) == false)
    #expect(HomeViewPresentation.placeholderIsPlaceable(filterRowHeight: 52))
  }

  @Test("the first-load placeholder is shaped like the shelves it stands in for")
  func loadingPlaceholderShelfCount() {
    #expect(HomeViewPresentation.loadingPlaceholderShelfCount >= 2)
  }
}
