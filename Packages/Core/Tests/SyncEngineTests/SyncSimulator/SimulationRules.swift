import Foundation

/// Sync rules and the checks that make a run worth
/// believing.
enum SimulationRule: String, Sendable, CaseIterable {
  case devicesAgree = "SIM-R1"
  case positionsAreReal = "SIM-R2"
  case oldPlacesStayGone = "SIM-R3"
  case neverCountedTwice = "SIM-R4"
  case neverLost = "SIM-R5"
  case noSilentJump = "SIM-R6"
  case resetsStick = "SIM-R7"
  case openingIsNotListening = "SIM-R8"
  case nothingStuck = "SIM-R9"
  case settlingIsFinal = "SIM-R10"
  case listeningAfterResetSurvives = "SIM-R11"
  case playStartsWhereShown = "SIM-R12"
  case playingKeepsSyncing = "SIM-R13"
  /// Reading never moves the listening place, and listening never moves the reading place.
  case placesAreIndependent = "SIM-R14"
  case askingPausesTheOther = "HND-R1"
  case startsWhereTheOtherWas = "HND-R2"
  case nothingStopsByItself = "HND-R3"
  case startsWhereLastHeard = "HND-R5"
  /// Counted, never failed: the phone starts a downloaded title, or carries on one it has open, at its own
  /// older place, and the Watch's last report could not have told it better. The Watch has played another
  /// title since or was killed, or the phone's row is at the beginning or finished, which has no date.
  case reportSaysNothing = "HND-report"
  /// Syncing never reached a round that changed nothing.
  case settles = "settles"
  /// The simulator itself is wrong: a request the fake cannot answer, or a time no device could
  /// have read from the simulated clock.
  case simulatorIsSound = "simulator"
}

struct SimulationFailure: Error, Sendable, Equatable {
  let rule: SimulationRule
  let detail: String
  /// Which place it is about, so shrinking one failure does not end at another.
  var isReading = false
}

/// The server as the rules see it.
struct SimulatedServerState: Sendable, Equatable {
  var rowID: String?
  var position: Double = 0
  var readingPosition: Double = 0
  var isFinished = false
  var updatedAt: Int64 = 0
  var totalListened: Double = 0

  func position(in medium: SimulatedMedium) -> Double { medium == .reading ? readingPosition : position }
}

/// A book's row removed from the server, and the client whose DELETE did it.
struct SimulatedDeletion: Sendable {
  let rowID: String
  let by: Int?
  var wasFinished = false
}

/// One book after one step, on the server and then on each device in order.
struct SimulationSample: Sendable, Equatable {
  var server = SimulatedServerState()
  var devices: [SimulatedDeviceState] = []
}

/// What people did with one book and what the rules make of its place in one medium. It never works
/// out which write should have won: only what they would notice.
struct SimulationLedger {
  static let tolerance = 1.0

  let book: SimulatedBook
  let medium: SimulatedMedium
  /// In both media.
  private(set) var moves: [SimulatedMove] = []
  private struct Gap: Equatable {
    let shown: Double
    let isFinished: Bool
    let serverTime: Int64
  }

  private(set) var exemptions: [SimulationRule: Int] = [:]
  private var sample: SimulationSample
  /// The last place everyone agreed on, and how many moves came before it.
  private var agreed: (position: Double, moveCount: Int) = (0, 0)
  /// Where a killed device's database says its listener was, once the kill lost the last ticks.
  private var committedPlace: Double?
  private(set) var hasResolvedSinceAgreement = false
  /// Close paths of sessions nobody listened in.
  private var onlyOpened: Set<String> = []
  private var wasUnfinishedSinceAgreement = false
  /// An explicit "mark finished" was still unsent when its listener moved on. It overrides on
  /// arrival (API rule 11).
  private var hasLateFinish = false
  /// Devices that never pulled a row another client reset. Only their own copy may outlive it.
  private var neverPulled: Set<Int> = []
  /// Devices that missed a row someone removed by resetting the other place. It took the finished mark
  /// too, and that is all it excuses.
  private var missedFinishReset: Set<Int> = []
  /// Devices that sent the server what it already had, and the row's time then. Each takes what it sent
  /// to be newer, so it misses what was already there until the row changes again.
  private var unchangedSaves: [Int: Int64] = [:]
  /// The last page the server took from each device, and how many moves came before it.
  private var takenPages: [Int: (place: Double, moveCount: Int)] = [:]
  /// What an excused device and the server showed. It stays excused only while neither changes.
  private var knownGaps: [Int: Gap] = [:]
  /// A device still had something unsent when another client's reset landed (SPEC §4).
  private var resetMetUnsent = false
  /// The last client whose reset removed a finished row, and how many moves came before that.
  private var wipedFinish: (by: Int?, moveCount: Int)?
  /// Index into `moves` of the last reset that must stick, when nothing excuses it.
  private var bindingReset: Int?
  private var resets: [Int?: Int] = [:]
  private var deletions: [Int?: Int] = [:]

  init(book: SimulatedBook, medium: SimulatedMedium, sample: SimulationSample) {
    self.book = book
    self.medium = medium
    self.sample = sample
  }

  private var allSinceAgreement: ArraySlice<SimulatedMove> { moves[agreed.moveCount...] }
  private var sinceAgreement: [SimulatedMove] { allSinceAgreement.filter(isPlace) }

  /// Whether it changed this medium's place. The reader's finish changes neither, and nor does one of
  /// an episode whose length is unknown.
  private func isPlace(_ move: SimulatedMove) -> Bool {
    move.medium == medium && move.kind != .finishInPlace && (move.medium == .listening || move.kind != .finish)
  }

  /// Whether it can have made this medium's place look out of date. A finish the server has lost did not.
  private func isOtherUse(_ move: SimulatedMove) -> Bool {
    isPlace(move) == false && (move.kind != .finishInPlace || sample.server.isFinished)
  }

  mutating func excuse(_ rule: SimulationRule) {
    exemptions[rule, default: 0] += 1
  }

  // MARK: - After each step

  /// - Parameters:
  ///   - moves: what listeners did with this book in this step.
  ///   - deleted: its rows removed in this step, and the client whose DELETE did it.
  ///   - unchangedBy: devices that sent this book's row a page or finish it already had, and its time then.
  ///   - pagesTaken: the page of this book the server took from each device in this step.
  mutating func record(
    moves newMoves: [SimulatedMove], deleted: [SimulatedDeletion], unchangedBy: [Int: Int64] = [:],
    pagesTaken: [Int: Double] = [:], after next: SimulationSample, resolved: Int?
  ) throws {
    let before = sample
    sample = next
    unchangedSaves.merge(unchangedBy) { $1 }
    if before.server.isFinished, next.server.isFinished == false { wasUnfinishedSinceAgreement = true }
    for move in newMoves {
      moves.append(move)
      if move.kind == .reset { resets[move.device, default: 0] += 1 }
      guard isPlace(move) else { continue }
      if move.kind != .finish, before.devices.contains(where: { $0.queued.contains(where: \.isExplicitFinish) }) {
        hasLateFinish = true
      }
      committedPlace = nil
      guard move.kind == .reset else {
        if move.kind != .resolve { bindingReset = nil }
        continue
      }
      let othersHaveUnsent = before.devices.enumerated().contains {
        $0.offset != move.device && $0.element.hasUnsent(in: medium)
      }
      bindingReset = othersHaveUnsent ? nil : moves.count - 1
    }
    for (device, place) in pagesTaken { takenPages[device] = (place, moves.count) }
    if resolved != nil { hasResolvedSinceAgreement = true }
    noteDeletions(deleted, before: before)
    try checkDeletions()
    try checkJumps(from: before, moves: newMoves, resolved: resolved)
  }

  mutating func recordKill(of device: Int, savedPosition: Double) {
    guard let last = moves.last(where: isPlace), last.device == device else { return }
    committedPlace = savedPosition
  }

  private mutating func noteDeletions(_ deleted: [SimulatedDeletion], before: SimulationSample) {
    for deletion in deleted {
      deletions[deletion.by, default: 0] += 1
      if deletion.wasFinished { wipedFinish = (deletion.by, moves.count) }
      if allSinceAgreement.contains(where: { $0.kind == .reset && $0.device == deletion.by }) {
        missedFinishReset.formUnion(
          before.devices.indices.filter {
            $0 != deletion.by && before.devices[$0].serverProgressID != deletion.rowID
          })
      }
      // Resetting one place deletes the row and puts the other back, so it excuses nothing about that one.
      guard sinceAgreement.contains(where: { $0.kind == .reset && $0.device == deletion.by }) else { continue }
      for (index, device) in before.devices.enumerated() where index != deletion.by {
        if device.asksBeforeStarting == false, device.serverProgressID != deletion.rowID { neverPulled.insert(index) }
        if device.hasUnsent(in: medium) { resetMetUnsent = true }
      }
    }
  }

  private func checkDeletions() throws {
    for (device, count) in deletions where count > resets[device, default: 0] {
      throw SimulationFailure(
        rule: .listeningAfterResetSurvives,
        detail: "\(Self.name(device)) reset \(resets[device, default: 0]) times and deleted \(count) rows")
    }
  }

  private func checkJumps(from before: SimulationSample, moves newMoves: [SimulatedMove], resolved: Int?) throws {
    for (index, (old, new)) in zip(before.devices, sample.devices).enumerated() {
      let (old, new) = (old.position(in: medium), new.position(in: medium))
      guard old > max(60, book.duration * 0.02), new <= 5, resolved != index else { continue }
      // A playing book is saved every 15 seconds, so its listener may have gone there some steps ago.
      let wentThere = (newMoves + [moves.last(where: isPlace)].compactMap { $0 }).contains {
        isPlace($0) && $0.device == index && $0.places.lowerBound <= 5 + Self.tolerance
      }
      let wasReset = sinceAgreement.contains { $0.kind == .reset }
      // Resetting either place replaces the row, so a 0 that someone else really went to is then followed.
      // The Watch cannot ask its wearer, as a phone does, so it follows any the server has.
      let watchFollowed =
        sample.devices[index].asksBeforeStarting && sample.server.rowID != nil
        && sample.server.position(in: medium) <= 5 + Self.tolerance
      // Play on a finished book starts it again, and until that is heard the Watch shows the start.
      let watchReplays = sample.devices[index].asksBeforeStarting && before.devices[index].isFinished
      let followed =
        watchFollowed || watchReplays
        || allSinceAgreement.contains { $0.kind == .reset }
          && moves.last(where: isPlace).map { $0.places.upperBound <= 5 + Self.tolerance } == true
      let finishedInPlace = newMoves.contains { $0.device == index && $0.kind == .finishInPlace }
      guard wentThere == false, wasReset == false, followed == false, finishedInPlace == false,
        wasUnfinishedSinceAgreement == false
      else { continue }
      throw SimulationFailure(
        rule: .noSilentJump, detail: "device \(index) went from \(old) to \(new) \(location)")
    }
  }

  func checkClosesOfOpenedSessions(_ requests: ArraySlice<SimulatedRequest>) throws {
    guard let close = requests.first(where: { onlyOpened.contains($0.path) && $0.writesProgress }) else { return }
    throw SimulationFailure(
      rule: .openingIsNotListening, detail: "device \(close.device) sent \(close.method) \(close.path) \(close.body)")
  }

  /// A device's requests while it was opened and closed with nothing left to send.
  mutating func checkOpenAndClose(
    device: Int, before: [SimulatedDeviceState], after: [SimulatedDeviceState], requests: [SimulatedRequest]
  ) throws {
    // A write may belong to whichever book had something to send. What is queued is known by book.
    if before.hasUnsent == false {
      if let write = requests.first(where: { $0.device == device && $0.writesProgress }) {
        throw SimulationFailure(
          rule: .openingIsNotListening, detail: "device \(device) sent \(write.method) \(write.path) \(write.body)")
      }
      // A close that failed is retried. That is no progress write, as long as it never carries one.
      onlyOpened.formUnion(requests.filter { $0.device == device && $0.route == .close }.map(\.path))
    }
    if Self.hasQueuedAnew(before: before, after: after)
      || zip(before, after).contains(where: { $0.hasUnsent == false && $1.unsentListening > 0.001 })
    {
      throw SimulationFailure(
        rule: .openingIsNotListening, detail: "device \(device) queued \(after.queued)")
    }
  }

  /// Whether a book that had nothing to send now has, other than the close of a session.
  private static func hasQueuedAnew(before: [SimulatedDeviceState], after: [SimulatedDeviceState]) -> Bool {
    zip(before, after).contains { old, new in
      old.hasUnsent == false && new.queued.contains { $0.kind != "sessionClose" }
    }
  }

  /// A paused player that says where it is again has not moved, so nothing is saved or queued, except
  /// the close of a stream that a download replaced. An open download can have listening of its own, so
  /// its place and that listening are checked even then.
  static func checkRestating(
    device: Int, before: [SimulatedDeviceState], after: [SimulatedDeviceState], requests: [SimulatedRequest]
  ) throws {
    let hasMoved = zip(before, after).contains { abs($0.position - $1.position) > tolerance }
    let hasListened = zip(before, after).contains { $1.unsentListening > $0.unsentListening + 0.001 }
    if before.hasUnsent == false, let write = requests.first(where: { $0.device == device && $0.writesProgress }) {
      throw SimulationFailure(
        rule: .openingIsNotListening,
        detail: "device \(device), paused, sent \(write.method) \(write.path) \(write.body)")
    }
    guard hasMoved || hasListened || hasQueuedAnew(before: before, after: after) else { return }
    let (old, new) = (before.map(\.position), after.map(\.position))
    throw SimulationFailure(
      rule: .openingIsNotListening,
      detail: "device \(device), paused, went from \(old) to \(new) with \(after.queued) queued")
  }

  // MARK: - Once settled

  mutating func checkSettled() throws {
    try checkRealPosition()
    try checkReset()
    let isHeld = sample.devices.contains(where: \.isHeld)
    let stillApart = try checkAgreement()
    guard isHeld == false else { return }
    try checkPlaces()
    agreed = (sample.server.position(in: medium), moves.count)
    committedPlace = nil
    hasResolvedSinceAgreement = false
    wasUnfinishedSinceAgreement = false
    hasLateFinish = false
    // Settling again gives an excused device no new evidence, so its excuse lasts until it agrees.
    neverPulled = stillApart
    missedFinishReset = []
    wipedFinish = nil
    resetMetUnsent = false
    bindingReset = nil
  }

  func checkQueues() throws {
    for (index, device) in sample.devices.enumerated() {
      guard let stuck = device.queued.first(where: { $0.state != .needsResolution }) else { continue }
      throw SimulationFailure(rule: .nothingStuck, detail: "device \(index) still has \(stuck)")
    }
  }

  private func checkRealPosition() throws {
    for (device, position) in places() where position > Self.tolerance {
      let name = device.map { "device \($0)" } ?? "the server"
      guard moves.contains(where: { isPlace($0) && Self.contains($0.places, position) }) == false else { continue }
      throw SimulationFailure(
        rule: .positionsAreReal, detail: "\(name) is at \(position) \(location), where nobody has been")
    }
  }

  private mutating func checkReset() throws {
    guard bindingReset != nil, hasResolvedSinceAgreement == false,
      sample.devices.contains(where: \.isHeld) == false
    else { return }
    for (device, position) in places() where position > Self.tolerance {
      if let device, neverPulled.contains(device) {
        excuse(.resetsStick)
        continue
      }
      let name = device.map { "device \($0)" } ?? "the server"
      throw SimulationFailure(
        rule: .resetsStick, detail: "\(name) is at \(position) \(location) after a reset nobody followed")
    }
  }

  /// Returns the devices that differ from the server with an excuse.
  private mutating func checkAgreement() throws -> Set<Int> {
    var excused: Set<Int> = []
    for (index, device) in sample.devices.enumerated() where device.isHeld == false {
      guard
        abs(device.position(in: medium) - sample.server.position(in: medium)) > Self.tolerance
          || device.isFinished != sample.server.isFinished
      else { continue }
      if resetMetUnsent || neverPulled.contains(index) {
        excuse(.devicesAgree)
        excused.insert(index)
        continue
      }
      // A reset waiting for its owner's answer has removed the row and not yet put the other place back.
      if sample.server.rowID == nil, sample.devices.contains(where: \.isHeld) {
        excuse(.devicesAgree)
        continue
      }
      let gap = Gap(
        shown: device.position(in: medium), isFinished: device.isFinished, serverTime: sample.server.updatedAt)
      if let rule = knownGaps[index] == gap ? .devicesAgree : excuseForDiffering(index, device) {
        excuse(rule)
        knownGaps[index] = gap
        continue
      }
      throw SimulationFailure(
        rule: .devicesAgree,
        detail:
          "\(location): device \(index) shows \(device.position(in: medium)) finished \(device.isFinished); the server has \(sample.server.position(in: medium)) finished \(sample.server.isFinished)"
      )
    }
    return excused
  }

  private func excuseForDiffering(_ index: Int, _ device: SimulatedDeviceState) -> SimulationRule? {
    if unchangedSaves[index] == sample.server.updatedAt { return .devicesAgree }
    let (shown, saved) = (device.position(in: medium), sample.server.position(in: medium))
    if abs(shown - saved) <= Self.tolerance {
      return missedFinishReset.contains(index) && device.isFinished && sample.server.isFinished == false
        ? .devicesAgree : nil
    }
    // Its own place was refused because someone used the other place later. It keeps showing
    // that place, and the server has none.
    let went = allSinceAgreement.lastIndex {
      isPlace($0) && $0.device == index && Self.contains($0.places, shown)
    }
    if let went, saved <= Self.tolerance, device.isFinished == sample.server.isFinished,
      moves[went...].contains(where: { isOtherUse($0) && $0.device != index && $0.kind != .reset })
    {
      return .placesAreIndependent
    }
    return hasOutlastedPage(index, device) || hasOutlastedReset(index, device) ? .devicesAgree : nil
  }

  /// Someone used the book elsewhere after this device's page, so the page was dropped unsent. By then the
  /// device has taken the row's time, and at the same time the further page wins. A page the
  /// server took has no such excuse: the later one must replace it.
  private func hasOutlastedPage(_ index: Int, _ device: SimulatedDeviceState) -> Bool {
    guard medium == .reading, device.readingPosition > sample.server.readingPosition + Self.tolerance,
      let went = allSinceAgreement.lastIndex(where: {
        isPlace($0) && $0.device == index && Self.contains($0.places, device.readingPosition)
      })
    else { return false }
    if let taken = takenPages[index], taken.moveCount > went,
      abs(taken.place - device.readingPosition) <= Self.tolerance
    {
      return false
    }
    let elsewhere = moves[went...].filter { $0.device != index }
    return elsewhere.isEmpty == false && elsewhere.contains { $0.kind == .reset } == false
  }

  /// This device reset the reading place after someone else had put the listening place back to 0. Nothing
  /// is put back for a 0, and the row that said so has gone.
  private func hasOutlastedReset(_ index: Int, _ device: SimulatedDeviceState) -> Bool {
    guard medium == .listening, sample.server.position <= Self.tolerance,
      let last = allSinceAgreement.last(where: isPlace), last.device != index,
      last.places.upperBound <= Self.tolerance
    else { return false }
    return allSinceAgreement.contains { $0.device == index && $0.kind == .reset && $0.medium == .reading }
  }

  /// Nobody did anything after a finish, so it stands, whoever used the item before. Only a reset made
  /// earlier on another device and delivered after it takes it away (ADR 0011).
  private mutating func checkLastFinish() throws {
    guard let last = allSinceAgreement.last, last.medium == medium, last.device != nil,
      last.kind == .finish || last.kind == .finishInPlace, sample.server.isFinished == false
    else { return }
    if let wipedFinish, wipedFinish.moveCount == moves.count, wipedFinish.by != last.device {
      return excuse(.oldPlacesStayGone)
    }
    throw SimulationFailure(
      rule: .oldPlacesStayGone,
      detail: "\(location): \(Self.name(last.device)) finished it last, and the server has it unfinished")
  }

  /// Finished after its last place, by an action that says nothing about the place. The server refuses
  /// that older place, and nobody resumes a finished item from it.
  private func hasFinishedInPlace(_ device: Int?) -> Bool {
    let since = allSinceAgreement.lastIndex(where: isPlace) ?? moves.startIndex
    return moves[since...].contains { $0.kind == .finishInPlace && $0.medium == medium && $0.device == device }
  }

  private mutating func checkPlaces() throws {
    let position = sample.server.position(in: medium)
    if hasResolvedSinceAgreement || resetMetUnsent { return excuse(.oldPlacesStayGone) }
    try checkLastFinish()
    let recent = sinceAgreement
    guard
      abs(position - agreed.position) <= Self.tolerance
        || recent.contains(where: { Self.contains($0.places, position) })
    else {
      throw SimulationFailure(
        rule: .oldPlacesStayGone,
        detail:
          "\(location): everyone agreed on \(agreed.position), nobody went to \(position) since, and the server has it")
    }
    guard let last = recent.last, Set(recent.map(\.device)).count == 1, last.device != nil else { return }
    let expected = committedPlace ?? last.places.upperBound
    let otherMedium = allSinceAgreement.filter { isPlace($0) == false }
    guard abs(position - expected) > Self.tolerance else { return }
    if hasLateFinish || hasFinishedInPlace(last.device), sample.server.isFinished { return excuse(.oldPlacesStayGone) }
    // The server has one timestamp for both places, so another device's use of the other one can make
    // this look out of date. Resetting the reading place must not.
    let since = allSinceAgreement.lastIndex(where: isPlace) ?? moves.startIndex
    let usedLater = moves[since...].contains {
      isOtherUse($0) && $0.device != last.device && ($0.kind != .reset || $0.medium == .listening)
    }
    if usedLater {
      return excuse(.placesAreIndependent)
    }
    let isAfterReset = last.kind != .reset && recent.contains { $0.kind == .reset }
    throw SimulationFailure(
      rule: isAfterReset
        ? .listeningAfterResetSurvives : otherMedium.isEmpty ? .oldPlacesStayGone : .placesAreIndependent,
      detail:
        "\(location): only \(Self.name(last.device)) was used, last at \(expected), and the server has \(position)"
    )
  }

  /// The server's position, then each device's.
  private func places() -> [(device: Int?, position: Double)] {
    [(nil, sample.server.position(in: medium))]
      + sample.devices.enumerated().map { ($0.offset, $0.element.position(in: medium)) }
  }

  private var location: String { medium == .reading ? "reading \(book.id)" : "in \(book.id)" }

  private static func contains(_ places: ClosedRange<Double>, _ position: Double) -> Bool {
    position >= places.lowerBound - tolerance && position <= places.upperBound + tolerance
  }

  private static func name(_ device: Int?) -> String {
    device.map { "device \($0)" } ?? "the stock client"
  }
}
