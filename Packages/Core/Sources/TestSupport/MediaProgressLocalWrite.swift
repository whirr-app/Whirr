import Foundation
import GRDB

@testable import Persistence

/// A local progress write that names its medium. Test-only seeding: production writes go through
/// the progress coordinator and the ebook enqueue writers.
public enum MediaProgressField: Sendable, Equatable {
  case audio(currentTime: Double, isFinished: Bool)
  case ebook(readingPositionJSON: String, ebookProgress: Double)
}

extension MediaProgressDAO {
  /// Applies one medium-tagged local position write to seed or advance a row.
  @discardableResult
  public func writeLocalAsync(
    accountId: Int64,
    identity: MediaProgressIdentity,
    field: MediaProgressField,
    originKey: String,
    now: Date = Date()
  ) async throws -> MediaProgressRecord {
    try await database.writeAsync { db in
      var record =
        try Self.fetchProgress(db, accountId: accountId, identity: identity)
        ?? MediaProgressRecord(
          accountId: accountId,
          itemId: identity.itemId,
          podcastEpisodeId: identity.podcastEpisodeId,
          currentTime: 0,
          isFinished: false,
          localSequence: 0,
          origin: .local,
          originKey: originKey)

      switch field {
      case .audio(let currentTime, let isFinished):
        record.currentTime = currentTime
        record.setLocalFinish(isFinished, at: now)
        record.hideFromContinueListening = false
      case .ebook(let readingPositionJSON, let ebookProgress):
        try Self.validateEbookPositionJSON(readingPositionJSON)
        let validatedProgress = try Self.validatedEbookProgress(ebookProgress)
        if validatedProgress != record.ebookProgress { record.lastReadAt = now }
        record.ebookProgress = validatedProgress
        record.readingPositionJSON = readingPositionJSON
      }

      record.localSequence += 1
      record.lastActivityAt = now
      record.origin = .local
      record.originKey = originKey
      try record.save(db)
      return record
    }
  }
}
