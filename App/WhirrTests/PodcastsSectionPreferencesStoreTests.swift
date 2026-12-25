import AppModel
import Foundation
import Observation
import TestSupport
import Testing

@testable import Whirr

@MainActor
@Suite("Podcasts section preferences store")
struct PodcastsSectionPreferencesStoreTests {
  @Test("an untouched install shows every section in the built-in order")
  func defaultsAreEmpty() throws {
    let suite = "podcasts-sections-default-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = PodcastsSectionPreferencesStore(defaults: defaults)

    #expect(store.hiddenSections == nil)
    #expect(store.sectionOrder == nil)
    #expect(
      PodcastsViewPresentation.visibleRootSections(
        hiddenSections: store.hiddenSections, sectionOrder: store.sectionOrder)
        == PodcastsRootSectionScope.connected.defaultOrder)
  }

  @Test("the settings editor's writes reach the tab root")
  func editorWritesArePublished() async throws {
    let suite = "podcasts-sections-editor-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = PodcastsSectionPreferencesStore(defaults: defaults)

    let hidden = PodcastsRootSectionVisibility.updating(
      "", section: .latestEpisodes, isVisible: false)
    let order = PodcastsRootSectionOrder.stored([.yourShows, .continueListening, .latestEpisodes])
    defaults.set(hidden, forKey: PodcastsRootSectionVisibility.storageKey)
    defaults.set(order, forKey: PodcastsRootSectionOrder.storageKey)
    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)

    #expect(
      await waitUntil("both preferences follow the editor") {
        store.hiddenSections == hidden && store.sectionOrder == order
      })
    #expect(store.preferences.hidden == [.latestEpisodes])
  }

  @Test("an unrelated defaults write does not invalidate a preferences reader")
  func unrelatedWriteDoesNotInvalidate() async throws {
    let suite = "podcasts-sections-unrelated-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = PodcastsSectionPreferencesStore(defaults: defaults)
    let invalidations = Locked(0)
    withObservationTracking {
      _ = store.hiddenSections
      _ = store.sectionOrder
    } onChange: {
      invalidations.withValue { $0 += 1 }
    }

    for _ in 0..<10 {
      defaults.set(Date(), forKey: "watch.context.timestamp")
      NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
    }

    #expect(
      await awaitQuiescence("preferences observation", stableFor: 100) {
        "\(invalidations.value)|\(store.hiddenSections ?? "-")|\(store.sectionOrder ?? "-")"
      }.isObserved)
    #expect(invalidations.value == 0)
    // No echo: the store must not answer a notification with a write of its own.
    #expect(defaults.object(forKey: PodcastsRootSectionVisibility.storageKey) == nil)
    #expect(defaults.object(forKey: PodcastsRootSectionOrder.storageKey) == nil)
  }

  @Test("the mode's store reads its own keys and the connected store ignores them")
  func scopesReadTheirOwnKeys() async throws {
    let suite = "podcasts-sections-scope-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let connected = PodcastsSectionPreferencesStore(scope: .connected, defaults: defaults)
    let mode = PodcastsSectionPreferencesStore(scope: .podcastsOnly, defaults: defaults)
    #expect(
      PodcastsViewPresentation.visibleRootSections(
        hiddenSections: mode.hiddenSections, sectionOrder: mode.sectionOrder, scope: .podcastsOnly)
        == [.continueListening, .latestEpisodes, .smartLists, .recentlyFinished])

    defaults.set("upNext", forKey: PodcastsRootSectionScope.podcastsOnly.visibilityStorageKey)
    defaults.set(
      "smartLists,upNext", forKey: PodcastsRootSectionScope.podcastsOnly.orderStorageKey)
    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)

    #expect(
      await waitUntil("the mode store follows its keys") {
        mode.hiddenSections == "upNext" && mode.sectionOrder == "smartLists,upNext"
      })
    #expect(connected.hiddenSections == nil)
    #expect(connected.sectionOrder == nil)
  }

  @Test("Home's keys do not move the Podcasts store")
  func homeKeysAreIndependent() async throws {
    let suite = "podcasts-sections-home-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = PodcastsSectionPreferencesStore(defaults: defaults)

    defaults.set("downloaded", forKey: HomeSectionVisibility.storageKey)
    defaults.set("recentlyAdded", forKey: HomeSectionOrder.storageKey)
    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)

    #expect(
      await awaitQuiescence("podcasts preferences", stableFor: 100) {
        "\(store.hiddenSections ?? "-")|\(store.sectionOrder ?? "-")"
      }.isObserved)
    #expect(store.hiddenSections == nil)
    #expect(store.sectionOrder == nil)
  }

  @Test("an absent hidden list takes the mode's defaults; a stored empty one shows everything")
  func absentDiffersFromEmpty() throws {
    let suite = "podcasts-sections-absent-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let absent = PodcastsSectionPreferencesStore(scope: .podcastsOnly, defaults: defaults)
    #expect(absent.preferences.hidden == [.savedForLater, .yourShows])

    defaults.set("", forKey: PodcastsRootSectionScope.podcastsOnly.visibilityStorageKey)
    let empty = PodcastsSectionPreferencesStore(scope: .podcastsOnly, defaults: defaults)
    #expect(empty.hiddenSections == "")
    #expect(empty.preferences.hidden.isEmpty)
  }

  @Test("an edit persists both keys, and reading never writes")
  func saveWritesBothKeys() throws {
    let suite = "podcasts-sections-save-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let scope = PodcastsRootSectionScope.podcastsOnly
    let store = PodcastsSectionPreferencesStore(scope: scope, defaults: defaults)
    _ = store.preferences
    #expect(defaults.object(forKey: scope.orderStorageKey) == nil)
    #expect(defaults.object(forKey: scope.visibilityStorageKey) == nil)

    store.save(store.preferences.stepping(.smartLists, by: -1))

    // Serialised in declaration order, whatever order they were hidden in.
    #expect(defaults.string(forKey: scope.visibilityStorageKey) == "yourShows,savedForLater")
    #expect(store.preferences.hidden == [.savedForLater, .yourShows])
    #expect(store.preferences.order.prefix(2) == [.continueListening, .smartLists])
  }
}
