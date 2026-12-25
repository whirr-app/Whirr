import AppModel
import Foundation
import Persistence
import TestSupport
import Testing

@testable import Whirr

/// The setup sheet's Download New Episodes row: which scopes it offers, and what Turn On writes.
@MainActor
@Suite("Ad skip setup downloads")
struct AdSkipSetupDownloadsTests {
  @Test("the downloads row offers each scope still off, once every scope it covers has loaded")
  func downloadTargets() {
    typealias Presentation = AdSkipSetupDownloadsPresentation
    let off = Presentation.Source(isLoaded: true, isOn: false)
    let on = Presentation.Source(isLoaded: true, isOn: true)
    let loading = Presentation.Source(isLoaded: false, isOn: false)
    let targets = Presentation.targets

    #expect(targets([.server], off, nil) == [.server])
    #expect(targets([.server], on, nil) == [])
    #expect(targets([.direct], loading, off) == [.direct])
    #expect(targets([.direct, .server], off, off) == [.direct, .server])
    #expect(targets([.direct, .server], on, off) == [.direct])
    // No account outside podcasts-only: the store never reports, so no switch that writes nowhere.
    #expect(targets([.server], loading, nil) == [])
    #expect(targets([.direct, .server], off, loading) == [])
    // A direct scope with no direct store is left out rather than guessed.
    #expect(targets([.direct], off, nil) == [])
  }

  @Test("podcasts-only: both scopes are the device's one store, and Turn On switches it on")
  func downloadsAliasedStore() async throws {
    let database = try AppDatabase.inMemory()
    let store = NativePodcastSettingsStore(database: database)
    let downloads = AdSkipSetupDownloads(
      AdSkipSetupDependencies(
        podcastSettingsReading: store, podcastSettingsWriting: store,
        nativePodcastSettingsAccess: NativePodcastSettingsStore(database: database),
        nativePodcastSubscriptionsReading: NoOpNativePodcastSubscriptionsReading()))
    await downloads.follow()
    _ = await awaitCondition(
      "both scopes load, still off", observing: { "\(downloads.targets)" },
      until: { downloads.targets == [.direct, .server] })

    #expect(await downloads.turnOn(downloads.targets))
    _ = await awaitCondition(
      "the store reports on", observing: { "\(downloads.targets)" },
      until: { downloads.targets.isEmpty })
  }

  @Test("a failed download write is reported, and leaves the row offered")
  func downloadsWriteFails() async throws {
    let downloads = try await Self.loaded(writer: FailingPodcastSettingsWriter())

    #expect(await downloads.turnOn([.server]) == false)
    #expect(downloads.targets == [.server])
  }

  /// A server-scope-only account (no direct-feed store) on an empty database, loaded with
  /// automatic downloads off. `writer` replaces the store's own writes when given.
  static func loaded(writer: (any PodcastSettingsWriting)?) async throws -> AdSkipSetupDownloads {
    let store = NativePodcastSettingsStore(database: try AppDatabase.inMemory())
    let downloads = AdSkipSetupDownloads(
      AdSkipSetupDependencies(
        podcastSettingsReading: store, podcastSettingsWriting: writer ?? store,
        nativePodcastSettingsAccess: nil,
        nativePodcastSubscriptionsReading: NoOpNativePodcastSubscriptionsReading()))
    await downloads.follow()
    _ = await awaitCondition(
      "the server scope loads, off", observing: { "\(downloads.targets)" },
      until: { downloads.targets == [.server] })
    return downloads
  }
}

struct FailingPodcastSettingsWriter: PodcastSettingsWriting {
  struct Refused: Error {}

  func setGlobalAutoDownloadEnabled(_: Bool) async throws { throw Refused() }
  func setGlobalKeepLatestCount(_: Int) async throws { throw Refused() }
  func setGlobalDeleteAfterPlayed(_: Bool) async throws { throw Refused() }
  func setGlobalAllowCellularAutoDownload(_: Bool) async throws { throw Refused() }
  func setShowAutoDownloadOverride(itemID _: String, override _: PodcastShowAutoDownloadOverride)
    async throws
  { throw Refused() }
  func setShowKeepLatestOverride(itemID _: String, count _: Int?) async throws { throw Refused() }
  func setShowDeleteAfterPlayedOverride(itemID _: String, enabled _: Bool?) async throws {
    throw Refused()
  }
  func setShowIncludeInLatest(itemID _: String, enabled _: Bool) async throws { throw Refused() }
}
