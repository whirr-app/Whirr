import AppModel
import DesignSystem
import SwiftUI

/// The shell bar's download indicator: an arrow in a ring that fills with the active downloads' mean
/// progress. Reads the model's `summary` itself, so progress redraws only this view.
struct DownloadActivityIndicator: View {
  let model: DownloadActivityModel
  let onOpen: () -> Void

  /// The last ring shown. The model clears `summary` one update before the bar removes this item
  /// (see `DownloadActivityPresenceHost`), so the leaving capsule keeps its ring instead of
  /// animating out empty.
  @State private var lastSummary: DownloadActivitySummary?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    content
      .onChange(of: model.summary, initial: true) { _, summary in
        if let summary { lastSummary = summary }
      }
  }

  @ViewBuilder
  private var content: some View {
    if let summary = model.summary ?? lastSummary {
      Button(action: onOpen) {
        ZStack {
          Circle()
            .stroke(WhirrColorToken.accent.color.opacity(0.25), lineWidth: 2)
          Circle()
            .trim(from: 0, to: summary.fraction)
            .stroke(
              WhirrColorToken.accent.color,
              style: StrokeStyle(lineWidth: 2, lineCap: .round)
            )
            .rotationEffect(.degrees(-90))
          Image(systemName: DownloadActivityPresentation.systemImage)
            .font(.caption.weight(.bold))
            .foregroundStyle(WhirrColorToken.accent.color)
        }
        .frame(width: 22, height: 22)
        .animation(
          DownloadProgressRing.progressAnimation(reduceMotion: reduceMotion), value: summary.percent)
      }
      .accessibilityLabel(DownloadActivityPresentation.accessibilityLabel(summary))
      .accessibilityHint(DownloadActivityPresentation.accessibilityHint)
      .accessibilityIdentifier("shell.downloadActivity")
    }
  }
}

/// Hands the shell bar the indicator's presence inside an animation transaction, so the system's
/// own toolbar transition brings the item in and out. A first appearance is not animated: a download
/// already running at launch is simply on screen.
struct DownloadActivityPresenceHost: ViewModifier {
  let model: DownloadActivityModel
  @Binding var isShown: Bool

  func body(content: Content) -> some View {
    content.onChange(of: model.isActive, initial: true) { oldValue, newValue in
      if oldValue == newValue {
        isShown = newValue
      } else {
        withAnimation(.smooth) { isShown = newValue }
      }
    }
  }
}
