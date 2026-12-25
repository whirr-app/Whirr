import AppModel
import Foundation
import Persistence
import PlayerCore
import SwiftUI
import SyncEngine
import Testing

@testable import Whirr

/// The player surfaces. Their roots
/// follow the playhead by design and are not budgeted; what is held to budget is every view that
/// builds a menu, which may not rebuild at all while a tick lands, because a rebuilt `Menu` pulses
/// its glass and, if open, can close. The views that print the playhead are the positive controls.
@MainActor
@Suite("Render budget: player", .serialized, .timeLimit(.minutes(1)))
struct RenderBudgetPlayerTests {
  /// The expanded player for the playing title. Same `itemID` as the one started, or the page
  /// never treats the player's item as its own and reads nothing live.
  @Test func expandedPlayer() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      RenderBudgetExpandedPlayer(session: run.session, itemID: UIHarnessFixtures.itemID),
      expectsProbes: [
        "QuickActionsControls", "PlayerOverflowMenu", "PlaybackTimelineSection",
        "ListeningMetadataSection", "SleepTimerQuickActionLabel",
      ])
    expectRenderBudget(
      run.probe,
      menuSources: ["QuickActionsControls", "PlayerOverflowMenu"],
      perEventControls: [
        "PlaybackTimelineSection", "ListeningMetadataSection", "SleepTimerQuickActionLabel",
      ])
  }

  /// The compact mini player's only menu is the long-press Mark as Finished and Close Player, and
  /// it has no per-tick reader (its position is read only by an accessibility closure), so the bar is held to the
  /// screen budget, its menu to none, and none of the regular-width views may appear.
  @Test func compactMiniPlayer() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      RenderBudgetMiniPlayer(session: run.session),
      expectsProbes: ["MiniPlayerContainerView", "MiniPlayerMenu"])
    expectRenderBudget(
      run.probe, screens: ["MiniPlayerContainerView"], menuSources: ["MiniPlayerMenu"])
    #expect(!run.probe.rendered.contains("MiniPlayerRegularWidthControls"))
  }

  /// At regular width the bar carries the speed popover, the sleep-timer menu (present because a
  /// timer is running) and the chapter title.
  @Test func regularWidthMiniPlayer() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      RenderBudgetMiniPlayer(session: run.session)
        .environment(\.horizontalSizeClass, .regular),
      bounds: RenderBudget.regularBounds,
      expectsProbes: [
        "MiniPlayerRegularWidthControls", "MiniPlayerSleepTimerLabel",
        "MiniPlayerChapterTitleReader",
      ])
    expectRenderBudget(
      run.probe,
      screens: ["MiniPlayerContainerView"],
      menuSources: ["MiniPlayerRegularWidthControls"],
      perEventControls: ["MiniPlayerSleepTimerLabel"])
  }
}

extension RenderBudget {
  /// Wider than `regularWidthControlsMinimumBarWidth` (560 pt), so the bar keeps its controls.
  static let regularBounds = CGRect(x: 0, y: 0, width: 820, height: 1180)
}

/// The production expanded player over a manual-tick session, as `HostedPlayer` builds it for the
/// chrome layout tests.
struct RenderBudgetExpandedPlayer: View {
  let session: UIHarnessSession
  let itemID: String

  var body: some View {
    ExpandedPlayerView(
      itemID: itemID,
      episodeID: nil,
      metadataSeed: ListeningIdentity.audiobook(itemID: itemID).map {
        PlayerMetadataSeed(identity: $0, title: UIHarnessFixtures.title, author: UIHarnessFixtures.author)
      },
      playback: session.playback,
      connectivityModel: nil,
      player: session.player,
      library: session.library,
      nativePodcastShowsReading: NoOpNativePodcastShowsReading(),
      coverClient: session.coverClient,
      navigation: session.navigation,
      paletteService: session.paletteService,
      actions: session.actions,
      playbackRate: session.playbackRate,
      finishedStatus: session.finishedStatus,
      extrasAccess: session.extrasAccess,
      authorSeriesReading: NoOpAuthorSeriesReading(),
      makeListeningQueueModel: { ListeningQueueModel() },
      makeItemHistoryModel: { itemID in
        ItemHistoryModel(itemId: itemID, category: .audiobook, history: session.historyAccess)
      }
    )
  }
}

/// The live mini player, with the rate coordinator the shell passes (the microstutter harness's
/// copy passes none, which hides the regular-width controls).
struct RenderBudgetMiniPlayer: View {
  let session: UIHarnessSession

  var body: some View {
    VStack {
      Spacer()
      MiniPlayerContainerView(
        playback: session.playback, connectivityModel: nil, player: session.player,
        library: session.library, nativePodcastShowsReading: NoOpNativePodcastShowsReading(),
        coverClient: session.coverClient, onExpand: { _ in }, contentColorScheme: .dark,
        paletteService: session.paletteService, playbackRate: session.playbackRate,
        actions: session.actions)
    }
  }
}
