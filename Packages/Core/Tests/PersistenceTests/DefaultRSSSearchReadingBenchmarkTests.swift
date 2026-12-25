import Foundation
import GRDB
import Testing

@testable import Persistence

/// Search over followed RSS shows is an unindexed `LIKE`, linear in `rssEpisode`. This measures it
/// over 20,000 episodes (`FeedParseLimits.maximumItems`) for the plan's 60 ms kill rule; the
/// device median is the real gate, this is the host baseline.
///
/// Opt-in, `WHIRR_BENCHMARKS=1`, alone on a quiet machine:
///
///     WHIRR_BENCHMARKS=1 swift test --package-path Packages/Core \
///       --filter DefaultRSSSearchReadingBenchmarkTests
@Suite(
  "DefaultRSSSearchReading benchmark",
  .enabled(if: ProcessInfo.processInfo.environment["WHIRR_BENCHMARKS"] == "1"),
  .timeLimit(.minutes(1)))
struct DefaultRSSSearchReadingBenchmarkTests {
  @Test("title and synopsis queries over 20,000 episodes report their duration")
  func twentyThousandEpisodes() async throws {
    let database = try AppDatabase.inMemory()
    let feedStore = RSSFeedStore(database: database)
    var feedList: [Int64] = []
    for index in 0..<10 {
      feedList.append(
        try await feedStore.subscribe(
          feedURL: URL(string: "https://a.example/\(index).xml")!, title: "Feed \(index)",
          author: "Host", synopsis: nil, artworkURL: nil, subscribedAt: Date()))
    }
    let feeds = feedList
    try await database.writeAsync { db in
      for index in 0..<20_000 {
        var record = RSSEpisodeRecord(
          feedId: feeds[index % feeds.count], identityKey: "ep-\(index)",
          title: "Episode number \(index) about topics",
          synopsisLine: "A one-line summary of episode \(index), café and more words here",
          enclosureURL: "https://audio.example/\(index).mp3",
          publishedAt: Date(timeIntervalSince1970: 2_000_000_000 + Double(index)),
          durationSeconds: 1_800, lastSeenGeneration: 0)
        try record.insert(db)
      }
    }
    let reading = DefaultRSSSearchReading(database: database)
    let clock = ContinuousClock()

    var titleHit = RSSSearchPage<RSSSearchEpisode>.empty
    let titleTime = try await clock.measure {
      titleHit = try await reading.searchEpisodes(query: "episode number 19999", limit: 25, offset: 0)
    }
    var synopsisHit = RSSSearchPage<RSSSearchEpisode>.empty
    let synopsisTime = try await clock.measure {
      synopsisHit = try await reading.searchEpisodes(query: "cafe words", limit: 25, offset: 0)
    }
    let showTime = try await clock.measure {
      _ = try await reading.searchShows(query: "feed", limit: 50, offset: 0)
    }

    print("RSS-SEARCH-20K title \(titleTime) synopsis \(synopsisTime) shows \(showTime)")
    #expect(titleHit.rows.count == 1)
    #expect(synopsisHit.rows.count == 25 && synopsisHit.hasMore)
  }
}
