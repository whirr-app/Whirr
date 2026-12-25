import Foundation
import Persistence
import Testing

@testable import AppModel
@testable import SyncEngine

/// `SettingsCopy` strings and formatting, which no `SettingsModel` state feeds.
@Suite struct SettingsCopyTests {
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
  }

  @Test func storageCopyInventoryUsesOneFormatter() {
    let used: Int64 = 6_200_000_000
    let available: Int64 = 42_000_000_000
    let limit = StorageCeiling.gigabytes(16)

    // `ByteCountFormatter` follows the host locale (a comma-decimal locale gives "6,2 GB"), so the
    // expected figures come from the same formatter and the test pins the composed sentences.
    func bytes(_ count: Int64) -> String {
      ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    #expect(
      SettingsCopy.storageUsage(usedBytes: used, ceiling: limit)
        == "\(bytes(used)) of \(bytes(StorageCeiling.bytesPerGigabyte * 16))")
    #expect(
      SettingsCopy.storageUsage(usedBytes: used, ceiling: .unlimited) == "\(bytes(used)) downloaded")
    #expect(SettingsCopy.compactAvailableCapacity(available) == "\(bytes(available)) available")
    #expect(SettingsCopy.downloadedBytes(used) == bytes(used))
    #expect(SettingsCopy.availableCapacity(available) == bytes(available))
    #expect(SettingsCopy.availableCapacity(nil) == "—")
    #expect(SettingsCopy.useStorageLimitAction(limit) == "Use \(bytes(StorageCeiling.bytesPerGigabyte * 16))")
    #expect(
      SettingsCopy.storageCeilingLabel(.gigabytes(1000))
        == bytes(StorageCeiling.bytesPerGigabyte * 1000))
  }

  /// The Rate Whirr row opens the listing's review sheet directly, so the link must carry Whirr's
  /// App Store ID and the write-review action rather than the plain listing.
  @Test func rateRowOpensWhirrsAppStoreReviewSheet() throws {
    let url = SettingsCopy.writeReviewURL
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(components.scheme == "https")
    #expect(components.host == "apps.apple.com")
    #expect(components.path.hasSuffix("/id6804774216"))
    #expect(components.queryItems == [URLQueryItem(name: "action", value: "write-review")])
  }
}
