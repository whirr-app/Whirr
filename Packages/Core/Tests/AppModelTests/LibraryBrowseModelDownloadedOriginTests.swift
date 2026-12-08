import Foundation
import Persistence
import TestSupport
import Testing

@testable import AppModel

/// Who turned the Library's Downloaded filter on. The offline prompt's filter is undone when the
/// device is back online; one the reader set from the funnel never is. The record is persisted with
/// the filter, so a relaunch can still undo the prompt's filter.
@MainActor
@Suite struct LibraryBrowseModelDownloadedOriginTests {

  @Test("the prompt's intent turns Downloaded on and records the prompt as its origin")
  func applyOfflineDownloadedOnlyRecordsPromptOrigin() {
    let (model, defaults, _) = Self.model()

    model.applyOfflineDownloadedOnly()

    #expect(model.filters == BrowseFilters(downloadedOnly: true))
    #expect(model.downloadedOnlyOrigin == .offlinePrompt)
    #expect(BrowseFilterStorage.loadLibrary(from: defaults).origin == .offlinePrompt)
  }

  @Test("the prompt's intent never takes over a Downloaded filter the reader set")
  func applyOfflineDownloadedOnlyLeavesReaderFilterAlone() {
    let (model, _, library) = Self.model()
    model.updateDownloadedOnly(true)
    let subscriptions = library.observedBrowseFilters.count

    model.applyOfflineDownloadedOnly()

    #expect(model.downloadedOnlyOrigin == .reader)
    #expect(library.observedBrowseFilters.count == subscriptions)
  }

  @Test("the revert turns off only a Downloaded filter the prompt set")
  func revertOfflineDownloadedOnlyTurnsOffOnlyPromptFilter() {
    let (prompted, _, _) = Self.model()
    prompted.applyOfflineDownloadedOnly()
    prompted.revertOfflineDownloadedOnly()
    #expect(prompted.filters == .unfiltered)
    #expect(prompted.downloadedOnlyOrigin == nil)

    let (chosen, _, _) = Self.model()
    chosen.updateDownloadedOnly(true)
    chosen.revertOfflineDownloadedOnly()
    #expect(chosen.filters == BrowseFilters(downloadedOnly: true))
    #expect(chosen.downloadedOnlyOrigin == .reader)
  }

  @Test("the revert keeps the media and playback dimensions")
  func revertKeepsCategoriesAndPlayback() {
    let (model, _, _) = Self.model()
    model.updateMediaFilter(.podcasts)
    model.updatePlayback(.inProgress)
    model.applyOfflineDownloadedOnly()

    model.revertOfflineDownloadedOnly()

    #expect(model.filters == BrowseFilters(categories: [.podcast], playback: .inProgress))
  }

  @Test("media and playback changes leave the prompt's origin in place")
  func mediaAndPlaybackIntentsKeepPromptOrigin() {
    let (model, _, _) = Self.model()
    model.applyOfflineDownloadedOnly()

    model.setMediaCategory(.audiobook, isOn: true)
    model.updatePlayback(.unfinished)

    #expect(model.downloadedOnlyOrigin == .offlinePrompt)
  }

  @Test("toggling Downloaded off and on in the funnel makes the filter the reader's")
  func readerToggleTakesOverPromptFilter() {
    let (model, defaults, _) = Self.model()
    model.applyOfflineDownloadedOnly()

    model.updateDownloadedOnly(false)
    #expect(model.downloadedOnlyOrigin == nil)
    model.updateDownloadedOnly(true)

    #expect(model.downloadedOnlyOrigin == .reader)
    #expect(BrowseFilterStorage.loadLibrary(from: defaults).origin == .reader)
  }

  @Test("the reader re-asserting Downloaded over the prompt's filter is saved as theirs")
  func readerReassertingDownloadedOverPromptFilterSavesReaderOrigin() {
    let (model, defaults, _) = Self.model()
    model.applyOfflineDownloadedOnly()

    model.updateDownloadedOnly(true)

    #expect(model.downloadedOnlyOrigin == .reader)
    #expect(BrowseFilterStorage.loadLibrary(from: defaults).origin == .reader)
  }

  @Test("an origin-only change saves without starting a new observation")
  func originOnlyChangeDoesNotResubscribe() {
    let (model, _, library) = Self.model()
    model.applyOfflineDownloadedOnly()
    let subscriptions = library.observedBrowseFilters.count

    model.updateDownloadedOnly(true)

    #expect(library.observedBrowseFilters.count == subscriptions)
  }

  @Test("clearing every filter clears the origin")
  func clearFiltersClearsOrigin() {
    let (model, defaults, _) = Self.model()
    model.applyOfflineDownloadedOnly()

    model.clearFilters()

    #expect(model.downloadedOnlyOrigin == nil)
    #expect(defaults.isEmpty)
  }

  @Test("the prompt's origin is the starting origin of the next instance")
  func promptOriginSurvivesRelaunch() {
    let (first, defaults, _) = Self.model()
    first.applyOfflineDownloadedOnly()

    let second = LibraryBrowseModel(
      library: FakeLibraryReading(), sync: FakeSyncCoordinating(), defaults: defaults)

    #expect(second.filters == BrowseFilters(downloadedOnly: true))
    #expect(second.downloadedOnlyOrigin == .offlinePrompt)
    second.revertOfflineDownloadedOnly()
    #expect(second.filters == .unfiltered)
  }

  // MARK: - Fixtures

  private static func model() -> (LibraryBrowseModel, FakeBrowseFilterDefaults, FakeLibraryReading) {
    let defaults = FakeBrowseFilterDefaults()
    let library = FakeLibraryReading()
    let model = LibraryBrowseModel(library: library, sync: FakeSyncCoordinating(), defaults: defaults)
    return (model, defaults, library)
  }
}
