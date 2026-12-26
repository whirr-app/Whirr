import Foundation

/// `SearchModel`'s injected debounce seam, so tests never depend on a real timer. Debounce needs
/// a suspension point (unlike `SyncEngine.SyncClock`, which only reads `now()`): production
/// suspends for real wall-clock time, test fakes resume deterministically.
public protocol SearchClock: Sendable {
  func sleep() async
}

/// Production conformance: a fixed debounce window. 150 ms is longer than a local search takes
/// on a real library once its text is stored, so the pause is what the person waits for; shorter
/// still would send a server search for more of what is typed.
public struct SystemSearchClock: SearchClock, Sendable {
  private let nanoseconds: UInt64

  public init(milliseconds: Int = 150) {
    nanoseconds = UInt64(milliseconds) * 1_000_000
  }

  public func sleep() async {
    try? await Task.sleep(nanoseconds: nanoseconds)
  }
}
