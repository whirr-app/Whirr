import AppModel
import DesignSystem
import Persistence
import SwiftUI

extension EnvironmentValues {
  @Entry var episodeCardPresentation: Binding<NavigationModel.PodcastEpisodeRef?>? = nil
  @Entry var episodeArchive: EpisodeArchiveModel? = nil
}

extension ListeningIdentity {
  static func archivable(_ itemID: String, _ episodeID: String) -> Self? {
    guard let id = resolving(itemID: itemID, episodeID: episodeID), case .rssEpisode = id.source else { return nil }
    return id
  }
}

extension ItemContextMenuPresentation {
  /// Add Archive after folding so it stays visible beside a single action or the Progress submenu.
  static func addingArchive(_ row: MediaContextAction, to sections: [[MediaContextAction]]) -> [[MediaContextAction]] {
    var result = sections
    if let index = result.firstIndex(where: { section in
      section.contains { entry in
        if entry.id == MediaItemMenuLayout.Submenu.progress.id { return true }
        guard let action = AppModel.MediaItemAction(actionID: entry.id) else { return false }
        return MediaItemMenuLayout.fold(for: action) == .submenu(.progress)
      }
    }) {
      result[index].append(row)
    } else {
      let removal = result.firstIndex { $0.first?.role == .destructive }
      result.insert([row], at: removal ?? result.endIndex)
    }
    return result
  }
}

struct ArchivableMenuItems: View {
  @Environment(\.episodeCardPresentation) private var episodeCard
  @Environment(\.episodeArchive) private var archive
  let itemID: String
  let episodeID: String?
  let sections: [[MediaContextAction]]
  let onSelect: (MediaContextAction) -> Void

  var body: some View {
    if let episodeID, let archive, let id = ListeningIdentity.archivable(itemID, episodeID) {
      let archived = archive.contains(id)
      let row = EpisodeArchiveButton.row(archived: archived, enabled: archive.loaded && !archive.isWorking)
      MediaActionMenuItems(sections: ItemContextMenuPresentation.addingArchive(row, to: sections)) { selected in
        if selected.id == row.id {
          Task {
            let succeeded = await archive.set([id], archived: !archived)
            // A skipped write also succeeds but has no change to undo.
            if let episodeCard, episodeCard.wrappedValue == .init(itemID: itemID, episodeID: episodeID),
              PodcastEpisodeCardViewPresentation.dismissesAfterArchive(
                restoring: archived, succeeded: succeeded, canUndo: archive.notice?.canUndo == true
              )
            {
              episodeCard.wrappedValue = nil
            }
          }
        } else {
          onSelect(selected)
        }
      }
    } else {
      MediaActionMenuItems(sections: sections, onSelectAction: onSelect)
    }
  }
}

struct EpisodeArchiveButton: View {
  @Environment(\.episodeArchive) private var archive
  let itemID: String
  let episodeID: String
  var isOffered = true

  nonisolated static func row(archived: Bool, enabled: Bool) -> MediaContextAction {
    MediaContextAction(
      id: "episode-archive", label: archived ? "Restore" : "Archive", hint: "",
      systemImage: archived ? "arrow.uturn.backward" : "archivebox", isEnabled: enabled)
  }

  var body: some View {
    if isOffered, let archive, let id = ListeningIdentity.archivable(itemID, episodeID) {
      let archived = archive.contains(id)
      let row = Self.row(archived: archived, enabled: archive.loaded && !archive.isWorking)
      Button(row.label, systemImage: row.systemImage) {
        Task { await archive.set([id], archived: !archived) }
      }
      .disabled(!row.isEnabled)
    }
  }
}

/// Composes one archive model per window and owns what must happen once per window: observing
/// membership, the Undo hold and the VoiceOver announcement. Banners only render the notice, since
/// several screens host one and each reappearance would otherwise announce again.
struct EpisodeArchiveHost: ViewModifier {
  let environment: AppEnvironment
  @State private var archive: EpisodeArchiveModel?
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.dynamicTypeSize) private var typeSize

  private var holdDuration: Duration { voiceOver || typeSize.isAccessibilitySize ? .seconds(24) : .seconds(8) }

  func body(content: Content) -> some View {
    content
      .environment(\.episodeArchive, archive)
      .task(id: ObjectIdentifier(environment)) {
        let model = environment.makeEpisodeArchive()
        model.holdDuration = holdDuration
        archive = model
        await model.observe()
      }
      .onChange(of: holdDuration) { _, hold in archive?.holdDuration = hold }
      .onChange(of: archive?.notice?.id) { _, id in
        guard id != nil, let message = archive?.notice?.message else { return }
        AccessibilityNotification.Announcement(message).post()
      }
  }
}

struct EpisodeArchiveNotice: View {
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.episodeArchive) private var archive
  var body: some View {
    if let archive, let notice = archive.notice {
      // The app's confirmation capsule, so archive reads like every other transient note; Undo
      // and Dismiss ride in its trailing slot.
      PlayerToastBanner(systemImage: PodcastEpisodeRowView.archivedSystemImage, message: notice.message) {
        Spacer(minLength: WhirrSpacing.xSmall)
        if notice.canUndo {
          Button("Undo") { Task { await archive.undo() } }
            .fontWeight(.semibold)
            .tint(.primary)
            .frame(minHeight: WhirrMetric.minimumTouchTarget)
            .disabled(archive.isWorking)
        }
        Button("Dismiss", systemImage: "xmark") { Task { await archive.dismiss(id: notice.id) } }
          .labelStyle(.iconOnly)
          .foregroundStyle(.secondary)
          .frame(minWidth: WhirrMetric.minimumTouchTarget, minHeight: WhirrMetric.minimumTouchTarget)
      }
      .buttonStyle(.borderless)
      .frame(maxWidth: MiniPlayerAccessoryPresentation.contentMaxWidth(for: sizeClass))
      .frame(maxWidth: .infinity)
      .padding(.horizontal, WhirrSpacing.medium)
      .padding(.bottom, WhirrSpacing.xSmall)
    }
  }
}
