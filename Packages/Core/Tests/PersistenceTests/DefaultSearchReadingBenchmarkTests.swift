import Foundation
import GRDB
import Testing

@testable import Persistence

/// Opt-in timings for in-app and Siri search over a 60,000-episode library, and over a copy of a
/// real one. Prints timings and asserts only behaviour; it is never compared with recorded numbers.
/// Run by hand, under the build lock and the no-output watchdog, in a release build:
///
///     WHIRR_BENCHMARKS=1 WHIRR_BENCHMARK_LOG=<file> swift test -c release \
///       -Xswiftc -enable-testing --package-path Packages/Core --no-parallel \
///       --filter DefaultSearchReadingBenchmarkTests
///
/// `WHIRR_BENCHMARK_DATABASE=<whirr.sqlite>` adds the real library, which is copied before it is
/// opened. `WHIRR_BENCHMARK_DUMP=<file>` writes every case's rows, to compare two builds' results.
@Suite(
  .serialized, .enabled(if: ProcessInfo.processInfo.environment["WHIRR_BENCHMARKS"] == "1"),
  .timeLimit(.minutes(10)))
struct DefaultSearchReadingBenchmarkTests {
  typealias Fixtures = DefaultSearchReadingBenchmarkFixtures

  /// `swift test` holds a test's stdout until the process exits, so the watchdog would see no
  /// progress: lines go straight to the file `WHIRR_BENCHMARK_LOG` names, as well as stdout.
  static func log(_ line: String) {
    print(line)
    guard let path = ProcessInfo.processInfo.environment["WHIRR_BENCHMARK_LOG"] else { return }
    append(line, to: path)
  }

  static func append(_ line: String, to path: String) {
    if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
    guard let handle = FileHandle(forWritingAtPath: path) else { return }
    handle.seekToEndOfFile()
    handle.write(Data((line + "\n").utf8))
    try? handle.close()
  }

  /// One search, abandoned past `cap` (GRDB interrupts SQLite on cancellation): `nil` means it did
  /// not finish.
  static func timed(cap: Duration = .seconds(30), _ body: @escaping @Sendable () async throws -> Void) async
    -> Duration?
  {
    let clock = ContinuousClock()
    return await withTaskGroup(of: Duration?.self) { group in
      group.addTask {
        let start = clock.now
        do { try await body() } catch { return nil }
        return clock.now - start
      }
      group.addTask {
        // Cancelled once the search finishes first; either way this side reports no time.
        do { try await Task.sleep(for: cap) } catch { return nil }
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }

  /// The median of `samples` runs, or `nil` if any run passed the cap.
  static func median(samples: Int = 3, _ body: @escaping @Sendable () async throws -> Void) async -> Duration? {
    var durations: [Duration] = []
    for _ in 0..<samples {
      guard let duration = await timed(body) else { return nil }
      durations.append(duration)
    }
    return durations.sorted()[samples / 2]
  }

  static func ms(_ duration: Duration?) -> String {
    duration.map { $0.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))) } ?? ">30 s"
  }

  @Test func syntheticLibraryTimings() async throws {
    let database = try await Fixtures.seed(log: Self.log)
    let reading = DefaultSearchReading(database: database)
    let timedQueries = ["ocean", "17", "zzzz", "cafe", "jean luc", "a", "the"]
    for test in Fixtures.cases() where timedQueries.contains(test.query) && test.libraryIDs == nil {
      for episodes in [false, true] {
        let rows = try await Fixtures.run(reading, test, episodes: episodes).rows.count
        let duration = await Self.median { _ = try await Fixtures.run(reading, test, episodes: episodes) }
        Self.log("SEARCH-BENCH \(episodes ? "episodes" : "items") \(test.label) rows=\(rows) \(Self.ms(duration))")
        #expect(rows <= 25)
      }
    }
  }

  /// Every case's first two pages, one row per line, for `diff` against another build's dump.
  @Test func dumpResults() async throws {
    guard let path = ProcessInfo.processInfo.environment["WHIRR_BENCHMARK_DUMP"] else { return }
    try? FileManager.default.removeItem(atPath: path)
    let database = try await Fixtures.seed(books: 300, shows: 6, log: Self.log)
    let reading = DefaultSearchReading(database: database)
    for test in Fixtures.cases() {
      for episodes in [false, true] {
        for offset in [0, 25] {
          let page = try await Fixtures.run(reading, test, episodes: episodes, offset: offset)
          Self.append(
            "\(episodes ? "episodes" : "items") \(test.label) offset=\(offset) hasMore=\(page.hasMore)", to: path)
          for row in page.rows {
            Self.append(
              "  \(row.entityID) \(row.matchReason?.field ?? "-") \(row.matchReason?.text ?? "-")", to: path)
          }
        }
      }
    }
  }

  /// In-app search's local reads on a copy of a real library. The named file is never opened.
  @Test func realLibraryTimings() async throws {
    guard let source = ProcessInfo.processInfo.environment["WHIRR_BENCHMARK_DATABASE"] else { return }
    let fileManager = FileManager.default
    let directory = fileManager.temporaryDirectory.appendingPathComponent("whirr-benchmark-\(UUID().uuidString)")
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: directory) }
    for suffix in ["", "-wal", "-shm"] where fileManager.fileExists(atPath: source + suffix) {
      try fileManager.copyItem(
        at: URL(fileURLWithPath: source + suffix), to: directory.appendingPathComponent("whirr.sqlite" + suffix))
    }
    let before = try await DatabaseQueue(path: directory.appendingPathComponent("whirr.sqlite").path).read { db in
      try String.fetchOne(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid DESC LIMIT 1")
    }
    // Opening migrates the copy, so this is the upgrade's cost on a real library.
    let clock = ContinuousClock()
    var opened: AppDatabase?
    let openDuration = try clock.measure {
      opened = try AppDatabase.onDisk(
        at: directory.appendingPathComponent("whirr.sqlite"), fileAttributes: POSIXFileAttributeApplier())
    }
    let database = try #require(opened)
    let (books, episodes) = try await database.readAsync { db in
      (
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM item WHERE mediaKind = 'book'") ?? 0,
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM podcastEpisode") ?? 0
      )
    }
    Self.log(
      "SEARCH-BENCH real books=\(books) episodes=\(episodes) open from \(before ?? "-") \(Self.ms(openDuration))")
    let reading = DefaultSearchReading(database: database)
    for query in ["s", "sa", "the", "king", "ocean", "cafe", "zzzz", "jean luc"] {
      for indexOnly in [false, true] {
        let test = Fixtures.Case(query: query, libraryIDs: nil, filters: .unfiltered, indexOnly: indexOnly)
        let items = await Self.median(samples: 5) { _ = try await Fixtures.run(reading, test, episodes: false) }
        let episodes = await Self.median(samples: 5) { _ = try await Fixtures.run(reading, test, episodes: true) }
        Self.log("SEARCH-BENCH real \(test.label) items=\(Self.ms(items)) episodes=\(Self.ms(episodes))")
      }
    }
  }
}
