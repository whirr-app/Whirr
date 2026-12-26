import ABSApi
import Foundation
import Persistence

/// A reset held because the server's progress may be another device's newer write. The user
/// either accepts the server, or puts back the other format's place the reset saved. Neither
/// deletes anything on the server. A no-op if the row is no longer held.
extension ResolutionCenter {
  /// Completes the reset locally without touching the server. Its server identity is cleared, so
  /// the next pull applies whatever the server holds.
  public func takeServerAfterReset(operationId: Int64) async throws {
    guard let operation = try await heldReset(operationId) else { return }
    try await mediaProgressDAO.acknowledgeProgressResetAsync(operationId: operation.id ?? operationId)
  }

  /// Sends the saved place of the format the reset left alone, then completes the reset. Writes
  /// only that format's fields. A failed send leaves the reset held. Unlike the drainer's restore
  /// it may replay after a token refresh: the user chose to overwrite what the server holds.
  public func restoreSavedPlace(operationId: Int64) async throws {
    guard let operation = try await heldReset(operationId) else { return }
    if let medium = operation.progressResetMedium,
      let update = OutboxDrainer.restoreUpdate(medium: medium, capture: operation.progressResetCapture)
    {
      guard let accountRecord = try await accountDAO.fetchAsync() else {
        throw ResolutionCenterError.notAuthenticated
      }
      let episodeID: String?
      if let episodeRowID = operation.podcastEpisodeId {
        guard let episode = try podcastEpisodes.fetchOne(id: episodeRowID) else {
          throw ResolutionCenterError.itemNotFound
        }
        episodeID = episode.serverEpisodeId
      } else {
        episodeID = nil
      }
      try await client.updateProgress(
        account: tokenAccount(for: accountRecord), libraryItemID: operation.entityKey, episodeID: episodeID,
        update: update)
    }
    try await mediaProgressDAO.acknowledgeProgressResetAsync(operationId: operation.id ?? operationId)
  }

  private func heldReset(_ operationId: Int64) async throws -> OutboxOperationRecord? {
    guard let operation = try await outboxStore.fetchOperationAsync(id: operationId),
      operation.operationKind == OutboxOperationKind.progressReset.rawValue,
      operation.state == .needsResolution
    else { return nil }
    return operation
  }
}
