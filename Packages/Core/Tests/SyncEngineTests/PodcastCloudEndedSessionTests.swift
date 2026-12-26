import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import SyncEngine

/// What an ended session leaves in the database: the server's record archives, which only that
/// session could use, and the file space they took.
@Suite struct PodcastCloudEndedSessionTests {
  typealias Device = PodcastCloudEntitySyncTests.Device
  private let key = PodcastCloudRecordNameKey.mint()

  private static func addArchives(
    _ count: Int, bytes: Int, namespace: String, to database: AppDatabase
  ) async throws {
    try await database.writeAsync { db in
      for index in 0..<count {
        try db.execute(
          sql: """
            INSERT INTO podcastCloudSystemFields (namespace, recordName, generation, archive)
            VALUES (?, ?, 1, randomblob(?))
            """, arguments: [Data(namespace.utf8), "v1.state.\(index)", bytes])
      }
    }
  }

  private static func archiveNamespaces(_ database: AppDatabase) async throws -> [Data: Int] {
    try await database.readAsync { db in
      let rows = try Row.fetchAll(
        db, sql: "SELECT namespace, COUNT(*) AS n FROM podcastCloudSystemFields GROUP BY namespace")
      return Dictionary(uniqueKeysWithValues: rows.map { ($0["namespace"], $0["n"]) })
    }
  }

  @Test func aSessionDropsTheArchivesOfEndedSessionsAndKeepsItsOwn() async throws {
    let server = FakePodcastCloudServer()
    var device = try await Device.make(key: key, server: server)
    try await device.subscribe()
    try await PodcastCloudEntitySyncTests.settle([device])
    let current = try PodcastCloudSyncCoordinator.namespace(for: PodcastCloudEntitySyncTests.fence)
    let own = try #require(try await Self.archiveNamespaces(device.database)[current])
    try await Self.addArchives(2_500, bytes: 8, namespace: "epoch-0", to: device.database)
    try await Self.addArchives(3, bytes: 8, namespace: "epoch-9", to: device.database)
    // Unsent work of an ended session is the listener's, not a cache, and stays.
    try await device.database.writeAsync { db in
      try db.execute(
        sql: """
          INSERT INTO podcastCloudOutbox (recordName, generation, payload, namespace, operation)
          VALUES ('v1.state.old', 1, ?, ?, 'save')
          """, arguments: [Data([1]), Data("epoch-0".utf8)])
    }

    try await device.relaunch()
    await device.coordinator.housekeeping?.value

    #expect(try await Self.archiveNamespaces(device.database) == [current: own])
    let unsent = try await device.database.readAsync { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM podcastCloudOutbox WHERE recordName = 'v1.state.old'")
    }
    #expect(unsent == 1)
    #expect(await device.coordinator.currentStatus == .upToDate)
    try await PodcastCloudEntitySyncTests.expectQuiet([device], server: server)
  }

  /// SQLite keeps deleted pages in the file, so dropping the archives alone frees nothing.
  @Test func droppingALotOfArchivesShrinksTheFile() async throws {
    try await withOnDiskDatabases { scope in
      let database = try scope.open("whirr.sqlite")
      try await Self.addArchives(3_000, bytes: 12_000, namespace: "epoch-0", to: database)
      let url = scope.url("whirr.sqlite")
      let before = try Self.bytesOnDisk(url)
      #expect(before > 30_000_000)

      let server = FakePodcastCloudServer()
      let device = try await Device.make(key: key, server: server, database: database)
      try await device.subscribe()
      try await PodcastCloudEntitySyncTests.settle([device])
      await device.coordinator.housekeeping?.value

      #expect(try Self.bytesOnDisk(url) < before / 4)
      #expect(try await device.feedID() != nil)
      let intact = try await database.readAsync { db in
        try String.fetchOne(db, sql: "PRAGMA integrity_check")
      }
      #expect(intact == "ok")
    }
  }

  private static func bytesOnDisk(_ url: URL) throws -> Int {
    try ["", "-wal"].reduce(0) { total, suffix in
      let path = url.path + suffix
      guard FileManager.default.fileExists(atPath: path) else { return total }
      return total + (try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int ?? 0)
    }
  }
}
