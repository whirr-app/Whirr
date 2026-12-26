import Foundation
import GRDB

public struct SpotlightDomainStore: Sendable {
  private let database: AppDatabase
  private let account: Int64?
  public init(database: AppDatabase, account: Int64?) {
    self.database = database
    self.account = account
  }

  public func digests() async throws -> [String: String] {
    try await database.readAsync { db in
      let rows = try Row.fetchAll(
        db, sql: "SELECT domain,digest FROM spotlightIndexDomain WHERE accountId IS ? AND entryCount >= 0",
        arguments: [account])
      return Dictionary(uniqueKeysWithValues: rows.map { ($0["domain"] as String, $0["digest"] as String) })
    }
  }

  /// Empty digest means an interrupted replacement. Retain its domain so even a subsequently
  /// removed library will get a delete on retry.
  public func record(domain: String, digest: String, count: Int) async throws {
    try await database.writeAsync { db in
      try db.execute(
        sql: """
          INSERT OR REPLACE INTO spotlightIndexDomain (domain,accountId,digest,entryCount,writtenAt)
          VALUES (?,?,?,?,?)
          """, arguments: [domain, account, digest, count, Date()])
    }
  }

  public func forget(_ domain: String) async throws {
    try await database.writeAsync { db in
      try db.execute(
        sql: "DELETE FROM spotlightIndexDomain WHERE domain=? AND accountId IS ?", arguments: [domain, account])
    }
  }

  /// The sentinel has no searchable items. Store the last acknowledged batch independently of
  /// the domain so removing that domain cannot lose the generation for every other one.
  public func generation(binding: String) async throws -> Data? {
    try await database.readAsync { db in
      let state = try String.fetchOne(
        db, sql: "SELECT digest FROM spotlightIndexDomain WHERE domain=? AND accountId IS ?",
        arguments: [binding, account])
      return state.flatMap { Data(base64Encoded: $0) }
    }
  }

  public func invalidate() async throws {
    try await database.writeAsync { db in
      try db.execute(sql: "UPDATE spotlightIndexDomain SET digest='' WHERE accountId IS ?", arguments: [account])
    }
  }
}
