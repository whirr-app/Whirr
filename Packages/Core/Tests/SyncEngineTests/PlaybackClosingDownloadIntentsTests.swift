import Foundation
import Persistence
import SyncEngine
import TestSupport
import Testing

/// A hand removal closes the titles it names before their files go; nothing else closes playback.
@Suite struct PlaybackClosingDownloadIntentsTests {
  private static let removed = ListeningIdentity.podcastEpisode(itemID: "show", episodeID: "gone")!

  @Test func everyHandRemovalClosesBeforeItRemoves() async throws {
    let (intents, wrapped, closes) = make()
    try await intents.purgeEpisodeDownload(itemID: "show", episodeID: "e1", source: .podcastEpisodeRemoval)
    try await intents.purgeItemDownload(itemID: "book", source: .contextMenu)
    try await intents.purgeItemAudioDownload(itemID: "book", source: .itemDetail)
    try await intents.purgeAllDownloads(source: .storage)
    try await intents.purgeTombstonedEpisodeDownloads(source: .storage)

    #expect(
      closes.value.map(\.removal) == [
        .episode(itemID: "show", episodeID: "e1"), .item("book"), .item("book"), .everything,
        .episodes([Self.removed]),
      ])
    #expect(closes.value.map(\.removalsBefore) == [0, 1, 2, 3, 4])
    #expect(wrapped.calls.count == 5)
  }

  @Test func automaticEbookAndUnfinishedRemovalsLeavePlaybackAlone() async throws {
    let (intents, wrapped, closes) = make()
    let automatic: [DownloadPurgeSource] = [
      .storageCeiling, .finishedDownloadAutoDelete, .pinnedListRelease, .smartListRelease,
      .autoDownloadReaper, .accountRemoval,
    ]
    for source in automatic {
      try await intents.purgeEpisodeDownload(itemID: "show", episodeID: "e1", source: source)
      try await intents.purgeItemDownload(itemID: "book", source: source)
      try await intents.purgeItemAudioDownload(itemID: "book", source: source)
      try await intents.purgeAllDownloads(source: source)
      try await intents.purgeTombstonedEpisodeDownloads(source: source)
    }
    try await intents.purgeEbookDownload(itemID: "book", source: .itemDetail)
    try await intents.purgeItemDownload(itemID: "book", source: .activityCancel)

    #expect(closes.value.isEmpty)
    #expect(wrapped.calls.count == automatic.count * 5 + 2)
  }

  @Test func aRemovalNamesOnlyItsOwnTitles() {
    #expect(DownloadRemoval.item("show").includes(itemID: "show", episodeID: "e1"))
    #expect(DownloadRemoval.item("show").includes(itemID: "book", episodeID: nil) == false)
    let episode = DownloadRemoval.episode(itemID: "show", episodeID: "e1")
    #expect(episode.includes(itemID: "show", episodeID: "e1"))
    #expect(episode.includes(itemID: "show", episodeID: "e2") == false)
    let gone = DownloadRemoval.episodes([Self.removed])
    #expect(gone.includes(itemID: "show", episodeID: "gone"))
    #expect(gone.includes(itemID: "show", episodeID: "e1") == false)
    #expect(gone.includes(itemID: "show", episodeID: nil) == false)
  }

  private struct Close: Sendable {
    let removal: DownloadRemoval
    let removalsBefore: Int
  }

  private func make() -> (PlaybackClosingDownloadIntents, FakeDownloadIntents, Locked<[Close]>) {
    let wrapped = FakeDownloadIntents()
    let closes = Locked<[Close]>([])
    let intents = PlaybackClosingDownloadIntents(
      wrapping: wrapped, removedEpisodes: { [Self.removed] },
      closePlayback: { removal in
        closes.withValue { $0.append(Close(removal: removal, removalsBefore: wrapped.calls.count)) }
      })
    return (intents, wrapped, closes)
  }
}
