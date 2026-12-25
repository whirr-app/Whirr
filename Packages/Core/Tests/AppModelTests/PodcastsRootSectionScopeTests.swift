import Foundation
import Testing

@testable import AppModel

@Suite("Podcasts root section scopes")
struct PodcastsRootSectionScopeTests {
  @Test("the connected scope leads with Up Next, then the podcast shelves in their order")
  func connectedDefaultOrder() {
    let expected: [PodcastsRootSection] = [
      .upNext, .continueListening, .recentlyFinished, .latestEpisodes, .smartLists, .savedForLater,
      .yourShows,
    ]
    #expect(PodcastsRootSectionScope.connected.defaultOrder == expected)
    #expect(PodcastsRootSectionOrder.ordered(in: "") == expected)
    #expect(PodcastsRootSectionOrder.ordered(in: "", scope: .connected) == expected)
  }

  @Test("the podcasts-only scope leads with listening and has six sections but no Up Next")
  func podcastsOnlyDefaultOrder() {
    let expected: [PodcastsRootSection] = [
      .continueListening, .latestEpisodes, .smartLists, .recentlyFinished, .savedForLater, .yourShows,
    ]
    #expect(PodcastsRootSectionScope.podcastsOnly.defaultOrder == expected)
    #expect(PodcastsRootSectionOrder.ordered(in: "", scope: .podcastsOnly) == expected)
  }

  @Test("Saved for Later is in both scopes; Up Next is the connected scope's alone")
  func sharedAndModeOnlySections() {
    #expect(PodcastsRootSectionScope.connected.contains(.savedForLater))
    #expect(PodcastsRootSectionScope.podcastsOnly.contains(.savedForLater))
    #expect(PodcastsRootSectionScope.connected.contains(.upNext))
    #expect(PodcastsRootSectionScope.podcastsOnly.contains(.upNext) == false)
    #expect(PodcastsRootSectionScope.connected.defaultHidden.isEmpty)
  }

  @Test("a connected order stored before Saved for Later gains it last, below the rest")
  func connectedStoredOrderAppendsSavedForLater() {
    let stored = PodcastsRootSectionOrder.stored(PodcastsRootSectionScope.connected.legacyDefaultOrder)
    #expect(
      PodcastsRootSectionOrder.ordered(in: stored)
        == PodcastsRootSectionScope.connected.legacyDefaultOrder + [.savedForLater])
  }

  @Test("the connected legacy order is the order before Saved for Later joined")
  func connectedLegacyOrderIsFrozen() {
    #expect(
      PodcastsRootSectionScope.connected.legacyDefaultOrder
        == [.upNext, .continueListening, .recentlyFinished, .latestEpisodes, .smartLists, .yourShows])
  }

  @Test("sections missing from a stored mode order are appended in the mode's order")
  func modeMissingSectionsAreAppended() {
    #expect(
      PodcastsRootSectionOrder.ordered(in: "yourShows", scope: .podcastsOnly)
        == [.yourShows, .continueListening, .latestEpisodes, .smartLists, .recentlyFinished, .savedForLater])
  }

  @Test("the mode steps and moves within its six sections")
  func modeEditsCoverAllSix() {
    let up = PodcastsRootSectionOrder.stepping(
      "", section: .savedForLater, by: -1, scope: .podcastsOnly)
    #expect(
      PodcastsRootSectionOrder.ordered(in: up, scope: .podcastsOnly)
        == [.continueListening, .latestEpisodes, .smartLists, .savedForLater, .recentlyFinished, .yourShows])
    #expect(
      PodcastsRootSectionOrder.canStep("", section: .yourShows, by: 1, scope: .podcastsOnly)
        == false)
    #expect(
      PodcastsRootSectionOrder.canStep(
        "", section: .continueListening, by: -1, scope: .podcastsOnly) == false)
    #expect(
      PodcastsRootSectionOrder.canStep("", section: .upNext, by: 1, scope: .podcastsOnly) == false)
    let moved = PodcastsRootSectionOrder.moving(
      "", fromOffsets: IndexSet(integer: 5), toOffset: 0, scope: .podcastsOnly)
    #expect(PodcastsRootSectionOrder.ordered(in: moved, scope: .podcastsOnly).first == .yourShows)
  }

  @Test("sections hide independently, and a scope ignores a section it does not have")
  func visibilityIsScoped() {
    let stored = PodcastsRootSectionVisibility.updating(
      "", section: .savedForLater, isVisible: false, scope: .podcastsOnly)
    #expect(stored == "savedForLater")
    #expect(
      PodcastsRootSectionVisibility.isVisible(.savedForLater, in: stored, scope: .podcastsOnly)
        == false)
    #expect(
      PodcastsRootSectionVisibility.isVisible(.latestEpisodes, in: stored, scope: .podcastsOnly))
    #expect(PodcastsRootSectionVisibility.hidden(in: "upNext", scope: .podcastsOnly).isEmpty)
    #expect(PodcastsRootSectionVisibility.hidden(in: "upNext") == [.upNext])
  }

  @Test("each scope has its own pair of keys, and the connected pair is unchanged")
  func storageKeys() {
    #expect(PodcastsRootSectionScope.connected.orderStorageKey == "podcasts.sectionOrder")
    #expect(PodcastsRootSectionScope.connected.visibilityStorageKey == "podcasts.hiddenSections")
    #expect(PodcastsRootSectionScope.podcastsOnly.orderStorageKey == "podcastsOnly.sectionOrder")
    #expect(
      PodcastsRootSectionScope.podcastsOnly.visibilityStorageKey
        == "podcastsOnly.sectionVisibility")
    #expect(
      PodcastsRootSectionOrder.storageKey == PodcastsRootSectionScope.connected.orderStorageKey)
    #expect(
      PodcastsRootSectionVisibility.storageKey
        == PodcastsRootSectionScope.connected.visibilityStorageKey)
  }

  /// Connected Home puts it straight after Continue Listening; the podcasts-only Home keeps it
  /// below everything it shows by default, ahead of the collection previews it hides.
  @Test func recentlyFinishedDefaultPositionInEachScope() {
    let connected = PodcastsRootSectionScope.connected.defaultOrder.map(\.rawValue)
    #expect(
      connected.drop(while: { $0 != "continueListening" }).dropFirst().first == "recentlyFinished")
    let standalone = PodcastsRootSectionScope.podcastsOnly
    let shownByDefault = standalone.defaultOrder.filter {
      standalone.defaultHidden.contains($0) == false
    }
    #expect(shownByDefault.last == .recentlyFinished)
    #expect(standalone.defaultHidden.contains(.recentlyFinished) == false)
  }
}
