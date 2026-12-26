import Foundation
import GRDB
import SyncEngine
import TestSupport

@testable import AppModel
@testable import Persistence

/// One thing done to Up Next, or to a title in it, without playing anything to its end.
enum UpNextEdit: Sendable {
  /// Titles are numbered as `UpNextTitle.all` lists them; rows by where they sit when it happens.
  case add(Int, chapter: Int?)
  case playNext(Int, chapter: Int?)
  case playNextTogether([Int])
  case remove(row: Int)
  case move(row: Int, to: Int)
  /// Takes out a row the screen still shows although it has just gone.
  case removeGoneRow
  case markFinished(Int)
  case clear, undo
  /// Longer than the Undo stays on offer.
  case wait
  /// A row starts playing: it leaves, and with `returning` the title it displaced comes back.
  case start(row: Int, returning: Int?)
  case removeDownload(Int)
  /// The title leaves its library or feed, or comes back to it.
  case withdraw(Int)
  case revive(Int)
  case unfollow
  case relaunch

  static func random(using random: inout SeededGenerator) -> UpNextEdit {
    let title = Int.random(in: 0..<UpNextTitle.all.count, using: &random)
    let row = Int.random(in: 0..<9, using: &random)
    let chapter = Bool.random(using: &random) ? Int.random(in: 0..<3, using: &random) : nil
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<24: return .add(title, chapter: UpNextTitle.all[title].isBook ? chapter : nil)
    case 24..<36: return .playNext(title, chapter: UpNextTitle.all[title].isBook ? chapter : nil)
    case 36..<41:
      return .playNextTogether(
        (0..<3).map { _ in Int.random(in: 0..<UpNextTitle.all.count, using: &random) })
    case 41..<49: return .remove(row: row)
    case 49..<62: return .move(row: row, to: Int.random(in: -1..<10, using: &random))
    case 62..<64: return .removeGoneRow
    case 64..<67: return .markFinished(title)
    case 67..<72: return .clear
    case 72..<79: return .undo
    case 79..<80: return .wait
    case 80..<87: return .start(row: row, returning: Bool.random(using: &random) ? title : nil)
    case 87..<90: return .removeDownload(title)
    case 90..<93: return .withdraw(title)
    case 93..<96: return .revive(title)
    case 96..<97: return .unfollow
    default: return .relaunch
    }
  }
}

/// The titles a history picks from: two books with chapters, two episodes from the server and
/// three from a followed feed.
struct UpNextTitle: Sendable {
  enum Source: Sendable { case book, serverEpisode, feedEpisode }
  let source: Source
  let id: String

  var isBook: Bool { source == .book }

  static let all = [
    UpNextTitle(source: .book, id: "book-1"), UpNextTitle(source: .book, id: "book-2"),
    UpNextTitle(source: .serverEpisode, id: "served-1"), UpNextTitle(source: .serverEpisode, id: "served-2"),
    UpNextTitle(source: .feedEpisode, id: "fed-1"), UpNextTitle(source: .feedEpisode, id: "fed-2"),
    UpNextTitle(source: .feedEpisode, id: "fed-3"),
  ]

  static func chapter(_ number: Int) -> ListeningQueueChapter {
    ListeningQueueChapter(
      start: Double(number) * 600, end: Double(number + 1) * 600, title: "Chapter \(number + 1)")
  }
}

/// What the listener asked for, kept as a plain list. It knows nothing of rows, positions or
/// transactions in the store; the rules are those the queue's own documentation states.
struct UpNextPlan {
  struct Row: Equatable, CustomStringConvertible {
    var title: Int
    var chapter: Int?

    var description: String { UpNextTitle.all[title].id + (chapter.map { "#\($0)" } ?? "") }
  }

  struct Cleared {
    var rows: [Row]
    var declined: Set<Int>
  }

  var rows: [Row] = []
  var withdrawn: Set<Int> = []
  /// Titles whose download the listener removed by hand while they were queued.
  var declined: Set<Int> = []
  var isFollowing = true
  /// What Undo would bring back, for as long as nothing else has changed the queue.
  var cleared: Cleared?
  /// The model still offers Undo. An edit made elsewhere leaves the offer up, and it then fails.
  var offersUndo = false

  func exists(_ title: Int) -> Bool { isFollowing || UpNextTitle.all[title].source != .feedEpisode }

  /// A withdrawn book is refused. An episode its show has dropped is taken, and waits unavailable:
  /// what the store does today, not a rule it states.
  func accepts(_ title: Int) -> Bool {
    exists(title) && (withdrawn.contains(title) == false || UpNextTitle.all[title].isBook == false)
  }

  /// A book is queued whole or as chapters, never both: the other form gives way.
  mutating func add(_ row: Row) -> Bool {
    if rows.contains(row) { return false }
    if let first = rows.firstIndex(where: { $0.title == row.title && ($0.chapter == nil || row.chapter == nil) }) {
      let kept = rows[..<first].filter { $0.title != row.title }
      let after = rows[first...].filter { $0.title != row.title }
      rows = kept + [row] + after
    } else {
      rows.append(row)
    }
    return true
  }

  mutating func putFirst(_ row: Row) {
    rows.removeAll { $0 == row || ($0.title == row.title && ($0.chapter == nil || row.chapter == nil)) }
    rows.insert(row, at: 0)
  }

  /// The queue changed, so an Undo would no longer put back what was there.
  mutating func changed() {
    cleared = nil
    declined.formIntersection(rows.map(\.title))
  }
}
