import GRDB

/// v131: reads iCloud once more on a device holding a fetched record it could not merge.
///
/// Builds before this one held a show's settings for ever when another build had written the same
/// settings without a newer field. The merge now settles those, but a resumed session fetches only
/// what changed, so the held record would never arrive again. Closing the bootstrap barrier makes
/// the next session fetch everything; admitting the record then releases its hold. The outbox is
/// untouched.
enum PodcastCloudHeldSettingsMigration {
  static func migrate(_ db: Database) throws {
    try db.execute(
      sql: """
        UPDATE podcastCloudTransport SET bootstrapComplete = 0, engineState = NULL
        WHERE EXISTS (
          SELECT 1 FROM podcastCloudHeldRecord AS held
          WHERE held.namespace = podcastCloudTransport.namespace
            AND held.category = 'unmergeable' AND held.generation IS NULL)
        """)
  }
}
