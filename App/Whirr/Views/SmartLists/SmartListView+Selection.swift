import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// Multiselect over the list's episodes: the shared toolbar and controller, with the batch run by
/// `ItemActionsModel.performBatch`, or by the list itself for Hide. Download All runs through the
/// same controller, so its outcome and failures surface the same way.
extension SmartListView {
  /// The selection toolbar while selecting, the "…" menu otherwise. Held outside `body`'s chain
  /// for the type checker.
  @ToolbarContentBuilder
  func screenToolbar(_ model: SmartListModel) -> some ToolbarContent {
    if editMode.isEditing {
      SelectionToolbar(
        screen: .smartListEpisodes,
        selectedCount: selection.selected.count,
        isEverythingSelected: selection.selected == loadedIDs(model),
        isWorking: selection.isPerforming,
        isSelectAllEnabled: !model.episodes.isEmpty,
        selectAllTitle: SmartListSelectionPolicy.selectAllTitle(
          isEverythingSelected: selection.selected == loadedIDs(model), hasMore: model.hasMore),
        onToggleSelectAll: {
          let ids = loadedIDs(model)
          selection.selected = selection.selected == ids ? [] : ids
        },
        download: {
          IsolatedRead(value: { isDisabled(.download, model) }) { disabled in
            SelectionDownloadControl(
              hasFormatChoice: false, isDisabled: disabled,
              request: { _ in requestSelectionAction(.download, model) })
          }
        },
        markAsFinished: { actionButton(progressAction(model), model) },
        more: { moreMenu(model) },
        destructive: { actionButton(.removeDownload, model, role: .destructive) })
    } else {
      listMenuToolbar(model)
    }
  }

  func loadedIDs(_ model: SmartListModel) -> Set<String> { Set(model.episodes.map(\.id)) }

  func beginSelecting() {
    withAnimation(StateMotion.modeChange(reduceMotion: reduceMotion)) { editMode = .active }
  }

  private func progressAction(_ model: SmartListModel) -> SmartListSelectionAction {
    SmartListSelectionPolicy.progressAction(
      for: model.episodes.filter { selection.selected.contains($0.id) }.map(\.status))
  }

  private func actionButton(
    _ action: SmartListSelectionAction, _ model: SmartListModel, role: ButtonRole? = nil
  ) -> some View {
    // Eligibility reads download presence and the playing episode; isolated, so their changes
    // redraw this button and not the screen.
    IsolatedRead {
      isDisabled(action, model)
    } content: { disabled in
      Button(role: role) {
        requestSelectionAction(action, model)
      } label: {
        Label(action.title, systemImage: action.label.systemImage)
      }
      .disabled(disabled)
    }
  }

  private func moreMenu(_ model: SmartListModel) -> some View {
    Menu {
      actionButton(.addToUpNext, model)
      actionButton(.saveForLater, model)
      Divider()
      actionButton(.hide, model)
    } label: {
      Label(SmartListsPresentation.episodeActionsLabel, systemImage: "ellipsis.circle")
    }
    .disabled(selection.isPerforming || selection.selected.isEmpty)
  }

  // MARK: - Eligibility

  func presence(_ episode: SmartListEpisode) -> ItemDownloadPresence {
    downloadStatus.presence(for: episode.itemID, episodeID: episode.episodeID)
  }

  private func eligible(
    _ action: SmartListSelectionAction, _ model: SmartListModel, ids: Set<String>? = nil
  ) -> [SmartListEpisode] {
    let ids = ids ?? selection.selected
    let nowPlaying = playback.nowPlayingIdentity
    return model.episodes.filter { episode in
      guard ids.contains(episode.id) else { return false }
      let subject = SmartListSelectionPolicy.Subject(
        status: episode.status, isSaved: episode.isSaved, presence: presence(episode),
        offersAddToUpNext: ListeningQueueActionPolicy.availability(
          itemID: episode.itemID, episodeID: episode.episodeID, category: .podcast,
          nowPlaying: nowPlaying
        ).offersAddToUpNext)
      return SmartListSelectionPolicy.accepts(
        action, subject, isPresenceResolved: downloadStatus.hasResolvedEpisodePresence)
    }
  }

  private func isDisabled(_ action: SmartListSelectionAction, _ model: SmartListModel) -> Bool {
    selection.isPerforming || eligible(action, model).isEmpty
  }

  // MARK: - Running

  private func requestSelectionAction(_ action: SmartListSelectionAction, _ model: SmartListModel) {
    let ids = Set(eligible(action, model).map(\.id))
    selection.request(
      action, eligibleIDs: ids,
      requiresConfirmation: SmartListSelectionPolicy.requiresConfirmation(action, count: ids.count),
      run: { performSelectionAction($0, ids: $1, model: model) })
  }

  func performSelectionAction(
    _ action: SmartListSelectionAction, ids: Set<String>, model: SmartListModel
  ) {
    guard let batchAction = action.batchAction else {
      // Hide: one write for the batch, all or nothing, with the banner's undo.
      let episodes = eligible(.hide, model, ids: ids)
      selection.perform(
        ids: { episodes.map(\.id) },
        dismissError: model.clearError,
        batch: { hidden in
          await model.hide(episodes)
          return model.error == nil ? Set(hidden) : []
        },
        exitEditMode: exitSelection)
      return
    }
    performBatch(batchAction, episodes: eligible(action, model, ids: ids))
  }

  /// The shared batch over `ItemActionsModel`, for the selection and for Download All.
  func performBatch(_ action: ItemBatchAction, episodes: [SmartListEpisode]) {
    selection.perform(
      targets: {
        episodes.map { episode in
          let target = ItemBatchTarget(
            itemID: episode.itemID, episodeID: episode.episodeID, category: .podcast,
            durationSeconds: episode.durationSeconds, downloadFormat: .audio)
          return (episode.id, target)
        }
      },
      dismissError: actions.dismissActionError,
      batch: { await actions.performBatch(action, on: $0, playback: playback).succeeded },
      exitEditMode: exitSelection)
  }

  private func exitSelection() {
    guard editMode.isEditing else { return }
    withAnimation(StateMotion.modeChange(reduceMotion: reduceMotion)) { editMode = .inactive }
  }

  var selectionConfirmationMessage: String {
    guard let pending = selection.pending else { return "" }
    return SmartListSelectionPolicy.confirmationMessage(pending.action, count: pending.ids.count)
  }

  // MARK: - Download All

  /// The loaded rows Download All would take, for the menu item's enabled state. The exact set,
  /// across every match, is read when the item is chosen.
  func hasDownloadAllCandidates(_ model: SmartListModel) -> Bool {
    downloadStatus.hasResolvedEpisodePresence && model.episodes.contains { presence($0) == .none }
  }

  func requestDownloadAll(_ model: SmartListModel) {
    Task {
      let candidates = await model.downloadAllCandidates(
        isPresenceResolved: downloadStatus.hasResolvedEpisodePresence, presence: presence)
      guard candidates.episodes.isEmpty == false else { return }
      if SmartListSelectionPolicy.downloadAllRequiresConfirmation(count: candidates.episodes.count) {
        pendingDownloadAll = candidates
      } else {
        performBatch(.download, episodes: candidates.episodes)
      }
    }
  }

  // MARK: - Confirmations

  /// The selection's confirmation and Download All's, kept out of `body`'s chain.
  func batchAlerts(_ screen: some View, model: SmartListModel) -> some View {
    screen
      .alert(
        selection.pending?.action.title ?? "",
        isPresented: Binding(get: { selection.pending != nil }, set: { _ in })
      ) {
        Button("Cancel", role: .cancel) { selection.cancelPending() }
        Button(
          selection.pending?.action.title ?? "",
          role: selection.pending.map { SmartListSelectionPolicy.isDestructive($0.action) } == true
            ? .destructive : nil
        ) {
          selection.confirmPending { performSelectionAction($0, ids: $1, model: model) }
        }
      } message: {
        Text(selectionConfirmationMessage)
      }
      .alert(
        SmartListSelectionPolicy.downloadAllConfirmationTitle,
        isPresented: Binding(
          get: { pendingDownloadAll != nil },
          set: { if $0 == false { pendingDownloadAll = nil } })
      ) {
        Button("Cancel", role: .cancel) {}
        Button(MediaActionCopy.download.title) {
          guard let candidates = pendingDownloadAll else { return }
          pendingDownloadAll = nil
          performBatch(.download, episodes: candidates.episodes)
        }
      } message: {
        Text(
          SmartListSelectionPolicy.downloadAllConfirmationMessage(
            count: pendingDownloadAll?.episodes.count ?? 0,
            exceedsCap: pendingDownloadAll?.exceedsCap ?? false))
      }
  }
}
