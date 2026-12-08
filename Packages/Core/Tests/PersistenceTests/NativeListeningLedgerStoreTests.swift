import Foundation
import GRDB
import TestSupport
import Testing

@testable import Persistence

/// The device-owned native listening ledger (v110): seconds per device day per followed show,
/// keyed by feed fingerprint so it outlives the `rssFeed` row.
@Suite struct NativeListeningLedgerStoreTests {

  // MARK: - Credit

  @Test func creditsSumWithinADayAndSplitAcrossDaysAndShows() async throws {
    let fixture = try await Fixture()
    let a = try await fixture.follow("https://a.example/feed.xml", title: "Show A")
    let b = try await fixture.follow("https://b.example/feed.xml", title: "Show B")

    try await fixture.credit(a.episodeId, 30, day: 0)
    try await fixture.credit(a.episodeId, 45, day: 0, hour: 22)
    try await fixture.credit(a.episodeId, 10, day: 1)
    try await fixture.credit(b.episodeId, 20, day: 1)

    let totals = try await fixture.store.totals(calendar: Fixture.calendar)
    #expect(
      totals.days == [
        .init(dayKey: "2026-11-02", seconds: 75),
        .init(dayKey: "2026-11-03", seconds: 30),
      ])
    #expect(totals.shows.map(\.title) == ["Show A", "Show B"])
    #expect(totals.shows.map(\.seconds) == [85, 20])
    #expect(totals.totalSeconds == 105)
    #expect(try await fixture.rowCount() == 3)
  }

  @Test func aCreditIsKeyedByTheCalendarDayInItsTimeZone() async throws {
    let fixture = try await Fixture()
    let a = try await fixture.follow("https://a.example/feed.xml")
    // 23:30 UTC on 2 November is already 3 November in Auckland.
    var auckland = Calendar(identifier: .gregorian)
    auckland.timeZone = try #require(TimeZone(identifier: "Pacific/Auckland"))
    try await fixture.store.credit(
      episodeRowID: a.episodeId, seconds: 5, at: Fixture.date(day: 0, hour: 23, minute: 30),
      calendar: auckland)

    let totals = try await fixture.store.totals(calendar: auckland)
    #expect(totals.days.map(\.dayKey) == ["2026-11-03"])
  }

  @Test func twoSpellingsOfOneFeedAddressAreOneEntry() async throws {
    let fixture = try await Fixture()
    let first = try await fixture.follow("https://Example.com/feed", title: "One Show")
    let second = try await fixture.follow("https://example.com/feed/", title: "One Show")

    try await fixture.credit(first.episodeId, 30, day: 0)
    try await fixture.credit(second.episodeId, 15, day: 0)

    let totals = try await fixture.store.totals(calendar: Fixture.calendar)
    #expect(totals.shows.count == 1)
    #expect(totals.shows.first?.seconds == 45)
    #expect(try await fixture.rowCount() == 1)
  }

  @Test func unfollowingKeepsTheListeningAndFollowingAgainContinuesTheEntry() async throws {
    let fixture = try await Fixture()
    let before = try await fixture.follow("https://a.example/feed.xml", title: "Old Title")
    try await fixture.credit(before.episodeId, 60, day: 0)

    try await fixture.unfollow(before.feedId)
    let kept = try await fixture.store.totals(calendar: Fixture.calendar)
    #expect(kept.shows.map(\.seconds) == [60])
    #expect(kept.shows.first?.title == "Old Title")

    let after = try await fixture.follow("https://a.example/feed.xml", title: "New Title")
    #expect(after.feedId != before.feedId)
    try await fixture.credit(after.episodeId, 40, day: 0)

    let totals = try await fixture.store.totals(calendar: Fixture.calendar)
    #expect(totals.shows.count == 1)
    #expect(totals.shows.first?.seconds == 100)
    #expect(totals.shows.first?.title == "New Title", "the latest credit names the show")
    #expect(try await fixture.rowCount() == 1)
  }

  @Test func aMissingEpisodeIsNotCredited() async throws {
    let fixture = try await Fixture()
    let credited = try await fixture.store.credit(
      episodeRowID: 9_999, seconds: 30, at: Fixture.date(day: 0), calendar: Fixture.calendar)
    #expect(credited == false)
    #expect(try await fixture.rowCount() == 0)
  }

  @Test func anEpisodeOfAnUnfollowedFeedIsNotCredited() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    try await fixture.unfollow(show.feedId)

    let credited = try await fixture.store.credit(
      episodeRowID: show.episodeId, seconds: 30, at: Fixture.date(day: 0),
      calendar: Fixture.calendar)
    #expect(credited == false)
    #expect(try await fixture.rowCount() == 0)
  }

  /// A feed whose address is not valid http(s) has no fingerprint; it cannot have been fetched or
  /// played, so nothing real is lost.
  @Test func aFeedWithoutAFingerprintIsNotCredited() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("not a feed address")
    let stored = try await fixture.database.readAsync { db in
      try String.fetchOne(
        db, sql: "SELECT podcastFeedFingerprint FROM rssFeed WHERE id = ?",
        arguments: [show.feedId])
    }
    #expect(stored == nil)

    let credited = try await fixture.store.credit(
      episodeRowID: show.episodeId, seconds: 30, at: Fixture.date(day: 0),
      calendar: Fixture.calendar)
    #expect(credited == false)
    #expect(try await fixture.rowCount() == 0)
  }

  @Test func aMalformedStoredFingerprintIsNotCredited() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    try await fixture.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE rssFeed SET podcastFeedFingerprint = 'not-a-hash' WHERE id = ?",
        arguments: [show.feedId])
    }

    #expect(
      try await fixture.store.credit(
        episodeRowID: show.episodeId, seconds: 30, at: Fixture.date(day: 0),
        calendar: Fixture.calendar) == false)
    #expect(try await fixture.rowCount() == 0)
  }

  @Test(arguments: [0, -5, Double.nan, Double.infinity, -Double.infinity])
  func aNonPositiveOrNonFiniteAmountIsNotCredited(seconds: Double) async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")

    let credited = try await fixture.store.credit(
      episodeRowID: show.episodeId, seconds: seconds, at: Fixture.date(day: 0),
      calendar: Fixture.calendar)
    #expect(credited == false)
    #expect(try await fixture.rowCount() == 0)
  }

  @Test func creditInsideACallersTransactionCommitsAndRollsBackWithIt() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    struct Abort: Error {}

    await #expect(throws: Abort.self) {
      try await fixture.database.writeAsync { db in
        _ = try NativeListeningLedgerStore.credit(
          in: db, episodeRowID: show.episodeId, seconds: 30, at: Fixture.date(day: 0),
          calendar: Fixture.calendar)
        throw Abort()
      }
    }
    #expect(try await fixture.rowCount() == 0)

    let credited = try await fixture.database.writeAsync { db in
      try NativeListeningLedgerStore.credit(
        in: db, episodeRowID: show.episodeId, seconds: 30, at: Fixture.date(day: 0),
        calendar: Fixture.calendar)
    }
    #expect(credited)
    #expect(try await fixture.rowCount() == 1)
  }

  // MARK: - Totals

  @Test func anEmptyLedgerHasEmptyTotals() async throws {
    let fixture = try await Fixture()
    let totals = try await fixture.store.totals(calendar: Fixture.calendar)
    #expect(totals.isEmpty)
    #expect(totals.days.isEmpty)
    #expect(totals.shows.isEmpty)
    #expect(totals.weekdaySeconds.isEmpty)
    #expect(totals.totalSeconds == 0)
    #expect(totals.lastCreditedAt == nil)
  }

  /// 2026-11-01 is a Sunday: `Calendar` weekday 1.
  @Test func weekdaysFoldEveryDayInTheLedgerByCalendarWeekday() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    try await fixture.credit(show.episodeId, 10, day: -1)  // Sunday 1 November
    try await fixture.credit(show.episodeId, 20, day: 0)  // Monday
    try await fixture.credit(show.episodeId, 5, day: 6)  // Sunday 8 November

    let totals = try await fixture.store.totals(calendar: Fixture.calendar)
    #expect(totals.weekdaySeconds == [1: 15, 2: 20])
  }

  /// A Monday-first locale changes where the week starts, not the weekday numbers.
  @Test func weekdayNumbersIgnoreTheCalendarsFirstWeekday() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    try await fixture.credit(show.episodeId, 10, day: -1)  // Sunday
    try await fixture.credit(show.episodeId, 20, day: 0)  // Monday
    var mondayFirst = Fixture.calendar
    mondayFirst.firstWeekday = 2

    let totals = try await fixture.store.totals(calendar: mondayFirst)
    #expect(totals.weekdaySeconds == [1: 10, 2: 20])
  }

  /// London leaves summer time on Sunday 25 October 2026, a 25-hour day.
  @Test func dayKeysAndWeekdaysHoldAcrossADaylightSavingChange() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    var london = Calendar(identifier: .gregorian)
    london.timeZone = try #require(TimeZone(identifier: "Europe/London"))
    let changeDay = try #require(london.date(from: DateComponents(year: 2026, month: 10, day: 25)))
    // 00:30 and 23:30 local on the change day, then 00:30 local the next day.
    for (offset, seconds) in [(0.5 * 3_600, 1.0), (24.5 * 3_600, 2.0), (25.5 * 3_600, 4.0)] {
      try await fixture.store.credit(
        episodeRowID: show.episodeId, seconds: seconds, at: changeDay + offset, calendar: london)
    }

    let totals = try await fixture.store.totals(calendar: london)
    #expect(totals.days == [.init(dayKey: "2026-10-25", seconds: 3), .init(dayKey: "2026-10-26", seconds: 4)])
    #expect(totals.weekdaySeconds == [1: 3, 2: 4])
  }

  @Test func totalsCarryTheLatestCreditTime() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    try await fixture.credit(show.episodeId, 10, day: 3)
    try await fixture.credit(show.episodeId, 10, day: 1)

    let totals = try await fixture.store.totals(calendar: Fixture.calendar)
    #expect(totals.lastCreditedAt == Fixture.date(day: 3))
  }

  /// Twenty shows over ten years is 73,000 rows. The read returns aggregates only: the 400 most
  /// recent days, one entry per show, and every day folded into the weekday totals.
  @Test func totalsStayAggregateOverTenYearsOfTwentyShows() async throws {
    let fixture = try await Fixture()
    let days = 3_650
    let shows = 20
    try await fixture.database.writeAsync { db in
      let statement = try db.makeStatement(
        sql: """
          INSERT INTO nativeListeningDay
            (dayKey, feedFingerprint, seconds, lastCreditedAt, showTitle, showAuthor)
          VALUES (?, ?, ?, ?, ?, NULL)
          """)
      for dayOffset in 0..<days {
        let date = Fixture.date(day: dayOffset - days)
        let key = NativeListeningLedgerStore.dayKey(for: date, calendar: Fixture.calendar)
        for show in 0..<shows {
          try statement.execute(arguments: [
            key, Fixture.fingerprint(show), 60.0, date, "Show \(show)",
          ])
        }
      }
    }

    let totals = try await fixture.store.totals(calendar: Fixture.calendar)
    #expect(totals.days.count == NativeListeningLedgerStore.retainedDays)
    #expect(totals.days.first?.dayKey ?? "" < totals.days.last?.dayKey ?? "", "oldest first")
    #expect(totals.days.allSatisfy { $0.seconds == 60 * Double(shows) })
    #expect(totals.shows.count == shows)
    #expect(totals.totalSeconds == 60 * Double(shows * days))
    #expect(totals.weekdaySeconds.values.reduce(0, +) == totals.totalSeconds)
  }

  // MARK: - Changes and Clear

  @Test func changesEmitOnCreditAndOnClear() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    var changes = fixture.store.changes().makeAsyncIterator()
    #expect(await changes.next() != nil, "the current state first")

    try await fixture.credit(show.episodeId, 30, day: 0)
    #expect(await changes.next() != nil)

    try await fixture.store.clear()
    #expect(await changes.next() != nil)
  }

  @Test func clearDeletesEveryRowAndNothingElse() async throws {
    let fixture = try await Fixture()
    let a = try await fixture.follow("https://a.example/feed.xml")
    let b = try await fixture.follow("https://b.example/feed.xml")
    try await fixture.credit(a.episodeId, 30, day: 0)
    try await fixture.credit(b.episodeId, 30, day: 1)

    try await fixture.store.clear()

    #expect(try await fixture.rowCount() == 0)
    let feeds = try await fixture.database.readAsync { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM rssFeed")
    }
    #expect(feeds == 2)
  }

  // MARK: - Ownership and sync scope

  @Test func theLedgerIsNotAccountOwned() throws {
    let database = try AppDatabase.inMemory()
    #expect(
      try AccountRemover(database: database).accountOwnedTables().contains("nativeListeningDay")
        == false)
  }

  /// Device-only: a credit queues no cloud work, no trigger watches the table, and a bootstrap
  /// `markAll` has nothing to say about it.
  @Test func ledgerWritesNeverQueueCloudSync() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    try await fixture.database.writeAsync { db in
      try db.execute(sql: "DELETE FROM podcastCloudDirty")
    }

    try await fixture.credit(show.episodeId, 30, day: 0)
    try await fixture.store.clear()

    let entries = try await fixture.database.readAsync { db in
      try PodcastCloudDirtyLog.entries(in: db)
    }
    #expect(entries.isEmpty)
    let triggers = try await fixture.database.readAsync { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT name FROM sqlite_master
          WHERE type = 'trigger'
            AND (tbl_name = 'nativeListeningDay' OR sql LIKE '%nativeListeningDay%')
          """)
    }
    #expect(triggers.isEmpty)
  }

  @Test func bootstrapMarkAllNamesNothingFromTheLedger() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    try await fixture.credit(show.episodeId, 30, day: 0)
    try await fixture.database.writeAsync { db in
      try db.execute(sql: "DELETE FROM podcastCloudDirty")
    }
    let withLedger = try await fixture.database.writeAsync { db in
      try PodcastCloudDirtyLog.markAll(in: db)
      return try PodcastCloudDirtyLog.entries(in: db)
    }
    try await fixture.store.clear()
    let withoutLedger = try await fixture.database.writeAsync { db in
      try db.execute(sql: "DELETE FROM podcastCloudDirty")
      try PodcastCloudDirtyLog.markAll(in: db)
      return try PodcastCloudDirtyLog.entries(in: db)
    }
    #expect(withLedger == withoutLedger)
  }

  // MARK: - Backup merge

  @Test func backupDaysReturnEveryRowByDayThenShow() async throws {
    let fixture = try await Fixture()
    let a = try await fixture.follow("https://a.example/feed.xml", title: "Show A")
    let b = try await fixture.follow("https://b.example/feed.xml", title: "Show B")
    try await fixture.credit(b.episodeId, 20, day: 1)
    try await fixture.credit(a.episodeId, 30, day: 0)
    try await fixture.credit(a.episodeId, 10, day: 1)

    let days = try await fixture.store.backupDays()
    #expect(days.map(\.dayKey) == ["2026-11-02", "2026-11-03", "2026-11-03"])
    #expect(days.map(\.seconds).reduce(0, +) == 60)
    #expect(days.first?.showTitle == "Show A")
    #expect(days.first?.showAuthor == "An Author")
    #expect(days[1].feedFingerprint < days[2].feedFingerprint)
  }

  @Test func aMergeIntoAnEmptyLedgerAddsEveryDay() async throws {
    let fixture = try await Fixture()
    let days = [
      Fixture.backupDay("2026-11-02", show: 0, seconds: 30),
      Fixture.backupDay("2026-11-03", show: 0, seconds: 40),
      Fixture.backupDay("2026-11-03", show: 1, seconds: 50),
    ]

    let outcome = try await fixture.store.merge(days)

    #expect(outcome == NativeListeningMergeOutcome(daysAdded: 3, daysRaised: 0, calendarDays: 2))
    let stored = try await fixture.store.backupDays()
    #expect(stored.count == 3)
    let describe: (NativeListeningBackupDay) -> String = {
      "\($0.dayKey)|\($0.feedFingerprint)|\($0.seconds)"
    }
    #expect(Set(stored.map(describe)) == Set(days.map(describe)))
    let totals = try await fixture.store.totals(calendar: Fixture.calendar)
    #expect(totals.totalSeconds == 120)
  }

  @Test func aLargerFigureRaisesARowAndASmallerOneLeavesIt() async throws {
    let fixture = try await Fixture()
    try await fixture.store.merge([
      Fixture.backupDay("2026-11-02", show: 0, seconds: 100),
      Fixture.backupDay("2026-11-03", show: 0, seconds: 100),
    ])

    let outcome = try await fixture.store.merge([
      Fixture.backupDay("2026-11-02", show: 0, seconds: 150),
      Fixture.backupDay("2026-11-03", show: 0, seconds: 60),
    ])

    #expect(outcome == NativeListeningMergeOutcome(daysAdded: 0, daysRaised: 1, calendarDays: 1))
    #expect(try await fixture.store.backupDays().map(\.seconds) == [150, 100])
  }

  @Test func mergingTheSameDaysTwiceChangesNothingTheSecondTime() async throws {
    let fixture = try await Fixture()
    let show = try await fixture.follow("https://a.example/feed.xml")
    try await fixture.credit(show.episodeId, 30, day: 0)
    let backup = try await fixture.store.backupDays()

    #expect(try await fixture.store.merge(backup) == NativeListeningMergeOutcome())
    try await fixture.store.merge(backup)
    #expect(try await fixture.store.backupDays() == backup)
  }

  @Test func titleAndAuthorFollowOnlyAStrictlyLaterCredit() async throws {
    let fixture = try await Fixture()
    let base = Fixture.date(day: 0)
    try await fixture.store.merge([
      Fixture.backupDay("2026-11-02", show: 0, seconds: 100, at: base, title: "Old", author: "Old A")
    ])

    // An earlier credit raises the seconds but keeps the device's title.
    try await fixture.store.merge([
      Fixture.backupDay(
        "2026-11-02", show: 0, seconds: 200, at: base.addingTimeInterval(-60), title: "Earlier",
        author: "Earlier A")
    ])
    var row = try #require(try await fixture.store.backupDays().first)
    #expect(row.seconds == 200)
    #expect(row.showTitle == "Old")
    #expect(row.lastCreditedAt == base)

    // A tie keeps the device's title.
    try await fixture.store.merge([
      Fixture.backupDay("2026-11-02", show: 0, seconds: 10, at: base, title: "Tie", author: "Tie A")
    ])
    row = try #require(try await fixture.store.backupDays().first)
    #expect(row.showTitle == "Old")

    // A later credit with less listening retitles without counting, and a missing author keeps
    // the device's.
    let later = base.addingTimeInterval(60)
    let outcome = try await fixture.store.merge([
      Fixture.backupDay("2026-11-02", show: 0, seconds: 10, at: later, title: "New", author: nil)
    ])
    #expect(outcome == NativeListeningMergeOutcome())
    row = try #require(try await fixture.store.backupDays().first)
    #expect(row.seconds == 200)
    #expect(row.showTitle == "New")
    #expect(row.showAuthor == "Old A")
    #expect(row.lastCreditedAt == later)
  }

  @Test func aPreviewCountsWhatTheMergeWouldDoAndWritesNothing() async throws {
    let fixture = try await Fixture()
    try await fixture.store.merge([Fixture.backupDay("2026-11-02", show: 0, seconds: 100)])
    let incoming = [
      Fixture.backupDay("2026-11-02", show: 0, seconds: 150),
      Fixture.backupDay("2026-11-03", show: 0, seconds: 10),
      Fixture.backupDay("2026-11-03", show: 1, seconds: 10),
    ]

    let preview = try await fixture.store.previewMerge(incoming)
    #expect(preview == NativeListeningMergeOutcome(daysAdded: 2, daysRaised: 1, calendarDays: 2))
    #expect(try await fixture.rowCount() == 1)
    #expect(try await fixture.store.merge(incoming) == preview)
  }

  @Test func aRepeatedDayInOneMergeCountsOnceAndKeepsTheLarger() async throws {
    let fixture = try await Fixture()
    let outcome = try await fixture.store.merge([
      Fixture.backupDay("2026-11-02", show: 0, seconds: 10),
      Fixture.backupDay("2026-11-02", show: 0, seconds: 40),
    ])
    #expect(outcome == NativeListeningMergeOutcome(daysAdded: 1, daysRaised: 0, calendarDays: 1))
    #expect(try await fixture.store.backupDays().map(\.seconds) == [40])
  }

  @Test(arguments: [0, -5, Double.nan, Double.infinity])
  func aNonPositiveOrNonFiniteFigureIsSkippedNotFatal(seconds: Double) async throws {
    let fixture = try await Fixture()
    let outcome = try await fixture.store.merge([
      Fixture.backupDay("2026-11-02", show: 0, seconds: seconds),
      Fixture.backupDay("2026-11-03", show: 0, seconds: 30),
    ])
    #expect(outcome == NativeListeningMergeOutcome(daysAdded: 1, daysRaised: 0, calendarDays: 1))
  }

  @Test func changesEmitAfterAMergeThatAddedADay() async throws {
    let fixture = try await Fixture()
    var changes = fixture.store.changes().makeAsyncIterator()
    #expect(await changes.next() != nil, "the current state first")

    try await fixture.store.merge([Fixture.backupDay("2026-11-02", show: 0, seconds: 30)])
    #expect(await changes.next() != nil)
  }

  // MARK: - Fixture

  private struct Fixture {
    static let calendar: Calendar = {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = TimeZone(identifier: "UTC")!
      return calendar
    }()

    /// Noon UTC on Monday 2 November 2026, plus `day` days.
    static func date(day: Int, hour: Int = 12, minute: Int = 0) -> Date {
      let base = calendar.date(
        from: DateComponents(year: 2026, month: 11, day: 2, hour: hour, minute: minute))!
      return calendar.date(byAdding: .day, value: day, to: base)!
    }

    static func fingerprint(_ index: Int) -> String {
      PodcastFeedIdentity.fingerprint("https://show\(index).example/feed.xml")!
    }

    static func backupDay(
      _ dayKey: String, show: Int, seconds: Double, at date: Date = Fixture.date(day: 0),
      title: String? = "A Show", author: String? = "An Author"
    ) -> NativeListeningBackupDay {
      NativeListeningBackupDay(
        dayKey: dayKey, feedFingerprint: fingerprint(show), seconds: seconds, lastCreditedAt: date,
        showTitle: title, showAuthor: author)
    }

    let database: AppDatabase
    let store: NativeListeningLedgerStore

    init() async throws {
      database = try AppDatabase.inMemory()
      store = NativeListeningLedgerStore(database: database)
    }

    func follow(_ url: String, title: String? = "A Show") async throws
      -> (feedId: Int64, episodeId: Int64)
    {
      try await database.writeAsync { db in
        var feed = RSSFeedRecord(
          feedURL: url, title: title, author: "An Author", subscribedAt: Date(),
          refreshGeneration: 1)
        try feed.insert(db)
        var episode = RSSEpisodeRecord(
          feedId: feed.id!, identityKey: "guid:\(url)", guid: url, title: "Episode",
          synopsis: nil, enclosureURL: "https://media.example/\(feed.id!).mp3",
          enclosureType: "audio/mpeg", declaredBytes: nil, publishedAt: nil, durationSeconds: 600,
          seasonNumber: nil, episodeNumber: nil, lastSeenGeneration: 1)
        try episode.insert(db)
        return (feed.id!, episode.id!)
      }
    }

    func unfollow(_ feedId: Int64) async throws {
      try await database.writeAsync { db in
        try db.execute(sql: "DELETE FROM rssFeed WHERE id = ?", arguments: [feedId])
      }
    }

    func credit(_ episodeId: Int64, _ seconds: Double, day: Int, hour: Int = 12) async throws {
      let credited = try await store.credit(
        episodeRowID: episodeId, seconds: seconds, at: Self.date(day: day, hour: hour),
        calendar: Self.calendar)
      #expect(credited)
    }

    func rowCount() async throws -> Int {
      try await database.readAsync { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM nativeListeningDay") ?? 0
      }
    }
  }
}
