/// The titles in the simulated library: two books, or two episodes of one show. Their lengths differ, and
/// the rules look at each on its own, so a place that leaks from one to the other is a place nobody went to.
struct SimulatedBook: Sendable, Equatable {
  static let audiobooks = [SimulatedBook(number: 1, duration: 7200), SimulatedBook(number: 2, duration: 5400)]
  static let first = audiobooks[0]
  static let episodes = audiobooks.map {
    SimulatedBook(number: $0.number, duration: $0.duration, showID: FakeAudiobookshelfServer.showID)
  }

  /// Counts from 1, as in its id. Events name a title by it.
  let number: Int
  let duration: Double
  /// Set for a podcast episode: the library item it belongs to. The app queues everything for one show
  /// together.
  var showID: String?

  var id: String { onServer.id }
  var title: String { onServer.title }
  var libraryItemID: String { onServer.libraryItemID }
  var episodeID: String? { onServer.episodeID }

  var onServer: FakeAudiobookshelfServer.Book {
    let kind = showID == nil ? "Book" : "Episode"
    return .init(
      id: "\(kind.lowercased())-\(number)", title: "Simulated \(kind) \(number)", duration: duration, showID: showID)
  }
}
