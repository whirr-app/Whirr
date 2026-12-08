import Foundation
import GRDB
import Testing

@testable import Persistence

@Suite("SmartListEpisodesReading search", .timeLimit(.minutes(1)))
struct SmartListEpisodesReadingSearchTests {
  typealias World = SmartListReadingWorld

  private func search(
    _ w: World, _ list: Int64, _ query: String, limit: Int = 1_000
  ) async throws -> SmartListSnapshot {
    try await w.reading().fetchSnapshot(listID: list, limit: limit, query: query)
  }

  private func ids(_ snapshot: SmartListSnapshot) -> [String] {
    snapshot.episodes.map { "\($0.source == .native ? "n" : "s"):\($0.episodeID)" }
  }

  private func retitle(_ w: World, native: Int64? = nil, server: Int64? = nil, _ title: String)
    async throws
  {
    try await w.database.writeAsync { db in
      if let native {
        try db.execute(sql: "UPDATE rssEpisode SET title = ? WHERE id = ?", arguments: [title, native])
      }
      if let server {
        try db.execute(
          sql: "UPDATE podcastEpisode SET title = ? WHERE id = ?", arguments: [title, server])
      }
    }
  }

  /// A native feed "Café Society" and a server show "Daily News", two episodes each.
  private func titledWorld() async throws -> (World, Int64) {
    let w = try await World.make()
    let feed = try await w.feed("https://f/1", title: "Café Society")
    let show = try await w.show("s", title: "Daily News")
    let n1 = try await w.native(feed: feed, "n1", published: World.at(-100))
    let n2 = try await w.native(feed: feed, "n2", published: World.at(-200))
    let s1 = try await w.server(show: show, "s1", published: World.at(-150))
    let s2 = try await w.server(show: show, "s2", published: World.at(-250))
    try await retitle(w, native: n1, "Rock 'n' Roll History")
    try await retitle(w, native: n2, "100% Pure_Data")
    try await retitle(w, server: s1, "Election Night")
    try await retitle(w, server: s2, "The Weekend Roundup")
    return (w, try await w.list())
  }

  @Test("matches the episode title and the show title across both halves")
  func matchesBothFieldsAndHalves() async throws {
    let (w, list) = try await titledWorld()
    #expect(ids(try await search(w, list, "election")) == ["s:s1"])
    #expect(ids(try await search(w, list, "news")) == ["s:s1", "s:s2"])
    #expect(ids(try await search(w, list, "society")) == ["n:n1", "n:n2"])
    // Fragments may match different fields: "cafe" the show, "rock" the episode.
    #expect(ids(try await search(w, list, "cafe rock")) == ["n:n1"])
    #expect(ids(try await search(w, list, "cafe election")).isEmpty)
  }

  @Test("diacritics, case and punctuation fold as the Library's filter does")
  func canonicalFolding() async throws {
    let (w, list) = try await titledWorld()
    #expect(ids(try await search(w, list, "CAFÉ")) == ["n:n1", "n:n2"])
    #expect(ids(try await search(w, list, "rock n roll")) == ["n:n1"])
    #expect(ids(try await search(w, list, "weekend-roundup")) == ["s:s2"])
  }

  @Test("% and _ never act as wildcards")
  func likeWildcardsAreLiteral() async throws {
    let w = try await World.make()
    let feed = try await w.feed("https://f/1", title: "F")
    let a = try await w.native(feed: feed, "a", published: World.at(-1))
    let b = try await w.native(feed: feed, "b", published: World.at(-2))
    try await retitle(w, native: a, "50%off")
    try await retitle(w, native: b, "5 dollars")
    let list = try await w.list()
    // Canonicalisation makes `%` and `_` separators, as the Library's filter does, so a query of
    // only those is not a search, and one around them matches its fragments literally.
    #expect(ids(try await search(w, list, "%")) == ["n:a", "n:b"])
    #expect(ids(try await search(w, list, "_")) == ["n:a", "n:b"])
    #expect(ids(try await search(w, list, "50%off")) == ["n:a"])
    #expect(ids(try await search(w, list, "0_o")) == ["n:a"])
    #expect(SearchLikePattern.escape("a%b_c\\d") == "a\\%b\\_c\\\\d")
    #expect(SearchLikePattern.contains("x_y") == "%x\\_y%")
  }

  @Test("the match count counts the matches, not the list")
  func matchCountIsFiltered() async throws {
    let (w, list) = try await titledWorld()
    let all = try await search(w, list, "")
    #expect(all.matchCount == 4)
    let found = try await search(w, list, "news", limit: 1)
    #expect(found.matchCount == 2)
    #expect(found.episodes.count == 1)
    #expect(found.hasMore)
    #expect(try await search(w, list, "nothing here").matchCount == 0)
  }

  @Test("a match past the first page is found")
  func matchBeyondFirstPage() async throws {
    let w = try await World.make()
    let feed = try await w.feed("https://f/1", title: "F")
    for index in 0..<250 {
      try await w.native(feed: feed, "e\(index)", published: World.at(-TimeInterval(index)))
    }
    let last = try await w.native(feed: feed, "needle", published: World.at(-10_000))
    try await retitle(w, native: last, "Needle in a haystack")
    let list = try await w.list()
    #expect(try await w.snapshot(list, limit: 200).episodes.contains { $0.episodeID == "needle" } == false)
    let found = try await search(w, list, "haystack", limit: 200)
    #expect(ids(found) == ["n:needle"])
  }

  @Test("the run, Play and auto-download never see a search")
  func otherReadsIgnoreSearch() async throws {
    let (w, _) = try await titledWorld()
    let list = try await w.list(SmartListRules(autoDownload: true))
    let reading = w.reading()
    var iterator = reading.observeEpisodes(listID: list, query: "election").makeAsyncIterator()
    let observed = try #require(await iterator.next())
    #expect(ids(observed) == ["s:s1"])
    #expect(try await reading.topEpisodes(listID: list, count: 10).count == 4)
    #expect(try await reading.nextEpisodes(listID: list, after: nil, count: 10).count == 4)
    #expect(try await reading.wantedEpisodes().filter { $0.listID == list }.count == 4)
  }

  /// Behaviour only: its timing belongs to `SmartListEpisodesReadingBenchmarkTests`, opt-in.
  @Test("a search past the row cap counts every match and returns the capped page", .timeLimit(.minutes(1)))
  func searchPastCap() async throws {
    let w = try await World.make()
    let feed = try await w.feed("https://f/1", title: "Long Running Show")
    try await w.database.writeAsync { db in
      for index in 0..<1_200 {
        var episode = RSSEpisodeRecord(
          feedId: feed, identityKey: "e\(index)", title: "Episode \(index) of the show",
          enclosureURL: "https://audio.example/\(index).mp3",
          publishedAt: World.at(-TimeInterval(index)), durationSeconds: 1_800,
          lastSeenGeneration: 1)
        try episode.insert(db)
      }
    }
    let list = try await w.list()
    let snapshot = try await search(w, list, "running episode")
    #expect(snapshot.matchCount == 1_200)
    #expect(snapshot.episodes.count == 1_000)
  }
}
