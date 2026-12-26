import Foundation
import Persistence

/// Something the listener can download: a book, or one episode of the show.
enum SimulatedDownload: String, CaseIterable, Sendable {
  /// Two files, so half of it can be wrong.
  case book1
  /// Follows `book1` in its series.
  case book2
  case book3
  case episode1
  case episode2
  case episode3

  struct File: Sendable, Equatable {
    let ino: String
    let size: Int

    /// Distinct for each file, so one saved in another's place shows.
    var contents: Data { Data(repeating: UInt8(size), count: size) }
  }

  static let show = "show"

  var itemID: String {
    switch self {
    case .book1: "book-1"
    case .book2: "book-2"
    case .book3: "book-3"
    case .episode1, .episode2, .episode3: Self.show
    }
  }

  var episodeID: String? {
    switch self {
    case .book1, .book2, .book3: nil
    case .episode1: "episode-1"
    case .episode2: "episode-2"
    case .episode3: "episode-3"
    }
  }

  var identity: ListeningIdentity { ListeningIdentity.resolving(itemID: itemID, episodeID: episodeID)! }

  var files: [File] {
    switch self {
    case .book1: [File(ino: "11", size: 40), File(ino: "12", size: 41)]
    case .book2: [File(ino: "21", size: 42)]
    case .book3: [File(ino: "31", size: 43)]
    case .episode1: [File(ino: "41", size: 44)]
    case .episode2: [File(ino: "42", size: 45)]
    case .episode3: [File(ino: "43", size: 46)]
    }
  }

  static let books: [SimulatedDownload] = [.book1, .book2, .book3]
  static let episodes: [SimulatedDownload] = [.episode1, .episode2, .episode3]

  static func owning(ino: String) -> SimulatedDownload? {
    allCases.first { $0.files.contains { $0.ino == ino } }
  }

  static func file(ino: String) -> File? {
    allCases.flatMap(\.files).first { $0.ino == ino }
  }
}
