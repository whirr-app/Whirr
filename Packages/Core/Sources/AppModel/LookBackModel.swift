import AdSkip
import Foundation
import Observation
import Persistence

/// The Look Back sheet's state: the stretch before the playhead
/// is transcribed newest chunk first as soon as the sheet opens, Show Earlier reaches
/// further back a chunk at a time, and a tapped sentence plays from there. Held in memory only, for
/// the loaded book, while the playhead stays near `t`.
///
/// The text is user content: never log it.
@MainActor
@Observable
public final class LookBackModel {
  public enum Unavailable: Sendable, Equatable {
    /// The book has neither a downloaded file nor a stream Look Back can read.
    case notDownloaded
    /// The device has no English recogniser to download.
    case noRecogniser
  }

  public enum Failure: Sendable, Equatable {
    /// The audio could not be read or recognised.
    case unreadable
    /// Stopped at critical thermal state.
    case tooHot
    /// A streamed book's audio could not be reached: offline, or signed out.
    case unreachable
    /// A streamed book's audio is held back by Low Data Mode.
    case lowDataMode
    /// A streamed book whose stream cannot be timed (an MP3 with no Xing header): only its
    /// download can be read. Trying again would refuse it again.
    case needsDownload

    /// Whether Try Again can do anything.
    public var isRetryable: Bool { self != .needsDownload }
  }

  public enum State: Sendable, Equatable {
    /// Before the first `appear()`.
    case loading
    case unavailable(Unavailable)
    case needsAsset
    case installingAsset
    /// Queued behind another analysis at the shared recogniser.
    case waiting
    case transcribing
    /// Everything asked for so far is transcribed.
    case ready
    case failed(Failure)
  }

  /// Whether the speech asset is there, can be fetched, or cannot exist on this device.
  public enum AssetState: Sendable, Equatable {
    case installed
    case downloadable
    case unsupported
  }

  public struct Dependencies {
    public var coordinator: LookBackCoordinator
    public var assetState: @Sendable () async -> AssetState
    public var installAsset: @Sendable () async throws -> Void

    public init(
      coordinator: LookBackCoordinator, assetState: @escaping @Sendable () async -> AssetState,
      installAsset: @escaping @Sendable () async throws -> Void
    ) {
      self.coordinator = coordinator
      self.assetState = assetState
      self.installAsset = installAsset
    }
  }

  /// Which way a run reaches from `playhead`.
  public enum Direction: Sendable, Equatable {
    case earlier
    case later
  }

  /// How far the playhead may move from `t` before the text is stale and a new Look Back starts.
  public static let reuseDistance: Double = 60

  /// The text's end, in seconds of book time: the book's playhead when Look Back opened, or the
  /// end of the stretch the sleep rewind sheet shows.
  public let playhead: Double
  public let source: LookBackSource?
  /// The furthest book second Show Later may reach; nil hides it. Never past the book's end.
  public let laterLimit: Double?

  public private(set) var state: State = .loading
  /// How far back before the playhead is asked for, in seconds: the initial reach on open, a chunk
  /// more each time the listener asks for earlier text, up to `maximumReach`.
  public private(set) var reach: Double
  /// How far forward of the playhead is asked for, in seconds: nothing until Show Later, then a
  /// chunk more each time, up to `laterLimit`.
  public private(set) var laterReach: Double = 0
  /// The direction of the run in flight, or of the run that failed; nil otherwise.
  public private(set) var runDirection: Direction?
  public private(set) var paragraphs = TranscriptParagraphs.empty
  /// Chapter titles keyed by the paragraph each heads.
  public private(set) var chapterHeadings: [Int: String] = [:]
  /// Where the last tapped sentence started playing from, in book time; nil before a tap.
  public private(set) var playingFrom: Double?
  /// The sentence drawn highlighted: the opening sentence (the newest by default) until a sentence
  /// is tapped, then the one playing,
  /// or none once playback has gone past the text. Assigned only when it changes, so the
  /// position tick does not redraw the sheet.
  public private(set) var highlightedSentenceIndex: Int?
  /// Whether the text keeps the highlighted sentence in view, as the podcast transcript does. The
  /// sheet opens at the newest sentence, so it starts out following; scrolling stops it.
  public private(set) var isFollowing = true

  private let dependencies: Dependencies
  /// The sentence to highlight before a tap, in book time; nil highlights the newest.
  private let openingSentenceTime: Double?
  private let play: (Double) -> Void
  private var words: [TranscriptWord] = []
  /// The playback position since the last tap, in book time.
  private var playbackTime: Double?
  /// Seconds before the playhead already transcribed, contiguous from the playhead.
  private var coveredSeconds: Double = 0
  /// Seconds after the playhead already transcribed, contiguous from the playhead.
  private var coveredLaterSeconds: Double = 0
  private var run: Task<Void, Never>?
  /// Tells a cancelled run's late events from the current run's.
  private var runID = 0
  private var isVisible = false
  /// Transcribing before the sheet shows; `appear()` takes the run over.
  private var isPrefetching = false

  public init(
    source: LookBackSource?, playhead: Double, dependencies: Dependencies,
    initialReach: Double = LookBackPlan.initialReach,
    openingSentenceTime: Double? = nil,
    laterLimit: Double? = nil,
    play: @escaping (Double) -> Void
  ) {
    self.source = source
    self.playhead = playhead
    self.dependencies = dependencies
    self.reach = initialReach
    self.openingSentenceTime = openingSentenceTime
    self.laterLimit = laterLimit
    self.play = play
  }

  /// Whether this model's text still serves a Look Back opened on `source` at `playhead`.
  public func canBeReused(for source: LookBackSource?, playhead: Double) -> Bool {
    guard let source, source == self.source else { return false }
    return abs(playhead - self.playhead) <= Self.reuseDistance
  }

  /// The sheet is showing: decide what it can offer, then transcribe whatever is asked for and not
  /// yet done, which on first open is the newest `initialReach`.
  public func appear() async {
    isVisible = true
    // A prefetched run in flight is now the visible one.
    isPrefetching = false
    guard await canTranscribe(), isVisible else { return }
    startRun()
  }

  /// Starts transcribing the opening reach before the sheet is shown. `appear()` then shows the
  /// run in flight rather than starting another. A missing asset starts nothing: the sheet asks.
  public func prefetch() async {
    guard isVisible == false, run == nil else { return }
    isPrefetching = true
    guard await canTranscribe() else {
      isPrefetching = false
      return
    }
    guard isPrefetching else { return }
    startRun()
  }

  /// The host gave up on a prefetch that was never shown (the player closed, the app
  /// backgrounded). A run the sheet is showing is left alone.
  public func cancelPrefetch() {
    isPrefetching = false
    guard isVisible == false else { return }
    run?.cancel()
    run = nil
  }

  /// Whether a run may start: sets the state that says why not.
  private func canTranscribe() async -> Bool {
    guard source != nil else {
      state = .unavailable(.notDownloaded)
      return false
    }
    switch await dependencies.assetState() {
    case .unsupported:
      state = .unavailable(.noRecogniser)
      return false
    case .downloadable:
      state = .needsAsset
      return false
    case .installed:
      return true
    }
  }

  /// The sheet closed or the app left the foreground: cancel the chunk in flight, which releases
  /// the recogniser. What has landed is kept.
  public func disappear() {
    isVisible = false
    run?.cancel()
    run = nil
  }

  /// Whether there is anything further back to ask for: neither the start of the book nor the
  /// limit.
  public var canLoadEarlier: Bool { reachesStartOfBook == false && reachesLimit == false }

  /// Whether the text reaches the start of the book.
  public var reachesStartOfBook: Bool { playhead - coveredSeconds <= 0 }

  /// Whether `LookBackPlan.maximumReach` is asked for: scrolling up reaches no further.
  public var reachesLimit: Bool { reach >= LookBackPlan.maximumReach }

  /// The listener asked for earlier text: transcribe one chunk further back. Ignored while a chunk
  /// is still running, so each ask is one chunk.
  public func loadEarlier() {
    guard state == .ready, canLoadEarlier else { return }
    reach = min(LookBackPlan.maximumReach, reach + LookBackPlan.chunkSeconds)
    startRun()
  }

  /// Whether Show Later can reach further: a limit is set and neither it nor the book's end is
  /// asked for yet.
  public var canLoadLater: Bool { laterLimit != nil && playhead + laterReach < laterEnd }

  /// Whether Show Later has asked for everything up to its limit: where playback stopped.
  public var reachesLaterLimit: Bool { laterLimit != nil && playhead + laterReach >= laterEnd }

  /// The listener asked for later text: transcribe one chunk further forward. Ignored while any
  /// run is in flight, as `loadEarlier()` is.
  public func loadLater() {
    guard state == .ready, run == nil, canLoadLater else { return }
    laterReach = min(laterEnd - playhead, laterReach + LookBackPlan.chunkSeconds)
    startRun()
  }

  /// Show Later's end: the limit, no later than the book's end.
  private var laterEnd: Double {
    let bookEnd = source?.tracks.map { $0.startOffset + $0.duration }.max() ?? playhead
    return min(laterLimit ?? playhead, bookEnd)
  }

  /// Runs the chunks a failure left undone, keeping what landed before it.
  public func retry() {
    guard case .failed(let failure) = state, failure.isRetryable else { return }
    startRun()
  }

  /// Fetches the speech asset after the listener agreed, then starts.
  public func installAsset() async {
    guard state == .needsAsset else { return }
    state = .installingAsset
    do {
      try await dependencies.installAsset()
    } catch {
      state = .needsAsset
      return
    }
    state = .loading
    await appear()
  }

  /// Plays from the sentence at `index`, which is then drawn as the one playing and followed.
  public func playSentence(at index: Int) {
    guard paragraphs.sentences.indices.contains(index) else { return }
    let start = paragraphs.sentences[index].start
    playingFrom = start
    playbackTime = start
    isFollowing = true
    updateHighlight()
    play(start)
  }

  /// The player's position moved. Followed only after a tap: before one, the book is paused at
  /// the playhead and the newest sentence stays highlighted.
  public func playbackMoved(to time: Double) {
    guard playingFrom != nil else { return }
    playbackTime = time
    updateHighlight()
  }

  /// The listener scrolled: leave the text where they put it.
  public func stopFollowing() {
    isFollowing = false
  }

  /// "Now": back to the highlighted sentence, and keep it in view.
  public func resumeFollowing() {
    isFollowing = true
  }

  /// Where the highlighted sentence starts: its identity, which older text landing above leaves
  /// alone while shifting its index. Following scrolls on this, so the text the sheet opened on
  /// stays put as earlier text fills in above it.
  public var highlightedSentenceStart: Double? {
    highlightedSentenceIndex.map { paragraphs.sentences[$0].start }
  }

  /// The sentence nearest the playhead: the newest.
  public var newestSentenceIndex: Int? {
    paragraphs.sentences.isEmpty ? nil : paragraphs.sentences.count - 1
  }

  // MARK: - Running

  /// Runs outstanding earlier work first, then outstanding later work, so a retry or a reopen
  /// resumes whichever was left.
  private func startRun() {
    guard run == nil, isVisible || isPrefetching, let source else { return }
    let earlier = LookBackPlan.chunks(
      playhead: playhead, length: reach, alreadyCovered: coveredSeconds, tracks: source.tracks)
    if earlier.isEmpty == false {
      begin(earlier, direction: .earlier)
      return
    }
    let later = LookBackPlan.laterChunks(
      from: playhead, to: max(playhead, min(playhead + laterReach, laterEnd)),
      alreadyCovered: coveredLaterSeconds, tracks: source.tracks)
    if later.isEmpty == false {
      begin(later, direction: .later)
      return
    }
    state = .ready
  }

  private func begin(_ chunks: [LookBackSegment], direction: Direction) {
    state = .waiting
    runID += 1
    runDirection = direction
    let id = runID
    let coordinator = dependencies.coordinator
    let existing = words
    run = Task { [weak self] in
      let result: (any Error)?
      do {
        let events: @Sendable (LookBackEvent) async -> Void = { [weak self] event in
          await self?.handle(event, run: id)
        }
        switch direction {
        case .earlier: _ = try await coordinator.run(chunks, before: existing, events: events)
        case .later: _ = try await coordinator.run(chunks, after: existing, events: events)
        }
        result = nil
      } catch {
        result = error
      }
      self?.runEnded(result, run: id)
    }
  }

  private func handle(_ event: LookBackEvent, run id: Int) {
    guard id == runID else { return }
    switch event {
    case .waiting:
      state = .waiting
    case .started:
      state = .transcribing
    case .chunk(let segment, let joined):
      if runDirection == .later {
        coveredLaterSeconds = max(coveredLaterSeconds, segment.bookWindow.end - playhead)
      } else {
        coveredSeconds = max(coveredSeconds, playhead - segment.bookWindow.start)
      }
      setWords(joined)
    }
  }

  private func runEnded(_ error: (any Error)?, run id: Int) {
    guard id == runID else { return }
    run = nil
    isPrefetching = false
    let direction = runDirection
    runDirection = nil
    switch error {
    case nil:
      state = .ready
    case is CancellationError:
      // Closed or backgrounded: what landed stays; the rest runs again on the next appear.
      state = words.isEmpty ? .loading : .ready
    case is AdSkipAnalysisDeferred:
      state = .needsAsset
    case is LookBackTooHot:
      state = .failed(.tooHot)
    case let unreachable as TranscriptionAudioUnreachable:
      switch unreachable.reason {
      case .lowDataMode: state = .failed(.lowDataMode)
      // Signed out: the latch has already raised the sign-in sheet.
      case .offline, .signedOut: state = .failed(.unreachable)
      }
    case is TranscriptionStreamRefused:
      state = .failed(.needsDownload)
    default:
      state = .failed(.unreadable)
    }
    // A failed run keeps its direction, so its row offers the retry.
    if case .failed = state { runDirection = direction }
  }

  private func setWords(_ joined: [TranscriptWord]) {
    words = joined
    paragraphs = TranscriptParagraphs(
      words: joined.map { StoredTranscriptWord(text: $0.text, start: $0.start, end: $0.end) })
    chapterHeadings = paragraphs.chapterHeadings(
      (source?.chapters ?? []).map { (start: $0.start, title: $0.title) })
    updateHighlight()
  }

  private func updateHighlight() {
    let index: Int?
    if let playbackTime {
      let sentences = paragraphs.sentences
      // After the last sentence by more than a pause, playback has gone past the text.
      let isPast = sentences.last.map { playbackTime > $0.end + TranscriptParagraphs.paragraphGap } ?? true
      index = isPast ? nil : paragraphs.sentenceIndex(at: playbackTime)
    } else if let openingSentenceTime {
      // Nil until the chunk holding it lands: never the newest, which is after the onset.
      index = paragraphs.sentenceIndex(at: openingSentenceTime)
    } else {
      index = newestSentenceIndex
    }
    if index != highlightedSentenceIndex { highlightedSentenceIndex = index }
  }
}
