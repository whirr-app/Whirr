#if DEBUG
  import AVFoundation
  import Speech
  import Testing

  @testable import Whirr

  /// The debug-only counters the transcript request trigger reads out. Process-wide state, so the
  /// suite is serialized; counts are checked as lower bounds in case a speech test records too.
  @Suite("Transcript benchmark", .serialized)
  nonisolated struct TranscriptBenchmarkTests {

    @Test("unarmed, a record changes nothing and disarming returns nothing")
    func unarmedRecordsNothing() {
      _ = TranscriptBenchmark.disarm()
      TranscriptBenchmark.record { counters, _ in counters.reads += 1 }
      #expect(TranscriptBenchmark.isArmed == false)
      #expect(TranscriptBenchmark.disarm() == nil)
    }

    @Test("armed, records accumulate until disarmed, which ends the measurement")
    func armedRecordsAccumulate() {
      TranscriptBenchmark.arm()
      TranscriptBenchmark.record { counters, elapsed in
        counters.reads += 1
        counters.frames += 1_000
        counters.firstInputSeconds = elapsed
        counters.target = "probe"
      }
      TranscriptBenchmark.record { counters, _ in counters.reads += 1 }

      let counters = TranscriptBenchmark.disarm()

      #expect((counters?.reads ?? 0) >= 2)
      #expect((counters?.frames ?? 0) >= 1_000)
      #expect((counters?.firstInputSeconds ?? -1) >= 0)
      #expect(counters?.target == "probe")
      #expect(TranscriptBenchmark.isArmed == false)
    }

    @Test("a format is described by rate, channels, sample type and layout")
    func formatDescription() throws {
      let format = try #require(
        AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false))
      #expect(TranscriptBenchmark.describe(format) == "16000Hz 1ch int16 non-interleaved")
    }

    @Test("a variant is named by experiment, and unknown names are refused")
    func variantNames() {
      #expect(TranscriptBenchmark.Variant(named: "utility")?.priority == .utility)
      #expect(TranscriptBenchmark.Variant(named: "background")?.priority == .background)
      #expect(TranscriptBenchmark.Variant(named: "lingering")?.modelRetention == .lingering)
      #expect(TranscriptBenchmark.Variant(named: "unlimited")?.ignoresResourceLimits == true)
      #expect(TranscriptBenchmark.Variant(named: "fast")?.fastResults == true)
      #expect(TranscriptBenchmark.Variant(named: "lead120")?.leadSeconds == 120)
      #expect(TranscriptBenchmark.Variant(named: "stall0.5")?.stallSeconds == 0.5)
      let both = TranscriptBenchmark.Variant(named: "lead60-stall0.5")
      #expect(both?.leadSeconds == 60)
      #expect(both?.stallSeconds == 0.5)
      #expect(TranscriptBenchmark.Variant(named: "lead60-fast") == nil)
      #expect(TranscriptBenchmark.Variant(named: "lead0") == nil)
      #expect(TranscriptBenchmark.Variant(named: "faster") == nil)
    }

    @Test("only analyser variants change the analyser's options; fast results change reporting")
    func variantOptions() {
      defer { TranscriptBenchmark.variant = nil }
      TranscriptBenchmark.variant = nil
      #expect(TranscriptBenchmark.analyzerOptions() == nil)
      #expect(TranscriptBenchmark.reportingOptions.isEmpty)

      TranscriptBenchmark.variant = TranscriptBenchmark.Variant(named: "lead60")
      #expect(TranscriptBenchmark.analyzerOptions() == nil)

      TranscriptBenchmark.variant = TranscriptBenchmark.Variant(named: "fast")
      #expect(TranscriptBenchmark.analyzerOptions() == nil)
      #expect(TranscriptBenchmark.reportingOptions == [.fastResults])

      TranscriptBenchmark.variant = TranscriptBenchmark.Variant(named: "utility")
      #expect(TranscriptBenchmark.analyzerOptions()?.priority == .utility)
      #expect(TranscriptBenchmark.reportingOptions.isEmpty)
    }
  }
#endif
