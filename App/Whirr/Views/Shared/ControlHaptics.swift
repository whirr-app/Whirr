import SwiftUI

/// The taps for direct playback and option controls, so the player, mini player and pickers share
/// one weight. Edits to queues and shelves use `ItemActionHaptics`. There is no enabled check:
/// `sensoryFeedback` honours the system Haptics setting.
///
/// Each control fires on a tap counter it owns, not on the state the tap asks for. A remote
/// command, the Watch, or a sleep timer that ends changes the same state, and only a tap the
/// listener made should be felt.
enum ControlHaptics {
  /// Play or pause: the most deliberate control on the page.
  static let transport = SensoryFeedback.impact(weight: .light, intensity: 0.8)

  /// A skip or chapter step. Softer than `transport`, so a run of skips reads as a run of small
  /// steps and not as repeated play/pause taps.
  static let skip = SensoryFeedback.impact(flexibility: .soft, intensity: 0.55)

  /// Choosing one option from an exclusive set: speed, sleep timer, a filter chip.
  static let pick = SensoryFeedback.selection
}
