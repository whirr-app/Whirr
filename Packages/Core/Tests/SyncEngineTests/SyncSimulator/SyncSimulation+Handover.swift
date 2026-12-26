import Foundation
import WatchPlayback
import WatchProtocol

/// Play on either side of the link, and the messages that follow from it.
extension SyncSimulation {
  func apply(_ event: SimulatedLinkEvent) async throws {
    switch event {
    case .next(let fate): link?.fates.append(fate)
    case .apart: link?.isApart = true
    case .together:
      link?.isApart = false
      // `WatchOfflineSyncController.peerDidReconnect`.
      await watch?.upload()
      try await observe()
    }
  }

  // MARK: - Play

  /// `PlaybackModel.start` behind `WatchCompanionRuntime.authorizePhoneStart`, or a plain resume.
  func playOnPhone(_ book: SimulatedBook) async throws {
    let phone = devices[0]
    guard phone.player.isPlaying == false || phone.book != book else { return }
    let isResume = phone.player.isLoaded && phone.book == book && phone.player.startsAfresh == false
    // A resume carries on at once, and only tells the Watch to pause.
    let before = try await handoverStart(of: book, on: .phone, waitsForPlace: isResume == false)
    if isResume {
      await phone.play()
    } else {
      let place = try await placeForPhoneStart(of: book)
      await phone.switchTo(book, at: place)
    }
    let started = phone.player.isPlaying && phone.book == book ? phone.player.position : nil
    if started != nil { link?.played[.phone] = clock.now() }
    try await observe()
    if started != nil { try await tellWatchToPause(for: book) }
    try await check(before, started: started, isOtherPlaying: watch?.isPlaying == true)
    try await runLink()
  }

  /// The Watch's Play button on a title: a resume when it is loaded and paused, else a start.
  func playOnWatch(_ book: SimulatedBook) async throws {
    guard let watch, watch.player?.book != book || watch.isPlaying == false else { return }
    let isResume = watch.machine.phase == .paused(book.onWatch)
    // A resume tells the phone to pause and takes the server's place, not the phone's answer.
    let before = try await handoverStart(of: book, on: .watch, waitsForPlace: isResume == false)
    if isResume {
      try await send(.resume(.ready, bookmark: nil))
    } else {
      try await send(.play(book.onWatch, .ready))
    }
    let started = watch.isPlaying && watch.player?.book == book ? watch.player?.position : nil
    if started != nil { link?.played[.watch] = clock.now() }
    try await observe()
    try await check(before, started: started, isOtherPlaying: devices[0].player.isPlaying)
    try await runLink()
  }

  func pause(_ watch: SimulatedWatch) async throws {
    if link != nil { try await send(.pause(.listener)) } else { try await watch.pause() }
  }

  func close(_ watch: SimulatedWatch) async throws {
    if link != nil { try await send(.stop(finished: false)) } else { try await watch.close() }
  }

  // MARK: - The Watch's machine

  func send(_ event: WatchPlaybackMachine.Event) async throws {
    guard let watch else { return }
    let effects = watch.machine.handle(event)
    for effect in effects { try await perform(effect, on: watch) }
  }

  private func perform(_ effect: WatchPlaybackMachine.Effect, on watch: SimulatedWatch) async throws {
    switch effect {
    case .pauseAudio: watch.silence()
    case .saveBookmark(let atStart): watch.saveBookmark(atStart: atStart)
    case .closeRow(let ending, let finished, let uploadAfter):
      if try await watch.closeRow(ending: ending, finished: finished), uploadAfter { await watch.upload() }
    case .stopAudio: watch.unload()
    case .publishPlaying(let isPlaying): try publishPlayingReport(isPlaying)
    case .requestUpload: await watch.upload()
    case .askPeer(let selection, let attempt):
      try await send(.peerAnswered(attempt, position: try await askPhoneToPause(starting: selection)))
    case .tellPeer(let selection): try await tellPhoneToPause(for: selection)
    case .prepare(let selection, let handoff, let attempt):
      guard let book = title(selection) else { return }
      try await watch.prepare(book, handoff: handoff)
      try await send(.prepared(attempt))
    case .catchUp(_, let attempt):
      try await watch.catchUp()
      try await send(.caughtUp(attempt))
    case .reopenRow(let attempt):
      try await watch.reopenRow()
      try await send(.reopened(attempt))
    case .playAudio(let attempt):
      watch.startAudio()
      try await send(.audioStarted(attempt))
    case .startListening: watch.noteListening()
    case .seekAudio(let target, let attempt):
      watch.moveAudio(to: target)
      try await send(.seekFinished(attempt))
    case .recordSeek:
      try await watch.recordSeek()
      if case .paused = watch.machine.phase { try publishPlayingReport(false) }
    case .recordTick: try await watch.recordTick()
    case .stopTicker, .startTicker, .checkpoint, .clearMessage, .show, .renew, .sendToPhone, .growRow: break
    }
  }

  private func title(_ selection: WatchSelection) -> SimulatedBook? {
    [1, 2].compactMap { title($0) }.first { $0.onWatch == selection }
  }

  // MARK: - Asking

  /// Both questions go out together, so either can reach the Watch first. Its place now beats the place it
  /// had saved.
  private func placeForPhoneStart(of book: SimulatedBook) async throws -> Double? {
    link?.phoneStarts += 1
    let isEven = link?.phoneStarts.isMultiple(of: 2) == true
    let saved = isEven ? try await pendingPlace(of: book) : nil
    let now = try await askWatchToPause(starting: book)
    let place = try await isEven ? saved : pendingPlace(of: book)
    // What the Watch published while it answered can arrive before the phone has loaded the title.
    if isEven { try await deliverReports() }
    if let told = now ?? place { return told }
    return devices[0].downloaded.contains(book.number) ? try placeLeftOnWatch(in: book) : nil
  }

  /// `WatchPhoneHandoffAsker.placeLeftOnWatch`, for a start that has no server to ask.
  func placeLeftOnWatch(in book: SimulatedBook) throws -> Double? {
    guard let report = link?.playingReport, report.accountStamp == watch?.stamp,
      report.selection == (try book.onWire()), let position = report.positionSeconds,
      let listenedAt = report.lastListenedAt
    else { return nil }
    guard let stored = devices[0].storedListen(of: book) else { return position }
    guard !stored.isFinished, stored.position > 0, listenedAt > (stored.changedAt ?? .distantPast) else { return nil }
    return position
  }

  private var isWatchAwake: Bool { link?.isWatchAwake(isPlaying: watch?.isPlaying == true, at: clock.now()) == true }

  /// `WatchPhoneHandoffAsker.positionForStart`.
  private func askWatchToPause(starting book: SimulatedBook) async throws -> Double? {
    guard let request = try phoneRequest(for: book) else { return nil }
    let selection = try book.onWire()
    let isSameTitle = link?.playingReport?.selection == selection
    let reply = try await deliver(request, to: .watch, waits: isSameTitle)
    guard isSameTitle, let reply, reply.handoffID == request.handoffID, let position = reply.position(for: selection),
      let listenedAt = reply.lastListenedAt,
      listenedAt > (devices[0].storedListen(of: book)?.changedAt ?? .distantPast)
    else { return nil }
    return position
  }

  /// `askOnResume`, which every phone that starts to play reaches.
  private func tellWatchToPause(for book: SimulatedBook) async throws {
    if let asked = link?.lastAskedAt, clock.now().timeIntervalSince(asked) < SimulatedCompanionLink.repeatWindow {
      return
    }
    guard let request = try phoneRequest(for: book) else { return }
    _ = try await deliver(request, to: .watch, waits: false)
    try await observe()
  }

  /// Nil unless the Watch reports playing.
  private func phoneRequest(for book: SimulatedBook) throws -> WatchHandoffRequest? {
    guard let stamp = watch?.stamp, let report = link?.playingReport, report.isPlaying(for: stamp, at: clock.now())
    else { return nil }
    link?.lastAskedAt = clock.now()
    return try WatchHandoffRequest(accountStamp: stamp, selection: book.onWire(), issuedAt: clock.now())
  }

  /// `WatchPendingProgressStartGate.position`.
  private func pendingPlace(of book: SimulatedBook) async throws -> Double? {
    let phone = devices[0]
    let isActive = phone.player.isLoaded && phone.book == book && phone.player.startsAfresh == false
    guard let watch, isActive == false, let held = link?.pendingReport,
      held.entry(itemID: book.libraryItemID, episodeID: book.episodeID) != nil
    else { return nil }
    if link?.isApart == false, isWatchAwake {
      let fate = link?.takeFate()
      if fate == nil || fate == .answeredLate { await watch.upload() }
      if fate == nil {
        let reply = try await nextPendingReport(from: watch)
        link?.pendingReport = reply
        try await observe()
        // No entry means that the server now has what the Watch heard.
        guard reply.entry(itemID: book.libraryItemID, episodeID: book.episodeID) != nil else { return nil }
      } else {
        try await advance(SimulatedCompanionLink.pendingProgressWait)
      }
    }
    let stored = phone.storedListen(of: book)
    return link?.pendingReport?.startPosition(
      itemID: book.libraryItemID, episodeID: book.episodeID, sharedPosition: stored?.position,
      sharedUpdatedAt: stored?.changedAt, now: clock.now())
  }

  /// `askPhoneToPause`.
  private func askPhoneToPause(starting selection: WatchSelection) async throws -> Double? {
    guard let request = try watchRequest(for: selection) else { return nil }
    let isSameTitle = link?.phoneSnapshot?.book?.onWatch == selection
    let reply = try await deliver(request, to: .phone, waits: isSameTitle)
    guard isSameTitle, let reply, reply.handoffID == request.handoffID, reply.lastListenedAt != nil else { return nil }
    return reply.position(for: request.selection)
  }

  private func tellPhoneToPause(for selection: WatchSelection) async throws {
    guard let request = try watchRequest(for: selection) else { return }
    _ = try await deliver(request, to: .phone, waits: false)
  }

  /// Nil unless the phone reports playing.
  private func watchRequest(for selection: WatchSelection) throws -> WatchHandoffRequest? {
    guard let watch, link?.phoneSnapshot?.isPlaying(at: clock.now()) == true else { return nil }
    return try WatchHandoffRequest(
      accountStamp: watch.stamp, selection: WatchABSSelection(selection: selection), issuedAt: clock.now())
  }

  // MARK: - Delivering

  /// Nil when the asker has no answer in time. `waits` is false for a request whose answer nobody reads.
  private func deliver(
    _ request: WatchHandoffRequest, to side: SimulatedCompanionLink.Side, waits: Bool
  ) async throws -> WatchHandoffReply? {
    guard link?.isApart == false, side == .phone || isWatchAwake else { return nil }
    let fate = link?.takeFate()
    if fate == nil { return try await answer(request, from: side) }
    if fate == .answeredLate { _ = try await answer(request, from: side) }
    if case .delayed(let seconds) = fate {
      link?.delayed.append(.init(request: request, to: side, due: clock.now().addingTimeInterval(Double(seconds))))
    }
    if waits { try await advance(SimulatedCompanionLink.sameTitleWait) }
    return nil
  }

  private func answer(
    _ request: WatchHandoffRequest, from side: SimulatedCompanionLink.Side
  ) async throws -> WatchHandoffReply {
    let wasPlaying = side == .phone ? devices[0].player.isPlaying : watch?.isPlaying == true
    let reply = side == .phone ? try await phoneAnswers(request) : try await watchAnswers(request)
    result.trace.append("    the \(side) answers \(reply.status) at \(reply.positionSeconds ?? -1)")
    let age = clock.now().timeIntervalSince(request.issuedAt)
    if wasPlaying, reply.status != .rejected, age >= WatchProtocolVersion.commandAdmissionWindow {
      throw SimulationFailure(
        rule: .nothingStopsByItself, detail: "the \(side) was stopped by a request \(Int(age)) s old")
    }
    if wasPlaying, reply.status != .rejected, let played = link?.played[side], request.issuedAt < played {
      // The listener pressed Play here after pressing it there, and the older request still stopped it.
      result.exemptions[.nothingStopsByItself, default: 0] += 1
      result.trace.append("    the \(side) was stopped by a request older than its own Play")
    }
    // The Watch replies first and then uploads, whether or not it was playing.
    if side == .watch { await watch?.upload() }
    try await observe()
    return reply
  }

  /// `answerHandoff`.
  private func watchAnswers(_ request: WatchHandoffRequest) async throws -> WatchHandoffReply {
    guard let watch,
      let admission = link?.watchResponder.admit(
        request, authenticatedAccountStamp: watch.stamp, now: clock.now())
    else { return .idle(request) }
    switch admission {
    case .reject(let reply): return reply
    case .pause: try await send(.pause(.peer))
    case .report: break
    }
    guard let state = watch.handoffState() else { return .idle(request) }
    return try .paused(
      request, selection: state.book.onWire(), position: state.position, lastListenedAt: state.listenedAt)
  }

  /// `WatchPhoneHandoffEndpoint.admit`.
  private func phoneAnswers(_ request: WatchHandoffRequest) async throws -> WatchHandoffReply {
    let phone = devices[0]
    guard
      let admission = link?.phoneResponder.admit(
        request, authenticatedAccountStamp: watch?.stamp, now: clock.now())
    else { return .idle(request) }
    switch admission {
    case .reject(let reply): return reply
    case .report:
      guard phone.player.isLoaded else { return .idle(request) }
      return try .paused(
        request, selection: phone.book.onWire(), position: phone.player.position,
        lastListenedAt: phone.player.isPlaying ? clock.now() : nil)
    case .pause:
      guard let state = await phone.pauseForPeer() else { return .idle(request) }
      let reply = try WatchHandoffReply.paused(
        request, selection: state.book.onWire(), position: state.position,
        lastListenedAt: state.wasPlaying ? clock.now() : nil)
      await phone.flushForPeer()
      return reply
    }
  }

  // MARK: - Reports

  /// Everything the two say to each other without being asked, after each step.
  func runLink() async throws {
    guard link != nil, let watch else { return }
    if watch.hasReachedEnd {
      try await send(.audioEnded)
      try await observe()
    }
    if watch.isPlaying, WatchPlayingReport.refreshDue(lastPublished: link?.playingReportedAt, now: clock.now()) {
      try publishPlayingReport(true)
    }
    publishSnapshot()
    let due = link?.delayed.filter { $0.due <= clock.now() } ?? []
    link?.delayed.removeAll { $0.due <= clock.now() }
    for message in due { _ = try await answer(message.request, from: message.to) }
    if watch.uploadRuns != link?.uploadsReported {
      link?.uploadsReported = watch.uploadRuns
      let report = try await nextPendingReport(from: watch)
      link?.sentPendingReport = report
    }
    try await deliverReports()
  }

  private func nextPendingReport(from watch: SimulatedWatch) async throws -> WatchPendingProgressReport {
    link?.reportSequence += 1
    return try await watch.pendingReport(
      sequence: link?.reportSequence ?? 0, titles: [1, 2].compactMap { title($0) })
  }

  func publishPlayingReport(_ isPlaying: Bool) throws {
    guard let watch else { return }
    let left = isPlaying ? nil : watch.placeLeft()
    let selection =
      try left?.book.onWire() ?? watch.machine.phase.selection.map { try WatchABSSelection(selection: $0) }
    link?.sentPlayingReport = try WatchPlayingReport(
      accountStamp: watch.stamp, selection: selection, playing: isPlaying && selection != nil, observedAt: clock.now(),
      positionSeconds: left?.position, lastListenedAt: left?.listenedAt)
    link?.playingReportedAt = isPlaying ? clock.now() : nil
  }

  private func publishSnapshot() {
    let phone = devices[0]
    let now = SimulatedCompanionLink.PhoneSnapshot(
      book: phone.player.isLoaded ? phone.book : nil, isPlaying: phone.player.isPlaying, observedAt: clock.now())
    if let last = link?.lastSnapshot, last.book == now.book, last.isPlaying == now.isPlaying,
      now.isPlaying == false
        || now.observedAt.timeIntervalSince(last.observedAt) < SimulatedCompanionLink.snapshotInterval
    {
      return
    }
    link?.lastSnapshot = now
    link?.sentSnapshot = now
  }

  private func deliverReports() async throws {
    guard link?.isApart == false else { return }
    if let snapshot = link?.sentSnapshot {
      link?.phoneSnapshot = snapshot
      link?.sentSnapshot = nil
    }
    if let pending = link?.sentPendingReport {
      link?.sentPendingReport = nil
      if pending.sequence > link?.pendingReport?.sequence ?? 0 { link?.pendingReport = pending }
    }
    if let playing = link?.sentPlayingReport {
      link?.sentPlayingReport = nil
      link?.playingReport = playing
      try await noteTakeover(playing)
    }
  }

  /// `noteTakeover` and `CompanionPlaybackHandoff.peerTookOver`.
  private func noteTakeover(_ report: WatchPlayingReport) async throws {
    let phone = devices[0]
    guard phone.player.isLoaded, phone.player.isPlaying == false, phone.player.startsAfresh == false,
      report.selection == (try phone.book.onWire())
    else { return }
    let stored = phone.storedListen(of: phone.book)
    let isNewer = (report.lastListenedAt ?? report.observedAt) > (stored?.changedAt ?? .distantPast)
    let isAlreadyStored =
      report.positionSeconds.flatMap { place in stored.map { abs($0.position - place) <= 1 } } ?? false
    guard isNewer || isAlreadyStored else { return }
    phone.player.startsAfresh = true
    await phone.flushForPeer()
    result.trace.append("    the phone knows that the Watch has \(phone.book.id)")
    try await observe()
  }
}
