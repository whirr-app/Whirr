import SwiftUI

/// Evaluates `value` in its own body rather than the caller's, so the observable state it reads
/// invalidates `content` alone. For a screen's control that turns on state the rest of the screen
/// does not draw, such as a menu item enabled by download presence: read in the screen's `body`,
/// each change would re-run the screen and every row in it.
struct IsolatedRead<Value, Content: View>: View {
  let value: () -> Value
  @ViewBuilder let content: (Value) -> Content

  var body: some View {
    content(value())
  }
}
