import Foundation
import GRDB
import Testing

@testable import Persistence

/// `v123`: `adSkipEpisode.refreshPending`, false on every existing row.
@Suite struct AdSkipRefreshPendingMigrationTests {
  @Test func anEpisodeAnalysedBeforeTheUpgradeHasNoPendingRefresh() throws {
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      SchemaV1.registerSearchFunctions(db)
    }
    let queue = try DatabaseQueue(configuration: configuration)
    try SchemaV1.migrator().migrate(queue, upTo: "v122")
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO adSkipEpisode
            (source, itemID, episodeID, fileByteSize, fileModificationTime, transcriberRevision,
             rulesRevision, state, analysedAt, failureCount)
          VALUES ('rss', 'rss:1', 'a', 10, 1.5, 't1', 14, 'analysed', '2026-12-13 08:07:36.807', 0)
          """)
    }

    try SchemaV1.migrator().migrate(queue)

    let row = try queue.read { db in try AdSkipEpisodeRecord.fetchOne(db) }
    #expect(row?.state == .analysed)
    #expect(row?.refreshPending == false)
  }

  @Test func settingTheFlagLeavesTheRangesAlone() async throws {
    let database = try AppDatabase.inMemory()
    let store = AdSkipEpisodeStore(database: database)
    let record = AdSkipEpisodeRecord(
      source: .rss, accountId: nil, itemID: "rss:1", episodeID: "a", fileByteSize: 10,
      fileModificationTime: 1.5, transcriberRevision: "t1", rulesRevision: 1, state: .analysed,
      transcriptFileName: "a.words", analysedAt: Date(timeIntervalSince1970: 1_700_000_000))
    let range = AdSkipRange(
      startTime: 10, endTime: 40, meanAdProbability: 0.9, rulesRevision: 1, fromStore: false,
      endsItem: false)
    let id = try #require(try await store.save(record, ranges: [range]).record.id)

    try await store.setRefreshPending(true, forEpisodeId: id)

    #expect(try await store.episode(for: record.identity)?.refreshPending == true)
    #expect(try await store.ranges(forEpisodeId: id).count == 1)
  }
}
