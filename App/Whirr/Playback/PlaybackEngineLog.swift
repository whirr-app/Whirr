import CoreSupport
import Foundation
import PlayerCore
import os

/// Release log lines for `AVQueuePlayerAudioEngine`'s transport and the ticks its position
/// observer withholds, so a playhead that froze while audio played can be explained from a problem
/// report rather than a DEBUG build. Numbers and closed reasons only: no title, item id or URL.
enum PlaybackEngineLog {
  private static let log = CoreLogging.logger(category: "PlaybackEngine")

  /// Why a periodic tick was not reported as a position.
  enum WithheldReason: String {
    case notRequested
    case noItem
    case positioning
  }

  static func load(generation: Int, localOffset: Double, reused: Bool) {
    log.notice(
      "load gen=\(generation) offset=\(Int(localOffset)) \(reused ? "reuse" : "replace", privacy: .public)")
  }

  static func play(generation: Int, alreadyRequested: Bool, rate: Float) {
    log.notice(
      "play gen=\(generation) alreadyRequested=\(alreadyRequested) rate=\(rate, format: .fixed(precision: 2))")
  }

  static func resumeDeclined(generation: Int) {
    log.notice("resumeIfRunning declined gen=\(generation): player stopped")
  }

  static func pause(generation: Int) {
    log.notice("pause gen=\(generation)")
  }

  static func stop(generation: Int) {
    log.notice("stop gen=\(generation)")
  }

  static func seek(generation: Int, localOffset: Double) {
    log.notice("seek gen=\(generation) offset=\(Int(localOffset))")
  }

  /// Every event but a position tick, which is far too frequent to log. A failure logs its
  /// recoverability only: its message can carry server text.
  static func event(_ event: AudioEngineEvent, requested: Bool, rate: Float) {
    let kind: String
    let generation: Int
    switch event {
    case .positionUpdated: return
    case .ready(let gen): (kind, generation) = ("ready", gen)
    case .buffering(let gen): (kind, generation) = ("buffering", gen)
    case .durationObserved(let gen, _): (kind, generation) = ("duration", gen)
    case .trackFinished(let gen): (kind, generation) = ("trackFinished", gen)
    case .failed(let gen, let failure):
      (kind, generation) = (failure.isRecoverable ? "failed.recoverable" : "failed", gen)
    case .trimDeclined(let gen): (kind, generation) = ("trimDeclined", gen)
    }
    log.notice(
      "emit \(kind, privacy: .public) gen=\(generation) req=\(requested) rate=\(rate, format: .fixed(precision: 2))"
    )
  }

  static func ticksWithheld(_ reason: WithheldReason, generation: Int, seconds: Double, playerTime: Double) {
    log.error(
      "ticks withheld reason=\(reason.rawValue, privacy: .public) gen=\(generation) for=\(Int(seconds))s time=\(Int(playerTime))"
    )
  }

  static func ticksResumed(generation: Int, afterSeconds seconds: Double) {
    log.notice("ticks resumed gen=\(generation) after=\(Int(seconds))s")
  }

  static func positioningLanded(generation: Int, playerTime: Double) {
    log.error("positioning landed without seek completion gen=\(generation) time=\(Int(playerTime))")
  }
}
