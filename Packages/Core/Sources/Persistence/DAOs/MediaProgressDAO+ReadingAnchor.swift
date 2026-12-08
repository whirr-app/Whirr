import Foundation
import GRDB

/// The reading anchor beside the saved position (v112): device-only, so
/// it is written straight to the row with no outbox operation and never stamps recency.
extension MediaProgressDAO {
  /// Sets the anchor on the item's existing progress row; does nothing when there is no row (an
  /// anchor follows its position's write, which creates one). The JSON is opaque here and bounded
  /// like the position's.
  public func writeReadingAnchorAsync(
    accountId: Int64, serverItemId: String, readingAnchorJSON: String
  ) async throws {
    try Self.validateEbookPositionJSON(readingAnchorJSON)
    try await database.writeAsync { db in
      guard
        let item =
          try ItemRecord
          .filter(Column("accountId") == accountId)
          .filter(Column("serverItemId") == serverItemId)
          .fetchOne(db),
        let itemId = item.id,
        var record = try Self.fetchProgress(
          db, accountId: accountId, identity: .item(itemId: itemId))
      else { return }
      // Only the anchor column, so no progress trigger sees a position write.
      try record.updateChanges(db) { $0.readingAnchorJSON = readingAnchorJSON }
    }
  }
}
