import Foundation
import GRDB

@testable import Persistence

/// A synthetic library for `DefaultSearchReadingBenchmarkTests`: 3,000 books over two libraries and
/// 200 shows of 300 episodes each, with HTML show notes, accented and punctuated names, numbered
/// titles and a sprinkling of soft-deleted episodes. Seeded deterministically.
enum DefaultSearchReadingBenchmarkFixtures {
  struct RNG {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
    mutating func pick<T>(_ values: [T]) -> T { values[Int(next() % UInt64(values.count))] }
    mutating func chance(_ percent: UInt64) -> Bool { next() % 100 < percent }
  }

  static let words = """
    ocean night river empire shadow garden winter summer stone fire glass silver golden dark light \
    story history science murder mystery kingdom dragon city house road journey storm star moon \
    sun forest island war peace love death life world secret hidden lost found broken last first \
    king queen prince witch ghost machine engine signal echo song voice blood iron crown sword \
    market money power truth lie dream memory future past station harbor bridge tower castle \
    economics politics climate health brain body mind habit design code data network culture \
    football cricket music film comedy news daily weekly morning evening interview special \
    subocean oceanic riverside starlight moonlit firestorm stonework kingdoms ghostly
    """.split(whereSeparator: \.isWhitespace).map(String.init)

  static let names = [
    "S.A. Corey", "Patrick O'Brian", "Jean-Luc Picard", "Zoë Heller", "Café Society", "Ursula K. Le Guin",
    "Terry Pratchett", "Neil Gaiman", "Brandon Sanderson", "Mary Beard", "Yuval Noah Harari",
    "Hilary Mantel", "N.K. Jemisin", "Adrian Tchaikovsky", "Ann Leckie", "Martha Wells",
  ]

  static func phrase(_ rng: inout RNG, _ count: Int) -> String {
    (0..<count).map { _ in rng.pick(words) }.joined(separator: " ").capitalized
  }

  static func seed(
    books: Int = 3_000, shows: Int = 200, log: @escaping @Sendable (String) -> Void
  ) async throws -> AppDatabase {
    let database = try AppDatabase.inMemory()
    try await database.writeAsync { db in
      var rng = RNG(state: 42)
      var account = AccountRecord(
        clientUUID: "u", serverBaseURL: "https://example.com", serverUserId: "user", serverVersion: "2.35.1")
      try account.insert(db)
      let accountId = account.id!
      var libraries: [Int64] = []
      for (id, type) in [("booksA", "book"), ("booksB", "book"), ("pods", "podcast")] {
        var library = LibraryRecord(accountId: accountId, serverLibraryId: id, mediaType: type, name: id)
        try library.insert(db)
        libraries.append(library.id!)
      }
      for index in 0..<books {
        let title = phrase(&rng, 1 + Int(rng.next() % 4)) + (rng.chance(10) ? " \(index % 50)" : "")
        var item = ItemRecord(
          accountId: accountId, libraryId: libraries[index % 2], serverItemId: "b\(index)",
          mediaKind: "book", title: title, sortTitle: title, author: rng.pick(names),
          numAudioFiles: 3, ebookFormat: nil,
          seriesName: rng.chance(40) ? phrase(&rng, 2) + " #\(index % 9)" : nil,
          narratorName: rng.chance(60) ? rng.pick(names) : nil)
        try item.insert(db)
      }
      for show in 0..<shows {
        if show % 20 == 0 { log("SEARCH-BENCH seed show \(show) of \(shows)") }
        let title = phrase(&rng, 2)
        var item = ItemRecord(
          accountId: accountId, libraryId: libraries[2], serverItemId: "p\(show)", mediaKind: "podcast",
          title: title, sortTitle: title, author: rng.pick(names))
        try item.insert(db)
        for number in 0..<300 {
          let episodeTitle = "\(number): " + phrase(&rng, 2 + Int(rng.next() % 4))
          let description =
            "<p>" + phrase(&rng, 20 + Int(rng.next() % 40)) + " with <a href=\"https://x.example/"
            + rng.pick(words) + "\">" + rng.pick(names) + "</a>.</p><p>" + phrase(&rng, 15) + "</p>"
          var episode = PodcastEpisodeRecord(
            accountId: accountId, itemId: item.id!, serverEpisodeId: "p\(show)e\(number)", title: episodeTitle,
            subtitle: rng.chance(50) ? phrase(&rng, 6) : nil, episodeDescription: description,
            durationSeconds: 1800, publishedAt: Date(timeIntervalSince1970: Double(number) * 86_400),
            lastSeenGeneration: 1, softDeleted: rng.chance(2))
          try episode.insert(db)
        }
      }
    }
    return database
  }

  /// Literal, prefix, numeric, punctuated, accented, multi-token and no-match queries.
  static let queries = [
    "ocean", "the ocean", "night river", "17", "1", "a", "o", "king", "kingdom", "dragon fire", "mystery",
    "zzzz", "qx", "ocea", "cean", "subocean", "obrian", "o'brian", "o brian", "s.a.", "sa corey", "jean luc",
    "jean-luc", "zoe", "zoë", "cafe", "café", "le guin", "k. le", "pratchett", "gaiman sanderson",
    "harari history", "money power truth", "x.example", "href", "dark #3", "200: storm", "sun moon star",
    "economics", "the", "with", "river 4", "silver golden dark light", "network culture",
  ]

  struct Case: Sendable {
    let query: String
    let libraryIDs: [String]?
    let filters: BrowseFilters
    let indexOnly: Bool

    var label: String {
      "q=\"\(query)\" libraries=\(libraryIDs?.joined(separator: ",") ?? "all") "
        + "unfinished=\(filters.playback == .unfinished) indexOnly=\(indexOnly)"
    }
  }

  /// Each query in-app, as Siri reads it (`indexOnly`), scoped to two libraries, and filtered.
  static func cases() -> [Case] {
    queries.flatMap { query in
      [
        Case(query: query, libraryIDs: nil, filters: .unfiltered, indexOnly: false),
        Case(query: query, libraryIDs: nil, filters: .unfiltered, indexOnly: true),
        Case(query: query, libraryIDs: ["booksA", "pods"], filters: .unfiltered, indexOnly: false),
        Case(query: query, libraryIDs: nil, filters: BrowseFilters(playback: .unfinished), indexOnly: false),
      ]
    }
  }

  static func run(
    _ reading: DefaultSearchReading, _ test: Case, episodes: Bool, limit: Int = 25, offset: Int = 0
  ) async throws -> SearchPage {
    episodes
      ? try await reading.searchEpisodes(
        query: test.query, libraryIDs: test.libraryIDs, filters: test.filters, limit: limit, offset: offset,
        indexOnly: test.indexOnly)
      : try await reading.searchItems(
        query: test.query, libraryIDs: test.libraryIDs, filters: test.filters, limit: limit, offset: offset,
        indexOnly: test.indexOnly)
  }
}
