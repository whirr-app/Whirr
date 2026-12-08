import Foundation
import Persistence

/// What ended a transfer, in the terms the retry decision needs. Classified where the failure is
/// written, because only there is the error domain or HTTP status still in hand; the row keeps
/// its coarse `DownloadErrorCategory`.
public enum AutomaticDownloadFailure: Sendable, Equatable {
  /// A URLSession `.failed` event, including the background adapter's own `whirr.adapter.*` domains.
  case transfer(domain: String?, code: Int?)
  /// The ABS token renewal during an auth challenge failed for a reason other than `401`.
  case renewal
  /// The transfer finished with this non-2xx HTTP status.
  case httpStatus(Int)
}

/// The cap, backoff and classification for retrying failed downloads of either origin, and the
/// only place those numbers live. The store receives the computed deadline and knows nothing of
/// this policy.
public struct AutomaticDownloadRetryPolicy: Sendable, Equatable {
  /// The wait before each automatic retry; its count is the cap. With the default, a row gets at
  /// most three retries after its first attempt. The short first steps fit the overnight task's
  /// 30-minute same-night retry; the last lets a server outage clear.
  public let backoff: [TimeInterval]
  /// The wait before each manual retry. The user asked for the download and is usually waiting, so
  /// the steps are shorter; the cap is the same.
  public let manualBackoff: [TimeInterval]

  public static let standard = AutomaticDownloadRetryPolicy(
    backoff: [10 * 60, 30 * 60, 2 * 60 * 60], manualBackoff: [60, 10 * 60, 30 * 60])

  public init(backoff: [TimeInterval], manualBackoff: [TimeInterval]? = nil) {
    self.backoff = backoff
    self.manualBackoff = manualBackoff ?? backoff
  }

  /// The earliest time to retry, or `nil` when this failure must not be retried: one that would
  /// recur, a plain cancellation of a manual row (the user stopping it), or a row that has spent
  /// its cap.
  public func nextAttempt(
    after failedAt: Date, retriesSoFar: Int, origin: DownloadOrigin, failure: AutomaticDownloadFailure
  ) -> Date? {
    // Exhaustive on purpose: a new origin must decide whether it retries, not inherit manual's.
    let steps: [TimeInterval]
    switch origin {
    case .automatic: steps = backoff
    case .manual: steps = manualBackoff
    }
    guard Self.isRetryable(failure, origin: origin), steps.indices.contains(retriesSoFar)
    else { return nil }
    return failedAt.addingTimeInterval(steps[retriesSoFar])
  }

  /// `NSURLErrorCancelled` is the signature of a user cancel racing the row's deletion, so it never
  /// retries a manual row; an automatic row has no user to stop it and keeps retrying it.
  public static func isRetryable(_ failure: AutomaticDownloadFailure, origin: DownloadOrigin) -> Bool {
    if origin == .manual, case .transfer(let domain, let code) = failure,
      domain == NSURLErrorDomain, code == NSURLErrorCancelled
    {
      return false
    }
    return isRetryable(failure)
  }

  /// Connection-level failures and system cancellations are transient; everything else, including
  /// any domain this table does not name, would fail the same way again.
  public static func isRetryable(_ failure: AutomaticDownloadFailure) -> Bool {
    switch failure {
    case .renewal:
      return true
    case .httpStatus(let status):
      return (500...599).contains(status) || status == 408 || status == 429
    case .transfer(let domain, let code):
      // The adapter reports an overrun or a denied redirect under its own domain, so a plain
      // `NSURLErrorCancelled` here is a system or force-quit cancellation.
      guard domain == NSURLErrorDomain, let code else { return false }
      return transientURLErrorCodes.contains(code)
    }
  }

  private static let transientURLErrorCodes: Set<Int> = [
    NSURLErrorTimedOut,
    NSURLErrorNetworkConnectionLost,
    NSURLErrorNotConnectedToInternet,
    NSURLErrorCannotConnectToHost,
    NSURLErrorCannotFindHost,
    NSURLErrorDNSLookupFailed,
    NSURLErrorDataNotAllowed,
    NSURLErrorInternationalRoamingOff,
    NSURLErrorCallIsActive,
    NSURLErrorCancelled,
  ]
}
