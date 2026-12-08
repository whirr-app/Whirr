import Foundation
import GRDB
import Persistence
import Testing

@testable import AppModel

/// The smart list's search runs in SQL (Persistence), the Library's in memory (AppModel). Both
/// must answer the same question, so a list search finds what the Library's filter would.
@Suite("Smart list search parity with LibraryQuickFilter", .timeLimit(.minutes(1)))
struct SmartListSearchParityTests {
  private static let showTitle = "Ångström & Co."
  private static let titles = [
    "Rock 'n' Roll History", "rock n roll", "Café Culture", "CAFE CULTURE II", "100% Pure_Data",
    "Dr. Who's Back", "e-mail etiquette", "Ünïcödé Tëst", "naïve résumé", "The 9/11 Report",
    "O'Brien's Pub", "St. Louis Blues",
  ]
  private static let queries = [
    "rock", "rock n roll", "rock 'n' roll", "cafe", "CAFÉ culture", "100", "pure data", "dr who",
    "who's", "email", "e mail", "unicode", "resume naive", "9 11", "obrien", "st louis", "angstrom",
    "angstrom rock", "co", "%", "_", "nothing", "ii", "",
  ]

  @Test("every query finds exactly what LibraryQuickFilter.matches would")
  func sqlMatchesInMemoryFilter() async throws {
    let fixture = try SmartListFixture()
    let feed = try await fixture.feed("https://a.example/feed", title: Self.showTitle)
    for (index, title) in Self.titles.enumerated() {
      let id = try await fixture.episode(feed: feed, "k\(index)", ageSeconds: TimeInterval(index))
      try await fixture.database.writeAsync { db in
        try db.execute(sql: "UPDATE rssEpisode SET title = ? WHERE id = ?", arguments: [title, id])
      }
    }
    let list = try await fixture.services.store.create(name: "Parity", rules: .default)
    let reading = fixture.services.makeReading(true)

    for query in Self.queries {
      let found = try await reading.fetchSnapshot(listID: list.id, limit: 1_000, query: query)
      let fragments = LibraryQuickFilter.fragments(query)
      let expected = Self.titles.indices.filter {
        LibraryQuickFilter.matches(fragments: fragments, fields: [Self.titles[$0], Self.showTitle])
      }.map { "k\($0)" }
      #expect(Set(found.episodes.map(\.episodeID)) == Set(expected), "query \(query)")
      #expect(found.matchCount == expected.count, "query \(query)")
    }
  }
}
