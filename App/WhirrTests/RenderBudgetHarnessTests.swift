import AppModel
import DesignSystem
import Foundation
import PlayerCore
import SwiftUI
import Testing

@testable import Whirr

/// The render-budget harness itself: manual ticks reach the screen at the cadence each source
/// publishes, and the live sources the budgets depend on are wired. A render-budget case is only as
/// good as these, so they are checked apart from any screen.
@MainActor
@Suite("Render budget harness", .serialized, .timeLimit(.minutes(1)))
struct RenderBudgetHarnessTests {
  @Test func aPlayheadReaderRunsOnEveryTick() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(PlayheadReader(playback: run.session.playback), expectsProbes: ["playhead"])
    #expect(run.probe.runs(of: "playhead") >= RenderBudget.windowTicks - 2)
  }

  @Test func aListPositionReaderRunsOnceInTheWindow() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(ListPositionReader(playback: run.session.playback), expectsProbes: ["list"])
    #expect(run.probe.runs(of: "list") == 1)
  }

  @Test func theSleepTimerCountdownRunsOnEveryTick() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(CountdownReader(player: run.session.player), expectsProbes: ["countdown"])
    #expect(run.probe.runs(of: "countdown") >= RenderBudget.windowTicks - 2)
  }

  @Test func aViewReadingNothingLiveNeverReruns() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(QuietView(playback: run.session.playback), expectsProbes: ["quiet"])
    #expect(run.probe.runs(of: "quiet") == 0)
  }

  @Test func speedSavingIsRecordedToTheLiveStore() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    let store = try #require(run.session.timeSaved)
    let before = store.local.speed
    await run.measure(QuietView(playback: run.session.playback), expectsProbes: ["quiet"])
    // 50 ticks of one second at 1.5× save 25 s; the rest of the window's ticks add a little more.
    #expect(store.local.speed - before >= 24)
  }
}

private struct PlayheadReader: View {
  let playback: PlaybackModel
  @Environment(\.renderProbe) private var renderProbe

  var body: some View {
    let _ = renderProbe?.count("playhead")
    Text(playback.currentTime, format: .number)
  }
}

private struct ListPositionReader: View {
  let playback: PlaybackModel
  @Environment(\.renderProbe) private var renderProbe

  var body: some View {
    let _ = renderProbe?.count("list")
    Text(
      playback.listPositionSeconds(itemID: UIHarnessFixtures.itemID, episodeID: nil, persisted: 0),
      format: .number)
  }
}

private struct CountdownReader: View {
  let player: PlayerController
  @Environment(\.renderProbe) private var renderProbe

  var body: some View {
    let _ = renderProbe?.count("countdown")
    Text(player.quickActionsSleepTimer.accessibleRemainingText ?? "")
  }
}

private struct QuietView: View {
  let playback: PlaybackModel
  @Environment(\.renderProbe) private var renderProbe

  var body: some View {
    let _ = renderProbe?.count("quiet")
    Text(playback.loadedItemID ?? "")
  }
}
