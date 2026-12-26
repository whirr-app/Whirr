import Foundation
import GRDB

extension PodcastRefreshStore {
  static func mergeProgress(
    _ application: PodcastRefreshApplication,
    decideProgress: PodcastProgressMergeDecider,
    in db: Database
  ) throws {
    var progressByServerID: [String: PodcastEpisodeProgressObservation] = [:]
    for observation in application.progressObservations {
      progressByServerID[observation.serverEpisodeId] = observation
    }
    if application.progressSnapshotIsComplete {
      for observed in try MediaProgressDAO.observedEpisodeServerIDs(
        db, accountId: application.accountId, itemIds: [application.itemId])
      where progressByServerID[observed.serverEpisodeId] == nil {
        progressByServerID[observed.serverEpisodeId] = .absent(
          serverEpisodeId: observed.serverEpisodeId)
      }
    }
    for serverEpisodeID in progressByServerID.keys.sorted() {
      guard
        let observation = progressByServerID[serverEpisodeID],
        let episode =
          try PodcastEpisodeRecord
          .filter(Column("accountId") == application.accountId)
          .filter(Column("itemId") == application.itemId)
          .filter(Column("serverEpisodeId") == serverEpisodeID)
          .fetchOne(db),
        let episodeID = episode.id
      else {
        continue
      }
      try mergeObservation(
        observation, serverEpisodeID: serverEpisodeID, episodeID: episodeID,
        durationSeconds: episode.durationSeconds,
        accountId: application.accountId, itemId: application.itemId,
        decideProgress: decideProgress, in: db)
    }
  }

  private static func mergeObservation(
    _ observation: PodcastEpisodeProgressObservation, serverEpisodeID: String, episodeID: Int64,
    durationSeconds: Double?,
    accountId: Int64, itemId: Int64, decideProgress: PodcastProgressMergeDecider, in db: Database
  ) throws {
    let identity = MediaProgressIdentity.episode(
      itemId: itemId, podcastEpisodeId: episodeID)
    let hasUnacknowledgedOperation = try MediaProgressDAO.hasUnacknowledgedLocalOperation(
      db, accountId: accountId, identity: identity)
    let hasUnacknowledgedLocalOperation =
      try hasUnacknowledgedOperation
      || Self.hasActiveSessionLocalIntent(
        db,
        accountId: accountId,
        itemId: itemId,
        podcastEpisodeId: episodeID)
    let hasUnacknowledgedVisibilityOperation =
      try MediaProgressDAO.hasUnacknowledgedLocalOperation(
        db, accountId: accountId, identity: identity,
        field: .continueListeningVisibility)
    let context = PodcastProgressMergeContext(
      serverEpisodeId: serverEpisodeID,
      identity: identity,
      currentProgress: try MediaProgressDAO.fetchProgress(
        db, accountId: accountId, identity: identity),
      hasUnacknowledgedLocalOperation: hasUnacknowledgedLocalOperation,
      outranksReset: try hasUnacknowledgedOperation
        || MediaProgressDAO.hasUnsentSessionActivity(db, accountId: accountId, identity: identity),
      incomingCurrentTime: observation.currentTime,
      incomingIsFinished: observation.isFinished,
      incomingServerUpdatedAt: observation.serverUpdatedAt,
      durationSeconds: durationSeconds,
      incomingServerRow: observation.serverRow,
      pendingReachedAt: hasUnacknowledgedLocalOperation
        ? try MediaProgressDAO.pendingAudioReachedAt(
          db, accountId: accountId, identity: identity) : nil)
    try applyDecision(
      decideProgress(context), context: context, observation: observation, accountId: accountId,
      in: db)
    if hasUnacknowledgedVisibilityOperation == false {
      try MediaProgressDAO.applyServerVisibility(
        db, accountId: accountId, identity: identity,
        hideFromContinueListening: observation.hideFromContinueListening)
    }
    if let serverRow = observation.serverRow {
      try MediaProgressDAO.recordObservedServerProgressId(
        db, accountId: accountId, identity: identity,
        serverProgressId: serverRow.progressId, serverUpdatedAt: observation.serverUpdatedAt)
    }
  }

  private static func applyDecision(
    _ decision: PodcastProgressMergeDecision, context: PodcastProgressMergeContext,
    observation: PodcastEpisodeProgressObservation, accountId: Int64, in db: Database
  ) throws {
    try applyDecision(
      decision, context: context, accountId: accountId,
      currentTime: observation.currentTime, isFinished: observation.isFinished,
      finishedAt: observation.finishedAt, serverUpdatedAt: observation.serverUpdatedAt, in: db)
  }

  /// Applies a server-pull merge decision for one episode. Shared by the show refresh and the
  /// account-wide hydration so the two pulls cannot drift.
  static func applyDecision(
    _ decision: PodcastProgressMergeDecision, context: PodcastProgressMergeContext,
    accountId: Int64, currentTime: Double, isFinished: Bool, finishedAt: Date?,
    serverUpdatedAt: Date?, in db: Database
  ) throws {
    let identity = context.identity
    switch decision {
    case .applyServer:
      try MediaProgressDAO.upsertServerProgress(
        db, accountId: accountId, identity: identity,
        currentTime: currentTime, isFinished: isFinished, finishedAt: finishedAt,
        serverUpdatedAt: serverUpdatedAt)
      try MediaProgressDAO.deleteConflict(db, accountId: accountId, identity: identity)
    case .recordConflict(let detectedAt):
      try MediaProgressDAO.upsertConflict(
        db, accountId: accountId, identity: identity,
        serverCurrentTime: currentTime, serverIsFinished: isFinished,
        serverFinishedAt: finishedAt, serverUpdatedAt: serverUpdatedAt, detectedAt: detectedAt)
    case .keepLocal:
      try MediaProgressDAO.fillEpisodeFinish(db, context: context, date: finishedAt)
    }
  }

  static func hasActiveSessionLocalIntent(
    _ db: Database,
    accountId: Int64,
    itemId: Int64,
    podcastEpisodeId: Int64
  ) throws -> Bool {
    // An open local session, a closed one whose upload is still queued, or an online session
    // with an unacknowledged row (PSW.2).
    try !MediaProgressDAO.pendingSessionClaims(
      db, accountId: accountId,
      identity: .episode(itemId: itemId, podcastEpisodeId: podcastEpisodeId)
    ).isEmpty
  }
}
