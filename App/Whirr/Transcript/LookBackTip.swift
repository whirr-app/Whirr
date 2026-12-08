import AppModel
import Foundation
import SwiftUI
import TipKit

/// The once-only popover on the player's overflow button that introduces Look Back, shown the
/// first time a book's player is opened after a sleep timer paused it: the moment the listener has
/// lost their place. TipKit keeps it to once and retires it when Look Back is used.
struct LookBackTip: Tip {
  /// Set when the player opens with a sleep-timer pause pending (`LookBackTipTrigger`), never at
  /// the pause itself, so the tip cannot appear over a player left on screen while they sleep.
  @Parameter static var isEligible: Bool = false

  var title: Text { Text(LookBackCopy.tipTitle) }
  var message: Text? { Text(LookBackCopy.tipMessage) }
  var image: Image? { Image(systemName: LookBackCopy.menuSymbol) }
  var rules: [Rule] { [#Rule(Self.$isEligible) { $0 }] }
}

/// The pending half of the tip's trigger. A sleep-timer pause is recorded here, durably, because
/// the listener often wakes to a relaunched app; the next player open or return to the app turns
/// it into eligibility.
nonisolated enum LookBackTipTrigger {
  static let pendingKey = "lookBackTip.sleepTimerPausePending"

  static func recordSleepTimerPause(in defaults: UserDefaults = .standard) {
    defaults.set(true, forKey: pendingKey)
  }

  /// True, once, when a pause was recorded since the last open.
  static func consumePending(in defaults: UserDefaults = .standard) -> Bool {
    guard defaults.bool(forKey: pendingKey) else { return false }
    defaults.removeObject(forKey: pendingKey)
    return true
  }
}

enum LookBackTipConfiguration {
  /// Called once at launch. TipKit stores which tips were shown in its own datastore.
  static func configure() {
    try? Tips.configure()
  }
}

extension View {
  /// On a book's expanded player: a pending sleep-timer pause makes the Look Back tip eligible
  /// when the player appears or the app comes back to it. Kept out of `ExpandedPlayerView`, as the
  /// Look Back sheet is, because that file is at the size where a split is due.
  ///
  /// Sleep rewind decides first: the open starts its check, and while the check or its offer is
  /// pending the pending pause is left alone, to be promoted once the offer comes to nothing or is
  /// dismissed, or consumed unseen once it is accepted.
  func lookBackTipTrigger(itemID: String, isBook: Bool) -> some View {
    modifier(LookBackTipTriggerModifier(itemID: itemID, isBook: isBook))
  }
}

/// What a player open or a sleep rewind change does with a pending sleep-timer pause.
nonisolated enum LookBackTipPromotion: Equatable {
  /// Leave the pending pause for later.
  case hold
  /// Consume the pending pause and make the tip eligible.
  case promote
  /// Consume the pending pause without showing the tip: the offer already took them back.
  case consumeSilently

  static func decide(gate: SleepRewindOfferModel.LookBackTipGate) -> Self {
    switch gate {
    case .open: .promote
    case .held: .hold
    case .consumed: .consumeSilently
    }
  }
}

private struct LookBackTipTriggerModifier: ViewModifier {
  let itemID: String
  let isBook: Bool
  @Environment(\.scenePhase) private var scenePhase
  @Environment(SleepRewindOfferModel.self) private var sleepRewind: SleepRewindOfferModel?

  func body(content: Content) -> some View {
    content
      .onAppear(perform: open)
      .onChange(of: scenePhase) { _, phase in
        if phase == .active { open() }
      }
      .onChange(of: sleepRewind?.lookBackTipGate(for: itemID)) { _, _ in promote() }
  }

  private func open() {
    guard isBook else { return }
    if let sleepRewind, sleepRewind.playerOpened(itemID: itemID) {
      let itemID = itemID
      Task { await sleepRewind.check(itemID: itemID) }
    }
    promote()
  }

  private func promote() {
    guard isBook else { return }
    switch LookBackTipPromotion.decide(gate: sleepRewind?.lookBackTipGate(for: itemID) ?? .open) {
    case .hold:
      return
    case .promote:
      guard LookBackTipTrigger.consumePending() else { return }
      // Read before this night promotes it, so Set Up never shares the Look Back tip's night.
      let lookBackRetired = LookBackTip().isRetired
      LookBackTip.isEligible = true
      if let sleepRewind,
        SleepRewindSetUpTipPromotion.makesEligible(
          lookBackRetired: lookBackRetired,
          offersSetUp: SleepRewindSettingsPresentation.offersSetUp(
            isHealthDataAvailable: sleepRewind.isHealthDataAvailable,
            isEnabled: sleepRewind.isEnabled))
      {
        SleepRewindSetUpTip.isEligible = true
      }
    case .consumeSilently:
      _ = LookBackTipTrigger.consumePending()
      sleepRewind?.lookBackTipConsumed(itemID: itemID)
    }
  }
}
