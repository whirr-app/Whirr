import AppModel
import Foundation
import Persistence
import SwiftUI
import Testing

@testable import Whirr

/// The expanded player lives in its own `UIHostingController`, which SwiftUI does not treat as part
/// of the presenting scene: an environment value the shell sets reads its default on the player and
/// in everything it presents unless `PresentingEnvironmentForwarding` carries it across. A missing
/// model compiles and renders; the feature behind it just never appears (the sleep rewind banner did
/// not, on device, while the mini player showed the offer).
@MainActor
@Suite("Player presenting environment")
struct PlayerPresentingEnvironmentTests {
  @Test func theHostedPlayerReadsTheShellsModels() async {
    let session = UIHarnessSession()
    let sleepRewind = SleepRewindOfferModel(
      dependencies: SleepRewindDependencies(
        traceStore: NoOpListeningTraceStore(), sleepData: NoOpSleepDataReading(),
        preferences: InMemorySleepRewindPreferences()),
      playback: session.playback)
    let smartListRun = SmartListRunModel()
    let seen = Seen()
    let forwarding = PresentingEnvironmentForwarding(
      environment: PlayerPresentingEnvironment(
        scenePhase: .active, showPlaybackEffects: nil, sleepRewind: sleepRewind,
        smartListRun: smartListRun),
      content: Probe(seen: seen))

    // A host outside a window never evaluates the probe, so it would pass or fail for nothing.
    await withKeyWindow(bounds: CGRect(x: 0, y: 0, width: 100, height: 100)) { scope in
      scope.host(forwarding).view.layoutIfNeeded()
    }

    #expect(seen.bodyRuns > 0)
    #expect(seen.sleepRewind === sleepRewind)
    #expect(seen.smartListRun === smartListRun)
  }

  /// Every observable model read through `@Environment(Type.self)` is forwarded into the player's
  /// host, or named here as never read inside the player, with the reason.
  @Test func everyEnvironmentModelIsForwardedOrNeverReadInThePlayer() throws {
    let neverInPlayer: Set<String> = [
      // The library's multi-select chrome; the player has no selection mode.
      "SelectionChromeModel"
    ]
    let forwarding = try ViewSourceScan.executableText(
      ofFileNamed: "InteractivePlayerPresentation.swift")
    let pattern = try Regex(#"@Environment\(([A-Z][A-Za-z0-9]*)\.self\)"#)
    var missing: Set<String> = []
    for source in try ViewSourceScan.appSources() {
      let text = try ViewSourceScan.executableText(of: source)
      for match in text.matches(of: pattern) {
        guard let type = match.output[1].substring.map(String.init) else { continue }
        guard neverInPlayer.contains(type) == false else { continue }
        if forwarding.contains(": \(type)?") == false { missing.insert(type) }
      }
    }
    #expect(
      missing.isEmpty,
      """
      \(missing.sorted().joined(separator: ", ")) is read from the environment but not forwarded \
      into the expanded player's host. Add it to `PlayerPresentingEnvironment`, or to \
      `neverInPlayer` with the reason no view inside the player reads it.
      """)
  }
}

@MainActor
private final class Seen {
  var sleepRewind: SleepRewindOfferModel?
  var smartListRun: SmartListRunModel?
  var bodyRuns = 0
}

private struct Probe: View {
  let seen: Seen
  @Environment(SleepRewindOfferModel.self) private var sleepRewind: SleepRewindOfferModel?
  @Environment(SmartListRunModel.self) private var smartListRun: SmartListRunModel?

  var body: some View {
    seen.bodyRuns += 1
    seen.sleepRewind = sleepRewind
    seen.smartListRun = smartListRun
    return Color.clear
  }
}
