import Foundation

@testable import Persistence

/// The real store with one mistake in it, to show the simulation would notice.
struct FaultyQueue: ListeningQueueStoring {
  enum Fault: CaseIterable {
    /// A drop lands one row short.
    case moveOffByOne
    /// Removing one chapter takes the book's others with it.
    case removesEveryChapter
    /// Undo brings the titles back whole, forgetting which chapters were asked for.
    case undoForgetsChapters
    /// Undo brings them back, and their removed downloads with them.
    case undoForgetsRemovedDownloads
  }

  let store: ListeningQueueStore
  let fault: Fault

  func move(rowID: Int64, to position: Int) async throws {
    try await store.move(rowID: rowID, to: fault == .moveOffByOne ? position - 1 : position)
  }

  func remove(rowID: Int64) async throws {
    if fault == .removesEveryChapter, let row = await store.fetchQueue().first(where: { $0.id == rowID }) {
      try await store.remove(identity: row.identity)
    } else {
      try await store.remove(rowID: rowID)
    }
  }

  func restore(token: ListeningQueueRestoreToken) async throws {
    let entries = token.entries.map {
      ListeningQueueRestoreToken.Entry(
        identity: $0.identity, chapter: fault == .undoForgetsChapters ? nil : $0.chapter,
        downloadDeclinedAt: fault == .undoForgetsRemovedDownloads ? nil : $0.downloadDeclinedAt)
    }
    try await store.restore(
      token: ListeningQueueRestoreToken(accountId: token.accountId, revision: token.revision, entries: entries))
  }

  func append(
    identity: ListeningIdentity, chapter: ListeningQueueChapter?
  ) async throws -> ListeningQueueAppendOutcome { try await store.append(identity: identity, chapter: chapter) }

  func insertNext(identity: ListeningIdentity, chapter: ListeningQueueChapter?) async throws {
    try await store.insertNext(identity: identity, chapter: chapter)
  }

  func insertNext(identities: [ListeningIdentity]) async throws -> [ListeningIdentity] {
    try await store.insertNext(identities: identities)
  }

  func remove(identity: ListeningIdentity) async throws { try await store.remove(identity: identity) }

  func clear() async throws -> ListeningQueueRestoreToken { try await store.clear() }

  func peekNextLive() async -> ListeningQueueItem? { await store.peekNextLive() }

  func acknowledgeStarted(identity: ListeningIdentity, rowID: Int64?) async throws {
    try await store.acknowledgeStarted(identity: identity, rowID: rowID)
  }

  func acknowledgeStarted(
    identity: ListeningIdentity, rowID: Int64?, returning displaced: ListeningIdentity
  ) async throws -> Bool {
    try await store.acknowledgeStarted(identity: identity, rowID: rowID, returning: displaced)
  }
}
