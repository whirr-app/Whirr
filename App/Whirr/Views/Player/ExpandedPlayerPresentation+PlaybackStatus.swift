import AppModel
import Persistence
import PlayerCore
import SyncEngine

extension ExpandedPlayerPresentation {

  nonisolated struct RemotePlaybackPresentation: Equatable {
    let subtitle: String
    let banner: ConnectivityStatusDescription

    var systemImage: String {
      banner.systemImage
    }
  }

  nonisolated enum StatusBanner: Equatable {
    case buffering
    case offline(RemotePlaybackPresentation)
    case recoverableError(message: String)
    case unrecoverableError(message: String)
  }

  nonisolated struct MiniPlayerStatus: Equatable {
    let subtitle: String
    let systemImage: String?
  }

  /// One presentation answer for both player surfaces. `PlaybackAvailability` owns the rule;
  /// this supplies the copy.
  static func remotePlaybackPresentation(
    phase: PlaybackModel.Phase,
    isStreamingSource: Bool,
    reachability: ServerReachability,
    itemID: String? = nil
  ) -> RemotePlaybackPresentation? {
    guard
      let reason = PlaybackAvailability.unavailableReason(
        phase: phase, isStreamingSource: isStreamingSource, reachability: reachability,
        itemID: itemID)
    else { return nil }

    let banner = ConnectivityStatusCopy.status(for: reason)
    return RemotePlaybackPresentation(
      subtitle: PlaybackUnavailableCopy.subtitle(for: reason), banner: banner)
  }

  /// The mini-player's subtitle shows the author unless a remote stream is unavailable, when
  /// status outranks it because the transport is the useful fact. A `chapterTitle` (supplied only
  /// by the regular-width bar, which has room for it) leads the author in the healthy case and
  /// yields to status the same way.
  static func miniPlayerStatus(
    author: String?,
    phase: PlaybackModel.Phase,
    isStreamingSource: Bool,
    reachability: ServerReachability,
    itemID: String? = nil,
    startFailureMessage: String? = nil,
    chapterTitle: String? = nil
  ) -> MiniPlayerStatus {
    if let remotePlayback = remotePlaybackPresentation(
      phase: phase, isStreamingSource: isStreamingSource, reachability: reachability,
      itemID: itemID)
    {
      return MiniPlayerStatus(
        subtitle: remotePlayback.subtitle, systemImage: remotePlayback.systemImage)
    }
    // A failed start stops audio without any visible transport change, and the mini player is
    // what the listener looks at first. The author here would make a title that is not playing
    // look like one that is.
    if phase == .recoverableError {
      return MiniPlayerStatus(
        subtitle: startFailureMessage ?? phase.copyText,
        systemImage: "exclamationmark.triangle")
    }
    if let chapterTitle = chapterTitle.map(ChapterTitleFormatting.compact) {
      let subtitle = author.map { "\(chapterTitle) · \($0)" } ?? chapterTitle
      return MiniPlayerStatus(subtitle: subtitle, systemImage: nil)
    }
    return MiniPlayerStatus(subtitle: author ?? phase.copyText, systemImage: nil)
  }

  /// The offline result is checked before the buffering debounce. A proven unreachable server is
  /// worth naming at once, while ordinary buffering keeps its grace period so transport controls
  /// do not move during normal playback.
  static func statusBanner(
    phase: PlaybackModel.Phase,
    isStreamingSource: Bool,
    reachability: ServerReachability,
    isBufferingDebounced: Bool,
    itemID: String? = nil,
    startFailureMessage: String? = nil
  ) -> StatusBanner? {
    if let remotePlayback = remotePlaybackPresentation(
      phase: phase, isStreamingSource: isStreamingSource, reachability: reachability,
      itemID: itemID)
    {
      return .offline(remotePlayback)
    }

    switch phase {
    case .buffering where isBufferingDebounced:
      return .buffering
    case .stalled:
      // ABS stalls resolve through `remotePlaybackPresentation` above with server-specific copy.
      // A device-owned feed has no ABS reachability explanation, but the retry action is still
      // valid and must stay visible after the terminal stall has torn down its dead session.
      guard isStreamingSource, let itemID,
        PodcastSourceIdentity(itemId: itemID)?.rssFeedId != nil
      else { return nil }
      return .recoverableError(message: PlaybackCopy.nativeFeedStalled)
    case .recoverableError:
      return .recoverableError(message: startFailureMessage ?? phase.copyText)
    case .unrecoverableError:
      return .unrecoverableError(message: phase.copyText)
    default:
      return nil
    }
  }
}
