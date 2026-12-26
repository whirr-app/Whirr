import AppModel
import DesignSystem
import PlayerCore
import SwiftUI

/// The receipt for an ad skip: "Skipped 0:32 of ads", with Undo
/// unless the skip ended the episode. Only the in-app player shows it.
enum AdSkipReceiptPresentation {
  nonisolated static let visibleDuration: Duration = .seconds(8)
  nonisolated static let voiceOverVisibleDuration: Duration = .seconds(30)
  static let undoTitle = "Undo"
  static let undoActionName = "Undo Ad Skip"

  /// "Skipped 0:32 of ads", with no separator glyph. A length, so unpadded minutes,
  /// unlike the playhead's "00:32".
  nonisolated static func text(for receipt: PlaybackSkipReceipt) -> String {
    let seconds = Int(duration(of: receipt).rounded())
    let remainder = seconds % 60
    return "Skipped \(seconds / 60):\(remainder < 10 ? "0" : "")\(remainder) of ads"
  }

  /// "Skipped 32 seconds of ads", for VoiceOver.
  nonisolated static func announcement(for receipt: PlaybackSkipReceipt) -> String {
    let seconds = Int(duration(of: receipt).rounded())
    let spoken = Duration.seconds(seconds).formatted(
      .units(allowed: [.minutes, .seconds], width: .wide))
    return "Skipped \(spoken) of ads"
  }

  private nonisolated static func duration(of receipt: PlaybackSkipReceipt) -> Double {
    max(0, receipt.range.end - receipt.range.start)
  }

  /// What a surface shows once `PlaybackModel.lastSkip` changes to `lastSkip`. A new skip
  /// replaces the receipt; an undone or superseded one goes from every surface. A receipt without
  /// Undo, which the model clears when the next item loads, stays out its time.
  nonisolated static func shown(after lastSkip: PlaybackSkipReceipt?, showing: PlaybackSkipReceipt?)
    -> PlaybackSkipReceipt?
  {
    if let lastSkip { return lastSkip }
    return showing?.canUndo == true ? nil : showing
  }

  /// Called by every surface that sees a skip. The first call for a skip announces it and starts
  /// its clock, so the mini and expanded players neither both speak nor disagree about how long
  /// is left.
  @MainActor
  static func note(_ receipt: PlaybackSkipReceipt) {
    guard current?.receipt != receipt else { return }
    current = (receipt, .now)
    AccessibilityNotification.Announcement(announcement(for: receipt)).post()
  }

  /// How long a surface keeps a receipt.
  nonisolated static func lifetime(extendsForVoiceOver: Bool, voiceOverEnabled: Bool) -> Duration {
    extendsForVoiceOver && voiceOverEnabled ? voiceOverVisibleDuration : visibleDuration
  }

  /// How long `receipt` has left on screen, or nil once its time is up or if it was never seen.
  @MainActor
  static func remaining(for receipt: PlaybackSkipReceipt, within lifetime: Duration = visibleDuration)
    -> Duration?
  {
    guard let current, current.receipt == receipt else { return nil }
    let left = lifetime - (ContinuousClock.now - current.seenAt)
    return left > .zero ? left : nil
  }

  @MainActor private static var current: (receipt: PlaybackSkipReceipt, seenAt: ContinuousClock.Instant)?
}

/// Follows `PlaybackModel.lastSkip` for one surface. A skip shows until `visibleDuration` after it
/// happened, including on a surface that appears part way through, such as the expanded player
/// opened from the mini player to reach Undo. With `extendsForVoiceOver`, it stays longer under
/// VoiceOver (`voiceOverVisibleDuration`), since a timed control could go before it is reached.
struct AdSkipReceiptTracker: ViewModifier {
  let playback: PlaybackModel
  @Binding var visible: PlaybackSkipReceipt?
  let extendsForVoiceOver: Bool

  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

  private var lifetime: Duration {
    AdSkipReceiptPresentation.lifetime(
      extendsForVoiceOver: extendsForVoiceOver, voiceOverEnabled: voiceOverEnabled)
  }

  func body(content: Content) -> some View {
    content
      .onAppear {
        guard let receipt = playback.lastSkip else { return }
        let left = AdSkipReceiptPresentation.remaining(
          for: receipt, within: lifetime)
        if left != nil { visible = receipt }
      }
      .onChange(of: playback.lastSkip) { _, receipt in
        if let receipt { AdSkipReceiptPresentation.note(receipt) }
        visible = AdSkipReceiptPresentation.shown(after: receipt, showing: visible)
      }
      .task(id: visible) {
        guard let receipt = visible else { return }
        if let remaining = AdSkipReceiptPresentation.remaining(for: receipt, within: lifetime) {
          try? await Task.sleep(for: remaining)
        }
        if Task.isCancelled == false, visible == receipt { visible = nil }
      }
  }
}

extension View {
  func tracksAdSkipReceipt(
    _ playback: PlaybackModel, visible: Binding<PlaybackSkipReceipt?>, extendsForVoiceOver: Bool
  ) -> some View {
    modifier(
      AdSkipReceiptTracker(
        playback: playback, visible: visible, extendsForVoiceOver: extendsForVoiceOver))
  }
}

/// Use the same selected hue as the show name, adjusted against the player's actual page.
/// Resolve it only while a receipt is on screen. The transport and progress colours are separate.
struct AdSkipUndoArtwork: Equatable {
  let accent: CoverAccentHSB
  let background: WhirrRGBColor

  var lightInk: WhirrRGBColor? {
    guard
      let mark = CoverWash.from(
        hue: accent.hue, saturation: accent.saturation, brightness: accent.brightness
      ).lightAccent
    else { return nil }
    return nonTextContrastColor(preferred: mark.rgbColor, on: background, minimumRatio: 4.5)
  }
}

extension EnvironmentValues {
  @Entry var adSkipUndoArtwork: AdSkipUndoArtwork? = nil
}

/// The whole pill is Undo. Keep the spoken duration even when only the action fits.
struct AdSkipReceiptCapsule: View {
  /// The narrowest slot the timeline reserves between its clocks for an Undo-only pill, with room
  /// for "Undo" at the pill's largest type size.
  static let undoOnlyWidth: CGFloat = 80

  let receipt: PlaybackSkipReceipt
  let onUndo: () -> Void
  let onDismiss: () -> Void

  @Environment(\.ambientProgressFill) private var accent
  @Environment(\.adSkipUndoArtwork) private var artwork
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Group {
      if receipt.canUndo {
        Button(action: onUndo) {
          pill
            .frame(minHeight: WhirrMetric.minimumTouchTarget, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AdSkipReceiptPresentation.undoActionName)
        .accessibilityValue(AdSkipReceiptPresentation.announcement(for: receipt))
        .accessibilityIdentifier(PlayerAccessibilityID.adSkipUndo)
      } else {
        pill
          .accessibilityLabel(AdSkipReceiptPresentation.announcement(for: receipt))
          .accessibilityIdentifier(PlayerAccessibilityID.adSkipReceipt)
      }
    }
    .accessibilityAction(named: "Dismiss", onDismiss)
  }

  private var pill: some View {
    GlassContainer(in: Capsule()) {
      ViewThatFits(in: .horizontal) {
        label(AdSkipReceiptPresentation.text(for: receipt))
        label("Ads skipped")
        if receipt.canUndo { label(nil) }
      }
      .font(.caption.weight(.semibold))
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .padding(.horizontal, WhirrSpacing.small)
      .frame(minWidth: WhirrMetric.minimumTouchTarget, minHeight: 30)
    }
  }

  private func label(_ summary: String?) -> some View {
    HStack(spacing: WhirrSpacing.xxSmall) {
      if let summary { Text(summary) }
      if receipt.canUndo {
        if summary != nil { Text("·").foregroundStyle(.secondary) }
        Text(AdSkipReceiptPresentation.undoTitle)
          .foregroundStyle(colorScheme == .dark ? accent ?? .mint : artwork?.lightInk?.color ?? .primary)
      }
    }
  }
}

/// Floats the loaded episode's analysis status just above the player controls, over the metadata, or
/// the one-time offer when the setting is off. Both give way while a skip receipt shows between the clocks: a receipt is
/// news, the status is not.
struct AdSkipStatusOverlay: ViewModifier {
  /// What the overlay draws.
  enum Slot: Equatable {
    case status(AdSkipStatusPresentation.Content)
    case offer
    case none

    /// The status, else the offer when the setting is off; neither while a receipt shows.
    static func resolve(
      receiptShowing: Bool, status: AdSkipStatusPresentation.Content?, offerEligible: Bool
    ) -> Slot {
      if receiptShowing { return .none }
      if let status { return .status(status) }
      return offerEligible ? .offer : .none
    }
  }

  let playback: PlaybackModel
  @State private var status: AdSkipStatusPresentation.Content?
  @State private var receipt: PlaybackSkipReceipt?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var slot: Slot {
    .resolve(
      receiptShowing: receipt != nil, status: status,
      offerEligible: playback.adAnalysisStatus == .notEnabled)
  }

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .top) {
        ZStack {
          switch slot {
          case .status(let status):
            AdSkipStatusCapsule(content: status, onCheckNow: { playback.checkLoadedEpisodeForAds() })
              .transition(.opacity)
          case .offer:
            AdSkipOfferSlot(playback: playback)
              .transition(.opacity)
          case .none:
            EmptyView()
          }
        }
        .animation(reduceMotion ? nil : .snappy, value: slot)
        .alignmentGuide(.top) { $0[.bottom] + WhirrSpacing.small }
      }
      .modifier(AdSkipStatusTracker(playback: playback, content: $status))
      .tracksAdSkipReceipt(playback, visible: $receipt, extendsForVoiceOver: true)
  }
}
