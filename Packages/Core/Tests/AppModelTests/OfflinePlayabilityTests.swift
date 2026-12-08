import Foundation
import Persistence
import SyncEngine
import Testing

@testable import AppModel

/// The one rule every offline surface and the play gate share: a title is unplayable only when
/// the device has no network path and its audio is not fully on disk.
@Suite struct OfflinePlayabilityTests {
  private static let since = Date(timeIntervalSince1970: 1_000)
  private static let noPath = ServerReachability.unreachable(.noNetworkPath, since: since)

  @Test(
    "with no network path, only audio that is not fully on disk is unplayable",
    arguments: [
      (ItemDownloadPresence.none, true),
      (.partial, true),
      (.completed, false),
      // `resolveSource` plays a deleting title from its remaining rows or refuses on its own.
      (.deleting, false),
    ])
  func noNetworkPathTable(presence: ItemDownloadPresence, unplayable: Bool) {
    #expect(
      OfflinePlayability.isUnplayable(
        reachability: Self.noPath, audioPresence: presence, hasResolvedPresence: true)
        == unplayable)
  }

  @Test(
    "a believed server outage, a reachable server or an unknown state is never offline",
    arguments: [
      ServerReachability.unreachable(.serverUnreachable, since: since),
      .reachable,
      .unknown,
    ])
  func onlyNoNetworkPathCountsAsOffline(reachability: ServerReachability) {
    for presence: ItemDownloadPresence in [.none, .partial, .completed, .deleting] {
      #expect(
        OfflinePlayability.isUnplayable(
          reachability: reachability, audioPresence: presence, hasResolvedPresence: true)
          == false)
    }
  }

  @Test("before the download projection has resolved, nothing is marked unplayable")
  func unresolvedPresenceIsPlayable() {
    #expect(
      OfflinePlayability.isUnplayable(
        reachability: Self.noPath, audioPresence: .none, hasResolvedPresence: false)
        == false)
  }
}
