import Foundation

/// When an episode analysis failed on is tried again under the same transcriber. A failure is
/// often the process being suspended mid-unit, or the speech service dropping a request, not a
/// fault in the file, so giving up at once would leave a good episode unanalysed until the next
/// OS update. Three spaced retries cover a passing fault; a file that fails all four times waits
/// for a new transcriber revision, as every failure used to.
public enum FailureRetry {
  /// The wait after each failure; past the last, analysis gives up.
  public static let backOffs: [TimeInterval] = [3_600, 6 * 3_600, 24 * 3_600]

  /// The wait between attempts at refreshing an analysed episode once its back-offs are spent. Its
  /// skips still play meanwhile, so an attempt a week costs little.
  public static let givenUpRefreshInterval: TimeInterval = 7 * 24 * 3_600

  /// When the episode may be tried again, given the failures recorded under the current
  /// transcriber and when the last one was; nil once it has given up. A row with no recorded
  /// failure (one failed before the count existed) is due at once.
  public static func retryDate(failures: Int, failedAt: Date) -> Date? {
    guard failures > 0 else { return failedAt }
    guard failures <= backOffs.count else { return nil }
    return failedAt.addingTimeInterval(backOffs[failures - 1])
  }
}
