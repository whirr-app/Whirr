import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// The Downloading section's pause, resume and cancel, routed to the spine each entry lives on.
@Suite("Download activity controls")
struct DownloadActivityControlTests {
  private static let book = DownloadActivityEntry(
    id: "item:book", kind: .audiobook, itemID: "book", episodeID: nil, title: "Book",
    subtitle: nil, artworkURL: nil, status: .downloading(progressFraction: 0.2), source: nil,
    receivedBytes: 0, expectedBytes: 10)
  private static let episode = DownloadActivityEntry(
    id: "episode:rss:7/ep", kind: .episode, itemID: "rss:7", episodeID: "ep", title: "Episode",
    subtitle: "Show", artworkURL: nil, status: .paused, source: .smartList, receivedBytes: 0,
    expectedBytes: nil)

  @Test("a book pauses, resumes and cancels as a whole item")
  func aBookUsesTheItemIntents() async throws {
    let intents = FakeDownloadIntents()
    for control in [DownloadActivityControl.pause, .resume, .cancel] {
      try await intents.perform(control, on: Self.book)
    }
    #expect(
      intents.calls == [
        .pauseItemDownload(itemID: "book"), .resumeItemDownload(itemID: "book"),
        .purgeItemDownload(itemID: "book", source: .storage),
      ])
  }

  @Test("an episode pauses, resumes and cancels on its own")
  func anEpisodeUsesTheEpisodeIntents() async throws {
    let intents = FakeDownloadIntents()
    for control in [DownloadActivityControl.pause, .resume, .cancel] {
      try await intents.perform(control, on: Self.episode)
    }
    #expect(
      intents.calls == [
        .pauseEpisodeDownload(itemID: "rss:7", episodeID: "ep"),
        .resumeEpisodeDownload(itemID: "rss:7", episodeID: "ep"),
        .purgeEpisodeDownload(itemID: "rss:7", episodeID: "ep", source: .storage),
      ])
  }

  @Test("cancel is a removal by hand, so the decline wrappers keep an auto-download cancelled")
  func cancelIsAHandRemoval() {
    #expect(DownloadActivityControl.cancelSource.isHandRemoval)
  }
}
