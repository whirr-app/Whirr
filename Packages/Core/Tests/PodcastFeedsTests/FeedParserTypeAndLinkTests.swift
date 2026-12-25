import Foundation
import PodcastFeeds
import Testing

@Suite("Feed parser show type, episode type and links")
struct FeedParserTypeAndLinkTests {
  private static let head =
    "<rss xmlns:itunes=\"http://www.itunes.com/dtds/podcast-1.0.dtd\" xmlns:atom=\"http://www.w3.org/2005/Atom\"><channel><title>Show</title>"

  private func parse(_ body: String, limits: FeedParseLimits = .standard) throws -> ParsedFeed {
    try FeedParser.parseRSS(Data((Self.head + body + "</channel></rss>").utf8), limits: limits)
  }

  @Test("reads channel itunes:type, lowercased, and drops unknown values")
  func showType() throws {
    #expect(try parse("<itunes:type> Serial </itunes:type>").showType == "serial")
    #expect(try parse("<itunes:type>episodic</itunes:type>").showType == "episodic")
    #expect(try parse("<itunes:type>weekly</itunes:type>").showType == nil)
    #expect(try parse("").showType == nil)
    #expect(try parse("<itunes:type>serial</itunes:type><itunes:type>episodic</itunes:type>").showType == "serial")
  }

  @Test("reads item itunes:episodeType, lowercased, and drops unknown values")
  func episodeType() throws {
    let feed = try parse(
      """
      <item><guid>a</guid><itunes:episodeType>Trailer</itunes:episodeType></item>
      <item><guid>b</guid><itunes:episodeType>bonus</itunes:episodeType></item>
      <item><guid>c</guid><itunes:episodeType>full</itunes:episodeType></item>
      <item><guid>d</guid><itunes:episodeType>teaser</itunes:episodeType></item>
      <item><guid>e</guid></item>
      """)
    #expect(feed.items.map(\.episodeType) == ["trailer", "bonus", "full", nil, nil])
  }

  @Test("the channel website is the plain RSS link, never atom:link or an item link")
  func websiteLink() throws {
    let feed = try parse(
      """
      <atom:link href="https://example.com/feed.xml" rel="self" type="application/rss+xml"/>
      <item><guid>a</guid><link>https://example.com/ep/1</link></item>
      <link> https://example.com/show </link>
      <link>https://example.com/other</link>
      """)
    #expect(feed.websiteURL?.absoluteString == "https://example.com/show")
    #expect(feed.items[0].linkURL?.absoluteString == "https://example.com/ep/1")
  }

  @Test("an item link is its own, not the channel's")
  func itemLinkScope() throws {
    let feed = try parse("<item><guid>a</guid></item><link>https://example.com/show</link>")
    #expect(feed.items[0].linkURL == nil)
    #expect(feed.websiteURL != nil)
  }

  @Test("links accept only absolute http and https URLs without credentials")
  func linkValidation() throws {
    for bad in [
      "/relative", "ftp://example.com/a", "javascript:alert(1)", "mailto:a@b.c",
      "https://user:pw@example.com/", "not a url", "",
    ] {
      let feed = try parse("<link>\(bad)</link><item><guid>a</guid><link>\(bad)</link></item>")
      #expect(feed.websiteURL == nil, "\(bad)")
      #expect(feed.items[0].linkURL == nil, "\(bad)")
    }
    #expect(try parse("<link>http://example.com/a</link>").websiteURL?.scheme == "http")
  }

  @Test("an oversized link or type drops the field instead of failing the feed")
  func oversizedDropsField() throws {
    let limits = FeedParseLimits(maximumStringBytes: 64)
    let long = "https://example.com/" + String(repeating: "a", count: 100)
    let feed = try parse(
      "<link>\(long)</link><itunes:type>serial</itunes:type><item><guid>a</guid><link>\(long)</link><itunes:episodeType>bonus</itunes:episodeType></item>",
      limits: limits)
    #expect(feed.websiteURL == nil)
    #expect(feed.showType == "serial")
    #expect(feed.items[0].linkURL == nil)
    #expect(feed.items[0].episodeType == "bonus")
  }
}
