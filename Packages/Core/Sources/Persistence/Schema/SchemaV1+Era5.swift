import GRDB

extension SchemaV1 {
  /// Registers migrations `v81`–`v120`, called in order from `migrator()`.
  ///
  /// Migrations `v81`–`v102` are verbatim from the original `SchemaV1.swift`.
  /// New migrations append here, after `v120`: add a `v121` registration at the end of this
  /// function. Never renumber, reorder or edit an existing body.
  static func registerEra5(
    on migrator: inout DatabaseMigrator
  ) {
    // Persisted stage-1 plans.
    migrator.registerMigration("v81") { db in
      try AdSkipMigration.addStageOnePlans(db)
    }

    // Audio edges stored with each plan.
    migrator.registerMigration("v82") { db in
      try AdSkipMigration.addStageOnePlanAudioEdges(db)
    }

    // The episode index tokenised the stored HTML, so `href`, `div` and every link's URL were
    // searchable words. Index and match the description's plain text instead.
    migrator.registerMigration("v83") { db in
      try reindexEpisodeSearchAsPlainText(db)
    }

    // Cross-show alignments stored with each plan.
    migrator.registerMigration("v84") { db in
      try AdSkipMigration.addStageOnePlanCrossShowAlignments(db)
    }

    // Same-show alignments stored with each plan.
    migrator.registerMigration("v85") { db in
      try AdSkipMigration.addStageOnePlanSameShowEdges(db)
    }

    // Ranges the tail proposer made.
    migrator.registerMigration("v86") { db in
      try AdSkipMigration.addRangeFromTail(db)
    }

    migrator.registerMigration("v87") { db in
      try AudioBookmarkMigration.migrate(db)
    }
    // One cached stats snapshot per account.
    migrator.registerMigration("v88") { db in
      try ListeningStatsMigration.addSnapshot(db)
    }
    // Whether the account signs in through the server's OpenID flow. A token pair cannot tell an
    // OIDC login from a password one, and a migration cannot read the Keychain, so every existing
    // row is correctly false.
    migrator.registerMigration("v89") { db in
      try db.alter(table: "account") { t in
        t.add(column: "signsInWithOpenID", .boolean).notNull().defaults(to: false)
      }
    }
    // Collections and playlists as ordered ids.
    migrator.registerMigration("v90") { db in
      try LibraryCollectionMigration.addTables(db)
    }
    // Pinned lists, their claims and declines.
    migrator.registerMigration("v91") { db in
      try PinnedListMigration.addTables(db)
    }
    // Pause runs per downloaded file, and the per-show Trim Silences and Voice Boost overrides on
    // both show-settings tables.
    migrator.registerMigration("v92") { db in
      try PauseTrimMigration.migrate(db)
    }
    // A downloaded file's own measured length. Nullable and unbackfilled: it fills on the next
    // play of each download.
    migrator.registerMigration("v93") { db in
      try db.alter(table: "rssDownload") { t in
        t.add(column: "measuredDurationSeconds", .double)
      }
    }
    // Each cover's measured shape, so the detail cover can be requested at the width its shape
    // needs. Derived and disposable; its own table because every pull rebuilds the item row.
    migrator.registerMigration("v94") { db in
      try db.create(table: "coverShape") { t in
        t.primaryKey("itemId", .text)
        t.column("revision", .text).notNull()
        t.column("aspectRatio", .double).notNull()
        t.column("fitPixelWidth", .integer).notNull()
        t.column("measuredAt", .datetime).notNull()
      }
    }
    // Smart lists, their shows, run, hidden episodes and download claims.
    migrator.registerMigration("v95") { db in
      try SmartListMigration.migrate(db)
    }
    // The one chapter a queued audiobook row may carry. SQLite cannot add a table CHECK by
    // ALTER, so the store enforces "both bounds or neither" and `end > start`.
    migrator.registerMigration("v96") { db in
      try db.alter(table: "listeningQueueEntry") { t in
        t.add(column: "chapterStart", .double)
        t.add(column: "chapterEnd", .double)
        t.add(column: "chapterTitle", .text)
      }
    }
    // The listener's episode transcripts.
    migrator.registerMigration("v97") { db in
      try EpisodeTranscriptMigration.migrate(db)
    }
    // Ranges the host-read pass made.
    migrator.registerMigration("v98") { db in
      try AdSkipMigration.addRangeFromHostRead(db)
    }
    // The listener's own ad marks, and the flags they leave on ranges and creatives.
    migrator.registerMigration("v99") { db in
      try AdSkipMigration.addListenerMarks(db)
    }
    // Smart-list episodes the listener removed by hand, so auto-download leaves them alone.
    migrator.registerMigration("v100") { db in
      try SmartListDownloadDeclineMigration.migrate(db)
    }
    // Up Next entries whose download the listener removed by hand.
    migrator.registerMigration("v101") { db in
      try UpNextDownloadDeclineMigration.migrate(db)
    }
    // Which teaching rules each listener mark was taught under, and the confirmed creatives an
    // episode's Undo suppresses there.
    migrator.registerMigration("v102") { db in
      try AdSkipMigration.addConfirmedReach(db)
    }
    // An episode's own feed-declared artwork; clearing validators makes every followed feed's next
    // refresh a full fetch, so stored episodes backfill it.
    migrator.registerMigration("v103") { db in
      try RSSEpisodeArtworkMigration.migrate(db)
    }
    // The phone's desired set of native-RSS episodes sent to the active Watch, and its set state.
    migrator.registerMigration("v104") { db in
      try RSSWatchCopyMigration.migrate(db)
    }
    // The Watch downloads the offered enclosure itself, so rows a pre-ADR-0020 build left in the
    // phone-transfer states rejoin the offer.
    migrator.registerMigration("v105") { db in
      try RSSWatchCopyLegacyStateMigration.migrate(db)
    }
    // The phone's desired set of Audiobookshelf books and episodes sent to the active Watch, and the
    // Audiobookshelf half of the shared set row (ADR 0021).
    migrator.registerMigration("v106") { db in
      try ABSWatchCopyMigration.migrate(db)
    }
    // Several chapter rows of one audiobook in Up Next, or its one whole-book row.
    migrator.registerMigration("v107") { db in
      try MultiChapterQueueMigration.migrate(db)
    }
    // Which automatic requester created each download row, for the Downloads screen's tag.
    migrator.registerMigration("v108") { db in
      try DownloadRequestSourceMigration.migrate(db)
    }
    // Sleep rewind's clock-time listening trace, recorded only while the setting is on.
    migrator.registerMigration("v109") { db in
      try ListeningTraceMigration.migrate(db)
    }
    // Seconds heard per device day per followed show, keyed by feed fingerprint; device-owned.
    migrator.registerMigration("v110") { db in
      try NativeListeningLedgerMigration.migrate(db)
    }
    // Which format this device last used for a book: the pick-up offer's recency.
    migrator.registerMigration("v111") { db in
      try FormatRecencyMigration.migrate(db)
    }
    // The first block on screen with each saved reading position: the listen offer's target.
    migrator.registerMigration("v112") { db in
      try ReadingAnchorMigration.migrate(db)
    }
    // When a queued progress write was reached, and a session's last activity (PSW.1).
    migrator.registerMigration("v113") { db in
      try ProgressStaleWriteMigration.migrate(db)
    }
    // The successors the next-in-series download has requested, so each is requested once.
    migrator.registerMigration("v114") { db in
      try SeriesSuccessorDownloadClaimMigration.migrate(db)
    }
    // What a feed declares (show type, episode type, website and episode links) and the show
    // page's per-show episode sort.
    migrator.registerMigration("v115") { db in
      try RSSShowTypeAndLinkMigration.migrate(db)
    }
    // The FTS5 index behind the podcasts-only mode's episode search.
    migrator.registerMigration("v116") { db in
      try RSSEpisodeSearchMigration.migrate(db)
    }
    // How often ad-skip analysis has failed on an episode, so a failure is retried a few times.
    migrator.registerMigration("v117") { db in
      try AdSkipFailureCountMigration.migrate(db)
    }
    migrator.registerMigration("v118") { db in
      for table in ["rssFeedSettings", "podcastShowSettings"] {
        for column in ["introSeconds", "outroSeconds"] {
          try db.execute(
            sql: """
              ALTER TABLE \(table) ADD COLUMN \(column) INTEGER NOT NULL DEFAULT 0
              CHECK (typeof(\(column)) = 'integer' AND \(column) BETWEEN 0 AND 600)
              """)
        }
      }
    }
    migrator.registerMigration("v119") { db in
      try db.execute(
        sql: """
          CREATE TABLE rssEpisodeArchive (
            episodeId INTEGER PRIMARY KEY REFERENCES rssEpisode(id) ON DELETE CASCADE,
            archivedAt DATETIME,
            revision TEXT NOT NULL
          );
          CREATE INDEX rssEpisodeArchiveByDate ON rssEpisodeArchive(archivedAt DESC, episodeId DESC);
          """)
    }
    migrator.registerMigration("v120") { db in
      try RecentlyPlayedMigration.migrate(db)
    }
    migrator.registerMigration("v121") { db in
      try db.execute(
        sql: """
          ALTER TABLE mediaProgress ADD COLUMN finishedAt DATETIME;
          ALTER TABLE rssEpisodeState ADD COLUMN finishedAt DATETIME;
          ALTER TABLE progressConflict ADD COLUMN serverFinishedAt DATETIME;
          CREATE INDEX mediaProgressByFinish ON mediaProgress(accountId, finishedAt DESC, id DESC)
            WHERE isFinished = 1 AND finishedAt IS NOT NULL;
          CREATE INDEX rssStateByFinish ON rssEpisodeState(finishedAt DESC, episodeId DESC)
            WHERE finished = 1 AND finishedAt IS NOT NULL;
          """)
    }
    // Recently Played was replaced by Recently Finished before any release carried v120.
    migrator.registerMigration("v122") { db in
      try db.execute(
        sql: """
          DROP TABLE IF EXISTS rssRecentlyPlayed;
          DROP TABLE IF EXISTS podcastRecentlyPlayed;
          """)
    }
    // Whether an analysed episode still has windows to transcribe, kept across launches.
    migrator.registerMigration("v123") { db in
      try AdSkipRefreshPendingMigration.migrate(db)
    }
    // The server row an interrupted reset may still delete. See `OutboxOperationRecord`.
    migrator.registerMigration("v124") { db in
      try db.alter(table: "outboxOperation") { t in
        t.add(column: "resetBaselineId", .text)
        t.add(column: "resetBaselineLastUpdate", .integer)
      }
    }
    migrator.registerMigration("v125") { db in
      // Existing memberships predate sync. Keep their original dates for conflict resolution.
      try db.execute(
        sql: """
          UPDATE rssEpisodeArchive SET revision = 'legacy' WHERE archivedAt IS NOT NULL;
          INSERT INTO podcastCloudDirty (kind, key)
            SELECT 'archive', CAST(episodeId AS TEXT) FROM rssEpisodeArchive WHERE archivedAt IS NOT NULL;
          """)
      // Restores write NULL. Deletions only expire Undo or cascade from a removed episode.
      for event in ["INSERT", "UPDATE"] {
        try PodcastCloudDirtyLogMigration.trigger(
          "podcastCloudDirty_rssEpisodeArchive_\(event)", "AFTER \(event) ON rssEpisodeArchive",
          "archive", "CAST(NEW.episodeId AS TEXT)", db)
      }
    }
    migrator.registerMigration("v126") { db in
      try db.alter(table: "outboxOperation") { t in
        t.add(column: "unverifiedSyncDelta", .double)
        t.add(column: "unverifiedSyncSequence", .integer)
        t.add(column: "resetPosition", .boolean)
      }
      // Sending rows are frozen. An older pending row may already have coalesced more
      // listening after losing a reply. Leave its sequence unknown for replacement upload.
      try db.execute(
        sql: """
          UPDATE outboxOperation SET unverifiedSyncDelta = payloadAccumulatedDeltaSeconds,
            unverifiedSyncSequence = CASE WHEN state = 'sending' THEN localSequence END
          WHERE operationKind = 'sessionSync' AND payloadAccumulatedDeltaSeconds > 0
            AND (state = 'sending' OR (state = 'pending' AND attempts > 0))
          """)
    }
    migrator.registerMigration("v127") { db in
      try db.create(table: "spotlightIndexDomain") { table in
        table.primaryKey("domain", .text)
        table.column("accountId", .integer).indexed().references("account", onDelete: .cascade)
        table.column("digest", .text).notNull()
        table.column("entryCount", .integer).notNull()
        table.column("writtenAt", .datetime).notNull()
      }
    }
    migrator.registerMigration("v128") { db in
      try EpisodeSearchTextMigration.migrate(db)
    }
    migrator.registerMigration("v129") { db in
      try ItemSearchTextMigration.migrate(db)
    }
    migrator.registerMigration("v130") { db in
      // The default keeps the first sync from rewriting every row: only missing items differ from it.
      try db.alter(table: "item") { t in
        t.add(column: "isMissing", .boolean).notNull().defaults(to: false)
      }
    }
    migrator.registerMigration("v131") { db in
      try PodcastCloudHeldSettingsMigration.migrate(db)
    }
  }
}
