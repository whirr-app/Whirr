#if DEBUG || PERF_INVESTIGATION
  import AdSkip
  import AppModel
  import Foundation
  import Persistence
  import PlayerCore
  import SwiftUI

  /// `WHIRR_UI_HARNESS_SCREEN=player-slept-through`: the morning after a night the fixture book
  /// played into. The real sleep rewind offer model resolves its offer from a fake listening trace
  /// and a fake night of Health sleep, so the banner and its Look Back sheet show; Look Back's
  /// transcriber is replaced by canned words, so the sheet fills without the speech model or audio.
  ///
  /// The clock is pinned: the listener fell asleep at 11:42 pm and opens the player at 7:30 am.
  /// The scene's pinned night, readable from the Sendable fakes.
  nonisolated enum HarnessNight {
    /// Where the trace left the book, and where the harness loads it.
    static let traceEndPosition: Double = 14_400
    /// The harness's midnight, so the times read the same on every run.
    static let midnight = Calendar.current.startOfDay(for: Date())
    static let onset = midnight.addingTimeInterval(-18 * 60)
    static let traceStart = onset.addingTimeInterval(-25 * 60)
    static let traceEnd = onset.addingTimeInterval(25 * 60)
    static let morning = midnight.addingTimeInterval(7.5 * 60 * 60)
  }

  @MainActor
  @Observable
  final class HarnessSleptThrough {
    static let shared = HarnessSleptThrough()

    /// The App's Look Back dependencies under the harness: canned words, the asset installed.
    nonisolated static var lookBackDependencies: LookBackModel.Dependencies {
      LookBackModel.Dependencies(
        coordinator: LookBackCoordinator(
          dependencies: .init(gate: TranscriberGate(), transcriber: HarnessCannedTranscriber())),
        assetState: { .installed },
        installAsset: {})
    }

    let player: PlayerController
    let playbackRate: PlaybackRateCoordinator
    let playback: PlaybackModel
    /// Built only once the book is loaded and paused, so the harness engine's opening tick cannot
    /// retire the candidate as a fresh play would.
    private(set) var offerModel: SleepRewindOfferModel?

    private init() {
      let player = PlayerController(engine: HarnessAudioEngine(), clock: SystemPlaybackClock())
      let playbackRate = PlaybackRateCoordinator(
        reading: NoOpItemPlaybackSettingsAccess(),
        writing: NoOpItemPlaybackSettingsAccess(),
        preferences: UserDefaultsPlaybackPreferences(),
        player: player)
      self.player = player
      self.playbackRate = playbackRate
      playback = PlaybackModel(
        sync: HarnessPlaybackSyncing(localBookStart: HarnessNight.traceEndPosition + 20),
        player: player,
        account: HarnessAccountLifecycle(),
        appLifecycle: HarnessAppLifecycle(),
        rateCoordinator: playbackRate)
    }

    func prepare() async {
      guard offerModel == nil else { return }
      await playback.start(itemID: UIHarnessFixtures.itemID)
      playback.pause()
      let itemID = UIHarnessFixtures.itemID
      offerModel = SleepRewindOfferModel(
        dependencies: SleepRewindDependencies(
          traceStore: HarnessListeningTrace(itemID: itemID),
          sleepData: HarnessNightOfSleep(),
          preferences: InMemorySleepRewindPreferences(
            isEnabled: true,
            candidate: SleepRewindCandidate(itemID: itemID, closedAt: HarnessNight.traceEnd))),
        playback: playback,
        now: { HarnessNight.morning })
    }
  }

  /// One unbroken run of listening, a sample every 30 seconds at 1×, ending in a stop.
  ///
  /// Scenario fake: the trace is recorded on-device from real playback overnight.
  private nonisolated struct HarnessListeningTrace: ListeningTraceStoring {
    let itemID: String

    private var all: [ListeningTraceSample] {
      let start = HarnessNight.traceStart
      let end = HarnessNight.traceEnd
      let span = end.timeIntervalSince(start)
      let steps = Int(span / 30)
      return (0...steps).map { step in
        let at = start.addingTimeInterval(Double(step) * 30)
        return ListeningTraceSample(
          itemID: itemID, recordedAt: at,
          position: HarnessNight.traceEndPosition - end.timeIntervalSince(at), runId: 1,
          closing: step == steps ? .stop : nil)
      }
    }

    func append(_ samples: [ListeningTraceSample]) async throws {}
    func samples(itemID: String, from: Date, to: Date) async throws -> [ListeningTraceSample] {
      all.filter { $0.itemID == itemID && $0.recordedAt >= from && $0.recordedAt <= to }
    }
    func latestSample(itemID: String) async throws -> ListeningTraceSample? { all.last }
    func prune(olderThan cutoff: Date) async throws {}
    func clear() async throws {}
  }

  /// Asleep from 11:42 pm for seven hours. Scenario fake: Health is device-owned.
  private nonisolated struct HarnessNightOfSleep: SleepDataReading {
    var isAvailable: Bool { true }
    func sleepIntervals(in window: DateInterval) async -> [SleepInterval] {
      let onset = HarnessNight.onset
      return [SleepInterval(start: onset, end: onset.addingTimeInterval(7 * 60 * 60), kind: .asleep)]
    }
    func requestAccess() async {}
    func sleepDataChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
  }

  /// The same short story at every point of the book, one word every 0.4 seconds, with a pause
  /// long enough to break the paragraph after each. Scenario fake: the speech model needs a real
  /// file and, on a simulator, may not be installable.
  nonisolated struct HarnessCannedTranscriber: EpisodeTranscribing {
    static let slot: Double = 0.4
    /// Silent slots after a paragraph: past `TranscriptParagraphs.paragraphGap`.
    static let paragraphPause = 6

    static let paragraphs = [
      """
      The train left the city a little after ten, and by the time we cleared the last of the \
      suburbs the carriage had emptied to three of us. The woman opposite had not turned a page of \
      her newspaper in twenty minutes. The man by the door kept checking his watch against the \
      station clocks as we passed them.
      """,
      """
      I had been told to change at the junction and wait for the slow train north. Nobody had \
      told me why. The envelope in my coat pocket held a ticket, a hotel name, and a single line \
      in pencil that said only, do not speak to the porter.
      """,
      """
      At the junction the fog had come down so thickly that the lamps were nothing but smudges of \
      yellow. I found a bench under the footbridge and sat with my back to the wall. Somewhere a \
      dog was barking, steady as a metronome, and then it stopped all at once.
      """,
      """
      The porter came along the platform pushing an empty trolley. He slowed as he reached me, \
      and I kept my eyes on the rails. He said it was a cold night to be waiting. I said nothing, \
      and after a while he went on, though I heard the trolley stop again just out of sight.
      """,
      """
      When the slow train finally came in it was nearly midnight. I took the last carriage and \
      sat facing backwards, so I could watch the platform. The porter was standing under the \
      clock, quite still, writing something in a small black book.
      """,
    ]

    /// Every slot of the story in order: a word, or nil for a silent one.
    static let slots: [String?] = paragraphs.flatMap { paragraph in
      paragraph.split(separator: " ").map { String($0) as String? }
        + Array(repeating: nil, count: paragraphPause)
    }

    func transcript(ofFileAt url: URL, windows: [TimeSpan]) async throws -> Transcript {
      // A moment per chunk, so the sheet's transcribing state is visible before the text lands.
      try await Task.sleep(for: .milliseconds(350))
      let words = windows.flatMap { window -> [TranscriptWord] in
        let first = Int((max(0, window.start) / Self.slot).rounded(.up))
        let last = Int((window.end / Self.slot).rounded(.down))
        guard first <= last else { return [] }
        return (first...last).compactMap { index in
          guard let text = Self.slots[index % Self.slots.count] else { return nil }
          let start = Double(index) * Self.slot
          return TranscriptWord(text: text, start: start, end: start + Self.slot * 0.85)
        }
      }
      return Transcript(words: words, duration: UIHarnessFixtures.duration)
    }
  }

  extension UIHarnessRootView {
    var playerSleptThroughBody: some View {
      let scene = HarnessSleptThrough.shared
      return ZStack {
        Color(red: 0.05, green: 0.45, blue: 0.4).ignoresSafeArea()
        if let offerModel = scene.offerModel {
          ExpandedPlayerView(
            itemID: UIHarnessFixtures.itemID,
            playback: scene.playback,
            connectivityModel: nil,
            player: scene.player,
            library: session.library,
            nativePodcastShowsReading: NoOpNativePodcastShowsReading(),
            coverClient: session.coverClient,
            navigation: session.navigation,
            paletteService: session.paletteService,
            actions: session.actions,
            playbackRate: scene.playbackRate,
            finishedStatus: session.finishedStatus,
            extrasAccess: session.extrasAccess,
            authorSeriesReading: NoOpAuthorSeriesReading(),
            makeListeningQueueModel: { ListeningQueueModel() },
            makeItemHistoryModel: { itemID in
              ItemHistoryModel(
                itemId: itemID, category: .audiobook, history: session.historyAccess)
            },
            effectiveAppColorScheme: Self.harnessColorScheme,
            isDownloaded: { _ in true }
          )
          .environment(offerModel)
        }
      }
      .task { await scene.prepare() }
    }
  }
#endif
