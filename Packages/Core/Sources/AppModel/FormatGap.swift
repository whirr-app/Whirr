import Foundation

/// How far one format is ahead of the other, in listening time at the book's own speed.
/// Worked out from the two places on the audio's timeline, so it is an
/// estimate and always worded as one.
enum FormatGap {
  /// A gap under this is too small to name.
  static let floorSeconds: Double = 120

  /// Listening time between the two places at `rate`. Nil when either fraction or the length is
  /// unknown, or the gap is too small to name, including when the `ahead` side is in fact behind.
  /// The floor is on the audio's own timeline, as the offers' floor is, so speed never decides
  /// whether a gap is named, only what it is called.
  static func seconds(
    ahead: Double?, behind: Double?, duration: Double?, rate: Double = 1
  ) -> Double? {
    guard let ahead, let behind, let duration, duration > 0, duration.isFinite else { return nil }
    let seconds = (ahead - behind) * duration
    guard seconds.isFinite, seconds >= floorSeconds else { return nil }
    return rate > 0 && rate.isFinite ? seconds / rate : seconds
  }

  /// The gap in minutes as named: to the nearest 5 below the hour (at least 5), to the
  /// nearest quarter hour from 57.5 minutes.
  static func roundedMinutes(_ seconds: Double) -> Int {
    let minutes = seconds / 60
    guard minutes >= 57.5 else { return max(5, Int((minutes / 5).rounded()) * 5) }
    return Int((minutes / 15).rounded()) * 15
  }

  /// "about 20 min", "about 1 hr", "about 1 hr 15 min": the reader's own style.
  static func phrase(_ seconds: Double) -> String {
    let total = roundedMinutes(seconds)
    let hours = total / 60
    let minutes = total % 60
    if hours > 0, minutes > 0 { return "about \(hours) hr \(minutes) min" }
    if hours > 0 { return "about \(hours) hr" }
    return "about \(total) min"
  }
}
