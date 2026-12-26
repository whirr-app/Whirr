import Foundation
import Testing

/// Listening to a followed show on several devices sharing iCloud, checked against the agreed rules.
///
/// `WHIRR_PODCAST_SIM_SEEDS=1-1000` searches those histories instead of the few kept here, and
/// `WHIRR_PODCAST_SIM_LOG` names a file for what it finds. Search in a release build.
@Suite struct PodcastCloudSimulatorTests {
  private typealias Event = PodcastCloudSimulatedEvent

  @Test func seedsKeepEveryRule() async throws {
    let hunt = PodcastCloudSeedHunt.fromEnvironment() ?? PodcastCloudSeedHunt(seeds: 1...25)
    let report = await hunt.run()
    #expect(report.failures.isEmpty, "\(report.summary)")
  }

  @Test func theSameHistoryRunsTheSameWayTwice() async throws {
    for seed: UInt64 in 1...5 {
      let first = PodcastCloudSimulation(PodcastCloudSimulatedHistory(seed: seed))
      let second = PodcastCloudSimulation(PodcastCloudSimulatedHistory(seed: seed))
      try? await first.run()
      try? await second.run()
      #expect(first.trace == second.trace)
    }
  }

  /// Another device resets or finishes an episode while this one is idle, paused with everything
  /// sent, paused with listening still to send, or playing. Then this one plays on.
  @Test(arguments: [false, true], 0..<4)
  func anActionElsewhereMeetsThisDevice(finishes: Bool, situation: Int) async throws {
    var events: [Event] = [.play(1, episode: 0), .listen(1, seconds: 600)]
    switch situation {
    case 0: events += [.close(1), .send(1)]
    case 1: events += [.pause(1), .send(1)]
    case 2: events += [.send(1), .listen(1, seconds: 300), .pause(1)]
    default: events += [.send(1)]
    }
    events += [
      .fetch(0), finishes ? .finish(0, episode: 0) : .reset(0, episode: 0), .send(0), .fetch(1),
      .play(1, episode: 0), .listen(1, seconds: 120), .pause(1), .send(1), .fetch(0),
    ]
    try await PodcastCloudSimulation(PodcastCloudSimulatedHistory(devices: 2, events: events)).run()
  }

  @Test func aDeviceThatHasNotReadTheFeedLearnsItsPlacesWhenItDoes() async throws {
    let history = PodcastCloudSimulatedHistory(
      devices: 2, lastDeviceIsNew: true,
      events: [
        .play(0, episode: 1), .listen(0, seconds: 900), .close(0), .send(0), .fetch(1), .refresh(1),
        .play(1, episode: 1), .listen(1, seconds: 60), .close(1),
      ])
    try await PodcastCloudSimulation(history).run()
  }

  @Test func dyingInTheMiddleOfASyncLosesNothing() async throws {
    let history = PodcastCloudSimulatedHistory(
      devices: 2,
      events: [
        .play(0, episode: 0), .listen(0, seconds: 600), .pause(0), .sendThenDie(0), .fetchThenDie(1),
        .play(1, episode: 0), .listen(1, seconds: 60), .close(1), .send(1), .fetch(0),
      ])
    try await PodcastCloudSimulation(history).run()
  }

  /// Seed 448. A relaunched device sends, meets the other's place, takes it, and is then paused where
  /// its player was. That place was made knowing of the other, so it is the one both end with.
  @Test func aPlaceMadeAfterMeetingAnotherWhileSendingIsTheNewer() async throws {
    let history = PodcastCloudSimulatedHistory(
      devices: 2,
      events: [
        .kill(0), .play(1, episode: 1), .seek(1, to: 2_821), .send(1), .play(0, episode: 1),
        .listen(0, seconds: 126), .send(0), .pause(0), .send(0), .fetch(1),
      ])
    let simulation = PodcastCloudSimulation(history)
    try await simulation.run()
    #expect(simulation.trace.last?.contains("-,126 | -,126 | iCloud -,126") == true, "\(simulation.trace.last ?? "")")
  }

  /// A finished episode played again is reopened by the first place saved while it plays.
  @Test func replayingAFinishedEpisodeKeepsThePlace() async throws {
    let history = PodcastCloudSimulatedHistory(
      devices: 2,
      events: [
        .play(0, episode: 0), .listen(0, seconds: 600), .finish(0, episode: 0), .send(0), .fetch(1),
        .play(0, episode: 0), .listen(0, seconds: 120), .pause(0), .send(0), .fetch(1),
      ])
    let simulation = PodcastCloudSimulation(history)
    try await simulation.run()
    #expect(simulation.counts.isEmpty, "\(simulation.counts)")
    #expect(simulation.trace.last?.contains("iCloud 120,-") == true, "\(simulation.trace.last ?? "")")
  }

  /// One device listens with no connection. Ten hours later the other, which cannot know, listens
  /// for two minutes. That is the later listening, whether or not the device was relaunched or last
  /// fetched an old record.
  @Test(arguments: [[], [Event.kill(1)], [.fetch(1)], [.fetch(1), .kill(1)]])
  private func listeningHoursLaterStands(before: [Event]) async throws {
    let history = PodcastCloudSimulatedHistory(
      devices: 2,
      events: [
        .play(0, episode: 1), .listen(0, seconds: 60), .close(0), .send(0),
        .play(0, episode: 0), .listen(0, seconds: 600), .close(0), .wait(minutes: 600),
      ] + before + [
        .play(1, episode: 0), .listen(1, seconds: 120), .close(1), .send(1), .send(0), .fetch(1),
      ])
    let simulation = PodcastCloudSimulation(history)
    try await simulation.run()
    #expect(simulation.counts.isEmpty, "\(simulation.trace.joined(separator: "\n"))")
    #expect(simulation.trace.last?.contains("iCloud 120,") == true, "\(simulation.trace.last ?? "")")
  }
}
