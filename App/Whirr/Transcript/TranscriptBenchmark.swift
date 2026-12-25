import CoreSupport

#if DEBUG
  import AVFoundation
  import AdSkip
  import Foundation
  import Speech
  import Synchronization
  import os

  /// Debug-only counters and signposts for the transcription performance plan (TP.0, TP.1): where
  /// a measured transcript session spends its time between readiness, the feed, the analyser's
  /// drain and its final results. Unarmed, every hook is a lock and a nil check. Armed only by
  /// `TranscriptDebugTrigger` for one measured request, so ad detection or Look Back running at
  /// the same time would be counted too: measure with them off. Counts and seconds only.
  nonisolated enum TranscriptBenchmark {
    struct Counters: Sendable, Equatable {
      /// Feed reads, the analyser inputs they produced, and the output frames those carried.
      var reads = 0
      var inputs = 0
      var frames: Int64 = 0
      /// Time spent inside `SpeechAudioFeed.next()`: decode, copy and conversion.
      var readSeconds = 0.0
      var finals = 0
      /// Seconds from arming to each milestone; nil until it happens.
      var readySeconds: Double?
      var firstInputSeconds: Double?
      var firstFinalSeconds: Double?
      var feedEndSeconds: Double?
      /// The analyser's `finalizeAndFinishThroughEndOfInput()`, after the feed ended.
      var drainSeconds: Double?
      var stalls: Int?
      var maxLeadSeconds: Double?
      /// The analyser's input format, e.g. `16000Hz 1ch int16 non-interleaved`.
      var target: String?
    }

    /// One TP.2 experiment applied to every analyser and transcriber made while it is set: an
    /// analyser priority (B, C), a model retention (J), Speech's resource limits lifted (K, iOS
    /// 27) or fast results (E). Nil runs the shipping configuration.
    struct Variant: Sendable, Equatable {
      var name: String
      var priority: TaskPriority?
      var modelRetention: SpeechAnalyzer.Options.ModelRetention?
      var ignoresResourceLimits = false
      var fastResults = false
      /// The session's feed lead and stall wait in seconds, in place of `TranscriptFeedPacer`'s
      /// defaults (TP.1).
      var leadSeconds: Double?
      var stallSeconds: Double?

      var changesPacing: Bool { leadSeconds != nil || stallSeconds != nil }

      /// `utility`, `background`, `lingering`, `unlimited`, `fast`, or pacing as `lead<seconds>`,
      /// `stall<seconds>` or both joined by `-` (`lead60-stall0.5`); nil for anything else.
      init?(named name: String) {
        self.name = name
        if name.hasPrefix("lead") || name.hasPrefix("stall") {
          for part in name.split(separator: "-") {
            if part.hasPrefix("lead"), let value = Double(part.dropFirst(4)), value > 0 {
              leadSeconds = value
            } else if part.hasPrefix("stall"), let value = Double(part.dropFirst(5)), value > 0 {
              stallSeconds = value
            } else {
              return nil
            }
          }
          return
        }
        switch name {
        case "utility": priority = .utility
        case "background": priority = .background
        case "lingering": modelRetention = .lingering
        case "unlimited": ignoresResourceLimits = true
        case "fast": fastResults = true
        default: return nil
        }
      }
    }

    private static let currentVariant = Mutex<Variant?>(nil)

    static var variant: Variant? {
      get { currentVariant.withLock { $0 } }
      set { currentVariant.withLock { $0 = newValue } }
    }

    /// The analyser options the variant asks for, or nil for Speech's defaults. An unset priority
    /// is the calling task's, an unset retention `.whileInUse`: what passing no options is assumed
    /// to mean, which is not documented, so compare these variants with each other with care.
    static func analyzerOptions() -> SpeechAnalyzer.Options? {
      guard let variant, variant.fastResults == false, variant.changesPacing == false else { return nil }
      let priority = variant.priority ?? Task.currentPriority
      let retention = variant.modelRetention ?? .whileInUse
      if variant.ignoresResourceLimits {
        guard #available(iOS 27.0, macOS 27.0, *) else { return nil }
        return SpeechAnalyzer.Options(
          priority: priority, modelRetention: retention, ignoresResourceLimits: true)
      }
      return SpeechAnalyzer.Options(priority: priority, modelRetention: retention)
    }

    static var reportingOptions: Set<SpeechTranscriber.ReportingOption> {
      variant?.fastResults == true ? [.fastResults] : []
    }

    private struct Armed {
      let origin: ContinuousClock.Instant
      var counters = Counters()
    }

    private static let state = Mutex<Armed?>(nil)

    static let signposter = OSSignposter(subsystem: CoreLogging.subsystem, category: "Transcription")

    static func arm() {
      state.withLock { $0 = Armed(origin: .now) }
    }

    /// The counters since `arm()`, and disarms.
    static func disarm() -> Counters? {
      state.withLock { armed in
        defer { armed = nil }
        return armed?.counters
      }
    }

    static var isArmed: Bool { state.withLock { $0 != nil } }

    /// Applies `update` when armed; `elapsed` is seconds since `arm()`.
    static func record(_ update: (_ counters: inout Counters, _ elapsed: Double) -> Void) {
      state.withLock { armed in
        guard var current = armed else { return }
        update(&current.counters, seconds(ContinuousClock.now - current.origin))
        armed = current
      }
    }

    static func seconds(_ duration: Duration) -> Double {
      Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    static func describe(_ format: AVAudioFormat) -> String {
      let sample =
        switch format.commonFormat {
        case .pcmFormatInt16: "int16"
        case .pcmFormatInt32: "int32"
        case .pcmFormatFloat32: "float32"
        case .pcmFormatFloat64: "float64"
        default: "other"
        }
      let layout = format.isInterleaved ? "interleaved" : "non-interleaved"
      return "\(Int(format.sampleRate))Hz \(format.channelCount)ch \(sample) \(layout)"
    }

    /// Run G: reads, converts and stamps `[start, end)` of the file exactly as a session would,
    /// with no analyser, as fast as the feed allows. Returns the counters for that read alone.
    static func feedOnly(fileAt url: URL, from start: Double) async throws -> Counters {
      let ready = try await AdSkipSpeech.readiness()
      let duration = try await SpeechAudioFeed.duration(ofFileAt: url)
      var counters = Counters()
      counters.target = describe(ready.target)
      let started = ContinuousClock.now
      var feed = try await SpeechAudioFeed.open(
        url: url, target: ready.target, slice: TimeSpan(start: min(start, duration), end: duration))
      counters.readySeconds = seconds(ContinuousClock.now - started)
      while true {
        try Task.checkCancellation()
        let before = ContinuousClock.now
        guard let next = try feed.next() else { break }
        counters.readSeconds += seconds(ContinuousClock.now - before)
        counters.reads += 1
        counters.inputs += next.count
        counters.frames += next.reduce(0) { $0 + Int64($1.buffer.frameLength) }
        if counters.firstInputSeconds == nil, next.isEmpty == false {
          counters.firstInputSeconds = seconds(ContinuousClock.now - started)
        }
      }
      counters.feedEndSeconds = seconds(ContinuousClock.now - started)
      return counters
    }
  }
#endif
