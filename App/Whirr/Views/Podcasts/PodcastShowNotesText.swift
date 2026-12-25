import SwiftUI
import UIKit

/// A link tapped in show notes, waiting for the listener to confirm leaving the app.
struct ShowNotesLinkConfirmation: Equatable, Identifiable {
  let url: URL
  /// The destination's host as `ReaderLinkPolicy` sanitises it, never the anchor's own text.
  let displayedTarget: String
  var id: URL { url }

  /// Feed text is untrusted (SECURITY 11b): the reader's scheme allowlist decides, and an allowed
  /// link is confirmed rather than followed. `nil` means the tap does nothing.
  static func forTap(on url: URL) -> ShowNotesLinkConfirmation? {
    guard ReaderLinkPolicy.decision(for: url) == .promptThenOpen else { return nil }
    return ShowNotesLinkConfirmation(url: url, displayedTarget: ReaderLinkPolicy.displayedTarget(for: url))
  }
}

/// Show notes with the feed's links tappable and drawn as links, and the text selectable. A tap never leaves the app on its own: it raises the
/// reader's "Leave Whirr?" confirmation, and only its Open button reaches `UIApplication.open`.
struct PodcastShowNotesText: View {
  let text: AttributedString
  @State private var pendingLink: ShowNotesLinkConfirmation?

  var body: some View {
    Text(Self.styled(text))
      .textSelection(.enabled)
      .environment(
        \.openURL,
        OpenURLAction { url in
          pendingLink = ShowNotesLinkConfirmation.forTap(on: url)
          return .handled
        }
      )
      .alert(
        "Leave Whirr?",
        isPresented: Binding(
          get: { pendingLink != nil },
          set: { if $0 == false { pendingLink = nil } }),
        presenting: pendingLink
      ) { link in
        Button("Cancel", role: .cancel) {}
        Button("Open") {
          // As in the reader: no `canOpenURL` pre-check, and a system refusal is silent.
          UIApplication.shared.open(link.url, options: [:], completionHandler: nil)
        }
      } message: { link in
        Text("This link opens \(link.displayedTarget) outside the app.")
      }
  }

  /// Links in the app tint and underlined. Run attributes win over the card's `foregroundStyle`,
  /// which otherwise draws a link in the same ink as the prose around it.
  static func styled(_ text: AttributedString) -> AttributedString {
    var styled = text
    for run in text.runs where run.link != nil {
      styled[run.range].swiftUI.foregroundColor = AppChrome.tint
      styled[run.range].swiftUI.underlineStyle = .single
    }
    return styled
  }
}
