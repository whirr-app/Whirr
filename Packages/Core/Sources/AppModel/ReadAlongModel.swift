import AdSkip
import Foundation
import Observation
import ReaderCore

/// Where read-along stands over the page. Nil on the model means it is not
/// following and shows nothing.
public enum ReadAlongStatus: Sendable, Equatable {
  /// Placing the first window.
  case starting
  case following
  /// The reader moved the page; the highlight stays and the audio plays on.
  case pausedByUser
  /// Three windows in a row did not match after following had begun (§4.7).
  case lost
  /// The book never matched from the start (pick-up's copy).
  case notFound
  /// Another book is loaded in the player, or this one stopped being local.
  case audioChanged
  /// Serious thermal state.
  case tooHot
  case failed
}

/// The book's audio and the recogniser a read-along model runs on.
public struct ReadAlongDependencies {
  public var coordinator: ReadAlongCoordinator
  public var playback: any ReadAlongPlayback

  public init(coordinator: ReadAlongCoordinator, playback: any ReadAlongPlayback) {
    self.coordinator = coordinator
    self.playback = playback
  }
}

/// Follows the audio in the reader: transcribes just ahead of the playhead in bursts, places each
/// window in the book, highlights the spoken sentence and turns the page to keep it on screen.
/// Sits beside `ReaderModel`, which owns it and reports the reader's own moves.
///
/// The transcripts, timeline and sentence table are user content: held in memory while the reader
/// is open and never logged or kept (SECURITY.md rule 20).
@MainActor
@Observable
public final class ReadAlongModel {
  public internal(set) var status: ReadAlongStatus?
  /// The highlighted sentence or paragraph, nil in a gap.
  public internal(set) var target: String?

  let itemID: String
  let text: BookText
  @ObservationIgnored let renderer: any ReadAlongRendering
  @ObservationIgnored let playback: any ReadAlongPlayback
  @ObservationIgnored let coordinator: ReadAlongCoordinator

  @ObservationIgnored var timeline = ReadAlongTimeline()
  @ObservationIgnored var planner = ReadAlongPlanner()
  @ObservationIgnored var sentences = BookSentences()
  @ObservationIgnored var hasMatched = false
  @ObservationIgnored var loopTask: Task<Void, Never>?
  @ObservationIgnored var movesTask: Task<Void, Never>?
  /// The last teardown's resume of transcripts; a new run waits for it, so a start never lands
  /// before the previous stop.
  @ObservationIgnored var stopTask: Task<Void, Never>?
  @ObservationIgnored var burstTask: Task<Void, Never>?
  @ObservationIgnored var burstSpan: TimeSpan?
  @ObservationIgnored var burstGeneration = 0
  /// The target last checked against the screen, so each sentence is checked once.
  @ObservationIgnored var ensuredTarget: String?
  /// The target that runs on past the page, and the share of it that page shows.
  @ObservationIgnored var runOn: (target: String, shown: Double)?
  @ObservationIgnored var isMoving = false
  @ObservationIgnored var lastMove: ContinuousClock.Instant?
  /// Following was running when the app left the foreground, so it restarts on return.
  @ObservationIgnored var resumesInForeground = false

  public init(
    itemID: String, text: BookText, renderer: any ReadAlongRendering,
    dependencies: ReadAlongDependencies
  ) {
    self.itemID = itemID
    self.text = text
    self.renderer = renderer
    self.playback = dependencies.playback
    self.coordinator = dependencies.coordinator
  }

  /// Whether following is under way, paused or not: the transport shows and bursts may run.
  public var isActive: Bool {
    switch status {
    case .starting, .following, .pausedByUser: true
    default: false
    }
  }

  /// Starts following from the playhead, afresh. Also Find It Again after `.lost`.
  public func follow() {
    tearDown()
    timeline = ReadAlongTimeline()
    planner = ReadAlongPlanner()
    hasMatched = false
    target = nil
    ensuredTarget = nil
    runOn = nil
    status = .starting
    let previousStop = stopTask
    loopTask = Task { [weak self] in
      await previousStop?.value
      await self?.run()
    }
  }

  /// Resume Following after a user move: back to the spoken sentence.
  public func resumeFollowing() {
    guard status == .pausedByUser else { return }
    status = .following
    ensuredTarget = nil
    runOn = nil
    lastMove = nil
  }

  /// The transport's close: stops following and leaves the audio playing.
  public func stop() {
    tearDown()
    status = nil
  }

  /// A page move Whirr did not make while following.
  public func userMoved() {
    guard status == .following else { return }
    status = .pausedByUser
  }

  /// Following runs only in the foreground; it restarts at the playhead on return.
  public func setForeground(_ isForeground: Bool) {
    if isForeground {
      guard resumesInForeground else { return }
      resumesInForeground = false
      follow()
    } else if isActive {
      resumesInForeground = true
      tearDown()
    }
  }

  /// Ends following for good: the reader closed or the book was marked finished.
  public func end() {
    resumesInForeground = false
    stop()
  }

  /// Stops with `status`, withdrawing the highlight.
  func finish(_ status: ReadAlongStatus) {
    tearDown()
    self.status = status
  }

  private func run() async {
    await coordinator.start()
    guard Task.isCancelled == false else { return }
    let moves = renderer.readAlongUserMoves()
    movesTask = Task { [weak self] in
      for await _ in moves { self?.userMoved() }
    }
    for await _ in playback.changes() {
      guard Task.isCancelled == false else { break }
      await tick()
    }
  }

  /// Cancels the loop and any burst, clears the highlight, and resumes transcripts once.
  private func tearDown() {
    loopTask?.cancel()
    loopTask = nil
    movesTask?.cancel()
    movesTask = nil
    cancelBurst()
    let renderer = self.renderer
    let coordinator = self.coordinator
    let hadTarget = target != nil
    target = nil
    ensuredTarget = nil
    runOn = nil
    let previousStop = stopTask
    stopTask = Task {
      await previousStop?.value
      if hadTarget { await renderer.highlightReadAlong(id: nil) }
      await coordinator.stop()
    }
  }
}
