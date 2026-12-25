#if DEBUG || PERF_INVESTIGATION
  import AVFoundation
  import AdSkip
  import AppModel
  import Persistence
  import PlayerCore
  import Testing

  @testable import Whirr

  @Suite("Podcast playback measurement")
  @MainActor
  struct PodcastPlaybackProbeTests {
    typealias Probe = PodcastPlaybackProbe
    private let ad = PlayerTrimMap.Cut(start: 20, end: 30)

    @Test("Default to a break with lead-in, falling back to the opening")
    func selection() {
      let opening = PlayerTrimMap.Cut(start: 0, end: 8)
      #expect(BoundaryPreview.preferred([opening, ad]) == 1)
      #expect(BoundaryPreview.preferred([opening]) == 0)
    }

    @Test("Original windows keep audio, edits change the two saved edges independently")
    func previewPlans() throws {
      let start = try BoundaryPreview.originalStart.plan(for: ad)
      let end = try BoundaryPreview.originalEnd.plan(for: ad)
      #expect(start.map.isEmpty && end.map.isEmpty)
      #expect(start.focus == 20 && end.focus == 30)
      let saved = try BoundaryPreview.saved.plan(for: ad)
      #expect(saved.map.cuts == [ad])
      let edit = try BoundaryPreview.adjusted(startMS: -250, endMS: 500).plan(for: ad)
      #expect(edit.map.cuts == [.init(start: 19.75, end: 30.5)])
      #expect(edit.focus == 19.75)
      #expect(edit.precise && !edit.liveSeek)
      #expect(throws: Probe.Failure.self) {
        try BoundaryPreview.adjusted(startMS: 6000, endMS: -5000).plan(for: ad)
      }
    }

    @Test("The launch flag is opt-in and cannot override the UI harness")
    func activation() {
      #expect(!Probe.enabled(in: [:]))
      #expect(!Probe.enabled(in: ["WHIRR_PLAYBACK_PROBE": "0"]))
      #expect(Probe.enabled(in: ["WHIRR_PLAYBACK_PROBE": "1"]))
      #expect(!Probe.enabled(in: ["WHIRR_PLAYBACK_PROBE": "1", "WHIRR_UI_HARNESS": "1"]))
    }

    @Test("Batch requires explicit opt-in, rotates the three modes and pairs reuse with fresh playback")
    func batch() {
      #expect(!Probe.batchEnabled(in: ["WHIRR_PLAYBACK_PROBE": "1"]))
      #expect(!Probe.batchEnabled(in: ["WHIRR_PLAYBACK_BATCH": "1"]))
      #expect(Probe.batchEnabled(in: ["WHIRR_PLAYBACK_PROBE": "1", "WHIRR_PLAYBACK_BATCH": "1"]))
      let orders = (0..<3).map { Probe.order(round: $0) }
      #expect(orders.map { $0.first } == [.current, .precise, .composed])
      for order in orders {
        #expect(order.count == 3)
        #expect(Set(order) == Set(Probe.Mode.allCases))
      }
    }

    @Test("Current timing needs an actual drifting trim, precise seeking needs no cuts")
    func timing() {
      for drift in [true, false] {
        let current = Probe.Plan(mode: .current, ad: ad, pauses: [], drift: drift, checkFormat: true)
        #expect(!current.precise)
        #expect(current.map.isEmpty)
        let precise = Probe.Plan(mode: .precise, ad: ad, pauses: [], drift: drift, checkFormat: true)
        #expect(precise.precise)
        #expect(precise.map.isEmpty)
        #expect(precise.liveSeek)
        let trimmed = Probe.Plan(mode: .current, ad: ad, pauses: [ad], drift: drift, checkFormat: true)
        #expect(trimmed.precise == drift)
      }
    }

    @Test("Composed playback removes overlap once and needs no live seek")
    func overlap() {
      let plan = Probe.Plan(
        mode: .composed, ad: ad, pauses: [.init(start: 19, end: 21)], drift: false, checkFormat: true)
      #expect(plan.precise)
      #expect(!plan.liveSeek)
      #expect(plan.map.totalTrimmed == 11)
      #expect(plan.map.sourceTime(forPlayed: 19) == 30)
      let exempt = Probe.Plan(mode: .composed, ad: ad, pauses: [], drift: false, checkFormat: false)
      #expect(!exempt.precise)
      #expect(!exempt.liveSeek)
    }

    @Test("Breaks join at nine seconds and exclude terminal groups and malformed ranges")
    func breaks() {
      let groups = Probe.breaks([
        .init(start: 29, end: 40, endsItem: false), .init(start: 10, end: 20, endsItem: false),
        .init(start: 49.1, end: 50, endsItem: false), .init(start: 51, end: 55, endsItem: true),
        .init(start: 90, end: 89, endsItem: false), .init(start: .nan, end: 100, endsItem: false),
      ])
      #expect(groups == [.init(start: 10, end: 40)])
    }

    @Test("The real composition builder can reuse a loaded source without changing its duration")
    func reuse() async throws {
      let bundle = Bundle(for: Token.self)
      let name = "playback-fixture-track1"
      let url = try #require(
        bundle.url(forResource: name, withExtension: "m4a", subdirectory: "Fixtures")
          ?? bundle.url(forResource: name, withExtension: "m4a"))
      let source = AVURLAsset(url: url)
      let duration = try await source.load(.duration).seconds
      for fraction in [0.1, 0.2] {
        let map = PlayerTrimMap(cuts: [.init(start: 0, end: duration * fraction)])
        let built = await CompositionTrimPreparer.buildComposition(map: map, source: source)
        let composition = try #require(built)
        let actual = try await composition.load(.duration).seconds
        #expect(abs(actual - duration + map.totalTrimmed) < 0.0001)
      }
    }

    @Test("Only a matching analysed download with served rows can enter the comparison")
    func validity() async throws {
      let db = try AppDatabase.inMemory()
      let bundle = Bundle(for: Token.self)
      let url = try #require(
        bundle.url(forResource: "trim-silences-cbr", withExtension: "mp3", subdirectory: "Fixtures")
          ?? bundle.url(forResource: "trim-silences-cbr", withExtension: "mp3"))
      let fingerprint = try #require(FileSystemAdSkipFingerprinting().fingerprint(ofFileAt: url))
      let episode = AdSkipLocalEpisode(
        identity: .init(source: .rss, accountId: nil, itemID: "feed", episodeID: "episode"),
        fileURL: url, languageTag: nil, showTitle: nil, linkedIdentities: [])
      let store = AdSkipEpisodeStore(database: db)
      var row = AdSkipEpisodeRecord(
        source: .rss, accountId: nil, itemID: "feed", episodeID: "episode", fileByteSize: fingerprint.byteSize,
        fileModificationTime: fingerprint.modificationTime, transcriberRevision: "test",
        rulesRevision: AdSkipRules.revision,
        state: .analysed, transcriptFileName: nil, analysedAt: .now)
      var range = AdSkipRange(
        startTime: 6, endTime: 7, meanAdProbability: 1, rulesRevision: AdSkipRules.revision, fromStore: false,
        endsItem: false)
      _ = try await store.save(row, ranges: [range])
      let valid = try await Probe.snapshot(episode, db: db, enabled: true)
      #expect(valid?.ads == [.init(start: 6, end: 7)])
      let disabled = try await Probe.snapshot(episode, db: db, enabled: false)
      #expect(disabled == nil)
      row.fileByteSize += 1
      _ = try await store.save(row, ranges: [range])
      let stale = try await Probe.snapshot(episode, db: db, enabled: true)
      #expect(stale == nil)
      row.fileByteSize -= 1
      range.rulesRevision = -1
      _ = try await store.save(row, ranges: [range])
      let obsolete = try await Probe.snapshot(episode, db: db, enabled: true)
      #expect(obsolete == nil)
    }

    private final class Token {}
  }
#endif
