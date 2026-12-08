/// What an engine position report means, judged against the position the reducer trusts in the
/// same file.
///
/// On the CarPlay route iOS 27 can move playback to the start of the file while reporting a time
/// 2^32 samples behind the real one (a large negative), and can snap a paused item to exactly 0
/// (first reported against BookPlayer, TortugaPower/BookPlayer#1605). Neither is where the
/// listener is, and adopting either would save and sync it as their progress.
enum EngineClockReading: Equatable {
  /// A real position.
  case valid
  /// Not a position, but nothing suggests the audio moved: drop it.
  case ignore
  /// The engine moved without a seek of ours: drop it and put the engine back.
  case recover

  /// A negative reading this close to the file start is output latency, not a wrapped clock.
  static let negativeReadingRecoveryThreshold: Double = 3
  /// How far into the file the trusted position must be before a reading at its very start is
  /// implausible. Below it, a quick restart is indistinguishable from the bug and is believed.
  static let fileStartRecoveryThreshold: Double = 30
  /// How close to zero counts as "the very start". The periodic observer fires the moment playback
  /// starts, so a snapped paused item reports well inside this.
  static let fileStartWindow: Double = 0.5

  init(localOffset: Double, trustedLocalOffset: Double) {
    guard localOffset.isFinite, localOffset >= 0 else {
      self = trustedLocalOffset > Self.negativeReadingRecoveryThreshold ? .recover : .ignore
      return
    }
    if localOffset < Self.fileStartWindow, trustedLocalOffset > Self.fileStartRecoveryThreshold {
      self = .recover
      return
    }
    self = .valid
  }
}
