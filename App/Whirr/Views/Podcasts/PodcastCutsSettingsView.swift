import AppModel
import DesignSystem
import Persistence
import SwiftUI

struct PodcastCutsSettingsView: View {
  enum Choice: Hashable {
    case preset(Int)
    case custom
  }

  private typealias Edge = ShowPodcastCutsModel.Edge
  private static let presets = [0, 15, 30, 45, 60, 90, 120]

  let itemID: String
  let store: PodcastCutStore
  @Bindable var model: ShowPodcastCutsModel
  @State private var editing: Edge?
  @State private var pendingEdit: (edge: Edge, seconds: Int)?

  var body: some View {
    Form {
      if let saved = model.saved {
        section(.intro, seconds: saved.intro)
        section(.outro, seconds: saved.outro)
      }
    }
    .navigationTitle("Intro & outro")
    .navigationBarTitleDisplayMode(.inline)
    // The show form's observation ends when the navigation push takes it off screen.
    .task(id: itemID) { await model.observe(store.observe(itemID: itemID), itemID: itemID) }
    .sheet(item: $editing, onDismiss: commitEdit) { edge in
      if let saved = model.saved {
        PodcastCutDurationSheet(title: edge.rawValue, seconds: edge.seconds(in: saved)) { seconds in
          pendingEdit = (edge, seconds)
          editing = nil
        }
        .adaptiveSheetPresentation(role: .form, compactDetents: [.height(360), .large])
      }
    }
    .alert("Couldn’t save this setting", isPresented: $model.failed) {
      Button("OK", role: .cancel) {}
    }
  }

  private func section(_ edge: Edge, seconds: Int) -> some View {
    Section(edge.rawValue) {
      SettingsPresetGrid(
        chips: Self.chips(seconds: seconds), offersAdd: false, addLabel: "",
        onSelect: { choice in
          switch choice {
          case .custom: editing = edge
          case .preset(let value): save(edge, seconds: value)
          }
        },
        onRemove: { _ in }, onAdd: {}
      )
      .disabled(model.saving)
    }
  }

  static func chips(seconds: Int) -> [SettingsPresetGrid<Choice>.Chip] {
    var chips = presets.map { value in
      SettingsPresetGrid<Choice>.Chip(
        id: .preset(value), title: shortLabel(value),
        accessibilityLabel: PodcastCutSettingsSection.label(value), isSelected: seconds == value)
    }
    let custom = !presets.contains(seconds)
    chips.append(
      .init(
        id: .custom, title: custom ? shortLabel(seconds) : "Custom",
        accessibilityLabel: custom ? "Custom, \(PodcastCutSettingsSection.label(seconds))" : "Custom",
        isSelected: custom))
    return chips
  }

  private static func shortLabel(_ seconds: Int) -> String {
    if seconds == 0 { return "Off" }
    if seconds < 60 { return "\(seconds)s" }
    let minutes = "\(seconds / 60)m"
    return seconds % 60 == 0 ? minutes : "\(minutes) \(seconds % 60)s"
  }

  private func commitEdit() {
    guard let edit = pendingEdit else { return }
    pendingEdit = nil
    save(edit.edge, seconds: edit.seconds)
  }

  private func save(_ edge: Edge, seconds: Int) {
    Task {
      await model.save(edge: edge, seconds: seconds, itemID: itemID, store: store)
    }
  }
}
