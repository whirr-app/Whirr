import AdSkip
import Foundation
import Testing

struct FailureRetryTests {
  let failedAt = Date(timeIntervalSince1970: 1_800_000_000)

  @Test func aRowFailedBeforeTheCountExistedIsDueAtOnce() {
    #expect(FailureRetry.retryDate(failures: 0, failedAt: failedAt) == failedAt)
  }

  @Test func eachFailureWaitsLongerThanTheLast() {
    let hours = (1...3).map {
      FailureRetry.retryDate(failures: $0, failedAt: failedAt)?.timeIntervalSince(failedAt)
    }
    #expect(hours == [3_600, 21_600, 86_400])
  }

  @Test func theFourthFailureGivesUp() {
    #expect(FailureRetry.retryDate(failures: 4, failedAt: failedAt) == nil)
    #expect(FailureRetry.retryDate(failures: 9, failedAt: failedAt) == nil)
  }
}
