import AppModel
import DesignSystem
import Foundation
import PlayerCore
import SwiftUI
import TestSupport
import Testing
import UIKit

@testable import Whirr

/// One render-budget run: a manual-tick harness session playing the fixture book at 1.5× with a
/// countdown sleep timer, and the probe its hosted screen counts into.
///
/// The window it measures starts after the phase reaches `.playing` and the list playhead has
/// settled, and lasts `RenderBudget.windowTicks`: 75 s of media, so exactly one list-cadence step
/// (`PlaybackModel.listPlayheadGranularity`, 60 s after the last settle) falls 15 s from either
/// edge.
@MainActor
struct RenderBudgetRun {
  let session: UIHarnessSession
  let probe = RenderProbe()

  /// Starts `itemID` playing over a fresh manual-tick session. Returns nil, having recorded why,
  /// if playback never reaches `.playing` at 1.5×.
  static func playing(
    itemID: String = UIHarnessFixtures.itemID, episodeID: String? = nil,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async -> RenderBudgetRun? {
    let session = UIHarnessSession(manualTicks: true)
    await session.playback.start(itemID: itemID, episodeID: episodeID)
    let isPlaying = await waitUntil("playback reaches .playing", sourceLocation: sourceLocation) {
      session.playback.phase == .playing
    }
    guard isPlaying else { return nil }
    _ = session.playbackRate.setRateForLoadedTitle(RenderBudget.rate)
    session.player.send(.setSleepTimer(.sixtyMinutes))
    let isConfigured = await waitUntil("rate and timer applied", sourceLocation: sourceLocation) {
      session.player.state.rate == RenderBudget.rate
        && session.player.quickActionsSleepTimer.mode != .off
    }
    guard isConfigured else { return nil }
    // A title that starts at zero turns from unplayed to in progress at its first list step, which
    // rightly changes the menus of rows that show it. Play past that step before measuring, so the
    // window holds only the steady state; it still crosses the next step.
    while session.playback.listPlayheadSeconds == 0 {
      let before = session.playback.currentTime
      session.engine.step()
      let moved = await waitUntil("warm-up tick reaches the model", sourceLocation: sourceLocation) {
        session.playback.currentTime != before
      }
      guard moved else { return nil }
    }
    return RenderBudgetRun(session: session)
  }

  /// Hosts `content` with the probe and time-saved store injected, checks every name in `expects`
  /// fired during the first layout (so a removed probe line fails here), then counts the window.
  /// The probe holds only the window's counts when this returns.
  func measure<Content: View>(
    _ content: Content,
    bounds: CGRect = RenderBudget.phoneBounds,
    expectsProbes expects: [String],
    sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    let rooted =
      content
      .environment(\.renderProbe, probe)
      .environment(\.timeSaved, session.timeSaved)
    await withKeyWindow(bounds: bounds, sourceLocation: sourceLocation) { scope in
      let host = scope.host(rooted)
      await settle(host)
      for name in expects {
        #expect(
          probe.runs(of: name) > 0,
          "\(name) never rendered: its probe line is missing or the fixture does not show it",
          sourceLocation: sourceLocation)
      }
      // One tick lands any work the first layout started before the window opens.
      await tick(host, sourceLocation: sourceLocation)
      probe.reset()
      for _ in 0..<RenderBudget.windowTicks {
        await tick(host, sourceLocation: sourceLocation)
      }
    }
  }

  /// One engine step, then waits for the playhead to reach the model and lays the screen out.
  private func tick(_ host: UIViewController, sourceLocation: SourceLocation) async {
    let before = session.playback.currentTime
    session.engine.step()
    await waitUntil("tick reaches the model", sourceLocation: sourceLocation) {
      session.playback.currentTime != before
    }
    await flush(host)
  }

  private func settle(_ host: UIViewController) async {
    await awaitQuiescence("first layout settles", stableFor: 100) {
      await flush(host)
      return probe.counts.sorted { $0.key < $1.key }.description
    }
  }

  /// Gives SwiftUI a turn to apply pending invalidations, then forces layout.
  private func flush(_ host: UIViewController) async {
    await Task.yield()
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
  }
}

/// Waits until SwiftUI honours `.equatable()` for the view a sentinel draws, so a window measured
/// afterwards counts redraws rather than skipped comparisons. Records an issue and returns false
/// if it never does.
///
/// SwiftUI compares a view's inputs through AttributeGraph, which builds each type's comparison
/// layout on a background queue after the type first appears. Until that layout is ready the
/// comparison reports a change without calling `==`, so a view held still by `.equatable()` runs
/// its body on every pass. In a freshly launched process that lasts a fraction of a second after a
/// screen first mounts, long enough to swallow a whole render-budget window. Layouts are per type
/// and process-wide, so a sentinel holding the same gated type proves the screen's copy compares.
///
/// `sentinel` gets a number that changes on every pass. It must change its own inputs and leave
/// the gated view's alone; `name` is the gated view's probe name.
func awaitEquatableComparisonLive<Sentinel: View>(
  of name: String,
  sourceLocation: SourceLocation = #_sourceLocation,
  _ sentinel: @escaping (Int) -> Sentinel
) async -> Bool {
  let probe = RenderProbe()
  let pass = EquatableGatePass()
  return await withKeyWindow(bounds: RenderBudget.phoneBounds, sourceLocation: sourceLocation) {
    scope in
    let host = scope.host(
      EquatableGateHost(pass: pass, sentinel: sentinel).environment(\.renderProbe, probe))
    host.view.layoutIfNeeded()
    return await awaitCondition(
      "\(name) is compared with ==", sourceLocation: sourceLocation,
      observing: { probe.counts.sorted { $0.key < $1.key }.description }
    ) {
      let hostRuns = probe.runs(of: EquatableGatePass.hostProbe)
      let gatedRuns = probe.runs(of: name)
      pass.number += 1
      await Task.yield()
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
      // The sentinel redrew around the gated view, which had mounted, and the gated view held.
      return probe.runs(of: EquatableGatePass.hostProbe) > hostRuns && gatedRuns > 0
        && probe.runs(of: name) == gatedRuns
    }.isObserved
  }
}

@MainActor @Observable
private final class EquatableGatePass {
  static let hostProbe = "EquatableGateHost"
  var number = 0
}

private struct EquatableGateHost<Sentinel: View>: View {
  let pass: EquatableGatePass
  let sentinel: (Int) -> Sentinel
  @Environment(\.renderProbe) private var renderProbe

  var body: some View {
    let _ = renderProbe?.count(EquatableGatePass.hostProbe)
    sentinel(pass.number)
  }
}

nonisolated enum RenderBudget {
  static let rate = 1.5
  /// 75 s of media at 1.5×: one list-cadence step, 15 s from either edge of the window.
  static let windowTicks = 50
  /// A screen or section may re-run this often in the window: once for the list-cadence step, with
  /// room for a stray SwiftUI pass.
  static let screenBudget = 4
  /// A view that builds a menu may not re-run at all: an open menu rebuilt is the visible pulse.
  static let menuSourceBudget = 0
  /// A leaf meant to follow every progress event must reach this, or the ticks never reached the
  /// screen and the budgets passed for nothing.
  static let perEventControlFloor = 25
  static let phoneBounds = CGRect(x: 0, y: 0, width: 393, height: 852)
}

/// Checks the budgets after `measure`. Names are probe names: screens and sections, menu sources,
/// and positive controls.
@MainActor
func expectRenderBudget(
  _ probe: RenderProbe,
  screens: [String] = [],
  menuSources: [String] = [],
  perEventControls: [String] = [],
  listCadenceControls: [String] = [],
  sourceLocation: SourceLocation = #_sourceLocation
) {
  // A zero budget on a view that never mounted passes for nothing.
  for name in screens + menuSources + perEventControls + listCadenceControls {
    #expect(
      probe.rendered.contains(name),
      "\(name) never rendered: its probe line is missing or the fixture does not show it",
      sourceLocation: sourceLocation)
  }
  for name in screens {
    #expect(
      probe.runs(of: name) <= RenderBudget.screenBudget,
      "\(name) rebuilt \(probe.runs(of: name)) times in \(RenderBudget.windowTicks) ticks",
      sourceLocation: sourceLocation)
  }
  for name in menuSources {
    #expect(
      probe.runs(of: name) <= RenderBudget.menuSourceBudget,
      "\(name) builds a menu and rebuilt \(probe.runs(of: name)) times in \(RenderBudget.windowTicks) ticks",
      sourceLocation: sourceLocation)
  }
  for name in perEventControls {
    #expect(
      probe.runs(of: name) >= RenderBudget.perEventControlFloor,
      "control \(name) ran \(probe.runs(of: name)) times: the ticks did not reach the screen",
      sourceLocation: sourceLocation)
  }
  for name in listCadenceControls {
    #expect(
      probe.runs(of: name) >= 1,
      "control \(name) never ran: the window did not cross a list-cadence step, or the playing title is not on the screen",
      sourceLocation: sourceLocation)
  }
}
