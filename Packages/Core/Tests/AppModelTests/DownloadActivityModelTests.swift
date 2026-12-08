import Foundation
import Persistence
import TestSupport
import Testing

@testable import AppModel

/// The shell's one view of downloads in flight: the bar indicator reads `isActive` and `summary`,
/// the Downloads screen reads `rows`, with speed and time left while it samples.
@MainActor
@Suite("Download activity model", .timeLimit(.minutes(1)))
struct DownloadActivityModelTests {
  // MARK: - Indicator

  @Test("the indicator shows only while something is queued or downloading")
  func indicatorFollowsQueuedAndDownloading() async {
    let fixture = Fixture()
    #expect(fixture.model.isActive == false)

    fixture.reading.push([.book("a", .queued), .episode("e", .paused)])
    await waitUntil { fixture.model.isActive }
    #expect(fixture.model.summary == DownloadActivitySummary(bookCount: 1, episodeCount: 0, percent: 0))

    fixture.reading.push([.book("a", .paused), .episode("e", .failed(category: .transport))])
    await waitUntil { fixture.model.isActive == false }
    #expect(fixture.model.summary == nil)
    #expect(fixture.model.rows.count == 2, "the section still lists what the ring ignores")

    fixture.reading.push([])
    await waitUntil { fixture.model.rows.isEmpty }
  }

  @Test("the summary counts books and episodes and floors the mean to a whole percent")
  func summaryCountsBothKinds() {
    let summary = DownloadActivitySummary.make(from: [
      .book("a", .downloading(progressFraction: 0.4199)),
      .episode("e", .queued),
      .episode("f", .waitingForWiFi),
    ])
    #expect(summary == DownloadActivitySummary(bookCount: 1, episodeCount: 1, percent: 20))
    #expect(summary?.activeCount == 2)
    #expect(summary?.fraction == 0.2)
    #expect(DownloadActivitySummary.make(from: [.book("a", .interrupted)]) == nil)
  }

  // MARK: - Rows

  @Test("rows are ordered downloading, queued, waiting, then stopped")
  func rowsAreOrderedByState() async {
    let fixture = Fixture()
    fixture.reading.push([
      .book("failed", .failed(category: .transport), title: "A"),
      .book("paused", .paused, title: "B"),
      .episode("wifi", .waitingForWiFi, title: "C"),
      .book("queued", .queued, title: "D"),
      .episode("moving", .downloading(progressFraction: 0.1), title: "E"),
    ])
    await waitUntil { fixture.model.rows.count == 5 }
    #expect(
      fixture.model.rows.map(\.entry.title) == ["E", "D", "C", "A", "B"],
      "stopped rows share a group and fall back to title order")
  }

  @Test("an unknown total has no fraction")
  func unknownTotalHasNoFraction() async {
    let fixture = Fixture()
    fixture.reading.push([
      .episode("e", .downloading(progressFraction: 0), received: 5_000_000, expected: nil)
    ])
    await waitUntil { fixture.model.rows.count == 1 }
    #expect(fixture.model.rows[0].progressFraction == nil)
  }

  // MARK: - Speed and time left

  @Test("speed and time left appear after three seconds of samples")
  func rateSettlesFromSamples() async throws {
    let fixture = Fixture()
    let moving = DownloadActivityEntry.book("a", .downloading(progressFraction: 0), expected: 10_000)
    fixture.reading.push([moving])
    await waitUntil { fixture.model.rows.count == 1 }

    for second in 0...2 {
      await fixture.sample(moving.with(received: Int64(second) * 1_000), at: second)
    }
    #expect(fixture.model.rows[0].bytesPerSecond == nil)
    #expect(fixture.model.rows[0].secondsRemaining == nil)

    await fixture.sample(moving.with(received: 3_000), at: 3)
    let row = fixture.model.rows[0]
    #expect(row.bytesPerSecond == 1_000)
    #expect(row.secondsRemaining == 7)
    #expect(row.receivedBytes == 3_000, "the exact sample beats the 1% observation")
    #expect(fixture.model.totalBytesPerSecond == 1_000)
  }

  @Test("no time left without a total, though the speed still shows")
  func unknownTotalHasNoTimeLeft() async throws {
    let fixture = Fixture()
    let moving = DownloadActivityEntry.episode(
      "e", .downloading(progressFraction: 0), received: 0, expected: nil)
    fixture.reading.push([moving])
    await waitUntil { fixture.model.rows.count == 1 }
    for second in 0...3 {
      await fixture.sample(moving.with(received: Int64(second) * 2_000), at: second)
    }
    #expect(fixture.model.rows[0].bytesPerSecond == 2_000)
    #expect(fixture.model.rows[0].secondsRemaining == nil)
  }

  @Test("no time left once a feed's declared length is passed")
  func passingTheDeclaredLengthHidesTimeLeft() async throws {
    let fixture = Fixture()
    let moving = DownloadActivityEntry.episode(
      "e", .downloading(progressFraction: 1), received: 0, expected: 2_000)
    fixture.reading.push([moving])
    await waitUntil { fixture.model.rows.count == 1 }
    for second in 0...3 {
      await fixture.sample(moving.with(received: Int64(second) * 1_000), at: second)
    }
    #expect(fixture.model.rows[0].bytesPerSecond == 1_000)
    #expect(fixture.model.rows[0].secondsRemaining == nil)
  }

  @Test("pausing clears the speed, and resuming warms up again")
  func pauseClearsTheRate() async throws {
    let fixture = Fixture()
    let moving = DownloadActivityEntry.book("a", .downloading(progressFraction: 0), expected: 10_000)
    fixture.reading.push([moving])
    await waitUntil { fixture.model.rows.count == 1 }
    for second in 0...3 {
      await fixture.sample(moving.with(received: Int64(second) * 1_000), at: second)
    }
    #expect(fixture.model.rows[0].bytesPerSecond == 1_000)

    let paused = DownloadActivityEntry.book("a", .paused, received: 3_000, expected: 10_000)
    fixture.reading.push([paused])
    await waitUntil { fixture.model.rows.first?.entry.status == .paused }
    #expect(fixture.model.rows[0].bytesPerSecond == nil)
    await fixture.sample(paused, at: 4)

    fixture.reading.push([moving.with(received: 3_000)])
    await waitUntil { fixture.model.rows.first?.entry.status != .paused }
    await fixture.sample(moving.with(received: 4_000), at: 5)
    #expect(fixture.model.rows[0].bytesPerSecond == nil)
  }

  @Test("the indicator alone never samples; Downloads samples while it is open")
  func samplingFollowsTheScreen() async throws {
    let fixture = Fixture()
    #expect(fixture.reading.currentReadCount == 0)

    fixture.model.beginSampling()
    await waitUntil { fixture.reading.currentReadCount == 1 }

    fixture.model.beginSampling()
    fixture.model.endSampling()
    #expect(fixture.model.isSampling, "a second screen's demand keeps it running")
    fixture.model.endSampling()
    #expect(fixture.model.isSampling == false)
  }

  @Test("ending sampling drops the speed it derived")
  func endingSamplingDropsRates() async throws {
    let fixture = Fixture()
    let moving = DownloadActivityEntry.book("a", .downloading(progressFraction: 0), expected: 10_000)
    fixture.reading.push([moving])
    await waitUntil { fixture.model.rows.count == 1 }
    for second in 0...3 {
      await fixture.sample(moving.with(received: Int64(second) * 1_000), at: second)
    }
    #expect(fixture.model.rows[0].bytesPerSecond == 1_000)

    fixture.model.beginSampling()
    fixture.model.endSampling()
    #expect(fixture.model.rows[0].bytesPerSecond == nil)
    #expect(fixture.model.rows[0].receivedBytes == 0, "back to the observation's bytes")
  }
}

// MARK: - Fixtures

@MainActor
private struct Fixture {
  let reading = FakeDownloadActivityReading()
  let clock = ManualDownloadActivityClock()
  let model: DownloadActivityModel

  init() {
    model = DownloadActivityModel(reading: reading, clock: clock)
  }

  func sample(_ entry: DownloadActivityEntry, at second: Int) async {
    clock.set(TimeInterval(second))
    reading.stubCurrent([entry])
    await model.sample()
  }
}

private final class ManualDownloadActivityClock: DownloadActivityClock, @unchecked Sendable {
  private let current = Locked<TimeInterval>(0)

  func set(_ seconds: TimeInterval) { current.value = seconds }
  func now() -> TimeInterval { current.value }
  /// Parks the sampling loop after its first sample until the test ends it.
  func sleep(seconds: TimeInterval) async throws { do { try await Task.sleep(for: .seconds(60)) } catch {} }
}

extension DownloadActivityEntry {
  fileprivate static func book(
    _ id: String, _ status: ItemDownloadStatus, title: String? = nil, received: Int64 = 0,
    expected: Int64? = 1_000
  ) -> DownloadActivityEntry {
    DownloadActivityEntry(
      id: "item:\(id)", kind: .audiobook, itemID: id, episodeID: nil, title: title ?? id,
      subtitle: nil, artworkURL: nil, status: status, source: nil, receivedBytes: received,
      expectedBytes: expected)
  }

  fileprivate static func episode(
    _ id: String, _ status: ItemDownloadStatus, title: String? = nil, received: Int64 = 0,
    expected: Int64? = 1_000
  ) -> DownloadActivityEntry {
    DownloadActivityEntry(
      id: "episode:show/\(id)", kind: .episode, itemID: "show", episodeID: id, title: title ?? id,
      subtitle: "Show", artworkURL: nil, status: status, source: .newEpisode,
      receivedBytes: received, expectedBytes: expected)
  }

  fileprivate func with(received: Int64) -> DownloadActivityEntry {
    DownloadActivityEntry(
      id: id, kind: kind, itemID: itemID, episodeID: episodeID, title: title, subtitle: subtitle,
      artworkURL: artworkURL, status: status, source: source, receivedBytes: received,
      expectedBytes: expectedBytes)
  }
}
