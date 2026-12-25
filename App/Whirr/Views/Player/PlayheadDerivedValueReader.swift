import SwiftUI

/// Reads a value derived from the playhead and writes it upward only when it changes, so the host
/// depends on the derived value rather than the playhead. `read` runs in this leaf's body, so the
/// leaf alone re-runs on every engine tick (`player.state` and `currentTime` republish twice a
/// second while playing); the host rebuilds once per change, for a chapter index once a chapter.
struct PlayheadDerivedValueReader<Value: Equatable>: View {
  @Binding var value: Value
  let read: () -> Value

  var body: some View {
    let current = read()
    Color.clear
      .accessibilityHidden(true)
      .onChange(of: current, initial: true) { _, newValue in
        if value != newValue { value = newValue }
      }
  }
}
