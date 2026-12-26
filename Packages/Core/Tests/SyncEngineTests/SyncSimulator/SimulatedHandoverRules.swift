import Foundation

/// What was true when Play was pressed, for HND-R1, HND-R2 and HND-R5.
struct SimulatedHandoverStart {
  let side: SimulatedCompanionLink.Side
  let book: SimulatedBook
  /// Where the other device was, if it was playing this title and this start waits to hear it.
  let otherPlace: Double?
  /// Whether everything that decides the start could have arrived: both have the server, nothing is waiting to
  /// fail, and the phone has sent what it knows unless it can say so itself.
  let isKnowable: Bool
  /// The phone's own place, for a title it plays from a download or carries on.
  let ownPlace: Double?
  /// Whether the Watch's last report gives a place that the phone may use for this title.
  let wasToldByReport: Bool
  /// Whether that report says the Watch is playing this title, so the phone has to ask it.
  let isReportedPlaying: Bool
  let heard: [Int: SimulatedCompanionLink.Heard]
  /// When both devices last played it at once.
  let playedTogether: Date?
}

extension SyncSimulation {
  /// A start a person would not call wrong.
  static let handoverTolerance = 30.0
  static let samePlaceTolerance = 5.0
  /// Two listens this close together count as one, and the further place wins.
  static let tieWindow: TimeInterval = 60
  static let finishedByServerWithin = 10.0

  func handoverStart(
    of book: SimulatedBook, on side: SimulatedCompanionLink.Side, waitsForPlace: Bool = true
  ) async throws -> SimulatedHandoverStart {
    link?.isDisturbed = false
    let phone = devices[0]
    var otherPlace: Double?
    if side == .watch, waitsForPlace, phone.player.isPlaying, phone.book == book { otherPlace = phone.player.position }
    if side == .phone, waitsForPlace, let player = watch?.player, player.isPlaying, player.book == book {
      otherPlace = player.position
    }
    let own = try await phone.state()[book.number - 1]
    let isDownloaded = phone.downloaded.contains(book.number)
    return SimulatedHandoverStart(
      side: side, book: book, otherPlace: otherPlace,
      isKnowable: phone.connection.isClear && watch?.connection.isClear == true
        && (side == .phone || own.hasUnsent == false || otherPlace != nil),
      ownPlace: side == .watch
        ? nil : waitsForPlace == false ? phone.player.position : isDownloaded ? own.position : nil,
      wasToldByReport: try placeLeftOnWatch(in: book) != nil,
      isReportedPlaying: try isReportedPlayingOnWatch(book),
      heard: link?.heard[book.number] ?? [:], playedTogether: link?.playedTogether[book.number])
  }

  private func isReportedPlayingOnWatch(_ book: SimulatedBook) throws -> Bool {
    guard let stamp = watch?.stamp, let report = link?.playingReport else { return false }
    return try report.isPlaying(for: stamp, at: clock.now()) && report.selection == book.onWire()
  }

  /// `started` is nil when nothing played, as when a phone without the server has no download.
  func check(_ start: SimulatedHandoverStart, started: Double?, isOtherPlaying: Bool) async throws {
    guard link?.isApart == false, link?.isDisturbed == false else { return }
    if isOtherPlaying, started != nil {
      throw SimulationFailure(
        rule: .askingPausesTheOther, detail: "Play on the \(start.side) left the other device playing")
    }
    guard let started else { return }
    if let place = start.otherPlace, abs(started - place) > Self.samePlaceTolerance {
      throw SimulationFailure(
        rule: .startsWhereTheOtherWas,
        detail: "the \(start.side) started \(start.book.id) at \(started), and the other was playing it at \(place)")
    }
    try await checkLastHeard(start, started: started)
  }

  /// A reset is SIM-R7's business, and the other two say nothing about where the listener was.
  private static func givesAPlace(_ kind: SimulatedMove.Kind) -> Bool {
    switch kind {
    case .listen, .seek, .finish: true
    case .reset, .resolve, .finishInPlace: false
    }
  }

  private func checkLastHeard(_ start: SimulatedHandoverStart, started: Double) async throws {
    let latest = start.heard.max { ($0.value.at, $0.key) < ($1.value.at, $1.key) }
    // HND-R2 says where a start goes that takes over from the other device.
    guard start.otherPlace == nil, start.isKnowable, let latest, latest.key >= 0, Self.givesAPlace(latest.value.kind)
    else { return }
    // A finished title starts again from the beginning.
    func startPlace(after place: Double) -> Double { place >= start.book.duration ? 0 : place }
    let expected = startPlace(after: latest.value.place)
    guard abs(started - expected) > Self.handoverTolerance,
      abs(started - latest.value.place) > Self.handoverTolerance
    else { return }
    // The server finishes a title this close to its end, and it then starts again from the beginning.
    if started == 0, latest.value.place >= start.book.duration - Self.finishedByServerWithin { return }
    // Both played it at once, after a lost message, and the server keeps the place it was sent last.
    let earlier = start.heard.filter { $0.key != latest.key }.map(\.value.at).max()
    let playedTogether =
      earlier.map { (start.playedTogether ?? .distantPast).addingTimeInterval(SimulatedDevice.tick) >= $0 } ?? false
    let isTie = start.heard.contains {
      $0.key != latest.key && ($0.value.place > latest.value.place || playedTogether)
        && latest.value.at.timeIntervalSince($0.value.at) <= Self.tieWindow
        && abs(startPlace(after: $0.value.place) - started) <= Self.handoverTolerance
    }
    if isTie {
      result.exemptions[.startsWhereLastHeard, default: 0] += 1
      return
    }
    if let own = start.ownPlace, start.wasToldByReport == false,
      start.isReportedPlaying == false, latest.key != 0,
      abs(started - startPlace(after: own)) <= Self.samePlaceTolerance
    {
      result.exemptions[.reportSaysNothing, default: 0] += 1
      return
    }
    // The phone kept its own place and asks its listener which one is right.
    if start.side == .phone, try await devices[0].state()[start.book.number - 1].isHeld {
      result.exemptions[.startsWhereLastHeard, default: 0] += 1
      return
    }
    throw SimulationFailure(
      rule: .startsWhereLastHeard,
      detail: "the \(start.side) started \(start.book.id) at \(started), and it was last heard at \(expected)"
        + " on device \(latest.key)")
  }
}
