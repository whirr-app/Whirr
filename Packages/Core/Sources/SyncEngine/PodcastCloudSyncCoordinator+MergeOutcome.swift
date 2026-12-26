import Foundation
import GRDB
import Persistence

/// The one place a record merge's outcome is carried out. Fetch admission (over a pending send or
/// over the accepted value) and conflict resolution differ only in what they hold before the merge
/// and in how they report the result, so they share this.
extension PodcastCloudSyncCoordinator {
  /// What applying a merge outcome did, for each caller to map to its own result.
  enum MergeApplication: Sendable, Equatable {
    /// The server's record won and was accepted.
    case keptServer
    /// The merge changed nothing on this device's side.
    case unchanged
    /// A merged or re-stamped local value was enqueued for publication.
    case republished
  }

  /// Carries out `outcome` for a merge of `local` against `server`, inside the admission
  /// transaction.
  ///
  /// - Parameters:
  ///   - pending: the outstanding send `local` came from, superseded when the server wins. `nil`
  ///     when `local` is the accepted value and nothing is pending.
  ///   - reacceptLocalWhenUnchanged: records `local` as accepted when the merge leaves it as it
  ///     was. Only conflict resolution asks for this.
  static func apply(
    outcome: PodcastCloudRecordMerge.Outcome, local: PodcastCloudRecordFields,
    server: PodcastCloudFetchedRecord, superseding pending: PodcastCloudPendingSend?,
    reacceptLocalWhenUnchanged: Bool, namespace: Data, receivedAt: Date,
    applier: any PodcastCloudRemoteApplying, monotonic: PodcastCloudMonotonicSource, in db: Database
  ) throws -> MergeApplication {
    let recordName = server.fields.recordName
    switch outcome {
    case .keepServer:
      if let pending {
        try PodcastCloudTransportStore.supersede(
          in: db, namespace: namespace, recordName: recordName, generation: pending.generation)
      }
      try accept(server.fields, receivedAt: receivedAt, applier: applier, in: db)
      return .keptServer
    case .publish(let merged):
      guard merged != local else {
        if reacceptLocalWhenUnchanged { try PodcastCloudLocalPublication.recordAccepted(local, in: db) }
        return .unchanged
      }
      // Parts of the server's record won, or neither side held this union (one device's follow
      // with the other's order): project it here and publish it, so the server reaches it too.
      try accept(merged, receivedAt: receivedAt, applier: applier, in: db)
      try PodcastCloudTransportStore.enqueue(
        in: db, recordName: recordName, payload: try PodcastCloudRecordPayload.encode(merged))
      return .republished
    case .adoptLocalAsExplicit(let localFields):
      // This device's own value stays local and is republished as a fresh explicit action. The
      // server's value, the reset, is never passed to `accept`, so the local row is untouched and
      // a playing session's sequence is not advanced by the reset it refuses to adopt.
      try republishAsExplicit(
        localFields, over: server, receivedAt: receivedAt, monotonic: monotonic, in: db)
      return .republished
    }
  }
}

extension PodcastCloudSyncCoordinator.FetchedOutcome {
  /// A fetched record's admission result: an unchanged merge ignores the delivery.
  init(_ application: PodcastCloudSyncCoordinator.MergeApplication) {
    switch application {
    case .keptServer: self = .applied
    case .unchanged: self = .ignored
    case .republished: self = .republish
    }
  }
}
