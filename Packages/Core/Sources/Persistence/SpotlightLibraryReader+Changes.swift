import Foundation
import GRDB

extension SpotlightLibraryReader {
  private struct Stamp: Equatable, Sendable, FetchableRecord, Decodable {
    let id: Int64
    let serverLibraryId: String
    let mediaType: String
    let completed: Date?
    let snapshot: Date?
  }

  /// One small row per included library, keeping each completion independent. Page writes
  /// never touch this observation. Snapshot replacement writes fetchedAt in the same transaction.
  private func stamps(_ account: Int64) -> AsyncStream<[Int64: Stamp]> {
    ObservationBridge.stream(in: database.dbWriter, deduplication: .unchangedValuesSuppressed) { db in
      let rows = try Stamp.fetchAll(
        db,
        sql: """
          SELECT l.id,l.serverLibraryId,l.mediaType,s.fetchedAt AS snapshot,
            MAX(r.completedAt) AS completed
          FROM library l LEFT JOIN libraryFilterDataSnapshot s ON s.libraryId=l.id
          LEFT JOIN syncRun r ON r.libraryId=l.id AND r.state='completed'
          WHERE l.accountId=? AND l.isIncluded=1 AND l.softDeleted=0 GROUP BY l.id
          """, arguments: [account])
      return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
    }
  }

  /// Downloads write byte counts several times a second: observe only identity and state. Feed
  /// refreshes stamp times, validators and generations on every foreground: observe only the
  /// columns the native reads show (insertions and deletions always count). `applyRefresh`
  /// notifies membership changes the generation columns would otherwise carry. Server podcast
  /// refreshes likewise stamp `lastSeenGeneration` on every episode they see, and `v128`'s search
  /// columns follow text no entry shows, so `.serverEpisodes` observes only what `episodeSQL` and
  /// its continue candidates read.
  private static func regions(_ account: Int64?) -> [LibraryIndexChange: [any DatabaseRegionConvertible]] {
    var sources: [LibraryIndexChange: [any DatabaseRegionConvertible]] = [
      .nativeCatalogue: [
        SQLRequest<Row>(sql: "SELECT id,podcastFeedFingerprint,title,author,artworkURL,feedURL FROM rssFeed")
      ],
      .nativeEpisodes: [
        SQLRequest<Row>(
          sql:
            "SELECT id,feedId,identityKey,title,publishedAt,durationSeconds,measuredDurationSeconds,retained FROM rssEpisode"
        ),
        Table("rssEpisodeArchive"),
      ],
      .personal: [
        Table("rssListeningQueueEntry"),
        SQLRequest<Row>(sql: "SELECT id,episodeId,state,measuredDurationSeconds FROM rssDownload"),
      ],
    ]
    if account != nil {
      sources[.serverEpisodes] = [
        SQLRequest<Row>(
          sql:
            "SELECT id,accountId,itemId,serverEpisodeId,title,publishedAt,durationSeconds,softDeleted FROM podcastEpisode"
        )
      ]
      sources[.personal, default: []] += [
        Table("listeningQueueEntry"),
        SQLRequest<Row>(sql: "SELECT id,accountId,itemId,podcastEpisodeId,state,mediaKind FROM download"),
      ]
    }
    return sources
  }

  static func structureRegion(accountID: Int64?) -> [any DatabaseRegionConvertible] {
    regions(accountID).values.flatMap { $0 }
  }

  private enum Event: Sendable {
    case progress(ProgressSummary)
    case stamps([Int64: Stamp])
    case standalone(Int64)
    case region(LibraryIndexChange)
  }

  public func changes(accountID: Int64?) -> AsyncStream<Set<LibraryIndexChange>> {
    let sources = Self.regions(accountID)
    let (events, sink) = AsyncStream<Event>.makeStream()
    let progress = ObservationBridge.stream(in: database.dbWriter, deduplication: .unchangedValuesSuppressed) {
      try Self.progressSummary($0, accountID: accountID)
    }
    var feeds = sources.map { change, regions in
      let updates = ObservationBridge.stream(
        in: database.dbWriter, observation: ValueObservation.tracking(regions: regions) { _ in })
      return Task { for await _ in updates { sink.yield(.region(change)) } }
    }
    feeds.append(Task { for await value in progress { sink.yield(.progress(value)) } })
    if let accountID {
      let writes = database.standaloneWrites()
      let snapshots = stamps(accountID)
      feeds.append(Task { for await value in writes { sink.yield(.standalone(value)) } })
      feeds.append(Task { for await value in snapshots { sink.yield(.stamps(value)) } })
    }
    return AsyncStream { [feeds] output in
      let relay = Task {
        var state = ChangeState(waiting: Set(sources.keys), libraries: accountID == nil ? [:] : nil)
        for await event in events {
          let changes = state.consume(event)
          if !changes.isEmpty { output.yield(changes) }
        }
        output.finish()
      }
      output.onTermination = { _ in
        sink.finish()
        for feed in feeds { feed.cancel() }
        relay.cancel()
      }
    }
  }

  private struct ChangeState {
    var waiting: Set<LibraryIndexChange>
    var libraries: [Int64: Stamp]?
    var progress: ProgressSummary?
    var ready: Bool { waiting.isEmpty && progress != nil && libraries != nil }

    mutating func consume(_ event: Event) -> Set<LibraryIndexChange> {
      let started = ready
      var changes = Set<LibraryIndexChange>()
      switch event {
      case .progress(let next):
        if let progress {
          changes.insert(progress.episodeMembershipChanged(next) ? .personal : .suggestions)
        }
        progress = next
      case .region(let source):
        waiting.remove(source)
        changes.insert(source)
        if source == .nativeCatalogue { changes.insert(.nativeEpisodes) }
      case .standalone(let id):
        if let stamp = libraries?[id] {
          changes.insert(.catalogue(stamp.serverLibraryId))
          if stamp.mediaType == "podcast" { changes.insert(.serverEpisodes) }
        }
      case .stamps(let next):
        for (id, stamp) in next where libraries?[id] != stamp {
          changes.insert(.catalogue(stamp.serverLibraryId))
          if stamp.mediaType == "podcast" { changes.insert(.serverEpisodes) }
        }
        for (id, stamp) in libraries ?? [:] where next[id] == nil {
          changes.insert(.catalogue(stamp.serverLibraryId))
          if stamp.mediaType == "podcast" { changes.insert(.serverEpisodes) }
        }
        libraries = next
      }
      // The initial full read covers all events up to the last observation's baseline.
      return started ? changes : (ready ? [.full] : [])
    }
  }
  /// What progress contributes to the index: which items are in progress (personal membership)
  /// and the five most recently heard (suggestions). Equal on every tick of the item already
  /// playing, so the deduplicated observation stays silent.
  struct ProgressSummary: Equatable, Sendable {
    var inProgress: Set<String>
    var recent: [String]
  }

  static func progressSummary(_ db: Database, accountID: Int64?) throws -> ProgressSummary {
    var rows: [(key: String, at: Date?)] = []
    if let accountID {
      rows += try Row.fetchAll(
        db,
        sql: """
          SELECT itemId, podcastEpisodeId, COALESCE(lastActivityAt, serverUpdatedAt) AS at FROM mediaProgress
          WHERE accountId = ? AND currentTime > 0 AND isFinished = 0
          """, arguments: [accountID]
      ).map { row in
        let episode = (row["podcastEpisodeId"] as Int64?).map(String.init) ?? ""
        return ("a\(row["itemId"] as Int64)/\(episode)", row["at"])
      }
    }
    rows += try Row.fetchAll(
      db, sql: "SELECT episodeId, updatedAt FROM rssEpisodeState WHERE position > 0 AND finished = 0"
    ).map { ("r\($0["episodeId"] as Int64)", $0["updatedAt"]) }
    let recent = rows.sorted { lhs, rhs in
      let left = lhs.at ?? .distantPast
      let right = rhs.at ?? .distantPast
      return left == right ? lhs.key < rhs.key : left > right
    }.prefix(5).map(\.key)
    return ProgressSummary(inProgress: Set(rows.map(\.key)), recent: recent)
  }
}

extension SpotlightLibraryReader.ProgressSummary {
  func episodeMembershipChanged(_ next: Self) -> Bool {
    // A book key ends with an empty episode component. Its membership affects suggestions only.
    inProgress.symmetricDifference(next.inProgress).contains { !$0.hasSuffix("/") }
  }
}
