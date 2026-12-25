import Foundation
import GRDB
import Testing

@testable import Persistence

/// v120 created the Recently Played tables on development installs; v122 removes them.
struct RecentlyPlayedRemovalMigrationTests {
  @Test func v122DropsTheRecentlyPlayedTables() throws {
    var configuration = Configuration()
    configuration.prepareDatabase { SchemaV1.registerSearchFunctions($0) }
    let queue = try DatabaseQueue(configuration: configuration)
    try SchemaV1.migrator().migrate(queue, upTo: "v121")
    func tables() throws -> Set<String> {
      try queue.read {
        Set(
          try String.fetchAll(
            $0, sql: "SELECT name FROM sqlite_master WHERE name LIKE '%RecentlyPlayed%'"))
      }
    }
    #expect(try tables().contains("rssRecentlyPlayed"))
    #expect(try tables().contains("podcastRecentlyPlayed"))
    try SchemaV1.migrator().migrate(queue)
    #expect(try tables().isEmpty)
  }
}
