import Foundation
import Testing

@testable import SyncEngine

@Suite struct PodcastCloudSyncStatusTests {
  @Test func statusTokensRoundTrip() {
    let all: [PodcastCloudSyncStatus] = [
      .off, .bootstrapping, .upToDate, .waiting(until: Date(timeIntervalSince1970: 1_700_000_000)),
      .accountUnavailable, .quotaExceeded, .zoneLost(.zoneNotFound), .zoneLost(.userDeletedZone),
      .clockRepairRequired, .needsAttention, .interrupted,
    ]
    for status in all {
      #expect(PodcastCloudSyncStatus(token: status.token, retryAfter: status.retryAfter) == status)
    }
    #expect(PodcastCloudSyncStatus(token: "fromTheFuture", retryAfter: nil) == nil)
    #expect(PodcastCloudSyncStatus(token: nil, retryAfter: nil) == nil)
  }
}
