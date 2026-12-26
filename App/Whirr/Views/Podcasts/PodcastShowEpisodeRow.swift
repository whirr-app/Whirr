import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// One episode row with its own `body`, so state that moves while the list doesn't is read here:
/// download fraction (every 2%), server-save state (every attempt-table write of a batch save)
/// and printed progress invalidate only visible rows, and the playing row follows the playhead
/// without invalidating the list. The content view resolves list-pass state (saved membership,
/// queue availability, player identity) and passes it as `Inputs`.
struct PodcastShowEpisodeRow: View, Equatable {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  @Environment(\.episodeTranscriptOpener) private var transcriptOpener
  @Environment(\.watchCopies) private var watchCopies
  @Environment(\.offlineAvailability) private var offlineAvailability

  struct Inputs: Equatable {
    let creator: String?
    let isSaved: Bool?
    let queueAvailability: ListeningQueueActionAvailability
    let isCurrentlyPlaying: Bool
    /// In the inputs, so a play or pause redraws the loaded row's pill and no other row.
    let playControl: PodcastEpisodeCardPlayControl
    let isHidden: Bool
    let isCheckingForAds: Bool
  }

  let model: PodcastShowModel
  let playback: PlaybackModel
  let itemID: String
  let episode: PodcastEpisodeSummary
  let inputs: Inputs
  let accent: Color?
  let onSelect: () -> Void
  let onSelectAction: (MediaContextAction) -> Void

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("PodcastShowEpisodeRow")
    #endif
    let row = presentation
    // Read here, so going offline or a download finishing redraws this row alone. The row has no
    // cover, so the whole row takes the cover's offline fade.
    let isUnplayableOffline = offlineAvailability.isUnplayable(
      itemID: itemID, episodeID: episode.id)
    return PodcastEpisodeRowView(
      title: row.title,
      synopsis: row.synopsis,
      dateText: row.dateText,
      durationText: row.durationText,
      progressText: row.progressText,
      playbackStatus: row.playbackStatus,
      playbackStatusText: row.playbackStatusText,
      serverAvailability: row.serverAvailability,
      // The row speaks its states in its value, so the offline copy joins them there.
      serverAvailabilityText: OfflineAvailability.spokenLabel(
        row.serverAvailabilityText, isUnplayable: isUnplayableOffline),
      deviceStatus: liveDeviceStatus(row),
      downloadAction: row.downloadAction,
      watchMark: PodcastShowViewPresentation.watchMark(
        for: watchCopies?.watchCopyState(itemID: itemID, episodeID: episode.id)),
      playPill: row.playPill.state,
      // Offline, an episode with no file here cannot start, but the loaded one still pauses.
      isPlayPillEnabled: isUnplayableOffline == false || row.playPill.tap.startsSession == false,
      accent: accent,
      isCheckingForAds: inputs.isCheckingForAds,
      isArchived: episode.isArchived,
      selectionAccessibilityHint: "Opens the episode.",
      contextMenuAccessibilityLabel: "Episode actions",
      contextMenuAccessibilityHint:
        "Shows playback, saved, navigation, download, and progress actions.",
      contextActionSections: row.actionSections + archiveActions,
      onSelect: onSelect,
      onSelectAction: onSelectAction,
      onPlayPill: { [playback, itemID, episodeID = episode.id] in
        let tap = row.playPill.tap
        Task { await playback.performPlayPillTap(tap, itemID: itemID, episodeID: episodeID) }
      }
    )
    .modifier(CoverOfflineDim(isDimmed: isUnplayableOffline))
  }

  private var archiveActions: [[MediaContextAction]] {
    guard model.isNativeFeed else { return [] }
    return [
      [
        MediaContextAction(
          id: "episodeArchive", label: episode.isArchived ? "Restore" : "Archive",
          hint: episode.isArchived ? "Returns to the show" : "Hides from Latest Episodes and the show",
          systemImage: episode.isArchived ? "arrow.uturn.backward" : "archivebox")
      ]
    ]
  }

  /// The row's presentation, built here because the server-save availability it folds into the
  /// action sections is the part of a row that changes during a batch save.
  private var presentation: PodcastShowViewPresentation.Episode {
    let serverSave: NativeEpisodeServerSaveAvailability
    let serverRemove: NativeEpisodeServerSaveAvailability
    if model.serverSave.isBatchServerSaveMember(episode.id) {
      // The batch owns these rows until its outcome lands; row actions must not race it.
      serverSave = .disabled(.unavailable)
      serverRemove = .hidden
    } else {
      let status = model.serverSave.serverSaveStatus(for: episode.id)
      serverSave = NativeEpisodeServerSaveStatus.saveAvailability(
        capability: model.serverSave.serverMutationCapability,
        isNativeFeed: model.isNativeFeed,
        isCredentialedFeed: model.serverSave.isCredentialedNativeFeed,
        status: status)
      serverRemove = NativeEpisodeServerSaveStatus.removeAvailability(
        capability: model.serverSave.serverMutationCapability,
        isNativeFeed: model.serverSave.hostsServerSaveRemoval,
        status: status,
        preflightPresence: model.serverSave.serverSavePreflightPresence(for: episode.id))
    }
    return PodcastShowViewPresentation.episode(
      episode,
      progressSeconds: playback.listPositionSeconds(
        itemID: itemID, episodeID: episode.id, persisted: episode.progressSeconds),
      creator: inputs.creator,
      isSaved: inputs.isSaved,
      queueAvailability: inputs.queueAvailability,
      isCurrentlyPlaying: inputs.isCurrentlyPlaying,
      playControl: inputs.playControl,
      isHidden: inputs.isHidden,
      serverSave: serverSave,
      serverRemove: serverRemove,
      offersTranscript: transcriptOpener != nil,
      watchCopy: watchCopies?.watchCopy(itemID: itemID, episodeID: episode.id),
      shareURL: PodcastShareGate.shareableURL(
        episode.linkURL,
        credentialReadCleared: model.serverSave.isCredentialReadCompleteWithNoCredential),
      isNativeFeed: model.isNativeFeed)
  }

  /// Lets the list skip a row whose own values did not change. The closures are rebuilt on every
  /// list pass and are left out: they capture the episode, `itemID`, the creator and the page
  /// accent, which are compared here or move with `accent`. The models are compared by identity;
  /// what the row reads from them in `body` invalidates the row directly.
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.episode == rhs.episode && lhs.inputs == rhs.inputs && lhs.itemID == rhs.itemID
      && lhs.accent == rhs.accent && lhs.model === rhs.model && lhs.playback === rhs.playback
  }

  /// The list reports a downloading row as fraction `0`; the ring's fraction is resolved here
  /// from the progress projection. Only a `.downloading` row with a known total asks the model,
  /// so other rows register no dependency on the progress map.
  private func liveDeviceStatus(
    _ row: PodcastShowViewPresentation.Episode
  ) -> PodcastEpisodeDeviceDownloadStatus {
    guard case .downloading = episode.downloadStatus, episode.isDownloadSizeKnown,
      let fraction = model.downloadProgressFraction(for: episode.id)
    else { return row.deviceStatus }
    return PodcastShowViewPresentation.deviceStatus(
      for: .downloading(progressFraction: fraction),
      isDownloadSizeKnown: episode.isDownloadSizeKnown)
  }
}
