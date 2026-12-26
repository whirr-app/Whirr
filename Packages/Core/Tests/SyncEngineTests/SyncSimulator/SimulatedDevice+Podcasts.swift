import ABSApi
import Foundation
import GRDB
import Persistence

@testable import SyncEngine

/// The rows a title's progress, sessions and downloads belong to.
struct SimulatedRows: Sendable, Equatable {
  let item: Int64
  let episode: Int64?
}

/// A show, as the app stores one whose page has been opened.
extension SimulatedDevice {
  func seedShow(in database: AppDatabase, accountID: Int64, libraryID: Int64) async throws {
    let titles = titles
    try await database.writeAsync { db in
      var show = ItemRecord(
        accountId: accountID, libraryId: libraryID, serverItemId: FakeAudiobookshelfServer.showID,
        mediaKind: "podcast", title: FakeAudiobookshelfServer.showTitle,
        sortTitle: FakeAudiobookshelfServer.showTitle.lowercased())
      try show.insert(db)
      for title in titles {
        var episode = PodcastEpisodeRecord(
          accountId: accountID, itemId: show.id!, serverEpisodeId: title.id, title: title.title,
          durationSeconds: title.duration, storedAudioIno: title.onServer.fileID,
          storedAudioExpectedSize: FakeAudiobookshelfServer.fileSize, storedAudioMimeType: "audio/mpeg",
          storedAudioDurationSeconds: title.duration, lastSeenGeneration: 0)
        try episode.insert(db)
      }
    }
  }

  /// `AppEnvironment+CatalogueRefreshComposition.swift`'s, with the simulated clock.
  func showRefresh(client: ABSClient, database: AppDatabase, clock: SimulatedClock) -> PodcastRefreshCoordinator {
    let account = account
    return PodcastRefreshCoordinator(
      client: client, persistence: PodcastRefreshStore(database: database),
      resolveContext: { showID in
        try await database.readAsync { db in
          guard let show = try ItemRecord.filter(Column("serverItemId") == showID).fetchOne(db), let id = show.id
          else { throw PodcastRefreshError.itemUnavailable }
          return PodcastRefreshContext(accountID: show.accountId, localItemID: id, tokenAccount: account)
        }
      }, now: { clock.now() })
  }

  /// A page that cannot be loaded shows what the device already has.
  func openShow() async {
    guard let show = titles[0].showID else { return }
    do {
      _ = try await process.shows.refresh(itemID: show)
    } catch APIError.decoding {
      preconditionFailure("the fake server's show page does not decode")
    } catch {}
  }
}
