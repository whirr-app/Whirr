import AppModel
import DesignSystem
import SwiftUI

/// Read Along's transport over the page: play/pause, the player's
/// own skip intervals, Resume Following or Find It Again when following has stopped, and a close
/// that stops following and leaves the audio playing. It fades with the chrome while following
/// plays, and stays while it has something to say (`ReaderReadAlongChrome`).
///
/// Following never moves VoiceOver focus: the pill announces only a change of status, never the
/// sentence being read (RA.5).
struct ReaderReadAlongPill: View {
  let status: ReadAlongStatus
  /// Nil when the reader was opened without the player, as previews and tests are.
  let transport: PlayerTransportIntents?
  let onResume: () -> Void
  let onFindAgain: () -> Void
  let onClose: () -> Void

  @AppStorage(SkipIntervalConfiguration.backwardStorageKey) private var storedBackward = 0
  @AppStorage(SkipIntervalConfiguration.forwardStorageKey) private var storedForward = 0

  private var backSeconds: Int {
    SkipIntervalConfiguration.resolvedSeconds(storedBackward, forward: false)
  }

  private var forwardSeconds: Int {
    SkipIntervalConfiguration.resolvedSeconds(storedForward, forward: true)
  }

  var body: some View {
    GlassContainer(in: Capsule()) {
      VStack(spacing: 4) {
        if let message = ReaderCopy.readAlongMessage(status) {
          Text(message)
            .font(WhirrTypeToken.subheadline.font.weight(.semibold))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
        controls
      }
      .buttonStyle(.plain)
      .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: 420)
    .padding(.horizontal, 16)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(ReaderAccessibilityID.readAlongPill)
    .onChange(of: status) { _, status in
      if let message = ReaderCopy.readAlongMessage(status) {
        AccessibilityNotification.Announcement(message).post()
      }
    }
  }

  private var controls: some View {
    HStack(spacing: 0) {
      if let transport {
        iconButton(
          SkipIntervalConfiguration.systemImage(seconds: backSeconds, forward: false),
          label: SkipIntervalConfiguration.accessibilityLabel(seconds: backSeconds, forward: false)
        ) { transport.skip(by: -Double(backSeconds)) }
        PlayPauseButton(transport: transport)
        iconButton(
          SkipIntervalConfiguration.systemImage(seconds: forwardSeconds, forward: true),
          label: SkipIntervalConfiguration.accessibilityLabel(seconds: forwardSeconds, forward: true)
        ) { transport.skip(by: Double(forwardSeconds)) }
      }
      if let recovery {
        Button(action: recovery.action) {
          Text(recovery.title)
            .font(WhirrTypeToken.subheadline.font.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier(ReaderAccessibilityID.readAlongResume)
      }
      iconButton("xmark", label: ReaderCopy.readAlongStop, action: onClose)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier(ReaderAccessibilityID.readAlongClose)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
  }

  /// Resume Following after a user move; Find It Again once the place is lost (§4.7).
  private var recovery: (title: String, action: () -> Void)? {
    switch status {
    case .pausedByUser: (ReaderCopy.readAlongResume, onResume)
    case .lost: (ReaderCopy.readAlongFindAgain, onFindAgain)
    default: nil
    }
  }

  private func iconButton(
    _ systemImage: String, label: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.title2.weight(.semibold))
        .frame(minWidth: 56, minHeight: 56)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(label)
  }
}

/// Reads the player's intent for this book, so the pill's glyph follows play and pause made
/// anywhere: the lock screen, a headset or the sleep timer.
private struct PlayPauseButton: View {
  let transport: PlayerTransportIntents

  private var isPlaying: Bool { transport.playback.isPlaybackIntended(for: transport.itemID) }

  var body: some View {
    Button(action: transport.toggle) {
      Image(systemName: isPlaying ? "pause.fill" : "play.fill")
        .font(.largeTitle)
        .frame(minWidth: 64, minHeight: 56)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(isPlaying ? ReaderCopy.readAlongPause : ReaderCopy.readAlongPlay)
    .accessibilityIdentifier(ReaderAccessibilityID.readAlongPlayPause)
  }
}
