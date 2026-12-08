import Foundation
import GRDB

/// A `listeningTrace` row (v109). Callers use `ListeningTraceSample`, keyed by ABS item id; this
/// record holds the resolved `item` row id.
struct ListeningTraceRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
  static let databaseTableName = "listeningTrace"

  var id: Int64?
  var accountId: Int64
  var itemId: Int64
  var recordedAt: Date
  var position: Double
  var runId: Int64
  var closing: ListeningTraceClosing?

  mutating func didInsert(_ inserted: InsertionSuccess) {
    id = inserted.rowID
  }
}
