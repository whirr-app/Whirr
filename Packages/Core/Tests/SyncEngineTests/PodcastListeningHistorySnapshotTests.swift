import Foundation
import Persistence
import Testing

@testable import SyncEngine

/// The optional native listening section of the podcast backup file (native listening plan,
/// revision 3).
@Suite struct PodcastListeningHistorySnapshotTests {
  private typealias Seed = PodcastBackupSnapshotMappingTests
  private typealias Codec = PodcastListeningHistorySnapshotCodec
  private typealias Section = PodcastListeningHistorySnapshot

  // MARK: - Export

  @Test func exportGroupsByShowSortedByFeedThenDayAndNamesTheShowByItsLatestCredit() throws {
    let rows = [
      Self.row("2026-11-03", show: 0, seconds: 40, at: 200, title: "New Name"),
      Self.row("2026-11-02", show: 0, seconds: 30, at: 100, title: "Old Name"),
      Self.row("2026-11-02", show: 1, seconds: 50, at: 150, title: "Other"),
    ]
    let export = Codec.section(from: rows)
    #expect(export.daysDropped == 0)
    let section = try #require(export.snapshot)
    #expect(section.shows.map(\.feed) == [Self.fingerprint(0), Self.fingerprint(1)].sorted())
    let first = section.shows.first { $0.feed == Self.fingerprint(0) }
    #expect(first?.title == "New Name")
    #expect(first?.days.map(\.day) == ["2026-11-02", "2026-11-03"])
    #expect(section.dayCount == 3)
  }

  @Test func anEmptyLedgerWritesNoSection() async throws {
    let database = try AppDatabase.inMemory()
    let export = try await Codec.export(from: database)
    #expect(export.snapshot == nil)
    #expect(export.daysDropped == 0)
  }

  @Test func exportClipsLongTitlesToTheSubscriptionLimit() {
    let long = String(repeating: "é", count: 3_000)
    let export = Codec.section(from: [Self.row("2026-11-02", show: 0, seconds: 30, title: long)])
    let title = export.snapshot?.shows.first?.title
    #expect((title?.utf8.count ?? 0) <= PodcastBackupSnapshotMapping.maxTitleBytes)
    #expect(title?.isEmpty == false)
  }

  @Test func theCapKeepsTheNewestDaysAndCountsTheRest() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let start = calendar.date(from: DateComponents(year: 2000, month: 1, day: 1))!
    let rows = (0..<(Codec.maxDays + 5)).map { offset in
      let date = calendar.date(byAdding: .day, value: offset, to: start)!
      let parts = calendar.dateComponents([.year, .month, .day], from: date)
      let key = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
      return Self.row(key, show: 0, seconds: 10)
    }
    let export = Codec.section(from: rows)
    #expect(export.daysDropped == 5)
    #expect(export.snapshot?.dayCount == Codec.maxDays)
    #expect(export.snapshot?.shows.first?.days.first?.day == "2000-01-06")
  }

  @Test func exportLeavesOutRowsTheFileCannotCarryAndCountsThem() {
    let export = Codec.section(from: [
      Self.row("2026-11-02", show: 0, seconds: 30),
      Self.row("2026-11-02", feed: "not-a-fingerprint", seconds: 30),
      Self.row("2026-11-03", show: 0, seconds: Codec.maxSecondsPerDay + 1),
    ])
    #expect(export.daysDropped == 2)
    #expect(export.snapshot?.dayCount == 1)
  }

  // MARK: - The file

  @Test func theSectionSurvivesTheWrappedFileRoundTrip() throws {
    let section = try #require(Codec.section(from: Self.sampleRows).snapshot)
    let decoded = try PodcastStateSnapshotCodec.decodeWrapped(try Self.file(section))
    #expect(decoded.listeningHistory == section)
  }

  @Test func twoExportsOfOneLedgerAreByteIdentical() throws {
    let first = try Self.file(try #require(Codec.section(from: Self.sampleRows).snapshot))
    let second = try Self.file(
      try #require(Codec.section(from: Self.sampleRows.reversed()).snapshot))
    #expect(first == second)
  }

  @Test func lastCreditedAtIsWrittenAsANumber() throws {
    let section = try #require(
      Codec.section(from: [Self.row("2026-11-02", show: 0, seconds: 30, at: 1_000)]).snapshot)
    let json = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(section))
    let shows = try #require((json as? [String: Any])?["shows"] as? [[String: Any]])
    let day = try #require((shows.first?["days"] as? [[String: Any]])?.first)
    #expect(day["lastCreditedAt"] as? Double == 1_000)
  }

  @Test func aFileWithoutTheSectionDecodesToNil() throws {
    let plain = try PodcastStateSnapshotCodec.encodeWrapped(
      PodcastBackupSnapshotMapping.snapshot(from: Seed.contents(), exportedAt: Seed.date(900)).snapshot)
    #expect(try PodcastStateSnapshotCodec.decodeWrapped(plain).listeningHistory == nil)
    #expect(try Self.payload(plain).contains("listeningHistory") == false)
  }

  @Test func aBuildThatDoesNotKnowTheSectionReadsTheRest() throws {
    struct Before: Decodable {
      let version: Int
      let subscriptions: [SubscriptionSnapshot]
      let episodes: [EpisodeSnapshot]
    }
    let section = try #require(Codec.section(from: Self.sampleRows).snapshot)
    let payload = try Self.payload(try Self.file(section))
    #expect(payload.contains("\"listeningHistory\""))
    let before = try JSONDecoder().decode(Before.self, from: Data(payload.utf8))
    #expect(before.version == 1 && before.subscriptions.count == 1 && before.episodes.count == 3)
  }

  @Test func theMappingCarriesTheSectionIntoTheSnapshot() throws {
    let section = try #require(Codec.section(from: Self.sampleRows).snapshot)
    let snapshot = try PodcastBackupSnapshotMapping.snapshot(
      from: Seed.contents(), exportedAt: Seed.date(900), listeningHistory: section
    ).snapshot
    #expect(snapshot.listeningHistory == section)
  }

  // MARK: - Lossy decode

  @Test(arguments: ["2026-1-5", "+2026-11-26", "2026-02-30", "2026-13-01", "2026/11/26", "２０２６-11-26", ""])
  func aMalformedDayKeyIsDroppedAndTheRestKept(key: String) throws {
    let decoded = try Self.decode(days: [Self.dayJSON(key), Self.dayJSON("2026-11-02")])
    #expect(decoded.shows.first?.days.map(\.day) == ["2026-11-02"])
  }

  @Test(arguments: ["0", "-5", "100001", "\"30\""])
  func anUnusableFigureIsDroppedAndTheRestKept(seconds: String) throws {
    let decoded = try Self.decode(days: [
      Self.dayJSON("2026-11-03", seconds: seconds), Self.dayJSON("2026-11-02"),
    ])
    #expect(decoded.dayCount == 1)
  }

  @Test func aNonFiniteFigureIsNotValid() {
    for seconds in [Double.nan, .infinity, -.infinity] {
      #expect(Codec.isValid(Section.Day(day: "2026-11-02", seconds: seconds, lastCreditedAt: .now)) == false)
    }
  }

  @Test func aShowWithABadFingerprintAnOverLongTitleOrNoValidDayIsDropped() throws {
    let long = String(repeating: "x", count: PodcastBackupSnapshotMapping.maxTitleBytes + 1)
    let json = """
      {"shows":[
        {"feed":"ABC","days":[\(Self.dayJSON("2026-11-02"))]},
        {"feed":"\(Self.fingerprint(1))","title":"\(long)","days":[\(Self.dayJSON("2026-11-02"))]},
        {"feed":"\(Self.fingerprint(2))","days":[\(Self.dayJSON("2026-02-30"))]},
        {"feed":"\(Self.fingerprint(3))","title":"Kept","days":[\(Self.dayJSON("2026-11-02"))]}
      ]}
      """
    let decoded = try JSONDecoder().decode(Section.self, from: Data(json.utf8))
    #expect(decoded.shows.map(\.title) == ["Kept"])
  }

  @Test func aSectionPastTheCapFailsValidation() {
    let days = (0...Codec.maxDays).map { _ in
      Section.Day(day: "2026-11-02", seconds: 1, lastCreditedAt: .now)
    }
    let section = Section(shows: [Section.Show(feed: Self.fingerprint(0), title: nil, author: nil, days: days)])
    #expect(throws: PodcastStateSnapshotCodecError.invalidValue) { try Codec.validate(section) }
  }

  // MARK: - Restore

  @Test func restoreMergesIntoTheLedgerAndPreviewMatches() async throws {
    let database = try AppDatabase.inMemory()
    let section = try #require(Codec.section(from: Self.sampleRows).snapshot)
    let preview = try await Codec.preview(section, in: database)
    #expect(preview.daysAdded == Self.sampleRows.count)
    let outcome = try await Codec.restore(section, into: database)
    #expect(outcome == preview)
    #expect(try await NativeListeningLedgerStore(database: database).backupDays().count == Self.sampleRows.count)
    #expect(try await Codec.restore(section, into: database) == NativeListeningMergeOutcome())
  }

  @Test func noSectionRestoresNothing() async throws {
    let database = try AppDatabase.inMemory()
    #expect(try await Codec.restore(nil, into: database) == nil)
    #expect(try await Codec.preview(nil, in: database) == NativeListeningMergeOutcome())
  }

  // MARK: - Fixtures

  private static let sampleRows = [
    row("2026-11-02", show: 0, seconds: 30, at: 100),
    row("2026-11-03", show: 0, seconds: 45.5, at: 200),
    row("2026-11-02", show: 1, seconds: 60, at: 150, title: nil, author: nil),
  ]

  private static func fingerprint(_ index: Int) -> String {
    PodcastFeedIdentity.fingerprint("https://show\(index).example/feed.xml")!
  }

  private static func row(
    _ day: String, show: Int = 0, feed: String? = nil, seconds: Double, at time: TimeInterval = 100,
    title: String? = "A Show", author: String? = "An Author"
  ) -> NativeListeningBackupDay {
    NativeListeningBackupDay(
      dayKey: day, feedFingerprint: feed ?? fingerprint(show), seconds: seconds,
      lastCreditedAt: Date(timeIntervalSinceReferenceDate: time), showTitle: title, showAuthor: author)
  }

  private static func file(_ section: Section) throws -> Data {
    try PodcastStateSnapshotCodec.encodeWrapped(
      PodcastBackupSnapshotMapping.snapshot(
        from: Seed.contents(), exportedAt: Seed.date(900), listeningHistory: section
      ).snapshot)
  }

  private static func payload(_ file: Data) throws -> String {
    struct Envelope: Decodable { let payload: String }
    return try JSONDecoder().decode(Envelope.self, from: file).payload
  }

  private static func dayJSON(_ day: String, seconds: String = "30") -> String {
    #"{"day":"\#(day)","seconds":\#(seconds),"lastCreditedAt":100}"#
  }

  private static func decode(days: [String]) throws -> Section {
    let json = #"{"shows":[{"feed":"\#(fingerprint(0))","days":[\#(days.joined(separator: ","))]}]}"#
    return try JSONDecoder().decode(Section.self, from: Data(json.utf8))
  }
}
