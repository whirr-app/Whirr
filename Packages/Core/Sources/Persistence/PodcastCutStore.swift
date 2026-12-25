import GRDB

public struct PodcastCutSettings: Sendable, Equatable {
  public let intro: Int
  public let outro: Int
  public static let off = Self(intro: 0, outro: 0)
  public static let range = 0...600

  public init(intro: Int, outro: Int) {
    self.intro = intro
    self.outro = outro
  }
}

public protocol PodcastCutReading: Sendable {
  func read(itemID: String) async throws -> PodcastCutSettings
}

public protocol PodcastCutWriting: Sendable {
  func save(_ value: PodcastCutSettings, itemID: String) async throws
}

/// One indexed lookup per loaded episode. A missing account still permits the device's RSS shows.
public struct PodcastCutStore: PodcastCutReading, PodcastCutWriting {
  private let database: AppDatabase
  private let accountID: Int64?

  public init(database: AppDatabase, accountID: Int64?) {
    self.database = database
    self.accountID = accountID
  }

  public func read(itemID: String) async throws -> PodcastCutSettings {
    try await database.readAsync { db in
      try self.settings(db, itemID: itemID)
    }
  }

  public func observe(itemID: String) -> AsyncStream<PodcastCutSettings> {
    ObservationBridge.stream(in: database.dbWriter) { db in
      try self.settings(db, itemID: itemID)
    }
  }

  private func settings(_ db: Database, itemID: String) throws -> PodcastCutSettings {
    let row: Row?
    switch PodcastSourceIdentity(itemId: itemID)?.source {
    case .rss(let feedID):
      row = try Row.fetchOne(
        db, sql: "SELECT introSeconds, outroSeconds FROM rssFeedSettings WHERE feedId = ?",
        arguments: [feedID])
    case .abs:
      guard let accountID else { throw PodcastSettingsStoreError.itemNotFound }
      let id = try PodcastSettingsStore.requireLiveItemRowId(db, accountId: accountID, itemID: itemID)
      row = try Row.fetchOne(
        db, sql: "SELECT introSeconds, outroSeconds FROM podcastShowSettings WHERE itemId = ? AND accountId = ?",
        arguments: [id, accountID])
    case nil: throw PodcastSettingsStoreError.itemNotFound
    }
    guard let row else { return .off }
    return PodcastCutSettings(intro: row["introSeconds"], outro: row["outroSeconds"])
  }

  public func save(_ value: PodcastCutSettings, itemID: String) async throws {
    try await database.writeAsync { db in
      switch PodcastSourceIdentity(itemId: itemID)?.source {
      case .rss(let feedID):
        try RSSFeedSettingsStore.requireFeed(db, feedId: feedID)
        try db.execute(
          sql: """
            INSERT INTO rssFeedSettings (feedId, introSeconds, outroSeconds) VALUES (?, ?, ?)
            ON CONFLICT(feedId) DO UPDATE SET
              introSeconds = excluded.introSeconds, outroSeconds = excluded.outroSeconds
            """,
          arguments: [feedID, value.intro, value.outro])
      case .abs:
        guard let accountID = self.accountID else { throw PodcastSettingsStoreError.itemNotFound }
        let id = try PodcastSettingsStore.requireLiveItemRowId(db, accountId: accountID, itemID: itemID)
        try db.execute(
          sql: """
            INSERT INTO podcastShowSettings (itemId, accountId, introSeconds, outroSeconds)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(itemId) DO UPDATE SET
              introSeconds = excluded.introSeconds, outroSeconds = excluded.outroSeconds
            """,
          arguments: [id, accountID, value.intro, value.outro])
      case nil: throw PodcastSettingsStoreError.itemNotFound
      }
    }
  }
}
