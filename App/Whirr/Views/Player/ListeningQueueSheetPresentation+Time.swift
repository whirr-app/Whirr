import ABSApi
import AppModel
import Foundation
import Persistence

/// How long each queued row and the whole queue will take, at 1×. Playback speed is not applied:
/// the figure is the content's, and it must agree with the same item elsewhere. Pure.
nonisolated extension ListeningQueueSheetPresentation {
  /// The time a row will play for when it starts: a chapter's remainder within its bounds, else
  /// the title's remainder. `nil` when no source declares a length.
  static func remainingSeconds(for row: ListeningQueueViewPresentation.Row) -> Double? {
    if let chapter = row.chapter {
      let length = max(chapter.end - chapter.start, 0)
      guard let position = row.progressSeconds, row.isFinished == false,
        position > chapter.start, position < chapter.end
      else { return length }
      return chapter.end - position
    }
    guard let duration = row.durationSeconds, duration > 0 else { return nil }
    guard let position = row.progressSeconds, row.isFinished == false,
      position > 0, position < duration
    else { return duration }
    return duration - position
  }

  /// The share already played, for the bar over the cover; `nil` for an unstarted or finished row.
  static func progressFraction(for row: ListeningQueueViewPresentation.Row) -> Double? {
    guard let remaining = remainingSeconds(for: row), let length = playLength(for: row),
      length > 0, remaining < length
    else { return nil }
    return (length - remaining) / length
  }

  /// One time fact: the length ("48m") or, once started, what is left ("31m left").
  static func timeText(for row: ListeningQueueViewPresentation.Row) -> String? {
    guard let remaining = remainingSeconds(for: row) else { return nil }
    return progressFraction(for: row) == nil
      ? DurationText.short(remaining) : DurationText.remaining(remaining)
  }

  private static func playLength(for row: ListeningQueueViewPresentation.Row) -> Double? {
    if let chapter = row.chapter { return max(chapter.end - chapter.start, 0) }
    return row.durationSeconds
  }

  // MARK: - Header

  /// "5 items · 4h 12m" under the title, and its spoken form, "4 hr 12 min" in words. The total
  /// sums the live rows; a row with no known length is left out and the total becomes a floor
  /// ("4h 12m+", read "at least"). The playing item is never a row, so it is never counted.
  struct HeaderSummary: Sendable, Equatable {
    let text: String
    let accessibilityLabel: String
  }

  static func headerSummary(rows: [ListeningQueueViewPresentation.Row]) -> HeaderSummary? {
    guard rows.isEmpty == false else { return nil }
    let count = rows.count == 1 ? "1 item" : "\(rows.count) items"
    let live = rows.filter(\.isSelectable)
    let known = live.compactMap(remainingSeconds(for:))
    guard known.isEmpty == false else { return HeaderSummary(text: count, accessibilityLabel: count) }
    let seconds = known.reduce(0, +)
    let total = DurationText.short(seconds)
    let spokenTotal = DurationText.long(seconds)
    guard known.count < live.count else {
      return HeaderSummary(
        text: "\(count) · \(total)", accessibilityLabel: "\(count), \(spokenTotal)")
    }
    return HeaderSummary(
      text: "\(count) · \(total)+", accessibilityLabel: "\(count), at least \(spokenTotal)")
  }
}
