import Foundation
import GRDB
import Testing

@testable import Persistence

/// `v117`: `adSkipEpisode.failureCount`, 0 on every existing row.
@Suite struct AdSkipFailureCountMigrationTests {
  @Test func anEpisodeFailedBeforeTheUpgradeHasNoRecordedFailure() throws {
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      SchemaV1.registerSearchFunctions(db)
    }
    let queue = try DatabaseQueue(configuration: configuration)
    try SchemaV1.migrator().migrate(queue, upTo: "v116")
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO adSkipEpisode
            (source, itemID, episodeID, fileByteSize, fileModificationTime, transcriberRevision,
             rulesRevision, state, analysedAt)
          VALUES ('rss', 'rss:1', 'a', 10, 1.5, 't1', 14, 'failed', '2026-12-13 08:07:36.807')
          """)
    }

    try SchemaV1.migrator().migrate(queue)

    let row = try queue.read { db in try AdSkipEpisodeRecord.fetchOne(db) }
    #expect(row?.state == .failed)
    #expect(row?.failureCount == 0)
  }
}
