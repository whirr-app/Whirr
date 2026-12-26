import Testing

/// Books that are read as well as heard.
@Suite("Sync simulator, reading")
struct SyncSimulatorReadingTests {
  /// §10.2: reading sent before older listening made the server refuse that listening's place.
  static let listenThenRead = SimulatedScenario(
    downloaded: [true],
    events: [
      .goOffline(0), .listen(0, seconds: 300), .stop(0), .wait(seconds: 700), .read(0, percent: 20),
      .wait(seconds: 700), .comeOnline(0), .settle,
    ])

  /// §10.2: the row an audio reset leaves was newer than what was heard after the reset.
  static let resetThenListen = SimulatedScenario(
    downloaded: [true],
    events: [
      .listen(0, seconds: 60), .stop(0), .read(0, percent: 20), .settle, .goOffline(0), .reset(0),
      .listen(0, seconds: 300), .stop(0), .wait(seconds: 700), .comeOnline(0), .settle,
    ])

  /// One device's ebook reset leaves another's unsent listening alone.
  static let ebookResetElsewhere = SimulatedScenario(
    downloaded: [true, false],
    events: [
      .listen(0, seconds: 60), .stop(0), .read(1, percent: 40), .settle, .goOffline(0), .listen(0, seconds: 300),
      .stop(0), .wait(seconds: 700), .resetReading(1), .comeOnline(0), .settle,
    ])

  @Test(arguments: [listenThenRead, resetThenListen, ebookResetElsewhere])
  func historyKeepsBothPlacesWithoutAnExemption(_ scenario: SimulatedScenario) async throws {
    let result = try await SyncSimulation.run(scenario)
    #expect(result.failure == nil && result.exemptions.isEmpty, "\(result.exemptions) \(result.report)")
    #expect(result.places[0] >= 299, "\(result.report)")
  }

  @Test func anEbookWithNoAudioIsReadFinishedAndReset() async throws {
    let events: [SimulatedEvent] = [
      .read(0, percent: 10), .settle, .read(1, percent: 90), .finishReading(1), .settle, .resetReading(0), .settle,
    ]
    let result = try await SyncSimulation.run(SimulatedScenario(downloaded: [false, false], events: events))
    #expect(result.failure == nil && result.exemptions.isEmpty, "\(result.exemptions) \(result.report)")
  }

  /// Accepted. If one of these stops counting its exemption, the app has improved,
  /// or the exemption no longer sees what it is for.
  static let accepted: [(SimulatedScenario, SimulationRule)] = [
    // The server does not stamp a page it already has, so the finish before it is missed.
    (
      SimulatedScenario(
        downloaded: [false, false],
        events: [.read(0, percent: 100), .stockClient(.finishReading), .read(1, percent: 100), .settle]),
      .devicesAgree
    ),
    // The device that finished never pulled the row, so it cannot tell that the row has gone.
    (
      SimulatedScenario(downloaded: [false, false], events: [.finishReading(0), .resetReading(1), .settle]),
      .devicesAgree
    ),
    // Later reading elsewhere has the listening refused. The device that listened keeps its place.
    (
      SimulatedScenario(
        downloaded: [true],
        events: [
          .goOffline(0), .listen(0, seconds: 300), .stop(0), .resetReading(0), .stockClient(.readTo(percent: 1)),
          .settle,
        ]),
      .placesAreIndependent
    ),
    // Someone read an earlier page later, and this device pulled that before retrying its own page. It
    // drops its page unsent, and still shows it.
    (
      SimulatedScenario(
        downloaded: [false],
        events: [
          .fail(0, .progressWrite, .gatewayError(502)), .read(0, percent: 40), .stockClient(.readTo(percent: 10)),
          .settle,
        ]),
      .devicesAgree
    ),
    // It resets the reading place before learning that the audiobook was moved to the start elsewhere.
    (
      SimulatedScenario(
        downloaded: [false], events: [.markFinished(0), .stockClient(.position(0)), .resetReading(0), .settle]),
      .devicesAgree
    ),
  ]

  /// The same, but the page read elsewhere is the further one, which this device takes.
  @Test func aFurtherPageReadLaterElsewhereIsTaken() async throws {
    let events: [SimulatedEvent] = [
      .fail(0, .progressWrite, .gatewayError(502)), .read(0, percent: 10), .stockClient(.readTo(percent: 40)), .settle,
    ]
    let result = try await SyncSimulation.run(SimulatedScenario(downloaded: [false], events: events))
    #expect(result.failure == nil && result.exemptions.isEmpty, "\(result.exemptions) \(result.report)")
    let sent = result.trace.filter { $0.contains("\"ebookProgress\":0.1") && $0.hasSuffix("-> 200") }
    #expect(sent.isEmpty, "the older page went over the newer one")
  }

  /// Nothing failed, so the earlier page read later elsewhere replaces this device's.
  @Test func anEarlierPageReadLaterElsewhereReplacesADeliveredOne() async throws {
    let events: [SimulatedEvent] = [.read(0, percent: 40), .stockClient(.readTo(percent: 10)), .settle]
    let result = try await SyncSimulation.run(SimulatedScenario(downloaded: [false], events: events))
    #expect(result.failure == nil && result.exemptions.isEmpty, "\(result.exemptions) \(result.report)")
  }

  /// The next page read elsewhere is newer than anything the device has, so the gap above does not last.
  @Test func aDroppedPageGivesWayToTheNextOneReadElsewhere() async throws {
    let events: [SimulatedEvent] = [
      .fail(0, .progressWrite, .gatewayError(502)), .read(0, percent: 40), .stockClient(.readTo(percent: 10)), .settle,
      .stockClient(.readTo(percent: 11)), .settle,
    ]
    let result = try await SyncSimulation.run(SimulatedScenario(downloaded: [false], events: events))
    #expect(result.failure == nil && result.exemptions == [.devicesAgree: 1], "\(result.exemptions) \(result.report)")
  }

  @Test(arguments: accepted)
  func anAcceptedGapIsCounted(_ scenario: SimulatedScenario, _ rule: SimulationRule) async throws {
    let result = try await SyncSimulation.run(scenario)
    #expect(result.failure == nil, "\(result.report)")
    #expect(result.exemptions[rule, default: 0] > 0, "\(result.exemptions) \(result.report)")
  }

  static let listenBetweenPages = SimulatedScenario(
    downloaded: [true],
    events: [
      .read(0, percent: 10), .settle, .goOffline(0), .listen(0, seconds: 60), .stop(0), .wait(seconds: 700),
      .read(0, percent: 40), .wait(seconds: 700), .comeOnline(0), .listen(0, seconds: 60), .stop(0), .settle,
    ])

  @Test(arguments: [
    (FakeAudiobookshelfServer.Fault.readingMovesListening, SimulationRule.positionsAreReal),
    (.listeningRestoresAnOldPage, .placesAreIndependent), (.dropsStampedReading, .placesAreIndependent),
  ])
  func aPlantedFaultIsCaught(_ fault: FakeAudiobookshelfServer.Fault, _ rule: SimulationRule) async throws {
    let scenario = Self.listenBetweenPages
    let result = try await SyncSimulation.run(scenario, fault: fault)
    #expect(result.failure?.rule == rule, "\(result.report)")
    #expect(try await SyncSimulation.run(scenario).failure == nil)
  }

  @Test(arguments: SimulatorEffort.seeds(1...4, everyday: 1))
  func theSameHistoryRunsTheSameWayTwice(_ seed: UInt64) async throws {
    let scenario = SimulatedScenario(readingSeed: seed)
    let first = try await SyncSimulation.run(scenario)
    let second = try await SyncSimulation.run(scenario)
    let difference = zip(first.trace, second.trace).first { $0 != $1 }
    #expect(first == second, "first difference: \(String(describing: difference))")
  }
}
