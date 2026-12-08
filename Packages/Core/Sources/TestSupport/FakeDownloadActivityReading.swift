import Persistence

/// `DownloadActivityReading`'s fake: the observation hands the test a live continuation, and the
/// exact read returns whatever the test last stubbed.
public final class FakeDownloadActivityReading: DownloadActivityReading, @unchecked Sendable {
  public init() {}

  private let continuations = Locked<[AsyncStream<[DownloadActivityEntry]>.Continuation]>([])
  private let currentBox = Locked<[DownloadActivityEntry]>([])
  private let currentReadCountBox = Locked(0)

  public func observeDownloadActivity() -> AsyncStream<[DownloadActivityEntry]> {
    AsyncStream { continuation in
      continuations.withValue { $0.append(continuation) }
    }
  }

  public func currentDownloadActivity() async throws -> [DownloadActivityEntry] {
    currentReadCountBox.withValue { $0 += 1 }
    return currentBox.value
  }

  /// Test-only: simulates the observation firing.
  public func push(_ entries: [DownloadActivityEntry]) {
    for continuation in continuations.value { continuation.yield(entries) }
  }

  /// Test-only: what `currentDownloadActivity()` returns from now on.
  public func stubCurrent(_ entries: [DownloadActivityEntry]) {
    currentBox.value = entries
  }

  /// Test-only: how many exact reads have been made.
  public var currentReadCount: Int { currentReadCountBox.value }
}
