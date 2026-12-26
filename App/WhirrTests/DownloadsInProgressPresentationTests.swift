import AppModel
import Foundation
import Persistence
import Testing

@testable import Whirr

/// The Downloads screen's "Downloading" section: each book or episode's detail line, its source
/// tag, and what its one control does. Speed and time left are derived in `DownloadActivityModel`;
/// this covers how they read.
@Suite("Downloads in progress presentation")
@MainActor
struct DownloadsInProgressPresentationTests {
  /// 3.1 MB/s as the host locale writes it: `ByteCountFormatter` follows the locale's decimal
  /// separator, so the expected figure comes from the same formatter.
  private static let pace = "\(ByteCountFormatter.string(fromByteCount: 3_100_000, countStyle: .file))/s"

  /// One line held all three and cut the time left off, so speed and time left are their own line
  /// under the bar, and VoiceOver still reads the whole.
  @Test("a moving download reads bytes of total, then speed and time left on their own line")
  func downloadingDetailSplitsBytesFromPace() {
    let row = Self.row(
      .downloading(progressFraction: 0.25), received: 120_000_000, expected: 480_000_000,
      rate: 3_100_000, remaining: 115)
    #expect(DownloadsInProgressPresentation.detail(for: row) == "120 MB of 480 MB")
    #expect(DownloadsInProgressPresentation.progressLine(for: row) == "\(Self.pace) · 2m left")
    #expect(
      DownloadsInProgressPresentation.accessibilityLabel(for: row).contains(
        "120 MB of 480 MB, \(Self.pace), 2 min left"))
  }

  @Test("before the speed settles, the bytes alone")
  func downloadingWithoutARate() {
    let row = Self.row(.downloading(progressFraction: 0.25), received: 120_000_000, expected: 480_000_000)
    #expect(DownloadsInProgressPresentation.detail(for: row) == "120 MB of 480 MB")
    #expect(DownloadsInProgressPresentation.progressLine(for: row) == nil)
  }

  @Test("an unknown total reads bytes and speed, under an indeterminate bar")
  func unknownTotal() {
    let row = Self.row(
      .downloading(progressFraction: 0), received: 120_000_000, expected: nil, rate: 3_100_000)
    #expect(DownloadsInProgressPresentation.detail(for: row) == "120 MB")
    #expect(DownloadsInProgressPresentation.progressLine(for: row) == Self.pace)
    #expect(DownloadsInProgressPresentation.progressBar(for: row) == .indeterminate)
  }

  /// "Interrupted · Will retry · 120 MB of 480 MB" outran the one-line detail, so the state is the
  /// detail and how far it got is the line below.
  @Test("a stopped download says why, then how far it got on its own line")
  func stoppedDetail() {
    let paused = Self.row(.paused, received: 120_000_000, expected: 480_000_000)
    #expect(DownloadsInProgressPresentation.detail(for: paused) == "Paused")
    #expect(DownloadsInProgressPresentation.progressLine(for: paused) == "120 MB of 480 MB")
    let queued = Self.row(.queued, received: 0, expected: 480_000_000)
    #expect(DownloadsInProgressPresentation.detail(for: queued) == "Queued")
    #expect(DownloadsInProgressPresentation.progressLine(for: queued) == "480 MB")
    let queuedUnknown = Self.row(.queued, received: 0, expected: nil)
    #expect(DownloadsInProgressPresentation.detail(for: queuedUnknown) == "Queued")
    #expect(DownloadsInProgressPresentation.progressLine(for: queuedUnknown) == nil)
    let waiting = Self.row(.waitingForWiFi, received: 0, expected: 1_000_000)
    #expect(DownloadsInProgressPresentation.detail(for: waiting) == "Waiting for Wi-Fi")
    #expect(DownloadsInProgressPresentation.progressLine(for: waiting) == "1 MB")
    #expect(
      DownloadsInProgressPresentation.detail(for: Self.row(.failed(category: .transport), received: 5, expected: 10))
        == "Failed")
  }

  /// The single-line detail cut the reason off mid-word, so the reason is its own wrapping line.
  @Test("a failed row carries its full reason apart from the one-line detail")
  func failedRowCarriesItsFullReason() {
    let failed = Self.row(.failed(category: .sizeMismatch), received: 0, expected: 10)
    #expect(
      DownloadsInProgressPresentation.failureReason(for: failed)
        == ItemDownloadCopy.failureReason(category: .sizeMismatch))
    #expect(
      DownloadsInProgressPresentation.accessibilityLabel(for: failed).contains(
        ItemDownloadCopy.failureReason(category: .sizeMismatch)))
    #expect(DownloadsInProgressPresentation.failureReason(for: Self.row(.paused, received: 1, expected: 10)) == nil)
  }

  @Test("a failed row with a scheduled retry shows the retry reason and keeps Resume")
  func scheduledRetryShowsTheReasonAndKeepsResume() {
    let status = ItemDownloadStatus.failed(category: .transport, retryScheduled: true)
    let failed = Self.row(status, received: 5, expected: 10)
    #expect(
      DownloadsInProgressPresentation.failureReason(for: failed) == "It will retry automatically.")
    #expect(
      DownloadsInProgressPresentation.accessibilityLabel(for: failed).contains(
        "It will retry automatically."))
    #expect(DownloadsInProgressPresentation.detail(for: failed) == "Failed")
    #expect(DownloadsInProgressPresentation.primaryAction(for: status) == .resume)
  }

  @Test("time left rounds up to whole minutes and hours")
  func timeLeftFormatting() {
    #expect(DownloadsInProgressPresentation.timeLeft(20) == "under a minute left")
    #expect(DownloadsInProgressPresentation.timeLeft(61) == "2m left")
    #expect(DownloadsInProgressPresentation.timeLeft(3_600) == "1h left")
    #expect(DownloadsInProgressPresentation.timeLeft(3_900) == "1h 5m left")
    #expect(DownloadsInProgressPresentation.timeLeft(3_900, spoken: true) == "1 hr 5 min left")
    #expect(DownloadsInProgressPresentation.timeLeft(90_000) == "over a day left")
  }

  @Test("bytes start at kilobytes and speed is per second")
  func byteAndRateFormatting() {
    #expect(DownloadsInProgressPresentation.bytes(0) == "0 KB")
    #expect(DownloadsInProgressPresentation.rate(512_000) == "512 KB/s")
  }

  @Test("each source has its own tag, and a download by hand has none")
  func sourceTags() {
    #expect(DownloadsInProgressPresentation.tag(for: .newEpisode) == "New episode")
    #expect(DownloadsInProgressPresentation.tag(for: .smartList) == "Smart List")
    #expect(DownloadsInProgressPresentation.tag(for: .pinnedList) == "Pinned")
    #expect(DownloadsInProgressPresentation.tag(for: .upNext) == "Up Next")
    #expect(DownloadsInProgressPresentation.tag(for: .savedForLater) == "Saved")
    #expect(DownloadsInProgressPresentation.tag(for: .nextInSeries) == "Next in Series")
    #expect(DownloadsInProgressPresentation.tag(for: nil) == nil)
  }

  /// The reason shares the pace line rather than taking a line of its own, so a tagged row is no
  /// taller than an untagged one.
  @Test("the reason leads the pace line, alone when there is no pace yet")
  func reasonLeadsThePaceLine() {
    let moving = Self.row(
      .downloading(progressFraction: 0.25), received: 120_000_000, expected: 480_000_000,
      rate: 3_100_000, remaining: 115, source: .savedForLater)
    #expect(
      DownloadsInProgressPresentation.reasonLine(for: moving)
        == .init(reason: "Saved", progress: "\(Self.pace) · 2m left"))

    let settling = Self.row(
      .downloading(progressFraction: 0.25), received: 120_000_000, expected: 480_000_000,
      source: .upNext)
    #expect(
      DownloadsInProgressPresentation.reasonLine(for: settling)
        == .init(reason: "Up Next", progress: nil))

    let byHand = Self.row(
      .downloading(progressFraction: 0.25), received: 120_000_000, expected: 480_000_000,
      rate: 3_100_000, remaining: 115)
    #expect(
      DownloadsInProgressPresentation.reasonLine(for: byHand)
        == .init(reason: nil, progress: "\(Self.pace) · 2m left"))

    let quiet = Self.row(.downloading(progressFraction: 0.25), received: 1, expected: 2)
    #expect(DownloadsInProgressPresentation.reasonLine(for: quiet) == nil)
  }

  @Test("the header shows a combined speed only when more than one download is moving")
  func headerRate() {
    let one = Self.row(.downloading(progressFraction: 0), received: 0, expected: 10, rate: 1_000_000)
    #expect(DownloadsInProgressPresentation.headerRate(for: [one]) == nil)
    #expect(DownloadsInProgressPresentation.headerRate(for: [one, one]) == "2 MB/s")
  }

  @Test("the row's control pauses a running download and resumes a stopped one")
  func primaryActionFollowsTheState() {
    #expect(DownloadsInProgressPresentation.primaryAction(for: .downloading(progressFraction: 0.4)) == .pause)
    #expect(DownloadsInProgressPresentation.primaryAction(for: .paused) == .resume)
    #expect(DownloadsInProgressPresentation.primaryAction(for: .pausedAuth) == .resume)
    #expect(DownloadsInProgressPresentation.primaryAction(for: .interrupted) == .resume)
    #expect(DownloadsInProgressPresentation.primaryAction(for: .failed(category: .transport)) == .resume)
    #expect(DownloadsInProgressPresentation.primaryAction(for: .failed(category: .sizeMismatch)) == nil)
    // Nothing to pause yet: cancelling, from the menu, is the only action.
    #expect(DownloadsInProgressPresentation.primaryAction(for: .queued) == nil)
    #expect(DownloadsInProgressPresentation.primaryAction(for: .waitingForWiFi) == nil)
    #expect(DownloadsInProgressPresentation.primaryAction(for: .completed) == nil)
  }

  @Test("a progress bar shows only while bytes are arriving")
  func progressBarIsShownWhileDownloading() {
    let moving = Self.row(.downloading(progressFraction: 0.42), received: 42, expected: 100)
    #expect(DownloadsInProgressPresentation.progressBar(for: moving) == .determinate(0.42))
    #expect(DownloadsInProgressPresentation.progressBar(for: Self.row(.queued, received: 0, expected: 100)) == nil)
  }

  private static func row(
    _ status: ItemDownloadStatus, received: Int64, expected: Int64?, rate: Double? = nil,
    remaining: TimeInterval? = nil, source: DownloadRequestSource? = nil
  ) -> DownloadActivityRow {
    DownloadActivityRow(
      entry: DownloadActivityEntry(
        id: "item:a", kind: .audiobook, itemID: "a", episodeID: nil, title: "A", subtitle: nil,
        artworkURL: nil, status: status, source: source, receivedBytes: received,
        expectedBytes: expected),
      receivedBytes: received, bytesPerSecond: rate, secondsRemaining: remaining)
  }
}
