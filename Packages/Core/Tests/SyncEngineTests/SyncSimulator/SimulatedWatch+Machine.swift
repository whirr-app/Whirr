import Foundation
import WatchPlayback
import WatchProtocol

/// The effects of `WatchPlaybackMachine` that concern this Watch alone, as `WatchPlaybackController` performs
/// them. The runner performs the ones that reach the phone.
extension SimulatedWatch {
  var hasReachedEnd: Bool { player.map { $0.isPlaying && $0.position >= $0.book.duration } ?? false }

  func silence() {
    guard let player, player.isPlaying else { return }
    listening.noteListening(player.book.onWatch, at: clock.now())
    self.player?.isPlaying = false
    self.player?.playedSinceCheckpoint = 0
  }

  func saveBookmark(atStart: Bool) {
    guard let player else { return }
    keepBookmark(player.book, at: atStart ? 0 : player.position)
  }

  /// Returns whether a closed row now waits for upload.
  func closeRow(ending: Bool, finished: Bool) async throws -> Bool {
    guard let player else { return false }
    let effect =
      ending
      ? try await player.lifecycle.stop(at: player.position, listened: 0, finished: finished)
      : try await player.lifecycle.pause(at: player.position, listened: 0)
    return effect == .upload
  }

  func unload() { player = nil }

  func prepare(_ book: SimulatedBook, handoff: Double?) async throws {
    try await load(book, handoff: handoff)
    try await reopenRow()
  }

  /// `sharedResumePosition`, and the seek and new row that follow it.
  func catchUp() async throws {
    guard let player else { return }
    if let shared = await catchUp(player.book, from: player.position) { self.player?.position = shared }
    try await reopenRow()
  }

  func reopenRow() async throws {
    guard let player else { return }
    try await player.lifecycle.play(at: player.position)
  }

  func startAudio() { player?.isPlaying = true }

  func noteListening() {
    guard let player else { return }
    listening.noteListening(player.book.onWatch, at: clock.now())
  }

  func moveAudio(to target: Double) {
    guard let player else { return }
    self.player?.position = min(max(target, 0), player.book.duration)
  }

  /// A listener's seek counts as a listen.
  func recordSeek() async throws {
    guard let player else { return }
    note(.seek, player.position...player.position, in: player.book)
    noteListening()
    keepBookmark(player.book, at: player.position)
    if try await player.lifecycle.seek(to: player.position) == .upload { await upload() }
  }

  func recordTick() async throws {
    guard let player else { return }
    try await player.lifecycle.record(position: player.position, listened: 0)
  }

  /// `WatchPlaybackController.placeLeft`: the title still loaded, or the one closed last.
  func placeLeft() -> (book: SimulatedBook, position: Double, listenedAt: Date)? {
    let left: (book: SimulatedBook, position: Double, listenedAt: Date?)?
    if let current = machine.phase.selection {
      left = player.flatMap { player in
        player.book.onWatch == current
          ? (player.book, player.position, listening.lastListened(current)) : nil
      }
    } else {
      left = bookmark
    }
    guard let left, let listenedAt = left.listenedAt else { return nil }
    return (left.book, left.position, listenedAt)
  }

  /// `currentHandoffState`, after any pause.
  func handoffState() -> (book: SimulatedBook, position: Double, listenedAt: Date?)? {
    guard let player else { return nil }
    let listenedAt = player.isPlaying ? clock.now() : listening.lastListened(player.book.onWatch)
    return (player.book, player.position, listenedAt)
  }

  func pendingReport(sequence: UInt64, titles: [SimulatedBook]) async throws -> WatchPendingProgressReport {
    try WatchPendingProgressReport(
      accountStamp: stamp, sequence: sequence, sessions: await store.allSessions(), downloaded: titles.map(\.onWatch))
  }
}

extension SimulatedBook {
  func onWire() throws -> WatchABSSelection { try WatchABSSelection(itemID: libraryItemID, episodeID: episodeID) }
}
