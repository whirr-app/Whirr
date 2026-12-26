import ABSApi
import Foundation
import WatchProtocol

/// The places the server last gave this account, kept between launches. A start weighs them when the
/// server does not answer: the bookmark holds one title, and a progress row goes once it is sent.
///
/// Fenced by the account that wrote it, excluded from backup, and readable after first unlock.
public struct WatchServerProgressFile: Sendable {
  /// Only a downloaded title can start without the server, so the newest rows are enough.
  public static let maximumRows = 500

  // Not private: a private argument to the stored generic crashes the compiler in other modules.
  struct Payload: Codable {
    let places: [Place]
  }

  struct Place: Codable {
    let itemID: String
    let episodeID: String?
    let position: Double
    let duration: Double?
    let isFinished: Bool
    let lastUpdate: Date

    /// `nil` for a row that could not place a start.
    init?(_ row: MediaProgress) {
      guard let position = row.currentTime, position.isFinite, position >= 0, let lastUpdate = row.lastUpdate
      else { return nil }
      itemID = row.libraryItemID
      episodeID = row.episodeID
      self.position = position
      duration = row.duration.flatMap { $0.isFinite ? $0 : nil }
      isFinished = row.isFinished
      self.lastUpdate = lastUpdate
    }

    var row: MediaProgress {
      MediaProgress(
        libraryItemID: itemID, episodeID: episodeID, mediaItemID: nil, mediaItemType: nil, duration: duration,
        progress: nil, currentTime: position, isFinished: isFinished, hideFromContinueListening: false,
        ebookLocation: nil, ebookProgress: nil, lastUpdate: lastUpdate, startedAt: nil, finishedAt: nil)
    }
  }

  private let fileURL: URL
  private let store: WatchAccountFencedJSONStore<Payload>

  public init(directory: URL, accountStamp: WatchAccountStamp) {
    fileURL = directory.appendingPathComponent("places.json")
    store = WatchAccountFencedJSONStore(location: .file(fileURL), accountStamp: accountStamp)
  }

  /// Empty when nothing was saved or it cannot be read. The next server read replaces the file.
  public func load() -> [MediaProgress] {
    ((try? store.load())?.places ?? []).map(\.row)
  }

  public func save(_ rows: [MediaProgress]) throws {
    let places = rows.compactMap(Place.init).sorted { $0.lastUpdate > $1.lastUpdate }.prefix(Self.maximumRows)
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try store.save(Payload(places: Array(places)))
  }
}
