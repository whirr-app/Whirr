import Foundation
import GRDB

/// Library pulls are observed through their completed runs. These signals cover the writers
/// outside a pull, after commit, and only while Spotlight upkeep is listening.
extension AppDatabase {
  private var observesCatalogue: Bool { catalogueListeners.withLock { !$0.isEmpty } }

  func catalogueChanged(_ library: Int64, in db: Database) {
    guard observesCatalogue else { return }
    db.afterNextTransaction(onCommit: { [weak self] _ in
      let listeners = self?.catalogueListeners.withLock { Array($0.values) } ?? []
      for listener in listeners { listener.yield(library) }
    })
  }

  func standaloneWrites() -> AsyncStream<Int64> {
    AsyncStream { stream in
      let id = UUID()
      catalogueListeners.withLock { $0[id] = stream }
      stream.onTermination = { [weak self] _ in
        self?.catalogueListeners.withLock { $0[id] = nil }
      }
    }
  }

  /// Runs a write to these items outside a pull, then signals each library whose Spotlight rows
  /// for them changed. Metadata backfill batches and search results mostly repeat what is indexed.
  func signalingCatalogueChanges<T>(
    account: Int64, items: [String], in db: Database, _ write: () throws -> T
  ) throws -> T {
    guard observesCatalogue, !items.isEmpty else { return try write() }
    let args: StatementArguments = ["account": account, "ids": try SpotlightLibraryReader.json(Set(items))]
    func rows() throws -> [String: SpotlightLibraryEntry] {
      let entries = try SpotlightLibraryReader.catalogue(db, args, scope: .selected)
      return Dictionary(
        entries.map { (($0.libraryID ?? "") + "/" + $0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
    }
    let before = try rows()
    let result = try write()
    let after = try rows()
    let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    let libraries = Set(changed.compactMap { (before[$0] ?? after[$0])?.libraryID })
    guard !libraries.isEmpty else { return result }
    let ids = try Int64.fetchAll(
      db,
      sql: "SELECT id FROM library WHERE accountId = ? AND serverLibraryId IN (SELECT value FROM json_each(?))",
      arguments: [account, try SpotlightLibraryReader.json(libraries)])
    for id in ids { catalogueChanged(id, in: db) }
    return result
  }
}
