import Foundation
import GRDB

@testable import Persistence

/// A sitting that is still held here while its title is reset on another device.
enum HeldSession: CaseIterable, Sendable {
  case downloadTheServerHas
  /// The app was offline when the stream closed, so its close waits with no place to send.
  case streamWithOnlyItsCloseToSend
  case downloadNotYetSent
  case streamNotYetSent

  var hasUnsentListening: Bool { self == .downloadNotYetSent || self == .streamNotYetSent }

  func insert(
    in database: AppDatabase, accountId: Int64, itemId: Int64, episodeId: Int64? = nil, heardAt: Date
  ) async throws {
    let isOffline = self == .downloadTheServerHas || self == .downloadNotYetSent
    try await database.writeAsync { db in
      var session = PlaybackSessionRecord(
        accountId: accountId, clientSessionId: "held", serverSessionId: isOffline ? nil : "server-held",
        itemId: itemId, podcastEpisodeId: episodeId, startedAt: heardAt.addingTimeInterval(-60),
        updatedAt: heardAt, listenedDeltaSeconds: 60, isOffline: isOffline, globalPosition: 1_200,
        lastActivityAt: heardAt,
        acknowledgedActivityAt: hasUnsentListening ? heardAt.addingTimeInterval(-15) : heardAt)
      try session.insert(db)
      guard isOffline == false else { return }
      var operation = OutboxOperationRecord(
        accountId: accountId, clientOperationId: "held", entityKey: "session:held", podcastEpisodeId: nil,
        operationKind: (hasUnsentListening ? OutboxOperationKind.sessionSync : .sessionClose).rawValue,
        coalescingKey: "session:held", payloadVersion: 1, localSequence: 1,
        // Backed off, so that the drain a refresh starts leaves it alone.
        nextAttemptAt: .distantFuture, state: .retryWaiting, payloadCurrentTime: 1_200,
        payloadAccumulatedDeltaSeconds: hasUnsentListening ? 15 : 0, playbackSessionId: session.id,
        reachedAt: heardAt)
      try operation.insert(db)
    }
  }
}
