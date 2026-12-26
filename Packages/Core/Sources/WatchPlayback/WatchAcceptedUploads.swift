import ABSApi
import Foundation

/// The sessions of one upload that the server answered for, and what follows from them here.
public struct WatchAcceptedUploads: Sendable {
  /// Less than this much left counts as the end, as it does on the server.
  static let endTolerance: Double = 10

  private struct Title: Hashable {
    let itemID: String
    let episodeID: String?
  }

  /// The newest of each title that the server has, whether or not it took the place.
  private let received: [Title: LocalPlaybackSession]
  /// The newest of each title whose place it took.
  private let taken: [Title: LocalPlaybackSession]

  public init(batch: [LocalPlaybackSession], outcome: LocalSessionSyncOutcome) {
    let received = batch.filter { outcome.acknowledged.contains($0.id.lowercased()) }
    self.received = Self.newest(received)
    taken = Self.newest(received.filter { outcome.progressNotSynced.contains($0.id.lowercased()) == false })
  }

  private static func newest(_ sessions: [LocalPlaybackSession]) -> [Title: LocalPlaybackSession] {
    Dictionary(
      sessions.map { (Title(itemID: $0.libraryItemID, episodeID: $0.episodeID), $0) },
      uniquingKeysWith: { $0.updatedAt > $1.updatedAt ? $0 : $1 })
  }

  /// The sessions at their title's end that the server leaves unfinished. It marks a title finished when
  /// an upload moves its row to the end, but not when the upload makes the row (API-CONVENTIONS rule 11).
  ///
  /// - Parameter rows: read before the upload. A row already waiting at the end was made by an earlier
  ///   attempt whose answer was lost.
  public func needingAFinish(after rows: [MediaProgress]) -> [LocalPlaybackSession] {
    let known = Dictionary(
      rows.map { (Title(itemID: $0.libraryItemID, episodeID: $0.episodeID), $0) },
      uniquingKeysWith: { first, _ in first })
    return received.compactMap { title, session -> LocalPlaybackSession? in
      guard Self.isAtTheEnd(session.currentTime, of: session.duration) else { return nil }
      guard let row = known[title] else { return taken[title] }
      let waits = row.isFinished == false && Self.isAtTheEnd(row.currentTime ?? 0, of: row.duration)
      return waits ? session : nil
    }
    .sorted { $0.id < $1.id }
  }

  /// `rows` as the server has them after the upload, for when it cannot be asked again.
  public func applied(to rows: [MediaProgress]) -> [MediaProgress] {
    var remaining = taken
    var result = rows.map { row in
      let title = Title(itemID: row.libraryItemID, episodeID: row.episodeID)
      return remaining.removeValue(forKey: title).map { Self.row(for: $0, replacing: row) } ?? row
    }
    result += remaining.values.sorted { $0.id < $1.id }.map { Self.row(for: $0, replacing: nil) }
    return result
  }

  private static func isAtTheEnd(_ position: Double, of duration: Double?) -> Bool {
    guard let duration, duration > 0 else { return false }
    return duration - position < endTolerance
  }

  private static func row(for session: LocalPlaybackSession, replacing row: MediaProgress?) -> MediaProgress {
    let duration = session.duration ?? row?.duration
    let fraction = duration.flatMap { $0 > 0 ? min(1, session.currentTime / $0) : nil }
    // The server also keeps a finished row finished when an upload leaves its place where it was.
    let isFinished =
      isAtTheEnd(session.currentTime, of: duration)
      || (row?.isFinished == true && row?.currentTime == session.currentTime)
    return MediaProgress(
      libraryItemID: session.libraryItemID, episodeID: session.episodeID, mediaItemID: row?.mediaItemID,
      mediaItemType: row?.mediaItemType, duration: duration, progress: isFinished ? 1 : fraction,
      currentTime: session.currentTime, isFinished: isFinished,
      hideFromContinueListening: row?.hideFromContinueListening ?? false, ebookLocation: row?.ebookLocation,
      ebookProgress: row?.ebookProgress, lastUpdate: session.updatedAt, startedAt: row?.startedAt ?? session.startedAt,
      finishedAt: isFinished ? session.updatedAt : nil, serverProgressID: row?.serverProgressID)
  }
}
