import CryptoKit
import Foundation
import Persistence

@MainActor public protocol SearchIndexWriting: AnyObject {
  func clientState() async throws -> Data?
  func delete(domain: String) async throws
  /// Returns how many of the entries should have a cover but were written without one.
  func write(_ entries: [SpotlightLibraryEntry], domain: String, expected: Data?, state: Data) async throws -> Int
  /// How many of the entries would be written without their cover now. Reads the local cache only.
  func missingCovers(_ entries: [SpotlightLibraryEntry]) async throws -> Int
}

public struct LibraryIndexCoordinator: Sendable {
  let binding: String
  let store: SpotlightDomainStore

  public init(binding: String, store: SpotlightDomainStore) {
    self.binding = binding
    self.store = store
  }

  private struct IndexedFields: Encodable {
    let id: String
    let text: [String?]
    let numbers: [Double?]
    init(_ entry: SpotlightLibraryEntry, _ id: String) {
      self.id = id
      text = [
        entry.title, entry.author, entry.series, entry.narrator, entry.showTitle, entry.artworkItemID,
        entry.artworkURL?.absoluteString,
      ]
      numbers = [
        entry.duration, entry.publishedAt?.timeIntervalSince1970, entry.bookCount.map(Double.init),
        entry.serverUpdatedAt?.timeIntervalSince1970,
      ]
    }
  }

  private struct Batch: Sendable {
    let rows: [SpotlightLibraryEntry]
    let digest: String
  }

  private struct Plan: Sendable {
    let groups: [String: Batch]
    let ids: Set<String>
  }

  /// Compute off the main actor. Sorting before hashing makes reorder-only updates cheap. Episodes
  /// get a domain per show and library rows one of 64 per library, so a change rewrites only its
  /// own share.
  private func makePlan(_ entries: [SpotlightLibraryEntry]) async throws -> Plan {
    var groups: [String: [(String, SpotlightLibraryEntry)]] = [:]
    var ids = Set<String>()
    var shows: [String: String] = [:]
    for row in Self.lendingCovers(entries) {
      try Task.checkCancellation()
      guard let id = LibraryEntityID(row)?.rawValue else { continue }
      ids.insert(id)
      let domain: String
      if row.kind == .episode {
        let show = row.feedFingerprint.map { "rss:" + $0 } ?? "abs:" + row.itemID
        domain = shows[show] ?? LibraryEntityID.personalDomain(binding: binding, show: show)
        shows[show] = domain
      } else if let library = row.libraryID {
        domain = LibraryEntityID.catalogueDomain(binding: binding, library: library, entity: id)
      } else {
        domain = binding + ".native"
      }
      groups[domain, default: []].append((id, row))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let batches = try groups.mapValues { values in
      let ordered = values.sorted { $0.0 < $1.0 }
      let data = try encoder.encode(ordered.map { IndexedFields($0.1, $0.0) })
      return Batch(rows: ordered.map { $0.1 }, digest: Data(SHA256.hash(data: data)).base64EncodedString())
    }
    return Plan(groups: batches, ids: ids)
  }

  /// A series has no cover of its own, so it borrows its first book's, as Library does.
  static func lendingCovers(_ entries: [SpotlightLibraryEntry]) -> [SpotlightLibraryEntry] {
    guard entries.contains(where: { $0.kind == .series }) else { return entries }
    var first: [String: (sequence: Double, book: SpotlightLibraryEntry)] = [:]
    func key(_ library: String?, _ name: String) -> String { (library ?? "") + "\u{1F}" + name }
    for book in entries where book.kind == .book || book.kind == .ebook {
      guard let series = LibraryEntityGrouping.seriesDescriptor(from: book.series) else { continue }
      let sequence = series.sequence ?? .infinity
      let key = key(book.libraryID, series.key)
      if let held = first[key],
        (held.sequence, held.book.title, held.book.itemID) <= (sequence, book.title, book.itemID)
      {
        continue
      }
      first[key] = (sequence, book)
    }
    return entries.map { row in
      guard row.kind == .series,
        let lender = first[key(row.libraryID, LibraryEntityGrouping.normalized(row.title))]
      else { return row }
      return row.borrowingCover(of: lender.book)
    }
  }

  /// What a domain's row records: its content digest and how many covers the write lacked. Covers
  /// are cached after the first fill, so a full pass rewrites a domain once more of them exist.
  private struct Recorded {
    let digest: String
    let missing: Int
    init(digest: String, missing: Int) {
      self.digest = digest
      self.missing = missing
    }
    init(_ value: String) {
      let parts = value.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
      digest = String(parts[0])
      missing = parts.count == 2 ? Int(parts[1]) ?? 0 : 0
    }
    var value: String { missing == 0 ? digest : "\(digest)|\(missing)" }
  }

  @MainActor private func domainsGainingCovers(
    _ groups: [String: Batch], _ old: [String: String], writer: any SearchIndexWriting
  ) async throws -> Set<String> {
    var gaining = Set<String>()
    for (domain, value) in old {
      let recorded = Recorded(value)
      guard recorded.missing > 0, let batch = groups[domain], batch.digest == recorded.digest else { continue }
      try Task.checkCancellation()
      if try await writer.missingCovers(batch.rows) < recorded.missing { gaining.insert(domain) }
    }
    return gaining
  }

  public struct IndexLost: Error {}

  /// An empty scoped result deletes only domains this read was authoritative for.
  private func owned(_ old: [String: String], _ changes: Set<LibraryIndexChange>) -> [String: String] {
    if changes.contains(.full) { return old }
    let libraries = Set(
      changes.compactMap { change -> String? in
        guard case .catalogue(let library) = change else { return nil }
        return LibraryEntityID.domain(binding: binding, library: library) + "-b"
      })
    return old.filter { domain, _ in
      libraries.contains { domain.hasPrefix($0) }
        || (changes.contains(.nativeCatalogue) && domain == binding + ".native")
        || (changes.includesPersonal && domain.hasPrefix(binding + ".episodes-"))
    }
  }

  /// Returns every id the index should hold, built off the main actor. When every digest matches
  /// and nothing was requested, makes no index call at all unless `verify` asks for the
  /// client-state check (the first pass of a graph).
  @discardableResult
  @MainActor public func reconcile(
    _ entries: [SpotlightLibraryEntry], writer: any SearchIndexWriting, requested: Set<String> = [],
    rebuild: SpotlightLibraryEntry.Kind? = nil, verify: Bool = false, changes: Set<LibraryIndexChange> = [.full]
  ) async throws -> Set<String> {
    let plan = try await makePlan(entries)
    let groups = plan.groups
    var old = owned(try await store.digests(), changes)
    let gaining =
      changes.contains(.full) ? try await domainsGainingCovers(groups, old, writer: writer) : []
    func replaces(_ domain: String) -> Bool {
      let batch = groups[domain]
      return gaining.contains(domain) || old[domain].map { Recorded($0).digest } != batch?.digest
        || (rebuild != nil && batch?.rows.contains { $0.kind == rebuild } == true)
    }
    let domains = Set(old.keys).union(groups.keys).sorted()
    guard verify || !requested.isEmpty || domains.contains(where: replaces) else { return plan.ids }
    var state = try await writer.clientState()
    if try await invalidateIfLost(state) {
      guard changes.contains(.full) else { throw IndexLost() }
      old = try await store.digests()
    }
    let prefix = Data((binding + ":").utf8)
    for domain in domains {
      try Task.checkCancellation()
      let batch = groups[domain]
      let replace = replaces(domain)
      // A targeted repair leaves the rest of its domain, and so its gaps, as they were.
      var missing = replace ? 0 : old[domain].map { Recorded($0).missing } ?? 0
      let rows: [SpotlightLibraryEntry]
      if replace {
        rows = batch?.rows ?? []
      } else {
        guard !requested.isEmpty, let batch else { continue }
        rows = batch.rows.filter { row in
          guard let id = LibraryEntityID(row) else { return false }
          return requested.contains(id.rawValue)
        }
        guard !rows.isEmpty else { continue }
      }
      // Even a targeted repair must leave a durable retry if the system interrupts it.
      try await store.record(domain: domain, digest: "", count: 0)
      try Task.checkCancellation()
      if replace { try await writer.delete(domain: domain) }
      guard let batch else {
        try await store.forget(domain)
        continue
      }
      for start in stride(from: 0, to: rows.count, by: 200) {
        try Task.checkCancellation()
        let end = min(start + 200, rows.count)
        let next = prefix + Data(UUID().uuidString.utf8)
        let gaps = try await writer.write(Array(rows[start..<end]), domain: domain, expected: state, state: next)
        if replace { missing += gaps }
        try await store.record(domain: binding, digest: next.base64EncodedString(), count: -1)
        state = next
      }
      let recorded = Recorded(digest: batch.digest, missing: missing)
      try await store.record(domain: domain, digest: recorded.value, count: batch.rows.count)
    }
    return plan.ids
  }

  /// The launch and foreground check, without reading the library. True when a lost or replaced
  /// index held domains this store recorded: every digest is cleared and a refill must follow.
  @MainActor public func indexLost(writer: any SearchIndexWriting) async throws -> Bool {
    let recorded = try await store.digests()
    return try await invalidateIfLost(writer.clientState()) && !recorded.isEmpty
  }

  private func invalidateIfLost(_ state: Data?) async throws -> Bool {
    let recorded = try await store.generation(binding: binding)
    guard state == nil || state != recorded else { return false }
    try await store.invalidate()
    return true
  }
}
