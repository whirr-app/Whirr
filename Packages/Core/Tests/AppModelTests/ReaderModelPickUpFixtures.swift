import AdSkip
import Foundation
import Persistence
import ReaderCore
import Synchronization
import TestSupport
import Testing

@testable import AppModel

/// A synthetic book read aloud at 0.4 s a word from zero, one file, no chapters: book word `w` is
/// spoken at `w × 0.4` s.
struct PickUpScenario {
  static let secondsPerWord = 0.4

  let book = SyntheticBook(seed: 3, wordCount: 6_000)
  let fileURL = URL(fileURLWithPath: "/book/audio.m4b")

  var source: LookBackSource {
    LookBackSource(
      itemID: "book-1",
      tracks: [
        LookBackTrack(
          audio: .file(fileURL), startOffset: 0,
          duration: Double(book.words.count) * Self.secondsPerWord)
      ],
      chapters: [])
  }

  /// The narration of `book` over `window`, as the recogniser would hear it.
  func narration(_ window: TimeSpan, of words: [String]? = nil) -> [TranscriptWord] {
    let words = words ?? book.words
    let first = Int((window.start / Self.secondsPerWord).rounded(.up))
    let last = min(
      words.count - 1, Int(((window.end - 0.3) / Self.secondsPerWord).rounded(.down)))
    guard first <= last else { return [] }
    return (first...last).map {
      let start = Double($0) * Self.secondsPerWord
      return TranscriptWord(text: words[$0], start: start, end: start + 0.3)
    }
  }
}

/// The book's audio, scripted.
@MainActor
final class FakePickUpAudio: ReaderPickUpAudio {
  /// The audio format's own status; `push(_:)` changes it for a waiting reader.
  private(set) var audioStatus: ItemDownloadStatus = .completed
  var isDownloaded: Bool {
    get { audioStatus == .completed }
    set { audioStatus = newValue ? .completed : .notDownloaded }
  }
  private var audioContinuations: [AsyncStream<ItemDownloadStatus>.Continuation] = []
  private(set) var localAudioWaits = 0
  var source: LookBackSource?
  var offerInputs: ReaderPickUpOfferInputs?
  /// What Go There's request answers; nil means the audio could not be loaded.
  var offerRequest: ReaderPickUpRequest?
  private(set) var loadRequests: [String] = []
  private(set) var offerRequests: [String] = []
  private(set) var plays: [(itemID: String, time: Double)] = []
  /// How many times the download state was read: the listen offer's first async read.
  private(set) var downloadChecks = 0

  init(source: LookBackSource?) {
    self.source = source
  }

  func isAudioDownloaded(itemID: String) async -> Bool {
    downloadChecks += 1
    return isDownloaded
  }

  func loadedSource(itemID: String) async -> LookBackSource? {
    loadRequests.append(itemID)
    return source
  }

  func play(itemID: String, from time: Double) {
    plays.append((itemID, time))
  }

  func offerInputs(itemID: String) async -> ReaderPickUpOfferInputs? { offerInputs }

  func readFromHereRequest(itemID: String) async -> ReaderPickUpRequest? {
    offerRequests.append(itemID)
    return offerRequest
  }

  /// The loaded book's playhead; nil means another book, or none, is loaded.
  var playhead: Double?

  func loadedPlayhead(itemID: String) async -> Double? { playhead }

  /// The book's speed; 1× unless a test sets it.
  var rate = 1.0

  func playbackRate(itemID: String) -> Double { rate }

  func observeAudioDownloadStatus(itemID: String) -> AsyncStream<ItemDownloadStatus> {
    let (stream, continuation) = AsyncStream<ItemDownloadStatus>.makeStream()
    continuation.yield(audioStatus)
    audioContinuations.append(continuation)
    return stream
  }

  func awaitLocalAudio(itemID: String) async { localAudioWaits += 1 }

  /// Moves the audio format to `status`, as the download system would.
  func push(_ status: ItemDownloadStatus) {
    audioStatus = status
    for continuation in audioContinuations { continuation.yield(status) }
  }

  /// How many readers are watching the audio's status.
  var audioObservers: Int { audioContinuations.count }
}

struct FixedPickUpOfferPreference: PickUpOfferPreference {
  let offersPickUp: Bool
}

/// The asset's state, which an install changes.
final class FakePickUpAsset: Sendable {
  private let state: Mutex<LookBackModel.AssetState>
  private let installs = Mutex(0)

  init(_ state: LookBackModel.AssetState) {
    self.state = Mutex(state)
  }

  var installCount: Int { installs.withLock { $0 } }

  func current() -> LookBackModel.AssetState { state.withLock { $0 } }

  func install() {
    installs.withLock { $0 += 1 }
    state.withLock { $0 = .installed }
  }
}

/// A reader opened on the scenario's book with pick-up wired to `transcriber`.
@MainActor
struct PickUpReader {
  let model: ReaderModel
  let renderer: FakeEPUBRendering
  let audio: FakePickUpAudio
  let gate: TranscriberGate
  let asset: FakePickUpAsset
  let lifecycle: FakeAppLifecycle
  let progress: TestReaderProgressAccess

  init(
    scenario: PickUpScenario = PickUpScenario(),
    transcriber: any EpisodeTranscribing,
    asset: LookBackModel.AssetState = .installed,
    toc: [TOCEntry] = [],
    openFailure: EPUBRenderingOpenFailure? = nil,
    mayOfferPickUp: Bool = false,
    goesToAudio: Bool = false,
    offersPickUp: Bool = true,
    readAlong: FakeReadAlongPlayback? = nil,
    followsAudio: Bool = false,
    readsFromAudio: Bool = false,
    category: ItemMediaCategory = .audiobook,
    restoringTo restoreTarget: ReaderRestoreTarget? = nil,
    downloadIntents: FakeDownloadIntents = FakeDownloadIntents(),
    configure: (FakePickUpAudio) -> Void = { _ in }
  ) async {
    let progress = TestReaderProgressAccess(restoreTarget: restoreTarget)
    self.progress = progress
    let gate = TranscriberGate()
    let asset = FakePickUpAsset(asset)
    let audio = FakePickUpAudio(source: scenario.source)
    configure(audio)
    let renderer = FakeEPUBRendering(
      publication: OpenedEPUBPublication(toc: toc, positions: nil, reflowable: true))
    renderer.bookTextElements = scenario.book.elements
    renderer.nextOpenFailure = openFailure
    let lookBack = LookBackModel.Dependencies(
      coordinator: LookBackCoordinator(
        dependencies: .init(
          gate: gate, transcriber: transcriber, yieldTranscripts: {}, resumeTranscripts: {},
          isTooHot: { false })),
      assetState: { asset.current() },
      installAsset: { asset.install() })
    let stateReading = TestReaderStateReading()
    let lifecycle = FakeAppLifecycle()
    let readAlongDependencies = readAlong.map {
      ReadAlongDependencies(
        coordinator: ReadAlongCoordinator(dependencies: .init(gate: gate, transcriber: transcriber)),
        playback: $0)
    }
    model = ReaderModel(
      itemID: "book-1", category: category, stateReading: stateReading, progress: progress,
      preferencesStore: TestReaderPreferencesStore(), downloadIntents: downloadIntents,
      renderer: renderer, appLifecycle: lifecycle,
      pickUp: ReaderPickUpDependencies(
        lookBack: lookBack, audio: audio,
        offerPreference: FixedPickUpOfferPreference(offersPickUp: offersPickUp),
        readAlong: readAlongDependencies),
      clock: SettableReadingClock(),
      openingIndicatorThreshold: .seconds(5))
    self.renderer = renderer
    self.audio = audio
    self.gate = gate
    self.asset = asset
    self.lifecycle = lifecycle
    let opening = Task { [model] in
      await model.open(
        mayOfferPickUp: mayOfferPickUp, goesToAudio: goesToAudio, followsAudio: followsAudio,
        readsFromAudio: readsFromAudio)
    }
    await stateReading.waitUntilSubscribed()
    stateReading.push(.downloadedReady(fileURL: URL(fileURLWithPath: "/tmp/book.epub")))
    await opening.value
  }

  /// Emits a reading position and waits for the model to take it.
  func read(at position: ReadingPosition) async {
    renderer.emit(position)
    await waitUntil { model.currentPosition == position }
  }

  /// Waits for the running pick-up action to finish.
  func settle() async {
    await model.pickUpTask?.value
  }
}

/// A transcriber that answers each window with the scenario's narration of `words`.
func narrating(
  _ scenario: PickUpScenario, words: [String]? = nil
) -> LookBackCoordinatorTests.ScriptedTranscriber {
  LookBackCoordinatorTests.ScriptedTranscriber { _, window in
    scenario.narration(window, of: words)
  }
}
