import Persistence
import Testing

@testable import AppModel

@Suite struct ListeningQueueRowTextTests {
  @Test("a numbered episode shows its stripped title over a numbered show line")
  func numberedEpisode() throws {
    let item = try Self.episode(title: "247. Why It Will Backfire", show: "The Rest Is Politics: US")
    #expect(ListeningQueueRowText.primary(item) == "Why It Will Backfire")
    #expect(ListeningQueueRowText.secondary(item) == "Ep 247 · The Rest Is Politics: US")
    #expect(
      ListeningQueueRowText.spokenSecondary(item) == "Episode 247, The Rest Is Politics: US")
    let seed = ListeningQueueRowText.playerSeedLines(item)
    #expect(seed.title == "Why It Will Backfire")
    #expect(seed.author == "The Rest Is Politics: US")
    #expect(seed.episodeNumber == 247)
    #expect(item.primaryTitle == "247. Why It Will Backfire")
  }

  @Test("an un-numbered episode is unchanged")
  func unnumberedEpisode() throws {
    let item = try Self.episode(title: "10 Things", show: "Show")
    #expect(ListeningQueueRowText.primary(item) == "10 Things")
    #expect(ListeningQueueRowText.secondary(item) == "Show")
    #expect(ListeningQueueRowText.spokenSecondary(item) == "Show")
    #expect(ListeningQueueRowText.playerSeedLines(item) == ("10 Things", "Show", nil))
  }

  @Test("an audiobook whose title looks numbered is untouched")
  func audiobookUntouched() throws {
    let item = ListeningQueueItem(
      id: 1, position: 0, identity: try #require(ListeningIdentity.audiobook(itemID: "book")),
      primaryTitle: "11. The Eleventh Hour", secondaryTitle: "An Author", category: .audiobook,
      isTombstone: false)
    #expect(ListeningQueueRowText.primary(item) == "11. The Eleventh Hour")
    #expect(ListeningQueueRowText.secondary(item) == "An Author")
    #expect(ListeningQueueRowText.playerSeedLines(item) == ("11. The Eleventh Hour", "An Author", nil))
  }

  @Test("a chapter row keeps its chapter name over its book, however the book is titled")
  func chapterRowUntouched() throws {
    let item = ListeningQueueItem(
      id: 1, position: 0, identity: try #require(ListeningIdentity.audiobook(itemID: "book")),
      primaryTitle: "11. Book", secondaryTitle: "Author", category: .audiobook, isTombstone: false,
      chapter: ListeningQueueChapter(start: 0, end: 60, title: "One"))
    #expect(ListeningQueueRowText.primary(item) == "One")
    #expect(ListeningQueueRowText.secondary(item) == "11. Book · Author")
  }

  @Test("an episode with no show title has no second line, and a bare number title keeps itself")
  func edges() throws {
    let noShow = try Self.episode(title: "5. Foo", show: "")
    #expect(ListeningQueueRowText.primary(noShow) == "Foo")
    #expect(ListeningQueueRowText.secondary(noShow) == nil)

    let bare = try Self.episode(title: "247.", show: "Show")
    #expect(ListeningQueueRowText.primary(bare) == "247.")
    #expect(ListeningQueueRowText.secondary(bare) == "Show")
  }

  @Test("an RSS episode follows the same rule")
  func rssEpisode() throws {
    let item = ListeningQueueItem(
      id: 1, position: 0,
      identity: try #require(ListeningIdentity.rssEpisode(feedID: 3, episodeID: "guid")),
      primaryTitle: "Episode 9: Foo", secondaryTitle: "Feed", category: .podcast,
      isTombstone: false)
    #expect(ListeningQueueRowText.primary(item) == "Foo")
    #expect(ListeningQueueRowText.secondary(item) == "Ep 9 · Feed")
  }

  private static func episode(title: String, show: String) throws -> ListeningQueueItem {
    ListeningQueueItem(
      id: 1, position: 0,
      identity: try #require(ListeningIdentity.podcastEpisode(itemID: "show", episodeID: "e1")),
      primaryTitle: title, secondaryTitle: show, category: .podcast, isTombstone: false)
  }
}
