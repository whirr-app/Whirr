import AppModel
import Foundation
import Persistence
import ReaderCore
import SyncEngine

extension AppEnvironment {
  /// The reader's boundaries, the per-title speed settings, and the reader's progress access.
  ///
  /// Core's `AppDependencies` is frozen at the renderer boundary, so these stay in the App
  /// composition; detail and reader views receive the same instances for the lifetime of one
  /// environment. `readerProgress` needs the playback composition's item-progress coordinator,
  /// so this is built on the runtime path immediately after `makePlaybackComposition`.
  struct ReaderBoundariesComposition {
    let readerStateReading: any ReaderStateReading
    let supplementReading: any ItemSupplementReading
    let readerTableOfContents: any EPUBTableOfContentsReading
    let readerContentsAccess: any EbookTableOfContentsAccess
    let readerText: any EPUBTextReading
    let readerProgress: any ReaderProgressAccessing
    let readerPreferencesStore: any ReaderPreferencesStoring
    let trimSilencesShowSettings: RoutingTrimSilencesShowSettingsAccess?
    let voiceBoostShowSettings: RoutingVoiceBoostShowSettingsAccess?
  }

  @MainActor
  static func makeReaderBoundariesComposition(
    database: AppDatabase,
    downloadRootURL: URL,
    audiobookshelf: AudiobookshelfContext?,
    itemProgress: ItemProgressCoordinator
  ) -> ReaderBoundariesComposition {
    let readerStateReading: any ReaderStateReading = DefaultReaderStateReading(
      database: database, downloadRootURL: downloadRootURL)
    // Both spines merged: the account's own show setting and the device-owned RSS one. With no
    // Audiobookshelf half the ABS side is the Core no-op, so the pause analyser still runs.
    let trimSilencesShowSettings: RoutingTrimSilencesShowSettingsAccess?
    let voiceBoostShowSettings: RoutingVoiceBoostShowSettingsAccess?
    if let accountID = audiobookshelf?.account?.id {
      trimSilencesShowSettings = RoutingTrimSilencesShowSettingsAccess(
        abs: PodcastSettingsStore(database: database, accountId: accountID),
        rss: RSSFeedSettingsStore(database: database))
      voiceBoostShowSettings = RoutingVoiceBoostShowSettingsAccess(
        abs: PodcastSettingsStore(database: database, accountId: accountID),
        rss: RSSFeedSettingsStore(database: database))
    } else if audiobookshelf == nil {
      trimSilencesShowSettings = RoutingTrimSilencesShowSettingsAccess(
        abs: NoOpTrimSilencesShowSettingsAccess(), rss: RSSFeedSettingsStore(database: database))
      voiceBoostShowSettings = RoutingVoiceBoostShowSettingsAccess(
        abs: NoOpVoiceBoostShowSettingsAccess(), rss: RSSFeedSettingsStore(database: database))
    } else {
      trimSilencesShowSettings = nil
      voiceBoostShowSettings = nil
    }
    let supplementReading: any ItemSupplementReading = ItemSupplementStore(
      database: database, downloadRootURL: downloadRootURL)
    let readerTableOfContents: any EPUBTableOfContentsReading = ReadiumTableOfContentsExtractor()
    let readerContentsAccess: any EbookTableOfContentsAccess = DefaultEbookTableOfContentsAccess(
      database: database)
    let readerPreferencesStore: any ReaderPreferencesStoring
    if let accountID = audiobookshelf?.account?.id {
      readerPreferencesStore = ReaderPreferencesStore(database: database, accountId: accountID)
    } else {
      readerPreferencesStore = NoOpReaderPreferencesStore()
    }
    let readerProgress: any ReaderProgressAccessing
    if let accountID = audiobookshelf?.account?.id {
      readerProgress = DefaultReaderProgressAccess(
        database: database, accountID: accountID,
        coordinator: itemProgress)
    } else {
      readerProgress = NoOpReaderProgressAccess()
    }

    return ReaderBoundariesComposition(
      readerStateReading: readerStateReading,
      supplementReading: supplementReading,
      readerTableOfContents: readerTableOfContents,
      readerContentsAccess: readerContentsAccess,
      readerText: ReadiumBookTextExtractor(),
      readerProgress: readerProgress,
      readerPreferencesStore: readerPreferencesStore,
      trimSilencesShowSettings: trimSilencesShowSettings,
      voiceBoostShowSettings: voiceBoostShowSettings)
  }
}
