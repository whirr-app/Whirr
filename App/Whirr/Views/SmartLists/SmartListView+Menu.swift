import AppModel
import Persistence
import SwiftUI

/// The list screen's "…" menu: Select Episodes, Sort by, Download All and Edit Rules. Hidden while
/// selecting, when the selection toolbar takes the bar.
extension SmartListView {
  @ToolbarContentBuilder
  func listMenuToolbar(_ model: SmartListModel) -> some ToolbarContent {
    if model.state == .loaded, let list = model.list {
      ToolbarItem(placement: .topBarTrailing) { listMenu(model, list: list) }
    }
  }

  private func listMenu(_ model: SmartListModel, list: SmartList) -> some View {
    Menu {
      Button(
        SelectionChromePresentation.Screen.smartListEpisodes.invitation,
        systemImage: "checkmark.circle", action: beginSelecting
      )
      .disabled(model.episodes.isEmpty)
      Picker(
        SmartListsPresentation.sortMenuTitle,
        selection: Binding(
          get: { list.rules.sortOrder },
          set: { requestSortOrder($0, model: model) })
      ) {
        ForEach(SmartListSortOrder.allCases, id: \.self) { order in
          Text(SmartListEditorLabels.order(order)).tag(order)
        }
      }
      .pickerStyle(.inline)
      // Download presence changes at every edge of every download; read here, it re-ran the screen.
      IsolatedRead(value: { hasDownloadAllCandidates(model) }) { hasCandidates in
        Button(
          SmartListSelectionPolicy.downloadAllTitle(isSearching: model.isSearching),
          systemImage: MediaActionCopy.download.systemImage
        ) {
          requestDownloadAll(model)
        }
        .disabled(selection.isPerforming || hasCandidates == false)
      }
      Button(SmartListsPresentation.editRulesTitle, systemImage: "slider.horizontal.3") {
        editorRequest = SmartListEditorRequest(mode: .edit(listID: listID), template: .blank)
      }
    } label: {
      Label(SmartListsPresentation.listActionsLabel, systemImage: "ellipsis.circle")
    }
  }

  /// A list that keeps its top N downloaded asks first, since a new order replaces some of them.
  private func requestSortOrder(_ order: SmartListSortOrder, model: SmartListModel) {
    guard order != model.list?.rules.sortOrder else { return }
    if model.sortChangeReplacesDownloads {
      pendingSortOrder = order
    } else {
      Task { await model.setSortOrder(order) }
    }
  }

  func sortConfirmationMessage(_ model: SmartListModel) -> String {
    SmartListsPresentation.sortChangeConfirmationMessage(
      keptCount: model.list?.rules.autoDownloadLimit.rawValue ?? 0)
  }

  /// The list's error and the sort confirmation, kept out of `body`'s chain.
  func listAlerts(_ screen: some View, model: SmartListModel) -> some View {
    screen
      .alert(
        SmartListsPresentation.errorTitle,
        isPresented: Binding(
          get: { model.error != nil },
          set: { if $0 == false { model.clearError() } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(model.error?.message ?? "")
      }
      .alert(
        SmartListsPresentation.sortChangeConfirmationTitle,
        isPresented: Binding(
          get: { pendingSortOrder != nil },
          set: { if $0 == false { pendingSortOrder = nil } })
      ) {
        Button(SmartListsPresentation.sortChangeConfirmationAction) {
          guard let order = pendingSortOrder else { return }
          pendingSortOrder = nil
          Task { await model.setSortOrder(order) }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(sortConfirmationMessage(model))
      }
  }
}
