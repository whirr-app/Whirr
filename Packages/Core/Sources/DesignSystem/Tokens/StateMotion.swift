import SwiftUI

/// Reduce-Motion-aware motion for a screen's state changes: loading, empty, error and content
/// swapping, figures and bars moving to a new value, and entering or leaving a mode such as
/// selection. Every token returns `nil` under Reduce Motion, so the change lands in one frame, as
/// the rest of the design system's motion does.
public enum StateMotion {
  /// Long enough to read as a dissolve rather than a flicker, short enough that a fast load never
  /// feels held back by it.
  public static let crossfadeDuration: Double = 0.22

  /// The dissolve between two of a screen's states.
  public static func crossfade(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .easeInOut(duration: crossfadeDuration)
  }

  /// A figure (`.contentTransition(.numericText())`) or a bar settling on a new value.
  public static func valueChange(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .smooth(duration: 0.3)
  }

  /// Entering or leaving a mode the system animates itself, such as list selection.
  public static func modeChange(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .default
  }
}

extension View {
  /// Crossfades this view's subtree whenever `phase` changes, and only then.
  ///
  /// The subtree is re-identified by `phase`, so the outgoing and incoming states coexist for the
  /// fade and neither slides. Key it on which state is showing, never on the data inside one: a
  /// key that changes with every row would rebuild the list, and its scroll position, on each
  /// update. Pass `isEnabled: false` where a transaction must stay unanimated (a pull-to-refresh
  /// retracting, for instance).
  public func stateCrossfade<Phase: Hashable>(on phase: Phase, isEnabled: Bool = true)
    -> some View
  {
    modifier(StateCrossfadeModifier(phase: phase, isEnabled: isEnabled))
  }
}

struct StateCrossfadeModifier<Phase: Hashable>: ViewModifier {
  let phase: Phase
  let isEnabled: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    ZStack {
      content
        .id(phase)
        .transition(.opacity)
    }
    .animation(
      isEnabled ? StateMotion.crossfade(reduceMotion: reduceMotion) : nil, value: phase)
  }
}
