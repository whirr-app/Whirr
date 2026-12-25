#if DEBUG || PERF_INVESTIGATION
  import AdSkip
  import AppModel
  import AVFoundation
  import Persistence
  import Testing

  @testable import Whirr

  extension PlaybackFixtureIntegrationTests {
    @Test("The playback probe seeks live or plays through an edit on the same fixture", .timeLimit(.minutes(1)))
    func probePlayback() async throws {
      let db = try AppDatabase.inMemory()
      let bundle = Bundle(for: ProbeToken.self)
      let url = try #require(
        bundle.url(forResource: "trim-silences-cbr", withExtension: "mp3", subdirectory: "Fixtures")
          ?? bundle.url(forResource: "trim-silences-cbr", withExtension: "mp3"))
      let fingerprint = try #require(FileSystemAdSkipFingerprinting().fingerprint(ofFileAt: url))
      let episode = AdSkipLocalEpisode(
        identity: .init(source: .rss, accountId: nil, itemID: "feed", episodeID: "episode"),
        fileURL: url, languageTag: nil, showTitle: nil, linkedIdentities: [])
      let row = AdSkipEpisodeRecord(
        source: .rss, accountId: nil, itemID: "feed", episodeID: "episode", fileByteSize: fingerprint.byteSize,
        fileModificationTime: fingerprint.modificationTime, transcriberRevision: "test",
        rulesRevision: AdSkipRules.revision,
        state: .analysed, transcriptFileName: nil, analysedAt: .now)
      let range = AdSkipRange(
        startTime: 6, endTime: 8, meanAdProbability: 1, rulesRevision: AdSkipRules.revision, fromStore: false,
        endsItem: false)
      _ = try await AdSkipEpisodeStore(database: db).save(row, ranges: [range])
      let saved = try await PodcastPlaybackProbe.snapshot(episode, db: db, enabled: true)
      let snapshot = try #require(saved)
      let ad = try #require(snapshot.ads.first)
      let fake = FakeAudioSessionControlling()
      fake.shouldThrow = true
      let session = AudioSessionConfigurator(session: fake)
      let manual = PodcastPlaybackTrial(snapshot: snapshot, ad: ad, mode: .current, strength: nil, rate: 1)
      let refusal = await manual.run(reusing: nil, database: db, enabled: true, session: session)
      #expect(refusal.outcome == "audioSession")
      #expect(refusal.ms["clockMoving"] == nil)
      let previews: [BoundaryPreview] = [.originalStart, .originalEnd, .saved, .adjusted(startMS: -250, endMS: 250)]
      for preview in previews {
        let sample = PodcastPlaybackTrial(snapshot: snapshot, ad: ad, mode: .composed, strength: nil, rate: 2)
        sample.preview = preview
        var markers = 0
        sample.onBoundary = { markers += 1 }
        let report = await sample.run(reusing: nil, database: db, enabled: true, muted: true)
        #expect(report.outcome == "complete")
        #expect(markers == 1)
        #expect(report.ms["seekCompletion"] == nil)
        #expect(report.precise)
        let plan = try preview.plan(for: ad)
        #expect(report.cuts == plan.map.cuts.count)
      }
      var source: PodcastPlaybackTrial.Source?
      for mode in PodcastPlaybackProbe.Mode.allCases {
        let trial = PodcastPlaybackTrial(snapshot: snapshot, ad: ad, mode: mode, strength: nil, rate: 2)
        let report = await trial.run(reusing: source, database: db, enabled: true, muted: true, session: session)
        #expect(report.outcome == "complete")
        #expect(report.precise == (mode != .current))
        #expect(report.reused == (mode == .composed))
        #expect(report.ms["clockMoving"] != nil)
        #expect(report.ms["boundary"] != nil)
        #expect((report.ms["seekCompletion"] != nil) == (mode != .composed))
        #expect(report.ms["programmeClock"] != nil)
        source = trial.source
        let startup = PodcastPlaybackTrial(snapshot: snapshot, ad: ad, mode: mode, strength: nil, rate: 1)
        let sample = await startup.run(
          reusing: source, database: db, enabled: true, startupOnly: true, session: session)
        #expect(sample.startupOnly && sample.reused)
        #expect(sample.outcome == "complete")
        #expect(sample.ms["clockMoving"] != nil)
        #expect(sample.ms["boundary"] == nil)
        #expect(sample.ms["seekCompletion"] == nil)
      }
    }

    private final class ProbeToken {}
  }
#endif
