import Testing

@testable import SyncEngine

/// The exemptions on their own: what each must not let through. A history shows only what the app does.
@Suite("Sync simulator exemptions")
struct SimulationRulesTests {
  private static let page = SimulatedPage(percent: 40).move(by: 0, in: .first)
  private static let listening = SimulatedMove(device: 1, book: .first, kind: .listen, places: 0...60)
  private static let finish = SimulatedMove(
    device: 0, book: .first, kind: .finish, places: 0...0, medium: .reading)

  @Test func onlyLaterListeningElsewhereExcusesALostPage() throws {
    var ledger = Self.ledger()
    try Self.record([Self.page, Self.listening], showing: Self.page, serverTime: 1, in: &ledger)
    try ledger.checkSettled()
    #expect(ledger.exemptions[.placesAreIndependent] == 2)

    var other = Self.ledger()
    try Self.record([Self.listening, Self.page], showing: Self.page, serverTime: 1, in: &other)
    #expect(throws: SimulationFailure.self) { try other.checkSettled() }
  }

  @Test func anExcusedGapIsNotExcusedOnceTheServerChanges() throws {
    var ledger = Self.ledger()
    try Self.record([Self.page, Self.listening], showing: Self.page, serverTime: 1, in: &ledger)
    try ledger.checkSettled()
    try ledger.checkSettled()

    let next = SimulatedPage(percent: 10).move(by: nil, in: .first)
    try Self.record([next], showing: Self.page, server: next, serverTime: 2, in: &ledger)
    #expect(throws: SimulationFailure.self) { try ledger.checkSettled() }
  }

  @Test func aPageThatOutlivesAResetElsewhereIsNotExcused() throws {
    let reset = SimulatedMove(device: 1, book: .first, kind: .reset, places: 0...0, medium: .reading)
    let next = SimulatedPage(percent: 10).move(by: 1, in: .first)
    var ledger = Self.ledger()
    try Self.record([Self.page, next], showing: Self.page, server: next, serverTime: 1, in: &ledger)
    try ledger.checkSettled()

    var other = Self.ledger()
    try Self.record([Self.page, reset, next], showing: Self.page, server: next, serverTime: 1, in: &other)
    #expect(throws: SimulationFailure.self) { try other.checkSettled() }
  }

  @Test func aPageTheServerTookMustGiveWayToALaterOne() throws {
    let next = SimulatedPage(percent: 10).move(by: 1, in: .first)
    var ledger = Self.ledger()
    try Self.record(
      [Self.page], showing: Self.page, server: Self.page, serverTime: 1,
      pagesTaken: [0: Self.page.places.upperBound], in: &ledger)
    try Self.record([next], showing: Self.page, server: next, serverTime: 2, in: &ledger)
    #expect(throws: SimulationFailure.self) { try ledger.checkSettled() }
  }

  @Test func aRepeatedSaveExcusesNothingOnceTheRowChanges() throws {
    for (serverTime, isExcused) in [(Int64(1), true), (2, false)] {
      var ledger = Self.ledger()
      try Self.record(
        [Self.page], showing: Self.page, server: Self.page, isFinished: true, serverTime: serverTime,
        unchangedBy: [0: 1], in: &ledger)
      if isExcused {
        try ledger.checkSettled()
        #expect(ledger.exemptions == [.devicesAgree: 1])
      } else {
        #expect(throws: SimulationFailure.self) { try ledger.checkSettled() }
      }
    }
  }

  @Test func aReadersFinishMustReachTheServer() throws {
    var ledger = Self.ledger()
    try Self.record([Self.page, Self.finish], showing: Self.page, server: Self.page, serverTime: 1, in: &ledger)
    #expect(throws: SimulationFailure.self) { try ledger.checkSettled() }
  }

  /// Another device finished it last, without saying where. Nothing excuses losing that, or the place.
  @Test(arguments: [0.0, 120]) func anotherDevicesFinishMustReachTheServer(place: Double) throws {
    for kind in [SimulatedMove.Kind.finish, .finishInPlace] {
      let heard = SimulatedMove(device: 0, book: .episodes[0], kind: .listen, places: 0...120)
      let finish = SimulatedMove(device: 1, book: .episodes[0], kind: kind, places: 0...0)
      var ledger = SimulationLedger(
        book: .episodes[0], medium: .listening, sample: SimulationSample(devices: [.init(), .init()]))
      var sample = SimulationSample(devices: [.init(), .init()])
      sample.server.rowID = "row"
      sample.server.position = place
      for index in sample.devices.indices { sample.devices[index].position = place }
      try ledger.record(moves: [heard, finish], deleted: [], after: sample, resolved: nil)
      #expect(throws: SimulationFailure.self) { try ledger.checkSettled() }
    }
  }

  /// A reset waits for its device to reconnect, and then deletes the row it finds.
  @Test func onlyAnEarlierResetDeliveredLaterExcusesALostFinish() throws {
    let reset = SimulatedMove(device: 1, book: .first, kind: .reset, places: 0...0)
    let finish = SimulatedMove(device: 0, book: .first, kind: .finish, places: 7200...7200)
    let wiped = SimulatedDeletion(rowID: "row", by: 1, wasFinished: true)
    func isExcused(_ steps: [(moves: [SimulatedMove], deleted: [SimulatedDeletion])]) throws -> Bool {
      let sample = SimulationSample(devices: [.init(), .init()])
      var ledger = SimulationLedger(book: .first, medium: .listening, sample: sample)
      for step in steps {
        try ledger.record(moves: step.moves, deleted: step.deleted, after: sample, resolved: nil)
      }
      do { try ledger.checkSettled() } catch is SimulationFailure { return false }
      return ledger.exemptions[.oldPlacesStayGone] == 1
    }
    #expect(try isExcused([([reset], []), ([finish], []), ([], [wiped])]))
    #expect(try isExcused([([reset], [wiped]), ([finish], [])]) == false)
    #expect(try isExcused([([reset], []), ([finish], []), ([], [.init(rowID: "row", by: 1)])]) == false)
  }

  /// Without a reset of either place, a device must not follow a 0 at all.
  @Test func aDeviceFollowsAPageBackToTheStartOnlyAfterAReset() throws {
    let start = SimulatedPage(percent: 0).move(by: 1, in: .first)
    let reset = SimulatedMove(device: 1, book: .first, kind: .reset, places: 0...0)
    for (moves, isFollowed) in [([start, reset], true), ([start], false), ([reset], false)] {
      var ledger = Self.ledger()
      try Self.record([Self.page], showing: Self.page, server: Self.page, serverTime: 1, in: &ledger)
      if isFollowed {
        try Self.record(moves, showing: start, server: start, serverTime: 2, in: &ledger)
      } else {
        #expect(throws: SimulationFailure.self) {
          try Self.record(moves, showing: start, server: start, serverTime: 2, in: &ledger)
        }
      }
    }
  }

  /// Resetting the ebook puts the listening place back, but not when someone has moved it to the start.
  @Test func onlyADevicesOwnReadingResetExcusesAPlaceMovedToTheStart() throws {
    func isExcused(resetBy device: Int, movedTo place: Double) throws -> Bool {
      let heard = SimulatedMove(device: 0, book: .first, kind: .listen, places: 0...60)
      let moved = SimulatedMove(device: nil, book: .first, kind: .listen, places: place...place)
      let reset = SimulatedMove(device: device, book: .first, kind: .reset, places: 0...0, medium: .reading)
      var sample = SimulationSample(devices: [.init(), .init()])
      sample.devices[0].position = 60
      return try Self.isExcused([heard, moved, reset], after: sample)
    }
    #expect(try isExcused(resetBy: 0, movedTo: 0))
    #expect(try isExcused(resetBy: 1, movedTo: 0) == false)
    #expect(try isExcused(resetBy: 0, movedTo: 30) == false)
  }

  /// A reset that waits for its owner's answer has removed the row and put nothing back yet.
  @Test func onlyAMissingRowAndADeviceWaitingForAnAnswerExcuseADifferentPlace() throws {
    let heard = SimulatedMove(device: 0, book: .first, kind: .listen, places: 0...60)
    for (hasRow, isHeld, expected) in [(false, true, true), (true, true, false), (false, false, false)] {
      var sample = SimulationSample(devices: [.init(), .init()])
      sample.devices[0].position = 60
      sample.devices[1].openConflicts = isHeld ? 1 : 0
      sample.server.rowID = hasRow ? "row" : nil
      #expect(try Self.isExcused([heard], after: sample) == expected)
    }
  }

  /// Whether one device's listening place may differ from the server's.
  private static func isExcused(_ moves: [SimulatedMove], after sample: SimulationSample) throws -> Bool {
    var ledger = SimulationLedger(book: .first, medium: .listening, sample: sample)
    try ledger.record(moves: moves, deleted: [], after: sample, resolved: nil)
    do { try ledger.checkSettled() } catch let failure as SimulationFailure {
      #expect(failure.rule == .devicesAgree)
      return false
    }
    return ledger.exemptions == [.devicesAgree: 1]
  }

  private static func ledger() -> SimulationLedger {
    SimulationLedger(
      book: .first, medium: .reading, sample: SimulationSample(devices: [SimulatedDeviceState()]))
  }

  /// `isFinished` is what the device shows. The server never has it finished.
  private static func record(
    _ moves: [SimulatedMove], showing: SimulatedMove, server: SimulatedMove? = nil, isFinished: Bool = false,
    serverTime: Int64, unchangedBy: [Int: Int64] = [:], pagesTaken: [Int: Double] = [:],
    in ledger: inout SimulationLedger
  ) throws {
    var sample = SimulationSample(devices: [SimulatedDeviceState()])
    sample.devices[0].readingPosition = showing.places.upperBound
    sample.devices[0].isFinished = isFinished
    sample.devices[0].serverProgressID = "row"
    sample.server.rowID = "row"
    sample.server.readingPosition = server?.places.upperBound ?? 0
    sample.server.updatedAt = serverTime
    try ledger.record(
      moves: moves, deleted: [], unchangedBy: unchangedBy, pagesTaken: pagesTaken, after: sample, resolved: nil)
  }
}
