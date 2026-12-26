import ABSApi
import Foundation
import Testing

@testable import WatchPlayback

/// What an answered upload says about the server's rows.
@Suite struct WatchAcceptedUploadsTests {
  private func session(
    _ id: String, _ itemID: String, episodeID: String? = nil, at position: Double, duration: Double? = 600,
    updatedAt: TimeInterval = 5_000
  ) -> LocalPlaybackSession {
    LocalPlaybackSession(
      id: id, libraryItemID: itemID, episodeID: episodeID, duration: duration, currentTime: position,
      timeListening: 60, startedAt: Date(timeIntervalSince1970: 4_000),
      updatedAt: Date(timeIntervalSince1970: updatedAt))
  }

  private func row(
    _ itemID: String, episodeID: String? = nil, position: Double, isFinished: Bool = false
  ) -> MediaProgress {
    MediaProgress(
      libraryItemID: itemID, episodeID: episodeID, mediaItemID: nil, mediaItemType: nil, duration: 600,
      progress: position / 600, currentTime: position, isFinished: isFinished, hideFromContinueListening: false,
      ebookLocation: "page", ebookProgress: 0.5, lastUpdate: Date(timeIntervalSince1970: 1_000), startedAt: nil,
      finishedAt: nil, serverProgressID: "row-\(itemID)")
  }

  private func uploads(_ batch: [LocalPlaybackSession], refused: Set<String> = [], failed: Set<String> = [])
    -> WatchAcceptedUploads
  {
    let ids = Set(batch.map(\.id))
    return WatchAcceptedUploads(
      batch: batch,
      outcome: LocalSessionSyncOutcome(
        acknowledged: ids.subtracting(failed), unacknowledged: failed, progressNotSynced: refused))
  }

  @Test func onlyATitleLeftUnfinishedAtItsEndNeedsAFinish() {
    let batch = [
      session("a", "new", at: 600), session("b", "show", episodeID: "new", at: 595),
      session("c", "known", at: 600), session("d", "short", at: 590),
      session("e", "unmeasured", at: 600, duration: nil),
      session("f", "refused", at: 600), session("g", "failed", at: 600),
      session("h", "resent", at: 600), session("i", "finished", at: 600),
    ]
    let rows = [
      row("known", position: 10), row("show", episodeID: "another", position: 10), row("resent", position: 600),
      row("finished", position: 600, isFinished: true),
    ]
    let unfinished = uploads(batch, refused: ["f", "h", "i"], failed: ["g"]).needingAFinish(after: rows)
    #expect(unfinished.map(\.id) == ["a", "b", "h"])
  }

  @Test func acceptedPlacesReplaceTheRowsReadBefore() throws {
    let batch = [
      session("a", "book", at: 300), session("b", "book", at: 400, updatedAt: 6_000), session("c", "new", at: 600),
      session("d", "refused", at: 500), session("e", "failed", at: 500),
    ]
    let before = [row("other", position: 5), row("book", position: 100), row("refused", position: 50)]
    let after = uploads(batch, refused: ["d"], failed: ["e"]).applied(to: before)

    #expect(after.map(\.libraryItemID) == ["other", "book", "refused", "new"])
    #expect(after.map(\.currentTime) == [5, 400, 50, 600])
    #expect(after.map(\.isFinished) == [false, false, false, true])
    let book = try #require(after.first { $0.libraryItemID == "book" })
    #expect(book.lastUpdate == Date(timeIntervalSince1970: 6_000))
    #expect(book.ebookLocation == "page" && book.serverProgressID == "row-book")
  }

  @Test(arguments: [(100.0, true), (300.0, false)])
  func aTitleMarkedFinishedElsewhereStaysFinishedUnlessItsPlaceMoves(position: Double, isFinished: Bool) throws {
    let before = [row("book", position: 100, isFinished: true)]
    let after = uploads([session("a", "book", at: position)]).applied(to: before)

    #expect(after.map(\.currentTime) == [position])
    #expect(after.map(\.isFinished) == [isFinished])
  }
}
