import ReaderCore

/// The AppModel-facing progress seam. Its production implementation is composed from the
/// ebook-safe Persistence DAO; the model never imports GRDB or a record type.
public protocol ReaderProgressAccessing: Sendable {
  func fetchRestoreTarget(itemID: String) async throws -> ReaderRestoreTarget?
  func write(position: ReadingPosition, ebookLocation: String?, itemID: String) async throws
  func markEbookAsFinished(itemID: String) async throws
  /// Requests an outbox drain and waits for it. The reader calls this when it goes to the
  /// background, after flushing its position, so the send runs while the process is still alive.
  func requestSync() async
  /// Stores the first block on screen beside the saved position.
  /// Device-only; conformers that keep no anchor drop it.
  func write(anchor: ReadingAnchor, itemID: String) async throws
  /// The stored anchor, whatever position it was taken with; callers check it against the saved
  /// position before trusting it.
  func fetchAnchor(itemID: String) async throws -> ReadingAnchor?
}

extension ReaderProgressAccessing {
  /// Conformers with nothing to send leave this as a no-op.
  public func requestSync() async {}

  /// Conformers that keep no anchor drop it.
  public func write(anchor: ReadingAnchor, itemID: String) async throws {}

  public func fetchAnchor(itemID: String) async throws -> ReadingAnchor? { nil }
}

public struct NoOpReaderProgressAccess: ReaderProgressAccessing, Sendable {
  public init() {}
  public func fetchRestoreTarget(itemID: String) async throws -> ReaderRestoreTarget? { nil }
  public func write(position: ReadingPosition, ebookLocation: String?, itemID: String) async throws {}
  public func markEbookAsFinished(itemID: String) async throws {}
}
