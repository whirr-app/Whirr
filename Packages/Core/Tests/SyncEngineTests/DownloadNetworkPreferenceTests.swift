import Foundation
import Persistence
import TestSupport
import Testing

@testable import SyncEngine

struct DownloadNetworkPreferenceTests {
  private let key = DownloadCoordinatorHarness.itemID

  private func startPair(_ h: DownloadCoordinatorHarness) async throws -> Set<TransferIdentity> {
    h.enqueueBookItemDetail(audioFiles: [(1, 101, 100, "audio/mp4", 10)])
    try await h.coordinator.requestDownload(itemID: key)
    let rss = try await h.seedRSSDownload()
    await h.coordinator.schedule()
    let id = try #require(try h.fetchDownloads(itemId: h.itemRowId).first?.id)
    let rssID = try #require(rss.id)
    return [.abs(rowID: id), .rss(rowID: rssID)]
  }

  private func checkRequests(_ h: DownloadCoordinatorHarness, count: Int, allowed: Bool) {
    let requests = h.backgroundTransferring.enqueuedRequests
    #expect(requests.count == count)
    for transfer in requests.suffix(2) {
      #expect(transfer.request.allowsCellularAccess == allowed)
      #expect(transfer.request.allowsExpensiveNetworkAccess == allowed)
      #expect(transfer.request.allowsConstrainedNetworkAccess == allowed)
    }
  }

  @Test func reissuesBothSourcesOnceAndHoldsOptOutUntilWiFi() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let pair = try await startPair(h)
    checkRequests(h, count: 2, allowed: false)
    h.networkConditions.isConstrainedOrCellular = true
    await h.coordinator.schedule()
    h.backgroundTransferring.incompatible.value = pair
    await h.downloadPreferences.setAllowCellular(true)
    await h.coordinator.schedule()
    await h.coordinator.schedule()
    checkRequests(h, count: 4, allowed: true)
    h.backgroundTransferring.incompatible.value = pair
    await h.downloadPreferences.setAllowCellular(false)
    await h.coordinator.schedule()
    #expect(try h.downloadStore.itemStatus(itemId: h.itemRowId) == .waitingForWiFi)
    #expect(h.backgroundTransferring.enqueuedRequests.count == 4)
    h.networkConditions.isConstrainedOrCellular = false
    await h.coordinator.schedule()
    checkRequests(h, count: 6, allowed: false)
    for id in pair {
      #expect(!h.backgroundTransferring.calls.contains(.resume(identity: id)))
    }
  }

  @Test func allowingCellularOnWiFiKeepsTasksUntilALinkIsMetered() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let pair = try await startPair(h)
    h.backgroundTransferring.incompatible.value = pair
    await h.downloadPreferences.setAllowCellular(true)
    await h.coordinator.schedule()
    #expect(h.backgroundTransferring.incompatible.value == pair, "a Wi-Fi task loses nothing by keeping its flags")
    #expect(h.backgroundTransferring.enqueuedRequests.count == 2)
    #expect(try h.fetchDownloads(itemId: h.itemRowId).first?.state == .downloading)
    h.networkConditions.isExpensive = true
    await h.coordinator.schedule()
    #expect(h.backgroundTransferring.incompatible.value.isEmpty)
    checkRequests(h, count: 4, allowed: true)
  }

  @Test func disallowingCellularOnWiFiStillRetiresPermissiveTasks() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    await h.downloadPreferences.setAllowCellular(true)
    h.networkConditions.isConstrainedOrCellular = true
    let pair = try await startPair(h)
    checkRequests(h, count: 2, allowed: true)
    h.networkConditions.isConstrainedOrCellular = false
    h.backgroundTransferring.incompatible.value = pair
    await h.downloadPreferences.setAllowCellular(false)
    await h.coordinator.schedule()
    #expect(h.backgroundTransferring.incompatible.value.isEmpty, "a permissive task could spend data while suspended")
    checkRequests(h, count: 4, allowed: false)
  }

  @Test func launchReplacesMismatchedTasksButPreservesUserPause() async throws {
    let h = try await DownloadCoordinatorHarness(startSubscriptions: false)
    let pair = try await startPair(h)
    try await h.coordinator.pauseItemDownload(itemID: key)
    h.backgroundTransferring.setCurrentTasks(pair.map { BackgroundTransferSnapshot(identity: $0) })
    h.backgroundTransferring.incompatible.value = pair
    let fresh = try DownloadStore(database: h.database)
    let coordinator = h.makeUnsubscribedCoordinator(
      downloadStore: fresh, rssDownloadStore: try RSSDownloadStore(database: h.database))
    await coordinator.reconcileAfterLaunch()
    #expect(try fresh.itemStatus(itemId: h.itemRowId) == .paused)
    #expect(h.backgroundTransferring.enqueuedRequests.count == 3)
    try await coordinator.resumeItemDownload(itemID: key)
    checkRequests(h, count: 4, allowed: false)
    await coordinator.teardown()
  }
}
