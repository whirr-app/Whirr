import Foundation

/// Lowers the programme under the ad skip chime, then brings it back. A detected ad edge is often
/// a little out, so the chime lands on speech and is lost without this.
@MainActor
final class SkipSoundDip {
  static let floor = 0.178  // −15 dB
  static let hold = Duration.milliseconds(380)
  static let recovery = Duration.milliseconds(350)
  private static let step = Duration.milliseconds(25)

  private let apply: (Double) -> Void
  private let now: () -> Duration
  private let wait: (Duration) async throws -> Void
  private(set) var running: Task<Void, Never>?

  init(
    apply: @escaping (Double) -> Void, now: @escaping () -> Duration,
    wait: @escaping (Duration) async throws -> Void
  ) {
    self.apply = apply
    self.now = now
    self.wait = wait
  }

  convenience init(apply: @escaping (Double) -> Void) {
    let origin = ContinuousClock.now
    self.init(
      apply: apply, now: { ContinuousClock.now - origin }, wait: { try await Task.sleep(for: $0) })
  }

  /// Levels follow the clock, not a count of steps, so a late wake-up never lengthens the dip. A
  /// second run replaces the first and starts again from the bottom.
  func run() {
    running?.cancel()
    let started = now()
    apply(Self.level(after: .zero))
    running = Task { [weak self, wait] in
      while true {
        do { try await wait(Self.step) } catch { return }
        guard let self, Task.isCancelled == false else { return }
        let level = Self.level(after: self.now() - started)
        self.apply(level)
        if level >= 1 { return }
      }
    }
  }

  static func level(after elapsed: Duration) -> Double {
    guard elapsed > hold else { return floor }
    return min(1, floor + (1 - floor) * ((elapsed - hold) / recovery))
  }
}
