import SwiftUI

/// A Reduce Ads switch with its reason beneath the title, on the Reduce Ads page and in the
/// setup sheet, so both say why the switch is worth having in the same words.
struct AdSkipChoiceToggle: View {
  let title: String
  let reason: String
  @Binding var isOn: Bool

  var body: some View {
    Toggle(isOn: $isOn) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(reason)
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
    .tint(AppChrome.brandTint)
  }
}
