import ABSApi
import Foundation
import Persistence
import Testing

@testable import Whirr

/// The lock screen, CarPlay and Control Center title an episode without its leading number and lead
/// the artist line with it ("Ep 247 · Show"), from the ABS and RSS sources alike. Books are untouched.
@Suite("Now Playing episode numbers")
struct NumberedEpisodeNowPlayingTests {
  private static func absProvider(
    episodeTitle: String, storedNumber: String? = nil, mediaKind: String = "podcast"
  ) throws -> LibraryBackedNowPlayingItemInfoProvider {
    let database = try AppDatabase.inMemory()
    let accountDAO = AccountDAO(database: database)
    let account = try accountDAO.save(
      AccountRecord(
        clientUUID: "client-uuid", serverBaseURL: "https://books.example.test",
        serverUserId: "user-1", serverVersion: "2.35.1"))
    let accountId = try #require(account.id)
    let library = try LibraryDAO(database: database).upsert(
      LibraryRecord(
        accountId: accountId, serverLibraryId: "lib-1", mediaType: mediaKind, name: "Podcasts",
        lastSeenGeneration: 1))
    let item = try ItemDAO(database: database).upsert(
      ItemRecord(
        accountId: accountId, libraryId: try #require(library.id), serverItemId: "item-1",
        mediaKind: mediaKind, title: "The Rest Is Politics: US",
        sortTitle: "The Rest Is Politics: US", author: "Goalhanger"))
    try PodcastEpisodeDAO(database: database).upsert(
      PodcastEpisodeRecord(
        accountId: accountId, itemId: try #require(item.id), serverEpisodeId: "episode-1",
        title: episodeTitle, episodeNumber: storedNumber, lastSeenGeneration: 1))
    return LibraryBackedNowPlayingItemInfoProvider(database: database, accountDAO: accountDAO)
  }

  @Test("an ABS episode titles without its number and numbers the show line")
  func absNumberedEpisode() throws {
    let provider = try Self.absProvider(episodeTitle: "247. Why It Will Backfire")
    let info = provider.nowPlayingItemInfo(forItemID: "item-1", episodeID: "episode-1")
    #expect(info?.title == "Why It Will Backfire")
    #expect(info?.author == "Ep 247 · The Rest Is Politics: US")
  }

  @Test("a stored number that disagrees with the title's prefix leaves the title whole")
  func absStoredNumberConflict() throws {
    let provider = try Self.absProvider(episodeTitle: "247. Why It Will Backfire", storedNumber: "5")
    let info = provider.nowPlayingItemInfo(forItemID: "item-1", episodeID: "episode-1")
    #expect(info?.title == "247. Why It Will Backfire")
    #expect(info?.author == "The Rest Is Politics: US")
  }

  @Test("an un-numbered ABS episode is unchanged")
  func absUnnumberedEpisode() throws {
    let provider = try Self.absProvider(episodeTitle: "Why It Will Backfire")
    let info = provider.nowPlayingItemInfo(forItemID: "item-1", episodeID: "episode-1")
    #expect(info?.title == "Why It Will Backfire")
    #expect(info?.author == "The Rest Is Politics: US")
  }

  @Test("an RSS episode follows the same rule")
  func rssNumberedEpisode() throws {
    let database = try AppDatabase.inMemory()
    let feedID = try database.write { db in
      var feed = RSSFeedRecord(
        feedURL: "https://feeds.example.test/show.xml", title: "Native Show",
        author: "Native Host", subscribedAt: Date())
      try feed.insert(db)
      let id = try #require(feed.id)
      var numbered = RSSEpisodeRecord(
        feedId: id, identityKey: "numbered", title: "Episode 9: Foo",
        enclosureURL: "https://cdn.example.test/a.mp3", lastSeenGeneration: 1)
      try numbered.insert(db)
      var plain = RSSEpisodeRecord(
        feedId: id, identityKey: "plain", title: "Foo",
        enclosureURL: "https://cdn.example.test/b.mp3", lastSeenGeneration: 1)
      try plain.insert(db)
      return id
    }
    let itemID = try #require(PodcastSourceIdentity.rss(feedId: feedID)).itemId
    let provider = RSSBackedNowPlayingItemInfoProvider(database: database)

    let numbered = provider.nowPlayingItemInfo(forItemID: itemID, episodeID: "numbered")
    let plain = provider.nowPlayingItemInfo(forItemID: itemID, episodeID: "plain")
    let show = provider.nowPlayingItemInfo(forItemID: itemID, episodeID: nil)

    #expect(numbered?.title == "Foo")
    #expect(numbered?.author == "Ep 9 · Native Show")
    #expect(plain?.author == "Native Show")
    #expect(show == NowPlayingItemInfo(title: "Native Show", author: "Native Host"))
  }
}
