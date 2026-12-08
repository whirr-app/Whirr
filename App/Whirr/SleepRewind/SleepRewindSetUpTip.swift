import AppModel
import SwiftUI
import TipKit

/// The once-only invitation to set up sleep rewind, on the
/// player's overflow button. It follows the Look Back tip on a later sleep-timer night, so a
/// listener who already saw that tip is still invited, and the two never share a popover. Set Up
/// opens the setting; it never turns it on, so the Health prompt follows a deliberate toggle.
struct SleepRewindSetUpTip: Tip {
  /// Set by `LookBackTipTriggerModifier.promote()` on a sleep-timer night after the Look Back tip
  /// retired (`SleepRewindSetUpTipPromotion`).
  @Parameter static var isEligible: Bool = false

  static let setUpActionID = "sleepRewind.setUp"

  var title: Text { Text(SleepRewindCopy.tipTitle) }
  var message: Text? { Text(SleepRewindCopy.tipMessage) }
  var image: Image? { Image(systemName: SleepRewindCopy.symbol) }
  var rules: [Rule] { [#Rule(Self.$isEligible) { $0 }] }
  var actions: [Action] { [Action(id: Self.setUpActionID, title: SleepRewindCopy.tipSetUp)] }

  /// Retires the tip once there is nothing left to set up: Set Up was chosen, or the setting was
  /// turned on in Settings.
  static func retire() {
    SleepRewindSetUpTip().invalidate(reason: .actionPerformed)
  }
}

/// Whether a sleep-timer night makes the Set Up tip eligible. Pure, so the rule is pinned without
/// TipKit.
nonisolated enum SleepRewindSetUpTipPromotion {
  /// Only once the Look Back tip has retired, read before this night promotes it: a first night
  /// shows Look Back alone, and Set Up waits for a later one.
  static func makesEligible(lookBackRetired: Bool, offersSetUp: Bool) -> Bool {
    lookBackRetired && offersSetUp
  }
}

extension Tip {
  /// Whether TipKit has retired this tip for good: closed, used, or out of displays.
  var isRetired: Bool {
    if case .invalidated = status { return true }
    return false
  }
}

/// How the overflow button's Set Up tip opens sleep rewind's setting. Set by the expanded player;
/// absent means nothing is offered (the setting is on, Health is unavailable, or it is an episode).
struct SleepRewindSetUp {
  let open: @MainActor () -> Void
}

extension EnvironmentValues {
  @Entry var sleepRewindSetUp: SleepRewindSetUp? = nil
}
