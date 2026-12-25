import Foundation
import Persistence
import Testing

@testable import Whirr

/// The shows grid's layout choice: its width, its fallback at accessibility sizes, its
/// device-local storage, and the label VoiceOver reads for a tile that hides its publisher.
@MainActor
@Suite("Podcast show grid density")
struct PodcastShowGridDensityTests {
  @Test("Compact fits three columns on a 375 pt phone and falls back at accessibility sizes")
  func compactWidth() {
    // (375 - 2 * 16 + 12) / 3 - 12 is about 106: the narrowest current phone's third column.
    #expect(PodcastShowGridDensity.compact.tileWidth(isAccessibilitySize: false) <= 106)
    #expect(
      PodcastShowGridDensity.compact.tileWidth(isAccessibilitySize: true)
        == PodcastsViewPresentation.showGridTileWidth(isAccessibilitySize: true))
    #expect(
      PodcastShowGridDensity.standard.tileWidth(isAccessibilitySize: false)
        == PodcastsViewPresentation.showGridTileWidth(isAccessibilitySize: false))
    #expect(PodcastShowGridDensity.compact.drawsCompactTiles(isAccessibilitySize: false))
    #expect(PodcastShowGridDensity.compact.drawsCompactTiles(isAccessibilitySize: true) == false)
    #expect(PodcastShowGridDensity.standard.drawsCompactTiles(isAccessibilitySize: false) == false)
  }

  @Test("a missing or unknown stored value is Standard")
  func storedValues() {
    #expect(PodcastShowGridDensity.stored(nil) == .standard)
    #expect(PodcastShowGridDensity.stored("junk") == .standard)
    #expect(PodcastShowGridDensity.stored("compact") == .compact)
  }

  @Test("the store persists a choice and a new store reads it back")
  func storeRoundTrip() throws {
    let suite = "PodcastShowGridDensityTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = PodcastShowGridDensityStore(defaults: defaults)
    #expect(store.density == .standard)
    #expect(!store.hideCaughtUp)
    store.set(.compact)
    #expect(store.density == .compact)
    #expect(defaults.string(forKey: PodcastShowGridDensity.Scope.podcastsOnly.storageKey) == "compact")
    #expect(PodcastShowGridDensityStore(defaults: defaults).density == .compact)
    store.set(.list)
    store.setHideCaughtUp(true)
    let restored = PodcastShowGridDensityStore(defaults: defaults)
    #expect(restored.density == .list)
    #expect(restored.hideCaughtUp)
    restored.setHideCaughtUp(false)
    #expect(!PodcastShowGridDensityStore(defaults: defaults).hideCaughtUp)
  }

  @Test("each mode keeps its own choice, and only podcasts-only offers Hide Caught Up")
  func scopesAreIndependent() throws {
    let suite = "PodcastShowGridDensityTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(PodcastShowGridDensity.Scope.podcastsOnly.offersHideCaughtUp)
    #expect(PodcastShowGridDensity.Scope.connected.offersHideCaughtUp == false)
    #expect(
      PodcastShowGridDensity.Scope.connected.storageKey
        != PodcastShowGridDensity.Scope.podcastsOnly.storageKey)

    let podcastsOnly = PodcastShowGridDensityStore(defaults: defaults)
    let connected = PodcastShowGridDensityStore(scope: .connected, defaults: defaults)
    podcastsOnly.set(.list)
    connected.set(.compact)
    #expect(PodcastShowGridDensityStore(defaults: defaults).density == .list)
    #expect(PodcastShowGridDensityStore(scope: .connected, defaults: defaults).density == .compact)
  }

  @Test("connected mode keeps a stored List and reads an unknown value as Standard")
  func connectedStoresList() throws {
    let suite = "PodcastShowGridDensityTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    defaults.set("list", forKey: PodcastShowGridDensity.Scope.connected.storageKey)
    #expect(PodcastShowGridDensityStore(scope: .connected, defaults: defaults).density == .list)
    let connected = PodcastShowGridDensityStore(scope: .connected, defaults: defaults)
    connected.set(.compact)
    #expect(PodcastShowGridDensityStore(scope: .connected, defaults: defaults).density == .compact)
    defaults.set("mosaic", forKey: PodcastShowGridDensity.Scope.connected.storageKey)
    #expect(PodcastShowGridDensityStore(scope: .connected, defaults: defaults).density == .standard)
  }

  @Test func onlyConfirmedCompletionsDisappearOutsideEditing() {
    let activity = PodcastLibraryActivity(
      counts: [
        "finished": .known(unplayed: 0, inProgress: 0),
        "started": .known(unplayed: 0, inProgress: 1),
        "failed": .unconfirmed,
        "recovery": .known(unplayed: 0, inProgress: 0),
        "history": .known(unplayed: 250, inProgress: 2),
      ], needsAttention: { $0 == "recovery" })
    let ids = ["history", "finished", "started", "unknown", "failed", "recovery"]
    for order in [ids, Array(ids.reversed()), Array(ids.dropFirst()) + ["history"]] {
      #expect(
        order.filter { activity.isVisible($0, hideCaughtUp: true, editing: false) }
          == order.filter { $0 != "finished" })
      #expect(order.allSatisfy { activity.isVisible($0, hideCaughtUp: true, editing: true) })
      #expect(order.allSatisfy { activity.isVisible($0, hideCaughtUp: false, editing: false) })
    }
    #expect(activity.label("history") == "250 unplayed, 2 in progress")
    #expect(activity.label("finished") == "Caught up")
    #expect(activity.label("unknown") == nil)
    #expect(activity.label("failed") == nil)
    #expect(activity.label("started") == "1 in progress")
    #expect(activity.label("recovery") == "Needs attention")
  }

  /// A server show's local episode list is usually incomplete, so its row never claims a total
  /// or "Caught up": only recent releases, and nothing when there are none.
  @Test("a server row names only recent releases, and has no status without one")
  func serverRowsNameRecentReleasesOnly() {
    let recent = ["two": 2, "one": 1, "none": 0]
    let activity = PodcastLibraryActivity(
      counts: ["followed": .known(unplayed: 0, inProgress: 0)],
      needsAttention: { _ in false },
      isRecentOnly: { $0 != "followed" },
      recentCount: { recent[$0] })
    #expect(activity.label("two") == "2 new episodes")
    #expect(activity.label("one") == "1 new episode")
    #expect(activity.label("none") == nil)
    #expect(activity.label("missing") == nil)
    #expect(activity.label("followed") == "Caught up")
  }

  @Test("a followed row has no status until counts have loaded")
  func unloadedCountsDrawNoStatus() {
    let activity = PodcastLibraryActivity(counts: nil, needsAttention: { $0 == "recovery" })
    #expect(activity.label("followed") == nil)
    #expect(activity.label("recovery") == "Needs attention")
    #expect(activity.isVisible("followed", hideCaughtUp: true, editing: false))
  }

  @Test("a Compact tile still speaks its publisher and any feed warning")
  func compactLabel() {
    #expect(
      PodcastShowsViewPresentation.compactTileAccessibilityLabel(
        title: "Show", author: "Publisher", warning: nil) == "Show, Publisher")
    #expect(
      PodcastShowsViewPresentation.compactTileAccessibilityLabel(
        title: "Show", author: nil, warning: "Feed Problem") == "Show, Feed Problem")
  }
}
