import Foundation
import GRDB
import SyncEngine
import TestSupport
import Testing

@testable import AppModel
@testable import Persistence

/// Runs one history against the real store and model over an on-disk database, and against the
/// plain list, and compares them after every step.
@MainActor
final class UpNextEditSimulation {
  struct Failure: Error, CustomStringConvertible { let description: String }

  /// What this history reached, of the `reachable`, so a hunt that goes quiet shows.
  private(set) var reached: Set<String> = []
  static let reachable: Set = [
    "a removed download stayed removed", "a swap returned the title it displaced", "a title was refused",
    "a withdrawn title stayed queued", "cleared with a withdrawn title", "one form of a book replaced the other",
    "relaunched after a clear", "undo came too late", "undo put rows back", "unfollowed",
  ]

  /// Stands between the model and the store, for a planted fault.
  typealias Fault = @Sendable (ListeningQueueStore) -> any ListeningQueueStoring

  private let directory: URL
  private let fault: Fault
  private let clock = FakeSyncClock(now: Date(timeIntervalSince1970: 1_800_000_000))
  private var database: AppDatabase
  private var store: ListeningQueueStore
  private var model: ListeningQueueModel
  private var accountID: Int64 = 0
  private var feedID: Int64 = 0
  private var plan = UpNextPlan()

  init(fault: @escaping Fault = { $0 }) async throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("UpNextEdit-\(UUID().uuidString)", isDirectory: true)
    self.fault = fault
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try await Self.library.value.write(to: directory.appendingPathComponent("whirr.sqlite"))
    database = try Self.open(directory)
    (accountID, feedID) = try await database.readAsync { db in
      (
        try Int64.fetchOne(db, sql: "SELECT id FROM account") ?? 0,
        try Int64.fetchOne(db, sql: "SELECT id FROM rssFeed") ?? 0
      )
    }
    store = ListeningQueueStore(database: database, accountId: accountID)
    model = ListeningQueueModel(reading: store, storing: fault(store), clock: clock)
  }

  deinit { try? FileManager.default.removeItem(at: directory) }

  private static func open(_ directory: URL) throws -> AppDatabase {
    try AppDatabase.onDisk(
      at: directory.appendingPathComponent("whirr.sqlite"), fileAttributes: POSIXFileAttributeApplier())
  }

  /// Nil when every step matched.
  func run(_ edits: [UpNextEdit], patience: TimeInterval = 5) async throws -> String? {
    for (step, edit) in edits.enumerated() {
      do {
        try await apply(edit)
        try await check(patience: patience)
      } catch let failure as Failure {
        return "step \(step) \(edit): \(failure)"
      }
    }
    return nil
  }

  // MARK: - Doing

  private func apply(_ edit: UpNextEdit) async throws {
    switch edit {
    case .add(let title, let chapter): try await add(title, chapter: chapter)
    case .playNext(let title, let chapter): try await playNext(title, chapter: chapter)
    case .playNextTogether(let titles): try await playNextTogether(titles)
    case .remove(let row):
      guard let row = try await shown(row) else { return }
      plan.rows.remove(at: row.index)
      plan.changed()
      await model.remove(rowID: row.id)
      try accepted()
    case .move(let row, let position):
      guard let row = try await shown(row) else { return }
      let moved = plan.rows.remove(at: row.index)
      plan.rows.insert(moved, at: min(max(position, 0), plan.rows.count))
      plan.changed()
      await model.move(rowID: row.id, to: position)
      try accepted()
    case .removeGoneRow:
      await model.remove(rowID: 9_999)
      try accepted()
    case .markFinished(let title):
      if plan.rows.contains(where: { $0.title == title }) {
        plan.rows.removeAll { $0.title == title }
        plan.changed()
      }
      try await store.remove(identity: identity(title))
    case .clear:
      if plan.withdrawn.isDisjoint(with: plan.rows.map(\.title)) == false { note("cleared with a withdrawn title") }
      let before = UpNextPlan.Cleared(rows: plan.rows, declined: plan.declined)
      plan.rows = []
      plan.changed()
      plan.cleared = before
      plan.offersUndo = true
      await model.clear()
      try expect(model.actionErrorMessage == nil, "Clear reported a failure")
    case .undo: try await undo()
    case .wait:
      clock.advance(by: ListeningQueueModel.clearUndoLifetime)
      plan.offersUndo = false
    case .start(let row, let returning): try await start(row, returning: returning)
    case .removeDownload(let title):
      guard plan.exists(title) else { return }
      if plan.rows.contains(where: { $0.title == title }) { plan.declined.insert(title) }
      let identity = identity(title)
      try await store.declineDownloads(itemID: identity.itemID, episodeID: identity.episodeID, at: clock.now())
    case .withdraw(let title):
      guard plan.exists(title) else { return }
      plan.withdrawn.insert(title)
      try await setWithdrawn()
    case .revive(let title):
      guard plan.exists(title) else { return }
      plan.withdrawn.remove(title)
      try await setWithdrawn()
    case .unfollow: try await unfollow()
    case .relaunch: try await relaunch()
    }
  }

  /// The model queues whole titles; chapters go to the store from the chapter list.
  private func add(_ title: Int, chapter: Int?) async throws {
    let row = UpNextPlan.Row(title: title, chapter: chapter)
    let accepts = plan.accepts(title)
    let replaces = plan.rows.contains { $0.title == title && ($0.chapter == nil) != (chapter == nil) }
    let isNew = accepts && plan.add(row)
    if isNew { plan.changed() }
    if isNew, replaces { note("one form of a book replaced the other") }
    if let chapter {
      let outcome = try? await store.append(identity: identity(title), chapter: UpNextTitle.chapter(chapter))
      let expected: ListeningQueueAppendOutcome? =
        accepts == false ? nil : isNew ? (replaces ? .replaced : .appended) : .alreadyQueued
      try expect(outcome == expected, "adding said \(String(describing: outcome))")
    } else {
      await model.append(identity: identity(title))
      try accepts ? accepted() : refused()
    }
  }

  private func playNext(_ title: Int, chapter: Int?) async throws {
    let accepts = plan.accepts(title)
    if accepts {
      plan.putFirst(.init(title: title, chapter: chapter))
      plan.changed()
    }
    if let chapter {
      let done: Void? = try? await store.insertNext(
        identity: identity(title), chapter: UpNextTitle.chapter(chapter))
      try expect((done != nil) == accepts, "playing a chapter next was \(done == nil ? "refused" : "accepted")")
    } else {
      await model.insertNext(identity: identity(title))
      try accepts ? accepted() : refused()
    }
  }

  private func playNextTogether(_ titles: [Int]) async throws {
    var wanted: [Int] = []
    for title in titles where plan.accepts(title) && wanted.contains(title) == false { wanted.append(title) }
    for title in wanted.reversed() { plan.putFirst(.init(title: title)) }
    if wanted.isEmpty == false { plan.changed() }
    let skipped = try await store.insertNext(identities: titles.map(identity))
    try expect(
      skipped == titles.filter { plan.accepts($0) == false }.map(identity), "the batch skipped \(skipped)")
  }

  private func undo() async throws {
    let works = plan.offersUndo && plan.cleared != nil
    if works, let cleared = plan.cleared {
      if cleared.rows.isEmpty == false { note("undo put rows back") }
      plan.rows = cleared.rows
      plan.changed()
      plan.declined = cleared.declined
    } else if plan.offersUndo {
      note("undo came too late")
    }
    plan.offersUndo = false
    await model.undoClear()
    try expect(
      model.actionErrorMessage == (works ? nil : ListeningQueueCopy.undoFailed),
      "Undo \(works ? "failed" : "claimed to work")")
    model.dismissActionError()
  }

  private func start(_ row: Int, returning: Int?) async throws {
    guard let row = try await shown(row) else { return }
    let started = plan.rows[row.index]
    let identity = identity(started.title)
    plan.rows.remove(at: row.index)
    plan.changed()
    if let returning {
      let queued = plan.rows.filter { $0.title == returning }
      let returns = plan.accepts(returning) && queued.allSatisfy { $0.chapter == nil }
      if returns {
        plan.putFirst(.init(title: returning))
        note("a swap returned the title it displaced")
      }
      let first = try await store.acknowledgeStarted(
        identity: identity, rowID: row.id, returning: self.identity(returning))
      try expect(first == returns, "the swap said \(first)")
    } else {
      try await store.acknowledgeStarted(identity: identity, rowID: row.id)
    }
  }

  private func setWithdrawn() async throws {
    let withdrawn = Set(plan.withdrawn.map { UpNextTitle.all[$0].id })
    try await database.writeAsync { [plan, feedID] db in
      for (index, title) in UpNextTitle.all.enumerated() where plan.exists(index) {
        let gone = withdrawn.contains(title.id)
        switch title.source {
        case .book:
          try db.execute(sql: "UPDATE item SET softDeleted = ? WHERE serverItemId = ?", arguments: [gone, title.id])
        case .serverEpisode:
          try db.execute(
            sql: "UPDATE podcastEpisode SET softDeleted = ? WHERE serverEpisodeId = ?", arguments: [gone, title.id])
        case .feedEpisode:
          try db.execute(
            sql: "UPDATE rssEpisode SET lastSeenGeneration = ? WHERE feedId = ? AND identityKey = ?",
            arguments: [gone ? 0 : 1, feedID, title.id])
        }
      }
    }
  }

  private func unfollow() async throws {
    guard plan.isFollowing else { return }
    note("unfollowed")
    plan.isFollowing = false
    plan.rows.removeAll { UpNextTitle.all[$0.title].source == .feedEpisode }
    plan.changed()
    try await RSSFeedStore(database: database).unsubscribe(feedId: feedID)
  }

  /// The process ends. Everything asked for is on disk; the offer to undo a Clear is not.
  private func relaunch() async throws {
    if plan.cleared != nil { note("relaunched after a clear") }
    plan.cleared = nil
    plan.offersUndo = false
    database = try Self.open(directory)
    store = ListeningQueueStore(database: database, accountId: accountID)
    model = ListeningQueueModel(reading: store, storing: fault(store), clock: clock)
  }

  // MARK: - Checking

  private func check(patience: TimeInterval) async throws {
    let queue = await store.fetchQueue()
    try expect(queue.map(\.identity) == plan.rows.map { identity($0.title) }, difference(queue))
    try expect(
      queue.map(\.chapter) == plan.rows.map { $0.chapter.map(UpNextTitle.chapter) }, difference(queue))
    try expect(queue.map(\.position) == Array(queue.indices), "positions are \(queue.map(\.position))")
    try expect(Set(queue.map(\.id)).count == queue.count, "two rows share an id")
    let withdrawn = plan.rows.map { plan.withdrawn.contains($0.title) }
    try expect(queue.map(\.isTombstone) == withdrawn, "unavailable rows are \(queue.map(\.isTombstone))")
    if withdrawn.contains(true) { note("a withdrawn title stayed queued") }

    let next = await store.peekNextLive()
    try expect(next?.id == queue.first { $0.isTombstone == false }?.id, "the next title is \(String(describing: next))")
    let live = queue.filter { $0.isTombstone == false }.prefix(3).map(\.id)
    let advance = await store.peekLiveRows(limit: 3).map(\.id)
    try expect(advance == live, "an advance would try \(advance)")
    var home: [Int64]?
    for await rows in store.observeLiveQueue(limit: 3) {
      home = rows.map(\.id)
      break
    }
    try expect(home == live, "Home shows \(home ?? [])")
    var titles: [Int] = []
    for row in plan.rows where plan.declined.contains(row.title) == false && titles.contains(row.title) == false {
      titles.append(row.title)
    }
    if plan.declined.isEmpty == false { note("a removed download stayed removed") }
    let toDownload = try await store.fetchQueueIdentitiesWithoutDownloads()
    try expect(toDownload == titles.map(identity), "Download Up Next would fetch \(toDownload.map(\.itemID))")

    let settled = await awaitCondition("the screen", timeout: patience, recordingIssue: false) {
      model.items == queue && model.state == (queue.isEmpty ? .empty : .loaded)
    }
    guard case .observed = settled else { throw Failure(description: "the screen shows \(model.items.count) rows") }
    try expect(model.canUndoClear == plan.offersUndo, "Undo is \(model.canUndoClear ? "" : "not ")offered")
  }

  private func difference(_ queue: [ListeningQueueItem]) -> String {
    "asked for \(plan.rows), got \(queue.map { "\($0.identity.episodeID ?? $0.identity.itemID)\($0.chapter.map { "@\(Int($0.start))" } ?? "")" })"
  }

  /// The model took an edit, which ends any offer to undo a Clear, even if the edit changed nothing.
  private func accepted() throws {
    plan.offersUndo = false
    try expect(model.actionErrorMessage == nil, "a good edit reported a failure")
  }

  private func refused() throws {
    note("a title was refused")
    try expect(model.actionErrorMessage == ListeningQueueCopy.editFailed, "a refused edit reported nothing")
    model.dismissActionError()
  }

  private func expect(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if condition == false { throw Failure(description: message()) }
  }

  private func note(_ what: String) { reached.insert(what) }

  /// The row a finger would land on.
  private func shown(_ row: Int) async throws -> (index: Int, id: Int64)? {
    guard plan.rows.isEmpty == false else { return nil }
    let index = row % plan.rows.count
    return (index, model.items[index].id)
  }

  private func identity(_ title: Int) -> ListeningIdentity {
    let title = UpNextTitle.all[title]
    let identity: ListeningIdentity? =
      switch title.source {
      case .book: .audiobook(itemID: title.id)
      case .serverEpisode: .podcastEpisode(itemID: "served-show", episodeID: title.id)
      case .feedEpisode: .rssEpisode(feedID: feedID, episodeID: title.id)
      }
    return identity!
  }

  // MARK: - The library

  /// A migrated store file holding every title. Made once, since migrating takes longer than a history.
  private static let library = Task { () -> Data in
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("UpNextLibrary-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try AppDatabase.inMemory()
    try await database.writeAsync { db in try seed(db) }
    let file = directory.appendingPathComponent("library.sqlite")
    try await database.dbWriter.writeWithoutTransaction { db in
      try db.execute(sql: "VACUUM INTO ?", arguments: [file.path])
    }
    return try Data(contentsOf: file)
  }

  nonisolated private static func seed(_ db: Database) throws {
    var account = AccountRecord(
      clientUUID: "client", serverBaseURL: "https://abs.example", serverUserId: "user", serverVersion: "2.35.1")
    try account.insert(db)
    var library = LibraryRecord(
      accountId: account.id!, serverLibraryId: "library", mediaType: "book", name: "Library")
    try library.insert(db)
    for title in UpNextTitle.all where title.isBook {
      var book = ItemRecord(
        accountId: account.id!, libraryId: library.id!, serverItemId: title.id, mediaKind: "book",
        title: title.id, sortTitle: title.id, author: "Author", numAudioFiles: 1)
      try book.insert(db)
    }
    var show = ItemRecord(
      accountId: account.id!, libraryId: library.id!, serverItemId: "served-show", mediaKind: "podcast",
      title: "Served", sortTitle: "served")
    try show.insert(db)
    var feed = RSSFeedRecord(
      feedURL: "https://rss.example/feed.xml", title: "Fed",
      subscribedAt: Date(timeIntervalSince1970: 1_700_000_000), refreshGeneration: 1)
    try feed.insert(db)
    for title in UpNextTitle.all {
      switch title.source {
      case .book: break
      case .serverEpisode:
        var episode = PodcastEpisodeRecord(
          accountId: account.id!, itemId: show.id!, serverEpisodeId: title.id, title: title.id,
          lastSeenGeneration: 1)
        try episode.insert(db)
      case .feedEpisode:
        var episode = RSSEpisodeRecord(
          feedId: feed.id!, identityKey: title.id, title: title.id,
          enclosureURL: "https://rss.example/\(title.id).mp3", lastSeenGeneration: 1)
        try episode.insert(db)
      }
    }
  }
}
