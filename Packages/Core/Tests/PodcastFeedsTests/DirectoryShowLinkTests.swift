import Foundation
import PodcastFeeds
import Testing

@Suite("Directory show link")
struct DirectoryShowLinkTests {
  @Test(
    "reads the show ID and storefront from Apple Podcasts links",
    arguments: [
      ("https://podcasts.apple.com/gb/podcast/the-rest-is-history/id1537788786", "gb"),
      ("https://podcasts.apple.com/gb/podcast/the-rest-is-history/id1537788786?i=1000650000000", "gb"),
      ("https://PODCASTS.APPLE.COM/US/podcast/the-rest-is-history/id1537788786", "us"),
      ("http://podcasts.apple.com/podcast/the-rest-is-history/id1537788786", nil),
      ("https://podcasts.apple.com/podcast/id1537788786", nil),
      ("https://itunes.apple.com/gb/podcast/the-rest-is-history/id1537788786?mt=2", "gb"),
      ("https://podcasts.apple.com/gb/podcast/the-rest-is-history/id1537788786/", "gb"),
    ] as [(String, String?)])
  func appleLinks(link: String, storefront: String?) throws {
    let url = try #require(URL(string: link))
    let parsed = try #require(DirectoryShowLink(url: url))
    #expect(parsed.showID == "1537788786")
    #expect(parsed.storefront == storefront)
  }

  @Test(
    "reads the iTunes ID from an Overcast show link without a storefront",
    arguments: [
      "https://overcast.fm/itunes1537788786/the-rest-is-history",
      "https://www.overcast.fm/itunes1537788786",
    ])
  func overcastLinks(link: String) throws {
    let url = try #require(URL(string: link))
    let parsed = try #require(DirectoryShowLink(url: url))
    #expect(parsed.showID == "1537788786")
    #expect(parsed.storefront == nil)
  }

  @Test(
    "leaves every other link to the feed-address path",
    arguments: [
      "https://feeds.example.com/podcast/id1537788786",
      "https://apple.com/podcast/id1537788786",
      "https://podcasts.apple.com.evil.example/gb/podcast/x/id1537788786",
      "https://podcasts.apple.com/gb/browse",
      "https://podcasts.apple.com/gb/podcast/the-rest-is-history",
      "https://podcasts.apple.com/gb/podcast/x/idABC",
      "https://podcasts.apple.com/gb/podcast/x/id",
      "https://podcasts.apple.com/gb/podcast/x/id1234567890123",
      "https://podcasts.apple.com/gb/channel/x/id1537788786",
      "https://user:pass@podcasts.apple.com/gb/podcast/x/id1537788786",
      "ftp://podcasts.apple.com/gb/podcast/x/id1537788786",
      "https://overcast.fm/+AbCdEfG",
      "https://overcast.fm/itunes",
      "https://overcast.fm/itunesABC",
      "https://pca.st/abcd1234",
    ])
  func rejects(link: String) throws {
    let url = try #require(URL(string: link))
    #expect(DirectoryShowLink(url: url) == nil)
  }
}
