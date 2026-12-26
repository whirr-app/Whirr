import Testing

/// Two episodes of one show.
@Suite("Sync simulator, episodes")
struct SyncSimulatorEpisodeTests {
  /// The phone listens to both, the other device sees both places, and each episode keeps its own.
  static let heardElsewhere = SimulatedScenario(
    downloaded: [false, false],
    events: [
      .listen(0, seconds: 60), .switchTo(0, book: 2), .listen(0, seconds: 40), .stop(0), .settle,
      .listen(1, seconds: 30), .stop(1), .openShow(0), .settle,
    ], isPodcast: true)

  /// Both episodes share a queue, and here it holds something for each.
  static let bothUnsent = SimulatedScenario(
    downloaded: [true, false],
    events: [
      .goOffline(0), .listen(0, seconds: 300), .switchTo(0, book: 2), .listen(0, seconds: 120), .stop(0),
      .reset(0, book: 2), .listen(0, seconds: 30), .stop(0), .wait(seconds: 700), .comeOnline(0), .settle,
    ], isPodcast: true)

  @Test(arguments: [heardElsewhere, bothUnsent])
  func historyKeepsBothPlacesWithoutAnExemption(_ scenario: SimulatedScenario) async throws {
    let result = try await SyncSimulation.run(scenario)
    #expect(result.failure == nil && result.exemptions.isEmpty, "\(result.exemptions) \(result.report)")
    #expect(result.places.allSatisfy { $0 > 25 }, "\(result.places)\n\(result.report)")
  }

  /// The finish goes without a place, so the server keeps its own.
  @Test func anEpisodeOfUnknownLengthIsFinishedWhereItIs() async throws {
    let result = try await SyncSimulation.run(
      SimulatedScenario(
        downloaded: [false, false],
        events: [.listen(0, seconds: 60), .stop(0), .settle, .markFinishedInPlace(0), .settle, .openShow(1), .settle],
        isPodcast: true))
    #expect(result.failure == nil, "\(result.report)")
    #expect(result.places[0] > 55, "\(result.report)")
  }

  /// The finish creates the row, so the listening before it is out of date. Finished everywhere is enough.
  @Test func anEpisodeFinishedWhereItIsOfflineMayLoseItsPlace() async throws {
    let result = try await SyncSimulation.run(
      SimulatedScenario(
        downloaded: [true],
        events: [.goOffline(0), .listen(0, seconds: 60), .markFinishedInPlace(0), .settle], isPodcast: true))
    #expect(result.failure == nil && result.exemptions.isEmpty == false, "\(result.exemptions) \(result.report)")
  }

  /// A finish that says nothing about the place takes nothing from listening after it.
  @Test func listeningAfterAFinishMadeOfflineIsKept() async throws {
    let result = try await SyncSimulation.run(
      SimulatedScenario(
        downloaded: [true],
        events: [
          .listen(0, seconds: 60), .stop(0), .settle, .goOffline(0), .markFinishedInPlace(0),
          .listen(0, seconds: 300), .stop(0), .comeOnline(0), .settle,
        ], isPodcast: true))
    #expect(
      result.failure == nil && result.exemptions[.oldPlacesStayGone] == nil, "\(result.exemptions) \(result.report)")
  }

  @Test func aServerThatMixesUpEpisodesIsCaught() async throws {
    let result = try await SyncSimulation.run(Self.heardElsewhere, fault: .mixesUpEpisodes)
    #expect(result.failure != nil, "\(result.report)")
  }

  @Test(.enabled(if: SimulatorEffort.isFull)) func aServerThatMixesUpEpisodesShrinks() async throws {
    let shrunk = try await ScenarioShrinker {
      try await SyncSimulation.run($0, fault: .mixesUpEpisodes).failure != nil
    }.shrink(Self.heardElsewhere)
    #expect(shrunk.events.count <= 3, "\(shrunk.source)")
    #expect(try await SyncSimulation.run(shrunk).failure == nil, "\(shrunk.source)")
  }

  /// The same seed, twice: nothing in a run depends on thread timing.
  @Test func theSameSeedRunsTheSameWayTwice() async throws {
    let scenario = SimulatedScenario(episodeSeed: 1)
    let first = try await SyncSimulation.run(scenario)
    let second = try await SyncSimulation.run(scenario)
    let difference = zip(first.trace, second.trace).first { $0 != $1 }
    #expect(first == second, "first difference: \(String(describing: difference))")
  }
}
