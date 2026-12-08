import Foundation
import GRDB
import Testing

@testable import Persistence

/// v113 adds when a queued write was reached and when a session last saw activity. Rows from
/// before it keep `NULL`, which the drainer reads as stale and the merge as "local wins", so an
/// upgrade changes no decision on its own.
@Suite struct ProgressStaleWriteMigrationTests {
  @Test func v113AddsNullableTimesWithoutTouchingExistingRows() throws {
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      try db.execute(sql: "PRAGMA foreign_keys = ON")
      SchemaV1.registerSearchFunctions(db)
    }
    let queue = try DatabaseQueue(configuration: configuration)
    try SchemaV1.migrator().migrate(queue, upTo: "v112")
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO account (id, clientUUID, serverBaseURL, serverUserId, serverVersion)
          VALUES (1, 'client', 'https://example.com', 'user', '2.35.1')
          """)
      try db.execute(
        sql: """
          INSERT INTO outboxOperation (accountId, clientOperationId, entityKey, operationKind,
            coalescingKey, payloadVersion, localSequence, state, attempts, payloadCurrentTime)
          VALUES (1, 'op-1', 'item-1', 'progress', 'local-session-progress', 1, 1, 'pending', 0, 600)
          """)
    }

    try SchemaV1.migrator().migrate(queue, upTo: "v113")

    try queue.read { db in
      let outboxColumns = try Set(db.columns(in: "outboxOperation").map(\.name))
      #expect(outboxColumns.isSuperset(of: ["reachedAt", "payloadTailPhase"]))
      let sessionColumns = try Set(db.columns(in: "playbackSession").map(\.name))
      #expect(sessionColumns.isSuperset(of: ["lastActivityAt", "acknowledgedActivityAt"]))
      let row = try #require(try Row.fetchOne(db, sql: "SELECT * FROM outboxOperation"))
      #expect(row["reachedAt"] as Date? == nil)
      #expect(row["payloadTailPhase"] as String? == nil)
      #expect(row["payloadCurrentTime"] as Double? == 600)
    }
  }
}
