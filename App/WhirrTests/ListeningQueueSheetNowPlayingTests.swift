import AppModel
import Foundation
import Persistence
import Testing

@testable import Whirr

/// The Now Playing card above the queue (UN.3): present only while something plays, described by
/// the retained bookmark, with its own time left.
@Suite("Up Next Now Playing card")
struct ListeningQueueSheetNowPlayingTests {
  private typealias Presentation = ListeningQueueSheetPresentation

  private static let book = PlaybackBookmark(
    serverItemId: "book", title: "The Name of the Wind", author: "Patrick Rothfuss",
    durationSeconds: 36_000, positionSeconds: 0, isFinished: false)
  private static let episode = PlaybackBookmark(
    serverItemId: "show", episodeID: "e", episodeTitle: "212. Hard Fork", showTitle: "Hard Fork",
    title: "Hard Fork", author: nil, durationSeconds: 2_880, positionSeconds: 0,
    isFinished: false)

  @Test("a book reads title over author; an episode drops its number over its show")
  func describesThePlayingItem() {
    let bookCard = Presentation.nowPlayingCard(
      nowPlaying: ListeningIdentity.audiobook(itemID: "book"), displayed: Self.book)
    #expect(bookCard?.title == "The Name of the Wind")
    #expect(bookCard?.subtitle == "Patrick Rothfuss")

    let episodeCard = Presentation.nowPlayingCard(
      nowPlaying: ListeningIdentity.podcastEpisode(itemID: "show", episodeID: "e"),
      displayed: Self.episode)
    #expect(episodeCard?.title == "Hard Fork")
    #expect(episodeCard?.subtitle == "Hard Fork")
    #expect(episodeCard?.episodeID == "e")
  }

  @Test("with nothing playing, or a bookmark for another item, there is no card")
  func absentWithoutPlayback() {
    #expect(Presentation.nowPlayingCard(nowPlaying: nil, displayed: Self.book) == nil)
    #expect(
      Presentation.nowPlayingCard(
        nowPlaying: ListeningIdentity.audiobook(itemID: "other"), displayed: Self.book) == nil)
  }

  @Test("time left is the player's rounded remainder, and absent with no length")
  func timeLeft() {
    #expect(
      Presentation.nowPlayingTimeText(durationSeconds: 36_000, positionSeconds: 14_280)
        == "6h 2m left")
    #expect(Presentation.nowPlayingTimeText(durationSeconds: nil, positionSeconds: 10) == nil)
  }
}
