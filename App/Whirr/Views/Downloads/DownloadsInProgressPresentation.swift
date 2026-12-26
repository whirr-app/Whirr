import AppModel
import Foundation
import Persistence

/// The Downloads screen's "Downloading" section: every book and episode on its way to the phone,
/// from `DownloadActivityModel.rows`, whether the listener started it or auto-download did. The
/// completed rows below come from Home's downloaded projection, which leaves partial items out.
enum DownloadsInProgressPresentation {
  static let sectionTitle = "Downloading"
  static let cancelLabel = "Cancel Download"

  /// What a row's trailing control does. A queued or Wi-Fi-waiting download has nothing to pause,
  /// so it shows no control and is cancelled from the row's menu instead.
  enum Action: Equatable {
    case pause
    case resume

    var label: String {
      switch self {
      case .pause: "Pause Download"
      case .resume: "Resume Download"
      }
    }

    var systemImage: String {
      switch self {
      case .pause: "pause.circle"
      case .resume: "arrow.down.circle"
      }
    }

    var control: DownloadActivityControl {
      switch self {
      case .pause: .pause
      case .resume: .resume
      }
    }
  }

  enum ProgressBar: Equatable {
    case determinate(Double)
    /// A feed that declared no length: bytes arrive with no total to measure them against.
    case indeterminate
  }

  /// Follows the item page's download control (`ItemDetailDownloadBubbleView`), minus the cancel
  /// it gives queued rows, which lives in this row's menu.
  static func primaryAction(for status: ItemDownloadStatus) -> Action? {
    switch status {
    case .downloading: .pause
    case .failed(.sizeMismatch, _): nil
    case .paused, .pausedAuth, .interrupted, .failed: .resume
    case .notDownloaded, .waitingForWiFi, .queued, .deleting, .completed: nil
    }
  }

  /// A bar only while bytes are arriving.
  static func progressBar(for row: DownloadActivityRow) -> ProgressBar? {
    guard case .downloading = row.entry.status else { return nil }
    return row.progressFraction.map(ProgressBar.determinate) ?? .indeterminate
  }

  /// Why the app downloaded it, or `nil` for a download by hand.
  static func tag(for source: DownloadRequestSource?) -> String? {
    switch source {
    case .newEpisode: "New episode"
    case .smartList: "Smart List"
    case .pinnedList: "Pinned"
    case .upNext: "Up Next"
    case .savedForLater: "Saved"
    case .nextInSeries: "Next in Series"
    case nil: nil
    }
  }

  /// The card's one-line detail: the bytes while moving (`120 MB of 480 MB`), otherwise the
  /// state (`Paused`). Everything else is `progressLine(for:)` below it, since one line cut the
  /// rest off.
  static func detail(for row: DownloadActivityRow) -> String {
    switch row.entry.status {
    case .downloading:
      return bytes(row.receivedBytes) + (row.entry.expectedBytes.map { " of \(bytes($0))" } ?? "")
    case .failed:
      return "Failed"
    default:
      return statusWord(row.entry.status)
        ?? progressText(received: row.receivedBytes, expected: row.entry.expectedBytes) ?? ""
    }
  }

  /// The wrapping line under the card's detail: speed and time left while moving
  /// (`3.1 MB/s · 2m left`), how far a stopped download got (`120 MB of 480 MB`), dropping what
  /// is not known yet, or `nil` when nothing is. A failed row's line is `failureReason(for:)`.
  static func progressLine(for row: DownloadActivityRow, spoken: Bool = false) -> String? {
    switch row.entry.status {
    case .downloading:
      let parts = [
        row.bytesPerSecond.map { rate($0) },
        row.secondsRemaining.map { timeLeft($0, spoken: spoken) },
      ]
      .compactMap(\.self)
      return parts.isEmpty ? nil : parts.joined(separator: spoken ? ", " : " · ")
    case .failed:
      return nil
    default:
      guard statusWord(row.entry.status) != nil else { return nil }
      return progressText(received: row.receivedBytes, expected: row.entry.expectedBytes)
    }
  }

  /// The wrapping line under the bar: why the app downloaded it, then the pace
  /// (`Saved · 3.1 MB/s · 2m left`). The reason shares this line, where a capsule of its own
  /// made a tagged card a line taller than the rest. `nil` when there is neither.
  struct ReasonLine: Equatable {
    let reason: String?
    let progress: String?
  }

  static func reasonLine(for row: DownloadActivityRow) -> ReasonLine? {
    let reason = tag(for: row.entry.source)
    let progress = progressLine(for: row)
    guard reason != nil || progress != nil else { return nil }
    return ReasonLine(reason: reason, progress: progress)
  }

  /// A failed row's reason, drawn on its own wrapping line: the detail line is one line long and
  /// cut the reason off mid-word.
  static func failureReason(for row: DownloadActivityRow) -> String? {
    guard case .failed(let category, let retryScheduled) = row.entry.status else { return nil }
    return ItemDownloadCopy.failureReason(category: category, retryScheduled: retryScheduled)
  }

  static func accessibilityLabel(for row: DownloadActivityRow) -> String {
    [
      row.entry.title, detail(for: row), progressLine(for: row, spoken: true),
      failureReason(for: row),
      tag(for: row.entry.source).map { "From \($0)" },
    ]
    .compactMap(\.self).joined(separator: ", ")
  }

  /// The section header's combined speed, shown only when more than one download is moving.
  static func headerRate(for rows: [DownloadActivityRow]) -> String? {
    let rates = rows.compactMap(\.bytesPerSecond)
    guard rates.count > 1 else { return nil }
    return rate(rates.reduce(0, +))
  }

  static func bytes(_ value: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowsNonnumericFormatting = false
    formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
    return formatter.string(fromByteCount: max(0, value))
  }

  static func rate(_ bytesPerSecond: Double) -> String {
    "\(bytes(Int64(bytesPerSecond.rounded())))/s"
  }

  /// Whole minutes, rounded up, so the line never promises sooner than it can deliver: "2m left",
  /// or "2 min left" in words for VoiceOver.
  static func timeLeft(_ seconds: TimeInterval, spoken: Bool = false) -> String {
    switch seconds {
    case ..<60: return "under a minute left"
    case ..<86_400:
      let rounded = (seconds / 60).rounded(.up) * 60
      return "\(spoken ? DurationText.long(rounded) : DurationText.short(rounded)) left"
    default: return "over a day left"
    }
  }

  /// Nothing received yet: the total alone, or nothing when that is unknown too.
  private static func progressText(received: Int64, expected: Int64?) -> String? {
    switch (received > 0, expected) {
    case (true, let expected?): "\(bytes(received)) of \(bytes(expected))"
    case (true, nil): bytes(received)
    case (false, let expected?): bytes(expected)
    case (false, nil): nil
    }
  }

  private static func statusWord(_ status: ItemDownloadStatus) -> String? {
    switch status {
    case .queued: "Queued"
    case .waitingForWiFi: "Waiting for Wi-Fi"
    case .paused: "Paused"
    case .pausedAuth: "Paused · Sign in to continue"
    case .interrupted: "Interrupted · Will retry"
    case .deleting: "Removing"
    case .completed: "Downloaded"
    case .notDownloaded, .downloading, .failed: nil
    }
  }
}
