import Foundation
import Persistence
import TestSupport

@testable import SyncEngine

/// Everything `SeriesSuccessorDownloadReconcilerTests` fakes: the store, the successor read, the
/// request boundary and the policy, plus a world that wires them to a reconciler.
final class SeriesSuccessorWorld: @unchecked Sendable {
  struct StoreState {
    var base: String?
    var claims: [String: String] = [:]
    var failBaseRead = false
  }

  let store = Locked(StoreState())
  let successors = Locked<[String: SeriesSuccessor]>([:])
  let requested = Locked<[String]>([])
  /// Thrown by `requestDownload`; cleared by the test to model recovery.
  let requestError = Locked<(any Error)?>(nil)
  let preferences = FakeDownloadPreferences(seriesAutoDownloadPolicy: .wifiOnly)
  let network = FakeNetworkConditions()
  let downloads = FakeDownloadReading()
  let diagnostics = FakeDiagnosticsRecording()

  func reconciler(accountID: Int64? = 1) -> SeriesSuccessorDownloadReconciler {
    SeriesSuccessorDownloadReconciler(
      accountID: accountID, store: Store(world: self), successors: Successors(world: self),
      downloads: downloads, requesting: Requesting(world: self), preferences: preferences,
      networkConditions: network, diagnostics: diagnostics,
      now: { Date(timeIntervalSince1970: 1_000) })
  }

  /// A base book with a successor, the common precondition.
  func seed(base: String = "book-1", successor: String = "book-2") {
    store.value.base = base
    successors.value[base] = SeriesSuccessor(
      serverItemId: successor, title: successor, seriesLabel: "S #2", isAudioDownloaded: false)
  }

  private struct Store: SeriesSuccessorDownloadStoring {
    let world: SeriesSuccessorWorld

    struct ReadFailed: Error {}

    func currentBase() async throws -> String? {
      if world.store.value.failBaseRead { throw ReadFailed() }
      return world.store.value.base
    }
    func hasClaim(serverItemId: String) async throws -> Bool {
      world.store.value.claims[serverItemId] != nil
    }
    func recordClaim(serverItemId: String, base: String, at date: Date) async throws {
      world.store.withValue { $0.claims[serverItemId] = base }
    }
  }

  private struct Successors: SeriesSuccessorReading {
    let world: SeriesSuccessorWorld
    func successor(afterItem baseItemID: String) async throws -> SeriesSuccessor? {
      world.successors.value[baseItemID]
    }
  }

  private struct Requesting: SeriesSuccessorDownloadRequesting {
    let world: SeriesSuccessorWorld
    func requestDownload(itemID: String) async throws {
      world.requested.withValue { $0.append(itemID) }
      if let error = world.requestError.value { throw error }
    }
  }
}
