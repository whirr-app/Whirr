import Foundation
import PlayerCore
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

enum PromotionRule: String, Sendable {
  case theChosenTitlePlays
  case aPauseIsNeverUndone
  case playbackGoesOn
  case thePlaceIsKept
  case aFinishedDownloadIsSwitchedTo
  case aStreamSurvivesARemoval
  case noDeletedFileIsOpened
  case aRemovedDownloadIsGone
  case listeningIsCountedOnce
  case aDownloadPlaysOffline
  /// The history itself went wrong, so nothing it says can be trusted.
  case simulatorIsSound
}

struct PromotionFailure: Error, Equatable, Sendable {
  let rule: PromotionRule
  let detail: String
}

struct PromotionResult: Sendable {
  var failure: PromotionFailure?
  var trace: [String] = []
  /// What the server was asked and how each report was saved, kept only for a failure.
  var requests: [String] = []
  /// What the history reached, so a rule that was never tested shows as a zero.
  var counts: [String: Int] = [:]
  /// The listening each title really lost with its queued reports, and how far back a title opened.
  var losses: [(seconds: Double, distance: Double)] = []

  func ranTheSame(as other: PromotionResult) -> Bool {
    failure == other.failure && trace == other.trace && counts == other.counts
  }

  func difference(after lines: Int) -> String {
    let outcome = failure.map { "\($0.rule.rawValue): \($0.detail)" } ?? "passed"
    return "\(outcome) | \(trace.dropFirst(lines).first ?? "-") | \(counts.sorted { $0.key < $1.key })"
  }

  var report: String {
    let outcome = failure.map { "\($0.rule.rawValue): \($0.detail)" } ?? "passed"
    return ([outcome] + trace + requests).joined(separator: "\n")
  }
}

/// Runs one history against one launch of the app, then opens it again with no server.
@MainActor
final class PromotionSimulation {
  /// What the listener last asked for. `either` follows a stall whose stream then came back by
  /// itself: staying paused and playing on are both right.
  private enum Intent { case playing, paused, either }

  private let phone: SimulatedListeningPhone
  private var app: SimulatedListeningApp
  private var result = PromotionResult()

  private var asked: SimulatedBook?
  private var intent = Intent.paused
  private var places: [SimulatedBook: Double] = [:]
  private var heard: [SimulatedBook: Double] = [:]
  /// Reports still queued behind a held switch go with the title when it is changed or closed. This
  /// is what that can cost: seconds that may never be counted, and an older place to open at.
  private var droppedSeconds: [SimulatedBook: Double] = [:]
  private var olderPlaces: [SimulatedBook: (place: Double, isBeforeAMove: Bool)] = [:]
  /// A switch waits only for the phone's own disk and database, so a real one is far shorter. A
  /// loss of more than this is a fault.
  private static let longestHold = 30.0
  private var heardWhileHeld = 0.0
  private var hasSoughtWhileHeld = false
  private var commandsSeen = 0
  private var openPlays = 0
  private var openRemoval: SimulatedBook?
  private var finishedRemovals: [(book: SimulatedBook, mustPlayOn: Bool)] = []
  private var watchedTail: Task<Void, Never>?
  private var isTailFinished = true

  static func run(
    _ scenario: PromotionScenario, plantedFault: PromotionPlantedFault? = nil
  ) async throws -> PromotionResult {
    let simulation = try PromotionSimulation(phone: await SimulatedListeningPhone(), plantedFault: plantedFault)
    return try await simulation.run(scenario)
  }

  private init(phone: SimulatedListeningPhone, plantedFault: PromotionPlantedFault?) throws {
    self.phone = phone
    app = try SimulatedListeningApp(phone, plantedFault: plantedFault)
  }

  private func run(_ scenario: PromotionScenario) async throws -> PromotionResult {
    await app.noteSavedReports()
    do {
      for event in scenario.events {
        try await perform(event)
        try await settle()
        try check()
        result.trace.append("\(event) -> \(snapshot)")
      }
      try await finish()
    } catch let failure as PromotionFailure {
      result.failure = failure
      result.trace.append("failed at \(snapshot)")
      result.requests = phone.server.answered + (try app.unsentListening())
    }
    for gate in app.sync.gates.values { gate.release() }
    app.close()
    return result
  }

  private var snapshot: String {
    let engine = app.engine
    let source = engine.url.map { $0.isFileURL ? "file" : "stream" } ?? "nothing"
    return "\(app.model.loadedItemID ?? "-") \(app.model.phase) \(source) at \(engine.place) "
      + "audible \(engine.isAudible) held \(app.sync.heldAt.map { "\($0)" } ?? "-")"
  }

  private func count(_ what: String) { result.counts[what, default: 0] += 1 }

  /// Counts an action that met a held switch, by where it was held.
  private func reached(_ what: String) {
    if let point = app.sync.heldAt { count("\(what) while held \(point)") } else { count(what) }
  }

  // MARK: - Events

  private var loaded: SimulatedBook? {
    SimulatedBook.allCases.first { $0.itemID == app.model.loadedItemID }
  }

  private func perform(_ event: PromotionEvent) async throws {
    let isCurrent = app.model.loadedPlaybackGeneration == app.model.playbackGeneration
    // While a stalled stream is being opened again, only a move is taken.
    let isReopening = !isCurrent && app.model.phase == .preparing && app.model.activeItemID == loaded?.itemID
    let isControllable = loaded != nil && openPlays == 0 && isCurrent
    let isIntended = app.player.isPlaybackIntended
    switch event {
    case .play(let book): play(book)
    case .pause where isControllable && isIntended:
      reached("pause")
      intent = .paused
      app.model.pause()
    case .resume where isControllable && isIntended == false:
      reached("resume")
      if app.model.phase == .stalled { noteReportsDropped() }
      intent = .playing
      app.model.togglePlayPause()
    case .listen(let seconds) where app.engine.isAudible: try await listen(Double(seconds))
    case .seek(let place) where (isControllable && app.model.phase != .stalled) || (loaded != nil && isReopening):
      reached(isReopening ? "seek while reopening" : "seek")
      loaded.map { places[$0] = Double(place) }
      if app.sync.heldAt != nil { hasSoughtWhileHeld = true }
      // A removal waiting for the switch closes the title before the move is handed over.
      if openRemoval == loaded { noteReportsDropped() }
      app.model.seek(toGlobalOffset: Double(place))
    case .audioReady where app.engine.url != nil && app.engine.isReady == false:
      if app.model.phase == .stalled, intent == .playing { intent = .either }
      app.engine.becomeReady()
    case .stall where isIntended && app.engine.url != nil && app.engine.isPlayingFile == false:
      try await stall()
    case .finishDownload(let book): try await finishDownload(of: book)
    case .repeatNotice(let book):
      if app.reading.repeatLast(for: book.itemID) > 0 { reached("repeated notice") } else { count("skipped") }
    case .removeDownload(let book): try removeDownload(of: book)
    case .hold(let point) where app.sync.gates.values.allSatisfy { $0.isHeld == false }:
      app.sync.gates[point]?.hold()
    case .release: release()
    default: count("skipped")
    }
  }

  private func release() {
    for gate in app.sync.gates.values { gate.release() }
    heardWhileHeld = 0
    hasSoughtWhileHeld = false
  }

  private func play(_ book: SimulatedBook) {
    reached(book == loaded ? "play again" : "play another")
    noteReportsDropped()
    asked = book
    intent = .playing
    openPlays += 1
    Task {
      await app.model.start(itemID: book.itemID, episodeID: nil, fromStart: false)
      openPlays -= 1
    }
  }

  private func noteReportsDropped() {
    guard app.sync.heldAt != nil, let book = loaded else { return }
    let handedOver = app.sync.handedOver[book.itemID, default: (0, 0)]
    let unrecorded = heard[book, default: 0] - handedOver.seconds
    let isBehind = abs(places[book, default: 0] - handedOver.place) >= 1
    let lost = max(0, unrecorded - droppedSeconds[book, default: 0])
    guard lost > 0.5 || isBehind else { return }
    count("queued reports dropped with the title")
    let distance = abs(places[book, default: 0] - handedOver.place)
    droppedSeconds[book, default: 0] += min(lost, Self.longestHold)
    if isBehind, hasSoughtWhileHeld || distance <= Self.longestHold {
      olderPlaces[book] = (handedOver.place, hasSoughtWhileHeld)
    }
  }

  /// Reports that arrive after all give their allowance back, so it cannot cover a later loss.
  private func withdrawUnusedAllowances() {
    for (book, allowed) in droppedSeconds {
      let missing = heard[book, default: 0] - app.sync.handedOver[book.itemID, default: (0, 0)].seconds
      droppedSeconds[book] = min(allowed, max(0, missing))
    }
  }

  private func listen(_ seconds: Double) async throws {
    reached("listen")
    var left = seconds
    while left > 0, let book = loaded, app.engine.isAudible, app.engine.place < SimulatedBook.lastPlace {
      let engine = app.engine
      let isHeld = app.sync.heldAt != nil
      let step = min(10, left, engine.trackDuration - engine.offset, SimulatedBook.lastPlace - engine.place)
      phone.clock.advance(by: step)
      let isLast = engine.offset + step >= engine.trackDuration
      if isLast { reached("track boundary") }
      heard[book, default: 0] += engine.advance(by: step)
      places[book, default: 0] += step
      left -= step
      // The title being replaced plays on until the start it waits for goes ahead.
      if openPlays > 0 || openRemoval == book { noteReportsDropped() }
      try await settle()
      try check()
      if isHeld { heardWhileHeld += step }
      if heardWhileHeld >= Self.longestHold {
        count("the longest hold ran out")
        release()
        try await settle()
      }
    }
  }

  /// A stall ends playback unless a finished download is about to take over. Otherwise it is left
  /// long enough that a download finishing later must not bring the sound back.
  private func stall() async throws {
    reached(app.engine.isReady ? "stall" : "stall in a seek or load")
    if app.engine.isReady { app.engine.runDry() }
    try await settle()
    let isSwitchComing = try loaded.map { try app.isDownloaded($0) } ?? false
    app.stallDeadline.expire()
    if isSwitchComing == false {
      intent = .paused
      try await settle()
      phone.clock.advance(by: 10)
    }
  }

  private func finishDownload(of book: SimulatedBook) async throws {
    guard try app.rows(of: book).isEmpty, openRemoval == nil else { return count("skipped") }
    reached(book == loaded ? "download finished" : "other download finished")
    try await app.downloads.requestDownload(itemID: book.itemID)
    try await wait("the transfers to start") { try app.rows(of: book).allSatisfy { $0.state == .downloading } }
    for row in try app.rows(of: book) {
      let file = phone.fixture.scope.directoryURL.appendingPathComponent(UUID().uuidString)
      try Data(repeating: 0x42, count: Int(row.expectedBytes)).write(to: file)
      app.transfers.pushEvent(
        .finished(
          identity: .abs(rowID: row.id!), temporaryFileURL: file,
          response: BackgroundTransferResponse(
            httpStatusCode: 200, mimeType: row.expectedMimeType, contentLength: row.expectedBytes)))
    }
    try await wait("the download to complete") { try app.isDownloaded(book) }
  }

  private func removeDownload(of book: SimulatedBook) throws {
    guard try app.rows(of: book).isEmpty == false, openRemoval == nil else { return count("skipped") }
    reached(book == loaded ? "removal" : "other removal")
    let isMovingToTheFiles = app.sync.heldAt != nil || app.model.promotion.preparedCopy != nil
    let mustPlayOn = book == loaded && app.model.isStreamingSource && !isMovingToTheFiles && openPlays == 0
    if book == loaded, mustPlayOn == false { noteReportsDropped() }
    openRemoval = book
    Task {
      try? await app.downloads.purgeItemDownload(itemID: book.itemID, source: .itemDetail)
      finishedRemovals.append((book, mustPlayOn))
      openRemoval = nil
    }
  }

  // MARK: - Waiting

  /// Waits until everything set going has come back, except what a gate holds.
  private func settle() async throws {
    var thrown: (any Error)?
    var busyPolls = 0
    let outcome = await awaitQuiescence("the simulated app", stableFor: 5, timeout: 10, recordingIssue: false) {
      do {
        if try self.isQuiet() { return "quiet" }
      } catch { thrown = error }
      busyPolls += 1
      return thrown == nil ? "busy \(busyPolls)" : "failed"
    }
    if let thrown { throw thrown }
    try require(
      outcome.isObserved, .simulatorIsSound,
      "never settled: work idle \(app.work.isIdle), tail \(isTailFinished), plays \(openPlays), "
        + "removal \(openRemoval.map(\.itemID) ?? "none"), heard \(heard), dropped \(droppedSeconds), "
        + "recorded \(app.sync.secondsRecorded), at \(snapshot)")
  }

  private func holds(within seconds: Double, _ condition: () async throws -> Bool) async throws -> Bool {
    var thrown: (any Error)?
    let outcome = await awaitCondition("the simulated app", timeout: seconds, recordingIssue: false) {
      do { return try await condition() } catch {
        thrown = error
        return true
      }
    }
    if let thrown { throw thrown }
    return outcome.isObserved
  }

  private func isQuiet() throws -> Bool {
    watchTail()
    guard app.work.isIdle else { return false }
    guard
      try SimulatedBook.allCases.allSatisfy({
        app.reading.hasReported(completed: try app.isDownloaded($0), for: $0.itemID)
      })
    else { return false }
    if app.sync.heldAt != nil { return true }
    // The app hands its reports over one at a time, after the player has moved on.
    let isRecorded = SimulatedBook.allCases.allSatisfy {
      heard[$0, default: 0] - droppedSeconds[$0, default: 0] - app.sync.secondsRecorded[$0.itemID, default: 0] < 0.5
    }
    return isTailFinished && openPlays == 0 && openRemoval == nil && isRecorded && isPlaceHandedOver
  }

  /// A move is reported with no listening, so the seconds alone do not show that it has gone.
  private var isPlaceHandedOver: Bool {
    guard let book = loaded, app.model.loadedPlaybackGeneration == app.model.playbackGeneration,
      let place = app.sync.handedOver[book.itemID]?.place
    else { return true }
    return abs(place - app.player.state.globalPosition) < 1
  }

  private func watchTail() {
    guard let tail = app.model.startOperationTail, tail != watchedTail else { return }
    watchedTail = tail
    isTailFinished = false
    Task {
      await tail.value
      if watchedTail == tail { isTailFinished = true }
    }
  }

  private func wait(_ what: String, until condition: () throws -> Bool) async throws {
    try require(try await holds(within: 20) { try condition() }, .simulatorIsSound, "gave up on \(what)")
  }

  // MARK: - Rules

  private var isSettled: Bool { app.sync.heldAt == nil && openPlays == 0 && openRemoval == nil }

  private func require(_ holds: Bool, _ rule: PromotionRule, _ detail: @autoclosure () -> String) throws {
    if holds == false { throw PromotionFailure(rule: rule, detail: detail()) }
  }

  private func check() throws {
    withdrawUnusedAllowances()
    try noteFinishedRemovals()
    let commands = app.engine.commands.dropFirst(commandsSeen)
    commandsSeen = app.engine.commands.count
    if commands.contains(where: { if case .load(true, _) = $0 { true } else { false } }) { count("file opened") }
    try require(intent != .paused || commands.contains(.play) == false, .aPauseIsNeverUndone, "\(commands)")
    try require(
      app.engine.missingFiles.isEmpty, .noDeletedFileIsOpened, "\(app.engine.missingFiles.count) opened")
    guard isSettled else { return }
    try require(loaded == asked, .theChosenTitlePlays, "asked for \(asked?.itemID ?? "nothing")")
    guard let book = loaded else { return }
    try checkPlace(of: book)
    try checkSource(of: book)
  }

  /// A removal closes the title it takes the files of; one that only streams plays on.
  private func noteFinishedRemovals() throws {
    for (book, _) in finishedRemovals {
      try require(try app.rows(of: book).isEmpty, .aRemovedDownloadIsGone, "\(book.itemID) is still listed")
    }
    for (book, mustPlayOn) in finishedRemovals where asked == book && loaded == nil && openPlays == 0 {
      try require(mustPlayOn == false, .aStreamSurvivesARemoval, "closed")
      count("closed by removal")
      asked = nil
      intent = .paused
    }
    finishedRemovals = []
  }

  private func checkPlace(of book: SimulatedBook) throws {
    let shown = app.player.state.globalPosition
    if let older = olderPlaces.removeValue(forKey: book), abs(shown - older.place) < 1 {
      count(older.isBeforeAMove ? "opened where it was before a move" : "opened at an older place")
      if older.isBeforeAMove == false {
        result.losses.append((0, abs(places[book, default: 0] - older.place)))
      }
      places[book] = older.place
    }
    let expected = places[book, default: 0]
    try require(
      abs(app.engine.place - expected) < 1 && abs(shown - expected) < 1, .thePlaceIsKept,
      "engine at \(app.engine.place), player at \(shown), listener at \(expected)")
  }

  private func checkSource(of book: SimulatedBook) throws {
    let phase = app.model.phase
    guard phase != .seeking, phase != .preparing else { return }
    if app.model.isStreamingSource, try app.isDownloaded(book) {
      throw PromotionFailure(rule: .aFinishedDownloadIsSwitchedTo, detail: "still streaming, \(phase)")
    }
    if let url = app.engine.url, url.isFileURL {
      try require(
        FileManager.default.fileExists(atPath: url.path), .noDeletedFileIsOpened, "playing a removed file")
    }
    if intent == .playing, app.engine.isReady {
      try require(app.engine.isAudible, .playbackGoesOn, "silent, \(phase)")
    }
  }

  // MARK: - The end

  private func finish() async throws {
    release()
    try await settle()
    // Nothing is judged while a title is still opening or moving, so let each one arrive.
    for _ in 0..<5 where app.engine.url != nil && app.engine.isReady == false {
      try await perform(.audioReady)
      try await settle()
    }
    try check()
    if app.model.loadedItemID != nil {
      intent = .paused
      await app.model.stop()
    }
    try await sendEverything()
    for book in SimulatedBook.allCases {
      try require(
        isCountedOnce(book), .listeningIsCountedOnce,
        "\(book.itemID) heard \(heard[book, default: 0]), sent \(phone.server.secondsListened(to: book.itemID)), "
          + "dropped \(droppedSeconds[book, default: 0])")
    }
    result.losses += droppedSeconds.values.map { ($0, 0) }
    for book in SimulatedBook.allCases { try await openOffline(book) }
  }

  /// An upload the app began by itself may still be starting when a drain returns.
  private func sendEverything() async throws {
    _ = try await holds(within: 1) {
      try await self.settle()
      await self.app.drainer.drainOutbox(now: self.phone.clock.now())
      await self.app.drainer.drainLocalSessionUploads(now: self.phone.clock.now())
      return SimulatedBook.allCases.allSatisfy(self.isCountedOnce)
    }
  }

  private func isCountedOnce(_ book: SimulatedBook) -> Bool {
    let sent = phone.server.secondsListened(to: book.itemID)
    let expected = heard[book, default: 0]
    return sent < expected + 0.5 && sent > expected - droppedSeconds[book, default: 0] - 0.5
  }

  private func openOffline(_ book: SimulatedBook) async throws {
    app.close()
    phone.server.isUp = false
    app = try SimulatedListeningApp(phone)
    heard = [:]
    watchedTail = nil
    isTailFinished = true
    openPlays = 1
    Task {
      await app.model.start(itemID: book.itemID, episodeID: nil, fromStart: false)
      openPlays -= 1
    }
    try await settle()
    try require(app.engine.missingFiles.isEmpty, .noDeletedFileIsOpened, "opened offline")
    guard try app.isDownloaded(book) else {
      return try require(app.model.loadedItemID == nil, .aDownloadPlaysOffline, "\(book.itemID) loaded with no files")
    }
    count("opened offline")
    try require(app.engine.isPlayingFile, .aDownloadPlaysOffline, "\(book.itemID) did not open")
    try checkPlace(of: book)
  }
}
