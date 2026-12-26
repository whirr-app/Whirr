import Persistence
import SwiftUI
import TipKit

/// The once-only popover on item detail's download control that says why both formats are worth
/// having. Anchored to a partial pair's control (one of audio and ebook local), the only state in
/// which the control names a missing format. One identity across every title and both partial
/// states, so it is shown once in the app's TipKit store, ever.
///
/// The close button retires it (TipKit invalidates with `.tipClosed`); completing a pair retires it
/// with `.actionPerformed` (`SwitchFormatsTipPolicy`). Nothing on the control depends on it: the
/// glyph, menu and VoiceOver label say the same thing without it.
struct SwitchFormatsTip: Tip {
  /// Set when a partial pair's resting control appears. Never set during a transfer, a failure or
  /// a removal, because the control is not a partial pair in those states.
  @Parameter static var hasSeenPartialPair: Bool = false

  var title: Text { Text(SwitchFormatsTipPolicy.title) }
  var message: Text? { Text(SwitchFormatsTipPolicy.message) }
  var image: Image? { Image(systemName: "arrow.left.arrow.right") }
  var rules: [Rule] { [#Rule(Self.$hasSeenPartialPair) { $0 }] }
  var options: [any TipOption] { [Tips.MaxDisplayCount(1)] }
}

/// The tip's decisions, apart from TipKit so they can be tested.
nonisolated enum SwitchFormatsTipPolicy {
  static let title = "Pick up where you left off"
  static let message =
    "Download both the audiobook and eBook to switch between reading and listening."

  /// Whether this format state completes the pair, which retires the tip unseen or seen.
  static func completesPair(_ formats: ItemFormatDownloadStatus) -> Bool {
    formats.audio == .completed && formats.ebook == .completed
  }

  /// Whether the tip may be offered and the pair counted as seen. A control behind the full-screen
  /// reader is on neither count.
  static func offersTip(isPartialPair: Bool, isReaderPresented: Bool) -> Bool {
    isPartialPair && isReaderPresented == false
  }
}

extension EnvironmentValues {
  /// True while the full-screen reader covers the screens under it.
  @Entry var isReaderPresented = false
}

extension View {
  /// Anchors the tip to a partial pair's control and keeps its eligibility and retirement in step
  /// with the item's format status. `isPartialPair` is false for every other state of the control,
  /// so the tip cannot appear over a transfer or a failure.
  func switchFormatsTip(isPartialPair: Bool, formats: ItemFormatDownloadStatus) -> some View {
    modifier(SwitchFormatsTipModifier(isPartialPair: isPartialPair, formats: formats))
  }
}

private struct SwitchFormatsTipModifier: ViewModifier {
  let isPartialPair: Bool
  let formats: ItemFormatDownloadStatus
  @Environment(\.isReaderPresented) private var isReaderPresented

  private var offersTip: Bool {
    SwitchFormatsTipPolicy.offersTip(
      isPartialPair: isPartialPair, isReaderPresented: isReaderPresented)
  }

  func body(content: Content) -> some View {
    content
      .popoverTip(offersTip ? (SwitchFormatsTip() as any Tip) : nil, arrowEdge: .top)
      .onAppear(perform: update)
      .onChange(of: isPartialPair) { _, _ in update() }
      .onChange(of: formats) { _, _ in update() }
      .onChange(of: isReaderPresented) { _, _ in update() }
  }

  private func update() {
    if SwitchFormatsTipPolicy.completesPair(formats) {
      SwitchFormatsTip().invalidate(reason: .actionPerformed)
    } else if offersTip, SwitchFormatsTip.hasSeenPartialPair == false {
      SwitchFormatsTip.hasSeenPartialPair = true
    }
  }
}
