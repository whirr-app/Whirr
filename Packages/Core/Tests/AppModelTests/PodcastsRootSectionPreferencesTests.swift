import Foundation
import Testing

@testable import AppModel

@Suite("Podcasts root section preferences")
struct PodcastsRootSectionPreferencesTests {
  private func resolve(
    order: String?, hidden: String?, scope: PodcastsRootSectionScope = .podcastsOnly
  ) -> PodcastsRootSectionPreferences {
    PodcastsRootSectionPreferences.resolve(storedOrder: order, storedHidden: hidden, scope: scope)
  }

  @Test("with nothing stored, the mode leads with listening and hides both collection previews")
  func freshDefaults() {
    let preferences = resolve(order: nil, hidden: nil)
    #expect(preferences.order == PodcastsRootSectionScope.podcastsOnly.defaultOrder)
    #expect(preferences.hidden == [.savedForLater, .yourShows])
    #expect(
      preferences.visibleSections
        == [.continueListening, .latestEpisodes, .smartLists, .recentlyFinished])
  }

  @Test("a stored empty hidden list shows everything, unlike an absent one")
  func explicitlyEmptyHiddenShowsAll() {
    let preferences = resolve(order: nil, hidden: "")
    #expect(preferences.hidden.isEmpty)
    #expect(preferences.visibleSections.count == 6)
  }

  @Test("a visibility-only choice keeps the order the listener saw before the defaults changed")
  func visibilityOnlyKeepsLegacyOrder() {
    let preferences = resolve(order: nil, hidden: "smartLists")
    // Recently Finished arrived after this order was stored, so it joins below everything else.
    #expect(
      preferences.order
        == PodcastsRootSectionScope.podcastsOnly.legacyDefaultOrder + [.recentlyFinished])
    #expect(preferences.hidden == [.smartLists])
  }

  @Test("an order-only choice keeps that order and hides nothing")
  func orderOnlyHidesNothing() {
    let preferences = resolve(order: "yourShows,smartLists", hidden: nil)
    #expect(preferences.order.prefix(2) == [.yourShows, .smartLists])
    #expect(preferences.hidden.isEmpty)
  }

  @Test("both stored values are used exactly")
  func bothStored() {
    let preferences = resolve(order: "smartLists", hidden: "latestEpisodes")
    #expect(preferences.order.first == .smartLists)
    #expect(preferences.hidden == [.latestEpisodes])
  }

  @Test("a first drag persists both values, so a default-hidden preview stays hidden")
  func firstMovePersistsBoth() {
    let moved = resolve(order: nil, hidden: nil)
      .moving(
        fromOffsets: IndexSet(
          integer: PodcastsRootSectionScope.podcastsOnly.defaultOrder.firstIndex(of: .yourShows)!),
        toOffset: 0)
    #expect(moved.order.first == .yourShows)
    let reread = resolve(order: moved.storedOrder, hidden: moved.storedHidden)
    #expect(reread == moved)
    #expect(reread.isVisible(.yourShows) == false)
  }

  @Test("a first toggle persists both values, so a visibility-only upgrader's order holds")
  func firstToggleKeepsOrder() {
    let before = resolve(order: nil, hidden: "smartLists")
    let toggled = before.setting(.smartLists, isVisible: true)
    let reread = resolve(order: toggled.storedOrder, hidden: toggled.storedHidden)
    #expect(reread.order == before.order)
    #expect(reread.hidden.isEmpty)
    #expect(toggled.storedHidden == "")
  }

  @Test("stepping and its guard read the effective order, not the stored string")
  func steppingUsesEffectiveOrder() {
    let fresh = resolve(order: nil, hidden: nil)
    #expect(fresh.canStep(.continueListening, by: -1) == false)
    #expect(fresh.canStep(.yourShows, by: 1) == false)
    let stepped = fresh.stepping(.smartLists, by: -1)
    #expect(stepped.order.prefix(3) == [.continueListening, .smartLists, .latestEpisodes])
    #expect(stepped.hidden == fresh.hidden)
  }

  @Test("the connected scope hides nothing by default, whatever is stored")
  func connectedHidesNothingByDefault() {
    for (order, hidden) in [(nil, nil), ("yourShows", nil), (nil, "smartLists")] as [(String?, String?)] {
      let preferences = resolve(order: order, hidden: hidden, scope: .connected)
      #expect(
        preferences.hidden
          == PodcastsRootSectionVisibility.hidden(in: hidden ?? "", scope: .connected))
      #expect(preferences.isVisible(.savedForLater))
    }
  }

  @Test("an untouched connected install shows Saved for Later just above Your Shows")
  func connectedFreshInstall() {
    let preferences = resolve(order: nil, hidden: nil, scope: .connected)
    #expect(preferences.order == PodcastsRootSectionScope.connected.defaultOrder)
    #expect(preferences.visibleSections.suffix(2) == [.savedForLater, .yourShows])
  }

  @Test("a connected listener who only hid sections keeps their order, with Saved for Later last")
  func connectedVisibilityOnlyKeepsOrder() {
    let preferences = resolve(order: nil, hidden: "smartLists", scope: .connected)
    #expect(
      preferences.order
        == PodcastsRootSectionScope.connected.legacyDefaultOrder + [.savedForLater])
    #expect(preferences.hidden == [.smartLists])
  }

  @Test("a connected listener who only reordered keeps that order, with Saved for Later last")
  func connectedOrderOnlyAppends() {
    let preferences = resolve(order: "yourShows,upNext", hidden: nil, scope: .connected)
    #expect(preferences.order.prefix(2) == [.yourShows, .upNext])
    #expect(preferences.order.last == .savedForLater)
    #expect(preferences.hidden.isEmpty)
  }

  @Test("a section in neither stored list still shows up in order, appended")
  func missingSectionsAppend() {
    let preferences = resolve(order: "yourShows", hidden: "")
    #expect(Set(preferences.order) == Set(PodcastsRootSectionScope.podcastsOnly.defaultOrder))
  }
}
