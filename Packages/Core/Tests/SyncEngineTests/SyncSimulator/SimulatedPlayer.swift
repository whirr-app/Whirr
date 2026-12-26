import Foundation
import TestSupport

@testable import SyncEngine

/// A place a listener went, on this device or through the stock client. The rules compare settled
/// positions with these, never with a second copy of the merge policy.
struct SimulatedMove: Sendable, Equatable {
  enum Kind: Sendable, Equatable {
    case listen, seek, finish, reset, resolve
    /// A finish with no length to go to, which leaves the server's place alone.
    case finishInPlace
  }

  /// Nil for the stock client.
  let device: Int?
  let book: SimulatedBook
  let kind: Kind
  /// Seconds, for reading too: its fraction of the book's length, so that one set of rules does for both.
  let places: ClosedRange<Double>
  var medium = SimulatedMedium.listening
}

/// A book has a place in each, and they share one server row and one timestamp.
enum SimulatedMedium: Sendable, Equatable { case listening, reading }

/// The player's own state. It dies with the process.
struct SimulatedPlayerState {
  var isLoaded = false
  var isPlaying = false
  var position: Double = 0
  /// When the pending periodic sync falls due, and which schedule that deadline belongs to.
  var cadence: (schedule: Int, due: Date)?
  /// `freshLocalSessionOnNextPlay`: the Watch has this title now, so the next Play is a start.
  var startsAfresh = false
}

/// What `PlayerCore`, `PlaybackEventBridge` and `PlaybackModel` ask of the sync layer, in their
/// order: the phase, then the tick, then the pause or seek trigger. Those types cannot be reached
/// from this target, so a mistake here is a mistake in the simulator.
extension SimulatedDevice {
  static let tick: Double = 5

  var sync: PlaybackSessionCoordinator { process.coordinator }

  /// Starts or resumes playback. Nothing plays when the start fails, as when streaming offline.
  /// `place` is where the Watch says it was, for a start.
  func play(at place: Double? = nil) async {
    guard player.isPlaying == false else { return }
    if player.isLoaded == false || player.startsAfresh, await load(book, at: place) == false { return }
    if player.position >= book.duration {
      note(.seek, 0...0)
      player.position = 0
    }
    await sync.notifyPlaybackPhase(.buffering)
    player.isPlaying = true
    await sync.notifyPlaybackPhase(.playing)
    noteCadence()
    await tick(listened: 0)
  }

  /// Play on a book that may not be the one in the player. The old book sounds until the new one
  /// loads, but `PlaybackModel` drops its reports from the moment the new one is asked for, so none
  /// is made here.
  func switchTo(_ next: SimulatedBook, at place: Double? = nil) async {
    guard player.isLoaded, next != book else {
      if player.isLoaded == false { book = next }
      return await play(at: place)
    }
    if player.isPlaying { switches += 1 }
    guard await load(next, at: place) else {
      // `stopDetachedTitleAfterFailedStart`: the book it was to replace stops too.
      player = SimulatedPlayerState()
      try? await sync.stopSession()
      return
    }
    await play()
  }

  /// Advances playback by time that has already passed on the shared clock.
  func hear(_ seconds: Double) async {
    guard player.isPlaying else { return }
    let start = player.position
    player.position = min(book.duration, start + seconds)
    let listened = player.position - start
    reportedListening += listened
    note(.listen, start...player.position)
    guard player.position < book.duration else { return await end(listened: listened) }
    await tick(listened: listened)
    await fireCadenceIfDue()
  }

  func pause() async {
    guard player.isPlaying else { return }
    player.isPlaying = false
    await sync.notifyPlaybackPhase(.paused)
    await tick(listened: 0)
    await requestSync(.paused)
  }

  /// Close Player. The app starts a drain and closes the session without waiting for it, so either
  /// can win. The two orders take turns here, because a run must not depend on thread timing.
  func stop() async {
    guard player.isLoaded else { return }
    player = SimulatedPlayerState()
    stops += 1
    if stops.isMultiple(of: 2) {
      try? await sync.stopSession()
      await sync.notifyImmediateSyncTrigger(.closing)
    } else {
      await sync.notifyImmediateSyncTrigger(.closing)
      await sync.waitForDrainCompletion()
      try? await sync.stopSession()
    }
    await sync.waitForDrainCompletion()
  }

  func seek(to target: Double) async {
    guard player.isLoaded else { return }
    let target = min(max(target, 0), book.duration)
    player.position = target
    note(.seek, target...target)
    await sync.notifyPlaybackPhase(.buffering)
    await tick(listened: 0, isSeek: true)
    await sync.notifyPlaybackPhase(player.isPlaying ? .playing : .paused)
    noteCadence()
    await tick(listened: 0)
    if player.isPlaying == false { await requestSync(.paused) }
    await requestSync(.seekCompleted)
  }

  /// Changing the speed emits a tick at the place the player already has.
  func changeSpeed() async {
    guard player.isLoaded else { return }
    await tick(listened: 0)
  }

  /// `PlaybackModel.performPromotion`: the session changes under the player, which then loads the
  /// file at its own place.
  func finishDownload(of arrived: SimulatedBook) async throws {
    guard downloaded.contains(arrived.number) == false else { return }
    try await completeDownload(of: arrived)
    guard player.isLoaded, arrived == book,
      await sync.promoteStreamingSessionToLocalDownload(
        itemID: book.libraryItemID, episodeID: book.episodeID, currentPosition: player.position,
        streamedDuration: book.duration) != nil
    else { return }
    await sync.notifyPlaybackPhase(.buffering)
    await tick(listened: 0)
    await sync.notifyPlaybackPhase(player.isPlaying ? .playing : .paused)
    noteCadence()
    await tick(listened: 0)
    if player.isPlaying == false { await requestSync(.paused) }
  }

  /// Opens the player without playing, then closes it.
  func openAndClose(_ opened: SimulatedBook) async {
    guard player.isLoaded == false, await load(opened) else { return }
    await sync.notifyPlaybackPhase(.paused)
    await tick(listened: 0)
    await requestSync(.paused)
    await stop()
  }

  /// `PodcastEpisodeProgressActions.finish`: stops the title first when it is the loaded one.
  /// The show page passes no length for an episode whose length it does not know.
  func markFinished(_ finished: SimulatedBook, knowsLength: Bool = true) async throws {
    if player.isLoaded, finished == book {
      await stop()
      await sync.notifyImmediateSyncTrigger(.catchUp)
    }
    guard hasDied == false else { return }
    let end = knowsLength ? finished.duration : 0
    note(knowsLength ? .finish : .finishInPlace, end...end, in: finished)
    try await process.items.markAsFinished(
      itemID: finished.libraryItemID, episodeID: finished.episodeID, duration: knowsLength ? end : nil)
  }

  /// `PodcastEpisodeProgressActions.resetProgress`: persists, then moves a loaded playhead to 0.
  func reset(_ reset: SimulatedBook) async throws {
    note(.reset, 0...0, in: reset)
    try await process.items.resetProgress(itemID: reset.libraryItemID, episodeID: reset.episodeID)
    if player.isLoaded, reset == book, hasDied == false { await seek(to: 0) }
  }

  // MARK: - Steps

  /// The app does not wait for this drain. A history does, so that it does not depend on thread timing.
  func requestSync(_ trigger: PlaybackImmediateSyncTrigger) async {
    await sync.notifyImmediateSyncTrigger(trigger)
    await sync.waitForDrainCompletion()
  }

  private func note(_ kind: SimulatedMove.Kind, _ places: ClosedRange<Double>, in other: SimulatedBook? = nil) {
    moves.append(SimulatedMove(device: index, book: other ?? book, kind: kind, places: places))
  }

  /// Puts a book in the player, paused. A start that fails leaves the player as it was.
  private func load(_ next: SimulatedBook, at place: Double? = nil) async -> Bool {
    let shown = try? await state()[next.number - 1].position
    let serverPlace = downloaded.contains(next.number) ? nil : await serverPosition(of: next)
    await sync.notifyPlaybackPhase(.buffering)
    guard let prepared = try? await sync.startSession(itemID: next.libraryItemID, episodeID: next.episodeID) else {
      await sync.notifyPlaybackPhase(.idle)
      return false
    }
    if let shown, place == nil {
      starts.append(
        SimulatedStart(device: index, shown: shown, started: prepared.startPosition, serverPlace: serverPlace))
    }
    book = next
    player = SimulatedPlayerState(isLoaded: true, position: min(next.duration, place ?? prepared.startPosition))
    if place != nil { note(.seek, player.position...player.position) }
    return true
  }

  private func tick(listened: Double, isSeek: Bool = false, isFinished: Bool = false) async {
    await sync.recordProgressTick(
      itemID: book.libraryItemID, episodeID: book.episodeID, currentTime: player.position,
      listenedDelta: listened, isFinished: isFinished, isSeek: isSeek)
  }

  /// `PlaybackModel.driveCompletion`: the last tick finishes the title, then its session closes.
  private func end(listened: Double) async {
    await sync.notifyPlaybackPhase(.stopped)
    await tick(listened: listened, isFinished: true)
    await stop()
  }

  private func fireCadenceIfDue() async {
    noteCadence()
    guard let cadence = player.cadence, process.clock.now() >= cadence.due else { return }
    await process.scheduler.fire()
    noteCadence()
  }

  private func noteCadence() {
    let schedule = process.scheduler.scheduleCount
    guard let interval = process.scheduler.pendingInterval else {
      player.cadence = nil
      return
    }
    guard player.cadence?.schedule != schedule else { return }
    player.cadence = (schedule, process.clock.now().addingTimeInterval(interval))
  }
}
