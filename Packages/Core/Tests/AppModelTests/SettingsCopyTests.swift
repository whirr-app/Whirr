import Foundation
import Persistence
import Testing

@testable import AppModel
@testable import SyncEngine

/// `SettingsCopy` strings and formatting, which no `SettingsModel` state feeds.
@Suite struct SettingsCopyTests {
  @Test func cellularCopyExplainsWhatTheToggleDoes() {
    #expect(SettingsCopy.cellularDownloadsToggleTitle.localizedCaseInsensitiveContains("mobile"))
  }

  /// The two pickers sit in one section, so they answer with the same three words; only the
  /// question differs.
  @Test func savedShelfAutoDownloadCopyMatchesTheQueuePickersVocabulary() {
    for policy in SavedShelfAutoDownloadPolicy.allCases {
      let queueEquivalent = QueueAutoDownloadPolicy(rawValue: policy.rawValue)
      #expect(queueEquivalent != nil)
      #expect(
        SettingsCopy.savedShelfAutoDownloadLabel(policy)
          == SettingsCopy.queueAutoDownloadLabel(queueEquivalent ?? .never))
    }
  }

  @Test func seriesAutoDownloadCopyMatchesTheQueuePickersVocabulary() {
    for policy in SeriesAutoDownloadPolicy.allCases {
      let queueEquivalent = QueueAutoDownloadPolicy(rawValue: policy.rawValue)
      #expect(queueEquivalent != nil)
      #expect(
        SettingsCopy.seriesAutoDownloadLabel(policy)
          == SettingsCopy.queueAutoDownloadLabel(queueEquivalent ?? .never))
    }
    #expect(SettingsCopy.seriesAutoDownloadTitle == "Download Next in Series")
  }

  @Test func storageCopyInventoryUsesOneFormatterAndHonestPolicyLanguage() {
    let used: Int64 = 6_200_000_000
    let available: Int64 = 42_000_000_000
    let limit = StorageCeiling.gigabytes(16)

    #expect(SettingsCopy.storageUsage(usedBytes: used, ceiling: limit) == "6.2 GB of 16 GB")
    #expect(SettingsCopy.storageUsage(usedBytes: used, ceiling: .unlimited) == "6.2 GB downloaded")
    #expect(SettingsCopy.compactAvailableCapacity(available) == "42 GB available")
    #expect(SettingsCopy.downloadedBytes(used) == "6.2 GB")
    #expect(SettingsCopy.availableCapacity(available) == "42 GB")
    #expect(SettingsCopy.availableCapacity(nil) == "—")
    #expect(SettingsCopy.useStorageLimitAction(limit) == "Use 16 GB")
    #expect(SettingsCopy.storageCeilingLabel(.gigabytes(1000)) == "1 TB")
    #expect(
      StorageCategory.allCases.map(SettingsCopy.storageCategoryTitle) == [
        "Audiobooks", "Podcasts", "Ebooks and PDFs",
      ])

    let policy = SettingsCopy.storageCeilingExplanation
    #expect(policy == "Only completed downloads are removed.")
    #expect(SettingsCopy.reduceStorageLimitMessage.localizedCaseInsensitiveContains("may remove"))
    #expect(SettingsCopy.reduceStorageLimitMessage.localizedCaseInsensitiveContains("playing"))
    #expect(SettingsCopy.reduceStorageLimitMessage.localizedCaseInsensitiveContains("queued"))
    #expect(SettingsCopy.reduceStorageLimitMessage.localizedCaseInsensitiveContains("in-progress"))
    #expect(SettingsCopy.reduceStorageLimitMessage.localizedCaseInsensitiveContains("will free") == false)
  }

  /// `LogoutJourneyTests` pins the rest of the logout warning's wording; this pins that it warns
  /// about listening progress that has not yet synced.
  @Test func logoutWarningNamesUnsyncedOfflineListening() {
    #expect(SettingsCopy.logoutMessage.localizedCaseInsensitiveContains("sync"))
  }
}
